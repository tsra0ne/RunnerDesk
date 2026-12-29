import Foundation

actor RunnerManager {
    nonisolated let files: RunnerFiles
    private let github: GitHubClient
    private let launch: LaunchAgent

    init(files: RunnerFiles = .standard, github: GitHubClient = GitHubClient(), launch: LaunchAgent = LaunchAgent()) {
        self.files = files
        self.github = github
        self.launch = launch
    }

    func records() throws -> [RunnerRecord] { try files.records() }
    func checkLogin() async throws { try await github.checkLogin() }

    func create(_ draft: RunnerDraft) throws -> UUID {
        let (scope, name, labels) = try draft.validated()
        if try files.records().contains(where: {
            $0.scope.kind == scope.kind && $0.scope.path.caseInsensitiveCompare(scope.path) == .orderedSame &&
                $0.name.caseInsensitiveCompare(name) == .orderedSame
        }) {
            throw RunnerError("That runner is already in Runner Desk. Select it in the sidebar to finish setup or manage it.")
        }
        let id = UUID()
        let directory = draft.parent.standardizedFileURL.resolvingSymlinksInPath()
            .appending(path: "\(name)-\(id.uuidString.lowercased())", directoryHint: .isDirectory)
        let record = RunnerRecord(id: id, scope: scope, name: name, labels: labels,
                                  directory: directory, background: draft.startup != .session, startup: draft.startup)
        try files.save(record)
        return id
    }

    func install(_ id: UUID, progress: @Sendable (String) async -> Void) async throws {
        var record = try files.get(id)
        guard !record.removing, !record.isExternal else {
            throw RunnerError("Setup is available for runners created in Runner Desk.")
        }

        await progress("Checking GitHub access")
        if let registeredID = try files.localRegistration(of: record) {
            guard record.remoteID == nil || registeredID == record.remoteID else {
                throw RunnerError("The local registration ID has changed. Review the runner on GitHub before continuing.")
            }
            record.remoteID = registeredID
            try files.save(record)
        } else {
            guard record.remoteID == nil else {
                throw RunnerError("The local runner registration is missing. Remove this runner and set it up again.")
            }
            try await requireAvailableName(for: record)
        }

        if !record.prepared {
            try files.prepareDirectory(for: record)
            let archive = try await github.latestArchive(for: .current)
            await progress("Downloading GitHub Actions runner")
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 60
            configuration.timeoutIntervalForResource = 600
            let session = URLSession(configuration: configuration)
            defer { session.finishTasksAndInvalidate() }
            let downloaded: URL
            let response: URLResponse
            do {
                (downloaded, response) = try await session.download(from: archive.url)
            } catch {
                throw RunnerError("Could not download GitHub’s runner package. Check your network and retry.")
            }
            defer { try? FileManager.default.removeItem(at: downloaded) }
            guard let response = response as? HTTPURLResponse, response.statusCode == 200 else {
                throw RunnerError("GitHub could not serve the runner package. Try again.")
            }
            await progress("Verifying SHA-256 checksum")
            try GitHubClient.verify(downloaded, sha256: archive.sha256)
            await progress("Extracting runner package")
            let package = try files.resetPackage(for: record)
            let extraction = try await Commands.run(
                URL(fileURLWithPath: "/usr/bin/tar"), ["-xzf", downloaded.path, "-C", package.path], timeout: 120
            )
            guard extraction.status == 0 else {
                throw RunnerError("Could not extract the runner package. Check disk space and write access, then retry.")
            }
            record.prepared = true
            try files.save(record)
        }

        if record.remoteID == nil {
            await progress("Registering runner with GitHub")
            try files.requireOwnership(of: record)
            let package = files.package(of: record)
            let config = package.appending(path: "config.sh")
            let token = try await github.registrationToken(for: record.scope)
            record.registrationAttempted = true
            try files.save(record)
            var environment = Commands.environment
            environment["ACTIONS_RUNNER_INPUT_TOKEN"] = token
            var arguments = ["--unattended", "--url", record.scope.url.absoluteString, "--name", record.name, "--work", "_work"]
            if !record.labels.isEmpty { arguments += ["--labels", record.labels.joined(separator: ",")] }
            let configured = try await Commands.run(config, arguments, in: package,
                                                     environment: environment, timeout: 90, capture: false)
            if let registeredID = try files.localRegistration(of: record) {
                record.remoteID = registeredID
                try files.save(record)
            }
            guard configured.status == 0, record.remoteID != nil else {
                throw RunnerError("GitHub’s runner configuration did not finish. Check the runner name, scope permissions, or organization runner policy, then retry setup.")
            }
        }

        await progress("Starting local runner")
        try await start(id)
    }

    func snapshot(_ record: RunnerRecord) async -> RunnerSnapshot {
        async let local = localState(for: record)
        var snapshot = RunnerSnapshot()
        do {
            if record.remoteRemoved {
                snapshot.github = .missing
            } else if let id = record.remoteID {
                let remote = try await github.runner(in: record.scope, id: id)
                snapshot.github = remote?.state ?? .missing
                snapshot.labels = remote?.labels.map(\.name)
            } else {
                snapshot.github = .unregistered
            }
        } catch {
            snapshot.github = .unavailable
            snapshot.githubError = error.localizedDescription
        }
        snapshot.local = await local
        snapshot.checkedAt = Date()
        return snapshot
    }

    func events(_ record: RunnerRecord) throws -> [DiagnosticEvent] {
        try files.recentEvents(for: record)
    }

    func start(_ id: UUID) async throws {
        let record = try files.get(id)
        guard !record.removing, !record.isExternal, let registeredID = record.remoteID,
              try files.localRegistration(of: record) == registeredID else {
            throw RunnerError("This runner needs a completed GitHub registration before it can start.")
        }
        try await launch.start(record, package: files.package(of: record))
    }

    func stop(_ id: UUID) async throws {
        let record = try files.get(id)
        guard !record.isExternal else { throw RunnerError("Control this runner from its original installation.") }
        try await launch.stop(record)
    }

    func restart(_ id: UUID) async throws {
        let record = try files.get(id)
        if record.startupMode == .boot {
            guard !record.isExternal, !record.removing, let registeredID = record.remoteID,
                  try files.localRegistration(of: record) == registeredID else {
                throw RunnerError("This runner needs a completed GitHub registration before it can restart.")
            }
            try await launch.restartBootService(record, package: files.package(of: record))
        } else {
            try await stop(id)
            try await start(id)
        }
    }

    func changeStartup(_ id: UUID, to startup: RunnerStartup) async throws {
        var record = try files.get(id)
        guard !record.isExternal, !record.removing, let registeredID = record.remoteID,
              try files.localRegistration(of: record) == registeredID else {
            throw RunnerError("Finish this runner’s setup in Runner Desk before changing its startup mode.")
        }
        guard record.startupMode != startup else { return }
        try await launch.stop(record)
        record.startup = startup
        try files.save(record)
        try await start(id)
    }

    func discover(in folder: URL?) throws -> DiscoveryResult {
        try RunnerDiscovery.scan(folder: folder, existing: files.records(), files: files)
    }

    func importRunner(_ candidate: DiscoveredRunner) throws -> UUID {
        guard let fresh = RunnerDiscovery.inspect(candidate.directory, service: candidate.service),
              fresh.remoteID == candidate.remoteID, fresh.scope == candidate.scope else {
            throw RunnerError("The external runner’s configuration changed. Search again before adding it.")
        }
        let found = try files.records()
        if let existing = found.first(where: { fresh.matches($0, files: files) }) { return existing.id }
        let record = RunnerRecord(
            id: UUID(), scope: fresh.scope, name: fresh.name, labels: [],
            directory: fresh.directory, background: true, prepared: true, remoteID: fresh.remoteID,
            external: ExternalInstallation(service: fresh.service)
        )
        try files.save(record)
        return record.id
    }

    func forgetExternalRunner(_ id: UUID) throws {
        guard try files.get(id).isExternal else { throw RunnerError("Use Remove for runners created in Runner Desk.") }
        try files.forget(id)
    }

    func remove(_ id: UUID, progress: @Sendable (String) async -> Void) async throws -> RemovalResult {
        var record = try files.get(id)
        guard !record.isExternal else { throw RunnerError("Use Forget to remove an external runner from Runner Desk.") }
        if record.remoteID == nil, !record.localRemoved {
            record.remoteID = try files.localRegistration(of: record)
        }
        record.removing = true
        try files.save(record)

        var localSummary = "Cleaned up"
        var remoteSummary = record.remoteID == nil ? "No registration found" : "Deregistered"

        if !record.localRemoved {
            await progress("Stopping local runner")
            if record.prepared || record.remoteID != nil {
                do {
                    try await launch.stop(record)
                } catch {
                    return RemovalResult(
                        remote: record.remoteRemoved ? remoteSummary : "Waiting for the local runner to stop.",
                        local: error.localizedDescription, complete: false
                    )
                }
            }
        }

        if !record.remoteRemoved {
            await progress("Deregistering from GitHub")
            do {
                if let remoteID = record.remoteID {
                    try await github.deleteRunner(in: record.scope, id: remoteID)
                } else if record.registrationAttempted {
                    try await requireAvailableName(for: record)
                }
                record.remoteRemoved = true
                try files.save(record)
            } catch {
                record.remoteRemoved = false
                remoteSummary = error.localizedDescription
            }
        }

        if !record.localRemoved {
            await progress("Cleaning up local runner files")
            do {
                try files.removeDirectory(for: record)
                record.localRemoved = true
                try files.save(record)
            } catch {
                record.localRemoved = false
                localSummary = error.localizedDescription
            }
        }

        let complete = record.remoteRemoved && record.localRemoved
        if complete { try files.forget(record.id) }
        return RemovalResult(remote: remoteSummary, local: localSummary, complete: complete)
    }

    func activeSessionRunners() async throws -> [RunnerRecord] {
        var active: [RunnerRecord] = []
        for record in try files.records() where record.startupMode == .session && !record.isExternal && record.remoteID != nil && !record.localRemoved {
            if try await launch.state(of: record).isActive { active.append(record) }
        }
        return active
    }

    private func localState(for record: RunnerRecord) async -> LocalState {
        if let external = record.external {
            guard let local = RunnerDiscovery.inspect(record.directory, service: external.service),
                  local.remoteID == record.remoteID, local.scope == record.scope else { return .unavailable }
            return await launch.externalState(of: local)
        }
        guard record.prepared, !record.localRemoved else { return .stopped }
        return (try? await launch.state(of: record)) ?? .unavailable
    }

    private func requireAvailableName(for record: RunnerRecord) async throws {
        let existing = try await github.runners(in: record.scope, name: record.name)
        guard !existing.contains(where: { $0.name.caseInsensitiveCompare(record.name) == .orderedSame }) else {
            let message = record.registrationAttempted
                ? "A runner with this name exists on GitHub, but its identity could not be recovered locally. Review it in GitHub’s Actions runner settings before retrying."
                : "A runner with that name already exists in this GitHub scope. Choose a different name or remove the old record in GitHub’s Actions runner settings."
            throw RunnerError(message)
        }
    }
}
