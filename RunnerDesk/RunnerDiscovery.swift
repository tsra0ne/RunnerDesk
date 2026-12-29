import Foundation

struct ExternalInstallation: Codable, Sendable {
    let service: ExternalService?
}

struct ExternalService: Codable, Sendable {
    let label: String
    let system: Bool
}

struct DiscoveredRunner: Identifiable, Sendable {
    let directory: URL
    let name: String
    let scope: GitHubScope
    let remoteID: Int64
    let service: ExternalService?

    var id: URL { directory }

    func matches(_ record: RunnerRecord, files: RunnerFiles) -> Bool {
        let sameScope = scope.kind == record.scope.kind &&
            scope.path.caseInsensitiveCompare(record.scope.path) == .orderedSame
        return files.package(of: record).resolvingSymlinksInPath().path == directory.path ||
            (sameScope && record.remoteID == remoteID)
    }
}

struct DiscoveryResult: Sendable {
    let runners: [DiscoveredRunner]
    let reachedLimit: Bool
}

enum RunnerDiscovery {
    private static let excluded = Set([
        "Library", "Applications", "Music", "Movies", "Pictures", "DerivedData",
        "node_modules", "venv", "build", "_work", "_diag", "externals", "bin"
    ])

    static func scan(
        folder: URL?,
        existing: [RunnerRecord],
        files: RunnerFiles,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        systemLibrary: URL = URL(fileURLWithPath: "/Library", isDirectory: true)
    ) throws -> DiscoveryResult {
        let fm = FileManager.default
        let home = home.resolvingSymlinksInPath()
        let services = serviceFolders(home: home, systemLibrary: systemLibrary)
        var results: [DiscoveredRunner] = []
        var visited: Set<String> = []

        func consider(_ directory: URL) -> Bool {
            let directory = directory.standardizedFileURL.resolvingSymlinksInPath()
            guard visited.insert(directory.path).inserted else { return false }
            guard let runner = inspect(directory, service: services[directory.path]) else { return false }
            if !existing.contains(where: { runner.matches($0, files: files) }) {
                results.append(runner)
            }
            return true
        }

        let roots: [URL]
        if let folder {
            let chosen = folder.standardizedFileURL.resolvingSymlinksInPath()
            _ = try fm.contentsOfDirectory(at: chosen, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            roots = [chosen]
        } else {
            for path in services.keys.sorted() { _ = consider(URL(fileURLWithPath: path)) }
            let topLevel = (try? fm.contentsOfDirectory(
                at: home, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: .skipsHiddenFiles
            )) ?? []
            for directory in topLevel where !excluded.contains(directory.lastPathComponent) {
                if (try? directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    _ = consider(directory)
                }
            }
            roots = [
                "actions-runner", "Runners", "Developer", "Projects",
                "Documents/Runners", "Documents/actions-runner", "Desktop/actions-runner"
            ].map { home.appending(path: $0, directoryHint: .isDirectory).resolvingSymlinksInPath() }
        }

        var examined = 0
        let limit = 20_000
        for root in roots {
            if consider(root) { continue }
            guard let iterator = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                               options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let entry as URL in iterator {
                examined += 1
                if examined >= limit { break }
                let attributes = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard attributes?.isDirectory == true, attributes?.isSymbolicLink != true else { continue }
                if excluded.contains(entry.lastPathComponent) || consider(entry) { iterator.skipDescendants() }
            }
            if examined >= limit { break }
        }
        return DiscoveryResult(runners: results.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }, reachedLimit: examined >= limit)
    }

    static func inspect(_ directory: URL, service: ExternalService?) -> DiscoveredRunner? {
        let directory = directory.standardizedFileURL.resolvingSymlinksInPath()
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: directory.appending(path: "run.sh").path),
              fm.isExecutableFile(atPath: directory.appending(path: "bin/Runner.Listener").path),
              let data = smallFile(directory.appending(path: ".runner")),
              let settings = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let id = (settings["agentId"] ?? settings["AgentId"]) as? Int64, id > 0,
              let name = (settings["agentName"] ?? settings["AgentName"]) as? String,
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let address = (settings["gitHubUrl"] ?? settings["GitHubUrl"] ?? settings["githubUrl"]) as? String,
              let url = URL(string: address), url.scheme == "https",
              url.host?.lowercased() == "github.com", url.user == nil, url.port == nil,
              url.query == nil, url.fragment == nil
        else { return nil }

        let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let kind: ScopeKind = path.contains("/") ? .repository : .organization
        guard let scope = try? GitHubScope(kind: kind, input: path) else { return nil }
        return DiscoveredRunner(directory: directory, name: name, scope: scope, remoteID: id, service: service)
    }

    private static func serviceFolders(home: URL, systemLibrary: URL) -> [String: ExternalService] {
        let locations = [
            (home.appending(path: "Library/LaunchAgents"), false),
            (systemLibrary.appending(path: "LaunchAgents"), false),
            (systemLibrary.appending(path: "LaunchDaemons"), true)
        ]
        var matches: [String: ExternalService] = [:]
        for (directory, system) in locations {
            let entries = (try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
            )) ?? []
            for plist in entries where plist.pathExtension == "plist" {
                guard let data = smallFile(plist),
                      let values = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
                      let label = values["Label"] as? String, !label.isEmpty,
                      !label.contains("/"), !label.contains(":"), !label.hasPrefix("dev.runnerdesk.runner."),
                      let workingPath = values["WorkingDirectory"] as? String, workingPath.hasPrefix("/")
                else { continue }
                let args = values["ProgramArguments"] as? [String] ?? []
                let program = values["Program"] as? String ?? ""
                let runnerExecutables = ["runsvc.sh", "run.sh", "Runner.Listener"]
                guard label.hasPrefix("actions.runner.") || ([program] + args).contains(where: {
                    runnerExecutables.contains(URL(fileURLWithPath: $0).lastPathComponent)
                }) else { continue }
                let path = URL(fileURLWithPath: workingPath).resolvingSymlinksInPath().path
                if matches[path] == nil { matches[path] = ExternalService(label: label, system: system) }
            }
        }
        return matches
    }

    private static func smallFile(_ url: URL) -> Data? {
        guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize, size <= 65_536
        else { return nil }
        return try? Data(contentsOf: url)
    }
}
