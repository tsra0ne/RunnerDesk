import Foundation
import XCTest
@testable import RunnerDesk

final class RunnerServiceDiscoveryTests: XCTestCase {
    func testBootDescriptorUsesNonRootUserAndStartsWithoutLogin() throws {
        let package = URL(fileURLWithPath: "/Users/fixture/Runner with ' spaces")
        let data = try BootService.configuration(label: "dev.runnerdesk.runner.fixture", package: package,
                                                 user: "fixture", home: "/Users/fixture")
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(plist["UserName"] as? String, "fixture")
        XCTAssertEqual(plist["RunAtLoad"] as? Bool, true)
        XCTAssertEqual(plist["KeepAlive"] as? Bool, true)
        XCTAssertEqual(plist["WorkingDirectory"] as? String, package.path)
        XCTAssertEqual(plist["ProgramArguments"] as? [String], ["/bin/bash", package.appending(path: "bin/runsvc.sh").path])
        XCTAssertEqual((plist["EnvironmentVariables"] as? [String: String])?["HOME"], "/Users/fixture")
        XCTAssertThrowsError(try BootService.configuration(label: "fixture", package: package, user: "root", home: "/var/root"))
    }

    func testBootServicePassesValidShellToAdministrator() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let mock = root.appending(path: "administrator")
        try executable("""
        #!/bin/sh
        set -eu
        /bin/sh -n -c "$4"
        /usr/bin/printf '%s' "$4" > "$(dirname "$0")/command"
        """, at: mock)

        let record = try runner(directory: root)
        let boot = BootService(administrator: mock)
        try await boot.start(record, package: root)
        let commandURL = root.appending(path: "command")
        let install = try String(contentsOf: commandURL, encoding: .utf8)
        XCTAssertTrue(install.contains("bootstrap system"))
        XCTAssertTrue(install.contains("/Library/LaunchDaemons/\(record.launchLabel).plist"))
        XCTAssertTrue(install.contains("chown root:wheel"))

        try await boot.start(record, package: root, restart: true)
        let restart = try String(contentsOf: commandURL, encoding: .utf8)
        XCTAssertTrue(restart.contains("bootout"))
        XCTAssertTrue(restart.contains("bootstrap system"))

        try await boot.stop(record)
        let stop = try String(contentsOf: commandURL, encoding: .utf8)
        XCTAssertTrue(stop.contains("bootout"))
        XCTAssertTrue(stop.contains("/bin/rm -f \"$file\""))
    }

    func testOlderRegistryRecordsKeepTheirStartupMode() throws {
        let root = URL(fileURLWithPath: "/tmp/runner-desk-test")
        for state in [false, true] {
            let record = try runner(directory: root, background: state)
            let data = try JSONEncoder().encode(record)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertNil(json["startup"])
            XCTAssertNil(json["external"])
            let restored = try JSONDecoder().decode(RunnerRecord.self, from: data)
            XCTAssertEqual(restored.startupMode, state ? .login : .session)
        }
    }

    func testFindsNestedAndServiceRunnersAndFiltersAlreadyAddedEntries() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appending(path: "Home")
        let agents = home.appending(path: "Library/LaunchAgents")
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        let manual = try externalRunner(at: home.appending(path: "Projects/mac runner"), id: 61, name: "manual")
        let service = try externalRunner(at: root.appending(path: "Other disk/service runner"), id: 62, name: "service")
        let label = "actions.runner.acme-repo.service"
        let plist = try PropertyListSerialization.data(fromPropertyList: [
            "Label": label,
            "WorkingDirectory": service.path
        ], format: .xml, options: 0)
        try plist.write(to: agents.appending(path: "\(label).plist"))
        let files = RunnerFiles(registry: root.appending(path: "Registry"), defaultParent: home)
        let scan = try RunnerDiscovery.scan(folder: nil, existing: [], files: files, home: home,
                                            systemLibrary: root.appending(path: "SystemLibrary"))
        XCTAssertEqual(scan.runners.map(\.name), ["manual", "service"])
        XCTAssertEqual(scan.runners.last?.service?.label, label)
        XCTAssertEqual(scan.runners.last?.service?.system, false)

        let existing = try runner(directory: manual, remoteID: 61, external: ExternalInstallation(service: nil))
        let chosen = try RunnerDiscovery.scan(folder: home, existing: [existing], files: files,
                                              home: home, systemLibrary: root.appending(path: "SystemLibrary"))
        XCTAssertTrue(chosen.runners.isEmpty)
    }

    func testFindsManuallyStartedRunnerByExecutablePath() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let installation = try externalRunner(at: root.appending(path: "manual runner"), id: 61, name: "manual")
        let listener = installation.appending(path: "bin/Runner.Listener")
        try FileManager.default.removeItem(at: listener)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/sleep"), to: listener)
        let process = Process()
        process.executableURL = listener
        process.arguments = ["15"]
        try process.run()
        defer {
            process.terminate()
            process.waitUntilExit()
        }

        let runner = try XCTUnwrap(RunnerDiscovery.inspect(installation, service: nil))
        let status = await LaunchAgent().externalState(of: runner)
        XCTAssertEqual(status, .running(Int(process.processIdentifier)))
    }

    func testImportedRunnerCanBeMonitoredAndForgottenWithoutRemovingIt() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let installation = try externalRunner(at: root.appending(path: "manual"), id: 61, name: "manual")
        let files = RunnerFiles(registry: root.appending(path: "Registry"), defaultParent: root)
        let manager = RunnerManager(files: files)
        let candidate = try XCTUnwrap(RunnerDiscovery.inspect(installation, service: nil))
        let original = try Data(contentsOf: installation.appending(path: ".runner"))
        let id = try await manager.importRunner(candidate)
        let duplicate = try await manager.importRunner(candidate)
        XCTAssertEqual(duplicate, id)
        let added = try files.get(id)
        XCTAssertTrue(added.isExternal)
        XCTAssertEqual(added.remoteID, 61)
        do {
            _ = try await manager.remove(id) { _ in }
            XCTFail("Remove must preserve external installations")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Forget"))
        }
        try await manager.forgetExternalRunner(id)
        XCTAssertTrue(try files.records().isEmpty)
        XCTAssertEqual(try Data(contentsOf: installation.appending(path: ".runner")), original)
    }

    private func temporaryFolder() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appending(path: "Runner Desk Extension Tests \(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory
    }

    private func runner(directory: URL, background: Bool = true, remoteID: Int64? = nil,
                        external: ExternalInstallation? = nil) throws -> RunnerRecord {
        RunnerRecord(id: UUID(), scope: try GitHubScope(kind: .repository, input: "acme/repo"),
                     name: "fixture", labels: [], directory: directory, background: background,
                     remoteID: remoteID, external: external)
    }

    private func externalRunner(at path: URL, id: Int64, name: String) throws -> URL {
        let bin = path.appending(path: "bin", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try executable("#!/bin/sh\nexit 0", at: path.appending(path: "run.sh"))
        try executable("#!/bin/sh\nexit 0", at: bin.appending(path: "Runner.Listener"))
        try JSONSerialization.data(withJSONObject: [
            "agentId": id, "agentName": name, "gitHubUrl": "https://github.com/acme/repo"
        ]).write(to: path.appending(path: ".runner"))
        return path
    }

    private func executable(_ content: String, at path: URL) throws {
        try Data((content + "\n").utf8).write(to: path)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.path)
    }
}
