import Foundation
import CryptoKit

struct GitHubClient: Sendable {
    enum Failure: LocalizedError {
        case notFound
        case request(String)

        var errorDescription: String? {
            switch self {
            case .notFound: "GitHub returned HTTP 404. Check the scope, your access, and organization SSO."
            case .request(let description): description
            }
        }
    }

    struct Archive: Sendable {
        let name: String
        let url: URL
        let sha256: String
    }

    private struct Release: Decodable {
        struct Asset: Decodable {
            let name: String
            let browserDownloadUrl: URL
            let digest: String?
        }
        let tagName: String
        let assets: [Asset]
    }

    let executable: URL?

    init(executable: URL? = nil) {
        self.executable = executable ?? Self.findCLI()
    }

    private static func findCLI() -> URL? {
        let path = ProcessInfo.processInfo.environment["PATH", default: ""] + ":" + Commands.toolPath
        return path.split(separator: ":")
            .filter { $0.hasPrefix("/") }
            .map { URL(fileURLWithPath: String($0)).appending(path: "gh") }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    func checkLogin() async throws {
        _ = try await api("user", extra: ["--jq", ".login"])
    }

    func runners(in scope: GitHubScope, name: String? = nil) async throws -> [GitHubRunner] {
        struct Page: Decodable { let runners: [GitHubRunner] }
        let query = name.map { "&name=\($0)" } ?? ""
        let data = try await api(scope.endpoint + "?per_page=100" + query, extra: ["--paginate", "--slurp"])
        guard let pages = try? JSONDecoder().decode([Page].self, from: data) else {
            throw RunnerError("GitHub returned an unreadable runner list. Update GitHub CLI and try again.")
        }
        return pages.flatMap(\.runners)
    }

    func runner(in scope: GitHubScope, id: Int64) async throws -> GitHubRunner? {
        do {
            let data = try await api("\(scope.endpoint)/\(id)")
            guard let runner = try? JSONDecoder().decode(GitHubRunner.self, from: data) else {
                throw RunnerError("GitHub returned an unreadable runner status.")
            }
            return runner
        } catch Failure.notFound {
            return try await runners(in: scope).first { $0.id == id }
        }
    }

    func registrationToken(for scope: GitHubScope) async throws -> String {
        struct Token: Decodable { let token: String }
        let data = try await api("\(scope.endpoint)/registration-token", method: "POST")
        guard let token = try? JSONDecoder().decode(Token.self, from: data), !token.token.isEmpty else {
            throw RunnerError("GitHub did not return a runner registration token.")
        }
        return token.token
    }

    func deleteRunner(in scope: GitHubScope, id: Int64) async throws {
        do {
            _ = try await api("\(scope.endpoint)/\(id)", method: "DELETE")
        } catch Failure.notFound {
            guard try await runners(in: scope).allSatisfy({ $0.id != id }) else {
                throw Failure.notFound
            }
        }
    }

    func latestArchive(for architecture: RunnerArchitecture) async throws -> Archive {
        let data = try await api("repos/actions/runner/releases/latest")
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let release = try? decoder.decode(Release.self, from: data),
              release.tagName.wholeMatch(of: /^v[0-9]+\.[0-9]+\.[0-9]+$/) != nil
        else {
            throw RunnerError("GitHub did not return a readable stable runner release.")
        }
        let name = "actions-runner-osx-\(architecture.rawValue)-\(release.tagName.dropFirst()).tar.gz"
        guard let asset = release.assets.first(where: { $0.name == name }),
              asset.browserDownloadUrl.scheme == "https",
              asset.browserDownloadUrl.host == "github.com",
              asset.browserDownloadUrl.path == "/actions/runner/releases/download/\(release.tagName)/\(name)",
              let digest = asset.digest,
              digest.wholeMatch(of: /^sha256:[a-fA-F0-9]{64}$/) != nil
        else {
            throw RunnerError("The official macOS package or its published SHA-256 digest was unavailable.")
        }
        return Archive(name: name, url: asset.browserDownloadUrl, sha256: String(digest.dropFirst(7)).lowercased())
    }

    static func verify(_ archive: URL, sha256 expected: String) throws {
        let handle = try FileHandle(forReadingFrom: archive)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty {
            hasher.update(data: data)
        }
        let actual = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard actual == expected else {
            throw RunnerError("The downloaded runner did not match GitHub’s published SHA-256 digest. Retry to download a fresh copy.")
        }
    }

    private func api(_ endpoint: String, method: String = "GET", extra: [String] = []) async throws -> Data {
        guard let executable else {
            throw Failure.request("Install GitHub CLI (brew install gh), then run gh auth login --hostname github.com in Terminal.")
        }

        var environment = Commands.environment
        environment["GH_CONFIG_DIR"] = ProcessInfo.processInfo.environment["GH_CONFIG_DIR"]
        environment["GH_PROMPT_DISABLED"] = "1"
        environment["GH_NO_UPDATE_NOTIFIER"] = "1"
        environment["GH_NO_EXTENSION_UPDATE_NOTIFIER"] = "1"
        environment["GH_PAGER"] = "cat"

        let result = try await Commands.run(
            executable, ["api", "--hostname", "github.com", "--method", method,
                "-H", "Accept: application/vnd.github+json", endpoint] + extra,
            environment: environment
        )
        guard result.status != 0 else { return result.stdout }

        let diagnostic = result.diagnostic.lowercased()
        if diagnostic.contains("(http 404)") { throw Failure.notFound }
        if diagnostic.contains("(http 401)") || diagnostic.contains("gh auth login") || result.status == 4 {
            throw Failure.request("Sign in with gh auth login --hostname github.com in Terminal, then retry.")
        }
        if diagnostic.contains("rate limit") {
            throw Failure.request("GitHub’s API rate limit was reached. Retry after it resets.")
        }
        if diagnostic.contains("(http 403)") || diagnostic.contains("single sign-on") {
            throw Failure.request("GitHub denied runner access. Check repository or organization admin access, CLI scopes, and organization SSO.")
        }
        if diagnostic.contains("(http 409)") || diagnostic.contains("(http 422)") {
            throw Failure.request("GitHub could not change this runner. Check for an active job, naming conflicts, or organization policy, then retry.")
        }
        if diagnostic.contains("unknown flag: --slurp") {
            throw Failure.request("Update GitHub CLI to a version that supports gh api --paginate --slurp.")
        }
        throw Failure.request("Could not complete the GitHub API request. Check your network and GitHub CLI sign-in, then retry.")
    }
}
