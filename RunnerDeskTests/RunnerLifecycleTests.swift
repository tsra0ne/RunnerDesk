import Foundation
import XCTest
@testable import RunnerDesk

final class RunnerLifecycleTests: XCTestCase {
    func testRunnerSetupStatusAndRemovalRetry() async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let manager = fixture.manager
        let id = try await fixture.prepareRegistration(manager)
        try await manager.install(id) { _ in }

        let installed = try fixture.files.get(id)
        XCTAssertEqual(installed.remoteID, 83)
        let package = fixture.files.package(of: installed)
        let plist = fixture.agents.appending(path: "\(installed.launchLabel).plist")
        let descriptor = try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil)
            as? [String: Any]
        XCTAssertEqual(descriptor?["WorkingDirectory"] as? String, package.path)
        XCTAssertEqual(descriptor?["RunAtLoad"] as? Bool, true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: package.appending(path: "config-was-run").path))

        for (status, busy, expected) in [("online", false, RemoteState.idle), ("online", true, .busy), ("offline", false, .offline)] {
            try fixture.status(status, busy: busy)
            let snapshot = await manager.snapshot(installed)
            XCTAssertEqual(snapshot.github, expected)
            XCTAssertEqual(snapshot.labels, ["mac-local"])
            XCTAssertTrue(snapshot.local.isRunning)
        }

        // Use a fixture instance without a real PID for a deterministic stop.
        try fixture.write("state = waiting\n", to: fixture.launchState)
        try await manager.stop(id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: plist.path))
        let stopped = await manager.snapshot(installed)
        XCTAssertEqual(stopped.local, .stopped)

        try await manager.start(id)
        try fixture.write("state = waiting\n", to: fixture.launchState)
        try await manager.restart(id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: plist.path))

        try fixture.write("state = waiting\n", to: fixture.launchState)
        try fixture.write("", to: fixture.root.appending(path: "deny-delete"))
        let partial = try await manager.remove(id) { _ in }
        XCTAssertFalse(partial.complete)
        XCTAssertEqual(partial.local, "Cleaned up")
        XCTAssertTrue(partial.remote.contains("GitHub denied"))
        let retry = try fixture.files.get(id)
        XCTAssertTrue(retry.localRemoved)
        XCTAssertEqual(retry.remoteID, 83)
        XCTAssertFalse(FileManager.default.fileExists(atPath: installed.directory.path))

        try FileManager.default.removeItem(at: fixture.root.appending(path: "deny-delete"))
        let removed = try await manager.remove(id) { _ in }
        XCTAssertTrue(removed.complete)
        let remaining = try await manager.records()
        XCTAssertTrue(remaining.isEmpty)
    }

    func testInterruptedRegistrationNeverDeletesByName() async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let manager = fixture.manager
        let id = try await fixture.prepareRegistration(manager)
        var record = try fixture.files.get(id)
        record.registrationAttempted = true
        try fixture.files.save(record)
        try fixture.write("", to: fixture.root.appending(path: "same-name"))

        do {
            try await manager.install(id) { _ in }
            XCTFail("Setup should reject unknown remote ownership")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("identity could not be recovered"))
        }
        let result = try await manager.remove(id) { _ in }
        XCTAssertFalse(result.complete)
        XCTAssertEqual(result.local, "Cleaned up")
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.root.appending(path: "delete-called").path))
    }

    func testOwnershipRejectsSymlinkedRunnerFolder() async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let manager = fixture.manager
        let id = try await fixture.prepareRegistration(manager)
        let record = try fixture.files.get(id)
        let moved = fixture.root.appending(path: "unrelated")
        try FileManager.default.moveItem(at: record.directory, to: moved)
        try FileManager.default.createSymbolicLink(at: record.directory, withDestinationURL: moved)
        XCTAssertThrowsError(try fixture.files.removeDirectory(for: record))
        XCTAssertTrue(FileManager.default.fileExists(atPath: moved.path))
    }

    func testChecksumAndDiagnostics() throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let sample = fixture.root.appending(path: "sample")
        try fixture.write("abc", to: sample)
        XCTAssertNoThrow(try GitHubClient.verify(sample, sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"))
        XCTAssertThrowsError(try GitHubClient.verify(sample, sha256: String(repeating: "0", count: 64)))
        let event = DiagnosticEvent.parse("[2026-12-29 22:10:15Z INFO JobDispatcher] Running job: private-job-data", id: "1")
        XCTAssertEqual(event?.time, "2026-12-29 22:10:15 UTC")
        XCTAssertEqual(event?.message, "Received a job")
        XCTAssertNil(DiagnosticEvent.parse("[2026-12-29 22:10:15Z INFO Other] secret-data", id: "2"))
    }
}

private struct Fixture {
    let root: URL
    let files: RunnerFiles
    let agents: URL
    let launchState: URL
    let manager: RunnerManager

    init() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appending(path: "Runner Desk Test \(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        self.root = root
        files = RunnerFiles(registry: root.appending(path: "Registry"), defaultParent: root.appending(path: "Runner Folders"))
        agents = root.appending(path: "LaunchAgents")
        launchState = root.appending(path: "launch-state")
        let gh = root.appending(path: "gh")
        let launchctl = root.appending(path: "launchctl")
        let service = LaunchAgent(executable: launchctl, agentsDirectory: agents, domain: "gui/test")
        manager = RunnerManager(files: files, github: GitHubClient(executable: gh), launch: service)

        try executable("""
        #!/bin/bash
        set -eu
        base="$(dirname "$0")"
        case "$*" in
          *"DELETE "*"actions/runners/83")
            touch "$base/delete-called"
            if [[ -f "$base/deny-delete" ]]; then
              echo 'gh: Forbidden (HTTP 403)' >&2
              exit 1
            fi ;;
          *"actions/runners/registration-token")
            echo '{"token":"fixture-registration-token"}' ;;
          *"actions/runners/83")
            cat "$base/status.json" ;;
          *"actions/runners?per_page=100"*)
            if [[ -f "$base/same-name" ]]; then
              echo '[{"runners":[{"id":99,"name":"test-mac","status":"offline","busy":false,"labels":[]}]}]'
            else
              echo '[{"runners":[]}]'
            fi ;;
          *) exit 9 ;;
        esac
        """, at: gh)
        try executable("""
        #!/bin/bash
        set -eu
        state="$(dirname "$0")/launch-state"
        case "$1" in
          print)
            if [[ -f "$state" ]]; then cat "$state"; else exit 113; fi ;;
          bootstrap)
            /usr/bin/plutil -lint "$3" >/dev/null
            printf 'state = running\\npid = 123\\n' > "$state" ;;
          bootout) rm -f "$state" ;;
          kickstart) true ;;
          *) exit 8 ;;
        esac
        """, at: launchctl)
    }

    func prepareRegistration(_ manager: RunnerManager) async throws -> UUID {
        let draft = RunnerDraft(scope: "acme/sandbox", name: "test-mac", labels: "mac-local", parent: files.defaultParent)
        let id = try await manager.create(draft)
        var record = try files.get(id)
        try files.prepareDirectory(for: record)
        let package = try files.resetPackage(for: record)
        let bin = package.appending(path: "bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: false)
        try executable("#!/bin/bash\nexit 0\n", at: bin.appending(path: "runsvc.sh"))
        try executable("""
        #!/bin/bash
        set -eu
        [[ "${ACTIONS_RUNNER_INPUT_TOKEN:-}" == fixture-registration-token ]]
        [[ "$*" == "--unattended --url https://github.com/acme/sandbox --name test-mac --work _work --labels mac-local" ]]
        printf '%s\\n' '{"agentId":83,"agentName":"test-mac","gitHubUrl":"https://github.com/acme/sandbox"}' > .runner
        touch config-was-run
        """, at: package.appending(path: "config.sh"))
        record.prepared = true
        try files.save(record)
        return id
    }

    func status(_ status: String, busy: Bool) throws {
        try write("""
        {"id":83,"name":"test-mac","status":"\(status)","busy":\(busy),"labels":[{"name":"mac-local"}]}
        """, to: root.appending(path: "status.json"))
    }

    func write(_ content: String, to url: URL) throws {
        try Data(content.utf8).write(to: url)
    }

    private func executable(_ content: String, at url: URL) throws {
        try write(content + "\n", to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }
}
