import SwiftUI

enum RunnerAction: String, Identifiable {
    case start = "Start"
    case stop = "Stop"
    case restart = "Restart"
    case remove = "Remove"

    var id: Self { self }
}

struct DeskNotice {
    enum Kind { case success, error }
    let title: String
    let detail: String
    var kind: Kind = .error
}

@MainActor
final class DeskModel: ObservableObject {
    @Published private(set) var records: [RunnerRecord] = []
    @Published private(set) var snapshots: [UUID: RunnerSnapshot] = [:]
    @Published private(set) var events: [DiagnosticEvent] = []
    @Published private(set) var logError: String?
    @Published var selection: UUID?
    @Published private(set) var progress: String?
    @Published private(set) var refreshing = false
    @Published var notice: DeskNotice?

    let manager: RunnerManager
    private var revision = 0

    init(manager: RunnerManager = RunnerManager()) { self.manager = manager }

    var selected: RunnerRecord? { records.first { $0.id == selection } }
    var defaultParent: URL { manager.files.defaultParent }
    var busy: Bool { progress != nil }

    func monitor() async {
        do {
            try await reload()
        } catch {
            notice = DeskNotice(title: "Could not open runner registry", detail: error.localizedDescription)
        }
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: .seconds(12))
        }
    }

    func refresh() async {
        guard !refreshing, !busy else { return }
        refreshing = true
        defer { refreshing = false }

        let revision = revision
        let manager = manager
        let incoming = await withTaskGroup(of: (UUID, RunnerSnapshot).self, returning: [UUID: RunnerSnapshot].self) { group in
            for record in records {
                group.addTask { (record.id, await manager.snapshot(record)) }
            }
            var updates: [UUID: RunnerSnapshot] = [:]
            for await (id, snapshot) in group { updates[id] = snapshot }
            return updates
        }
        guard revision == self.revision, !Task.isCancelled else {
            refreshing = false
            if !busy, !Task.isCancelled { Task { await refresh() } }
            return
        }
        snapshots = incoming
        await refreshEvents()
    }

    func refreshEvents() async {
        guard let record = selected else {
            events = []
            logError = nil
            return
        }
        do {
            let result = try await manager.events(record)
            guard selection == record.id else { return }
            events = result
            logError = nil
        } catch {
            guard selection == record.id else { return }
            events = []
            logError = error.localizedDescription
        }
    }

    func add(_ draft: RunnerDraft) async {
        await perform("Preparing runner setup", errorTitle: "Setup needs attention") {
            let id = try await manager.create(draft)
            try await reload()
            selection = id
            try await manager.install(id, progress: progressUpdate)
        }
    }

    func retrySetup(_ record: RunnerRecord) async {
        await perform("Resuming runner setup", errorTitle: "Setup needs attention") {
            try await manager.install(record.id, progress: progressUpdate)
        }
    }

    func changeStartup(_ startup: RunnerStartup, for record: RunnerRecord) async {
        await perform("Changing runner startup", errorTitle: "Startup mode needs attention") {
            try await manager.changeStartup(record.id, to: startup)
        }
    }

    func importRunner(_ candidate: DiscoveredRunner) async {
        await perform("Adding discovered runner", errorTitle: "Could not add discovered runner") {
            let id = try await manager.importRunner(candidate)
            try await reload()
            selection = id
        }
    }

    func forgetExternalRunner(_ record: RunnerRecord) async {
        await perform("Forgetting external runner", errorTitle: "Could not forget external runner") {
            try await manager.forgetExternalRunner(record.id)
        }
    }

    func checkLogin() async {
        await perform("Checking GitHub CLI sign-in", errorTitle: "GitHub CLI needs attention") {
            try await manager.checkLogin()
            notice = DeskNotice(title: "GitHub CLI is signed in", detail: "Runner setup also requires admin access to the repository or organization.", kind: .success)
        }
    }

    func action(_ action: RunnerAction, on record: RunnerRecord) async {
        let activity: String
        switch action {
        case .start: activity = "Starting \(record.name)"
        case .stop: activity = "Stopping \(record.name)"
        case .restart: activity = "Restarting \(record.name)"
        case .remove: activity = "Removing \(record.name)"
        }
        await perform(activity, errorTitle: "Could not \(action.rawValue.lowercased()) runner") {
            switch action {
            case .start: try await manager.start(record.id)
            case .stop: try await manager.stop(record.id)
            case .restart: try await manager.restart(record.id)
            case .remove:
                let result = try await manager.remove(record.id, progress: progressUpdate)
                notice = DeskNotice(
                    title: result.complete ? "Removed \(record.name)" : "Removal needs attention",
                    detail: "GitHub: \(result.remote)\nLocal files: \(result.local)",
                    kind: result.complete ? .success : .error
                )
            }
        }
    }

    private var progressUpdate: @Sendable (String) async -> Void {
        { [weak self] message in await self?.setProgress(message) }
    }

    private func setProgress(_ message: String) { progress = message }

    private func reload() async throws {
        records = try await manager.records()
        if !records.contains(where: { $0.id == selection }) {
            selection = records.first?.id
        }
    }

    private func perform(_ message: String, errorTitle: String, operation: () async throws -> Void) async {
        guard !busy else { return }
        revision += 1
        progress = message
        notice = nil
        do {
            try await operation()
        } catch {
            notice = DeskNotice(title: errorTitle, detail: error.localizedDescription)
        }
        do {
            try await reload()
        } catch {
            notice = DeskNotice(title: "Could not update runner list", detail: error.localizedDescription)
        }
        progress = nil
        await refresh()
    }
}
