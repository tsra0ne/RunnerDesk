import Foundation

enum ScopeKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case repository = "Repository"
    case organization = "Organization"

    var id: Self { self }
}

struct GitHubScope: Codable, Equatable, Sendable {
    let kind: ScopeKind
    let path: String

    init(kind: ScopeKind, input: String) throws {
        let input = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = input.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == (kind == .repository ? 2 : 1),
              parts[0].wholeMatch(of: /^[A-Za-z0-9]+(?:-[A-Za-z0-9]+)*$/) != nil,
              parts.allSatisfy({ $0.count <= 100 }),
              kind == .organization ||
                  (parts[1].wholeMatch(of: /^[A-Za-z0-9._-]+$/) != nil && parts[1] != "." && parts[1] != "..")
        else {
            throw RunnerError(kind == .repository ? "Enter a repository as owner/repository." : "Enter the organization’s GitHub login.")
        }
        self.kind = kind
        path = input
    }

    var url: URL { URL(string: "https://github.com")!.appending(path: path) }

    var endpoint: String {
        "\(kind == .repository ? "repos" : "orgs")/\(path)/actions/runners"
    }

    func matches(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == "github.com" &&
            url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                .caseInsensitiveCompare(path) == .orderedSame
    }
}

enum RunnerStartup: String, Codable, CaseIterable, Identifiable, Sendable {
    case session, login, boot

    var id: Self { self }

    var title: String {
        switch self {
        case .session: "While Runner Desk is open"
        case .login: "At macOS sign-in"
        case .boot: "At Mac startup"
        }
    }

    var serviceDescription: String {
        switch self {
        case .session: "App session"
        case .login: "Sign-in service"
        case .boot: "Boot-time service"
        }
    }
}

struct RunnerDraft: Sendable {
    var kind = ScopeKind.repository
    var scope = ""
    var name = ""
    var labels = ""
    var parent: URL
    var startup: RunnerStartup = .login

    func validated() throws -> (GitHubScope, String, [String]) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.wholeMatch(of: /^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$/) != nil else {
            throw RunnerError("Enter a runner name of up to 64 characters using letters, numbers, periods, underscores, or hyphens. Start with a letter or number.")
        }
        var seen: Set<String> = []
        let labels = labels.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        guard labels.allSatisfy({ $0.wholeMatch(of: /^[A-Za-z0-9][A-Za-z0-9._-]{0,62}$/) != nil }) else {
            throw RunnerError("Use letters, numbers, periods, underscores, or hyphens in each comma-separated label. Start each label with a letter or number.")
        }
        return (try GitHubScope(kind: kind, input: scope), name, labels)
    }
}

struct RunnerRecord: Identifiable, Codable, Sendable {
    let id: UUID
    let scope: GitHubScope
    let name: String
    let labels: [String]
    let directory: URL
    let background: Bool

    var prepared = false
    var registrationAttempted = false
    var remoteID: Int64?
    var removing = false
    var remoteRemoved = false
    var localRemoved = false
    var startup: RunnerStartup?
    var external: ExternalInstallation?

    var startupMode: RunnerStartup { startup ?? (background ? .login : .session) }
    var isExternal: Bool { external != nil }

    var launchLabel: String { "dev.runnerdesk.runner.\(id.uuidString.lowercased())" }
    var defaultLabels: [String] {
        var seen: Set<String> = []
        return (["self-hosted", "macOS", RunnerArchitecture.current.label] + labels)
            .filter { seen.insert($0.lowercased()).inserted }
    }
}

enum RunnerArchitecture: String, Sendable {
    case arm64, x64

    static var current: Self {
        var arm64: Int32 = 0
        var length = MemoryLayout.size(ofValue: arm64)
        let result = sysctlbyname("hw.optional.arm64", &arm64, &length, nil, 0)
        return result == 0 && arm64 == 1 ? .arm64 : .x64
    }

    var label: String { self == .arm64 ? "ARM64" : "X64" }
}

struct GitHubRunner: Decodable, Sendable {
    struct Label: Decodable, Sendable { let name: String }

    let id: Int64
    let name: String
    let status: String
    let busy: Bool
    let labels: [Label]

    var state: RemoteState {
        switch status.lowercased() {
        case "online": busy ? .busy : .idle
        case "offline": .offline
        default: .unavailable
        }
    }
}

enum RemoteState: String, Sendable {
    case idle = "Idle"
    case busy = "Busy"
    case offline = "Offline"
    case missing = "Removed"
    case unregistered = "Unregistered"
    case unavailable = "Unavailable"
}

enum LocalState: Equatable, Sendable {
    case running(Int)
    case starting
    case stopped
    case unavailable

    var title: String {
        switch self {
        case .running: "Running"
        case .starting: "Loaded"
        case .stopped: "Stopped"
        case .unavailable: "Unavailable"
        }
    }

    var isActive: Bool { self == .starting || isRunning }

    var isRunning: Bool {
        if case .running = self { return true }
        return false
    }
}

struct RunnerSnapshot: Sendable {
    var local: LocalState = .unavailable
    var github: RemoteState = .unavailable
    var labels: [String]?
    var checkedAt = Date()
    var githubError: String?
}

struct RunnerError: LocalizedError, Equatable, Sendable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct RemovalResult: Sendable {
    var remote: String
    var local: String
    var complete: Bool
}
