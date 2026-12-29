import Foundation

struct RunnerFiles: Sendable {
    let registry: URL
    let defaultParent: URL

    static var standard: Self {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "Runner Desk", directoryHint: .isDirectory)
        return Self(registry: support.appending(path: "Registry"), defaultParent: support.appending(path: "Runners"))
    }

    func records() throws -> [RunnerRecord] {
        guard FileManager.default.fileExists(atPath: registry.path) else { return [] }
        do {
            return try FileManager.default.contentsOfDirectory(at: registry, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "json" }
                .map { try JSONDecoder().decode(RunnerRecord.self, from: Data(contentsOf: $0)) }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        } catch {
            throw RunnerError("Could not read the Runner Desk registry. Check access to \(registry.path).")
        }
    }

    func get(_ id: UUID) throws -> RunnerRecord {
        try JSONDecoder().decode(RunnerRecord.self, from: Data(contentsOf: recordURL(id)))
    }

    func save(_ record: RunnerRecord) throws {
        try FileManager.default.createDirectory(at: registry, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(record).write(to: recordURL(record.id), options: .atomic)
    }

    func forget(_ id: UUID) throws {
        try FileManager.default.removeItem(at: recordURL(id))
    }

    func prepareDirectory(for record: RunnerRecord) throws {
        let files = FileManager.default
        if !files.fileExists(atPath: record.directory.path) {
            try files.createDirectory(at: record.directory.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.createDirectory(at: record.directory, withIntermediateDirectories: false,
                                      attributes: [.posixPermissions: 0o700])
            do {
                try Data(record.id.uuidString.utf8).write(to: marker(for: record), options: [.withoutOverwriting])
            } catch {
                try? files.removeItem(at: record.directory)
                throw error
            }
        }
        try requireOwnership(of: record)
    }

    func requireOwnership(of record: RunnerRecord) throws {
        let directory = record.directory
        let ownershipFile = marker(for: record)
        guard directory.resolvingSymlinksInPath().path == directory.path,
              ownershipFile.resolvingSymlinksInPath().path == ownershipFile.path,
              (try? directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
              (try? String(contentsOf: ownershipFile, encoding: .utf8)) == record.id.uuidString
        else {
            throw RunnerError("Runner Desk could not verify ownership of the runner directory. Check whether it was moved or replaced.")
        }
    }

    func package(of record: RunnerRecord) -> URL {
        record.isExternal ? record.directory : record.directory.appending(path: "runner", directoryHint: .isDirectory)
    }

    func resetPackage(for record: RunnerRecord) throws -> URL {
        try requireOwnership(of: record)
        let package = package(of: record)
        let files = FileManager.default
        if files.fileExists(atPath: package.path) { try files.removeItem(at: package) }
        try files.createDirectory(at: package, withIntermediateDirectories: false)
        return package
    }

    func localRegistration(of record: RunnerRecord) throws -> Int64? {
        let config = package(of: record).appending(path: ".runner")
        guard FileManager.default.fileExists(atPath: config.path) else { return nil }
        try requireOwnership(of: record)
        guard config.resolvingSymlinksInPath().path == config.path,
              let data = try? Data(contentsOf: config),
              let settings = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let id = (settings["agentId"] ?? settings["AgentId"]) as? Int64,
              let name = (settings["agentName"] ?? settings["AgentName"]) as? String,
              let address = (settings["gitHubUrl"] ?? settings["GitHubUrl"] ?? settings["githubUrl"]) as? String,
              let url = URL(string: address), id > 0,
              name.caseInsensitiveCompare(record.name) == .orderedSame, record.scope.matches(url)
        else {
            throw RunnerError("The local .runner file could not be matched to this GitHub scope and runner name.")
        }
        return id
    }

    func removeDirectory(for record: RunnerRecord) throws {
        guard FileManager.default.fileExists(atPath: record.directory.path) else { return }
        try requireOwnership(of: record)
        let files = FileManager.default
        let items = try files.contentsOfDirectory(at: record.directory, includingPropertiesForKeys: nil)
        // Retain the marker while the runner files are being removed so cleanup can be retried.
        for item in items where item.lastPathComponent != marker(for: record).lastPathComponent {
            try files.removeItem(at: item)
        }
        try files.removeItem(at: record.directory)
    }

    func recentEvents(for record: RunnerRecord) throws -> [DiagnosticEvent] {
        let diagnostics = package(of: record).appending(path: "_diag", directoryHint: .isDirectory)
        guard FileManager.default.fileExists(atPath: diagnostics.path) else { return [] }
        if let external = record.external {
            guard let current = RunnerDiscovery.inspect(record.directory, service: external.service),
                  current.remoteID == record.remoteID, current.scope == record.scope else {
                throw RunnerError("The external runner’s configuration changed. Search again to locate it.")
            }
        } else {
            try requireOwnership(of: record)
        }
        guard diagnostics.resolvingSymlinksInPath().path == diagnostics.path else {
            throw RunnerError("The diagnostics directory was moved or replaced.")
        }

        let directory = try FileManager.default.contentsOfDirectory(at: diagnostics, includingPropertiesForKeys: [.isRegularFileKey])
        let logs = directory.filter {
            $0.lastPathComponent.hasPrefix("Runner_") && $0.pathExtension == "log"
        }.sorted { $0.lastPathComponent > $1.lastPathComponent }

        let events = try logs.prefix(4).reversed().flatMap { file -> [DiagnosticEvent] in
            guard file.resolvingSymlinksInPath().path == file.path,
                  try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { return [] }
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            let size = try handle.seekToEnd()
            let offset = size > 262_144 ? size - 262_144 : 0
            try handle.seek(toOffset: offset)
            let tail = String(decoding: try handle.read(upToCount: 262_144) ?? Data(), as: UTF8.self)
            let lines = tail.split(whereSeparator: \.isNewline)
            return lines.dropFirst(offset == 0 ? 0 : 1).enumerated().compactMap { index, line in
                DiagnosticEvent.parse(line, id: "\(file.lastPathComponent)-\(index)")
            }
        }
        return Array(events.suffix(80))
    }

    private func marker(for record: RunnerRecord) -> URL { record.directory.appending(path: ".runner-desk") }
    private func recordURL(_ id: UUID) -> URL { registry.appending(path: "\(id.uuidString).json") }
}

struct DiagnosticEvent: Identifiable, Equatable, Sendable {
    let id: String
    let time: String
    let message: String

    // Only surface lifecycle events. Raw runner diagnostics can contain workflow data.
    static func parse(_ line: Substring, id: String) -> Self? {
        guard let timestamp = line.prefixMatch(of: #/^\[([0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2})Z /#) else {
            return nil
        }
        let content = line.lowercased()
        let message: String
        switch true {
        case content.contains("listening for jobs"): message = "Listening for jobs"
        case content.contains("connected to github"): message = "Connected to GitHub"
        case content.contains("running job:") || content.contains("job request") && content.contains("received"):
            message = "Received a job"
        case content.contains("job") && content.contains("completed"): message = "Job completed"
        case content.contains("runner connect error") || content.contains("failed to create session"):
            message = "Could not connect to GitHub"
        case content.contains("session conflict"): message = "Another runner session is active"
        case content.contains("runner update") || content.contains("self-update"): message = "Runner update activity"
        case content.contains("runner shutdown") || content.contains("shutting down"): message = "Runner stopped"
        default: return nil
        }
        return Self(id: id, time: String(timestamp.1) + " UTC", message: message)
    }
}
