import Foundation

struct LaunchAgent: Sendable {
    var executable = URL(fileURLWithPath: "/bin/launchctl")
    var agentsDirectory = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/LaunchAgents")
    var domain = "gui/\(getuid())"
    var boot = BootService()

    func state(of record: RunnerRecord) async throws -> LocalState {
        try await state(ofTarget: target(for: record))
    }

    private func state(ofTarget target: String) async throws -> LocalState {
        let result = try await run(["print", target])
        if result.status == 0 {
            if let pid = result.output.split(whereSeparator: \.isNewline)
                .map({ $0.trimmingCharacters(in: .whitespaces) })
                .first(where: { $0.hasPrefix("pid = ") })
                .flatMap({ Int($0.dropFirst("pid = ".count)) }), pid > 0 {
                return .running(pid)
            }
            return .starting
        }
        let diagnostic = result.diagnostic.lowercased()
        if result.status == 113 || diagnostic.contains("could not find service") { return .stopped }
        throw RunnerError("macOS could not read the runner’s launchd status.")
    }

    func start(_ record: RunnerRecord, package: URL) async throws {
        let current = try await state(of: record)
        if current.isRunning { return }
        try requireServiceScript(in: package)
        if record.startupMode == .boot {
            try await boot.start(record, package: package)
            return
        }
        if current == .starting {
            let result = try await run(["kickstart", target(for: record)])
            guard result.status == 0 else { throw startError }
            return
        }
        let script = package.appending(path: "bin/runsvc.sh")
        let plist = plistURL(for: record)
        let body: [String: Any] = [
            "Label": record.launchLabel,
            "ProgramArguments": ["/bin/bash", script.path],
            "WorkingDirectory": package.path,
            "EnvironmentVariables": ["PATH": Commands.toolPath],
            "ExitTimeOut": 35,
            "RunAtLoad": true
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: body, format: .xml, options: 0)
        try FileManager.default.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: plist, options: .atomic)

        do {
            let result = try await run(["bootstrap", domain, plist.path])
            guard result.status == 0 else { throw startError }
        } catch {
            // Keep the descriptor if bootstrap reached launchd, so Stop can clean it up.
            if (try? await state(of: record)) == .stopped { try? FileManager.default.removeItem(at: plist) }
            throw error
        }
    }

    func restartBootService(_ record: RunnerRecord, package: URL) async throws {
        try requireServiceScript(in: package)
        try await boot.start(record, package: package, restart: true)
    }

    func stop(_ record: RunnerRecord) async throws {
        if record.startupMode == .boot {
            let current = try await state(of: record)
            if current.isActive || FileManager.default.fileExists(atPath: BootService.plistPath(for: record)) {
                try await boot.stop(record)
                try await waitForExit(current)
            }
            return
        }
        // Remove the login descriptor first so the service cannot relaunch at the next sign-in.
        let plist = plistURL(for: record)
        if FileManager.default.fileExists(atPath: plist.path) { try FileManager.default.removeItem(at: plist) }
        let current = try await state(of: record)
        if current.isActive {
            let result = try await run(["bootout", target(for: record)], timeout: 45)
            if result.status != 0, try await state(of: record) != .stopped {
                throw RunnerError("macOS could not stop this runner. Try stopping it again from your desktop session.")
            }
        }
        try await waitForExit(current)
    }

    private func waitForExit(_ current: LocalState) async throws {
        if case .running(let pid) = current {
            for _ in 0..<70 {
                if kill(Int32(pid), 0) != 0, errno == ESRCH { return }
                try await Task.sleep(for: .milliseconds(500))
            }
            throw RunnerError("The runner process is still shutting down. Wait a moment before retrying.")
        }
    }

    func externalState(of runner: DiscoveredRunner) async -> LocalState {
        var serviceState: LocalState = .stopped
        if let service = runner.service {
            let target = "\(service.system ? "system" : domain)/\(service.label)"
            serviceState = (try? await state(ofTarget: target)) ?? .unavailable
            if serviceState.isRunning { return serviceState }
        }

        // Compare actual executable paths so similarly named runner processes stay distinct.
        guard let processes = try? await Commands.run(URL(fileURLWithPath: "/bin/ps"), ["-axww", "-o", "pid=,comm="]),
              processes.status == 0 else { return serviceState == .stopped ? .unavailable : serviceState }
        let expected = runner.directory.appending(path: "bin/Runner.Listener").resolvingSymlinksInPath().path
        for line in processes.output.split(whereSeparator: \.isNewline) {
            let columns = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard columns.count == 2, columns[1].hasSuffix("Runner.Listener"), let pid = Int32(columns[0]) else { continue }
            var path = [CChar](repeating: 0, count: 4096)
            if proc_pidpath(pid, &path, UInt32(path.count)) > 0,
               URL(fileURLWithPath: String(cString: path)).resolvingSymlinksInPath().path == expected {
                return .running(Int(pid))
            }
        }
        return serviceState
    }

    private func requireServiceScript(in package: URL) throws {
        let script = package.appending(path: "bin/runsvc.sh")
        guard FileManager.default.isReadableFile(atPath: script.path) else {
            throw RunnerError("The runner’s service script is missing. Check the local runner installation.")
        }
    }

    private var startError: RunnerError {
        RunnerError("macOS could not start the runner. Check that this Mac has a signed-in desktop session and that the runner folder is accessible.")
    }

    private func target(for record: RunnerRecord) -> String {
        "\(record.startupMode == .boot ? "system" : domain)/\(record.launchLabel)"
    }

    private func plistURL(for record: RunnerRecord) -> URL {
        let parent = record.startupMode == .login ? agentsDirectory : record.directory
        return parent.appending(path: "\(record.launchLabel).plist")
    }

    private func run(_ arguments: [String], timeout: TimeInterval = 10) async throws -> CommandResult {
        try await Commands.run(executable, arguments, timeout: timeout)
    }
}
