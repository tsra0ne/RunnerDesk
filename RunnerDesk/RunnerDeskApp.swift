import AppKit
import SwiftUI

@main
struct RunnerDeskApp: App {
    @NSApplicationDelegateAdaptor(DeskAppDelegate.self) private var delegate
    @StateObject private var model = DeskModel()

    var body: some Scene {
        Window("Runner Desk", id: "runners") {
            Dashboard(model: model)
                .frame(minWidth: 820, minHeight: 570)
                .task {
                    delegate.model = model
                    await model.monitor()
                }
        }
        .defaultSize(width: 1060, height: 730)
        .windowToolbarStyle(.unifiedCompact(showsTitle: false))
        .commands {
            CommandGroup(after: .help) {
                Button("Check GitHub CLI Sign-In") { Task { await model.checkLogin() } }
                    .disabled(model.busy)
            }
        }
    }
}

@MainActor
final class DeskAppDelegate: NSObject, NSApplicationDelegate {
    weak var model: DeskModel?
    private var quitting = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        if quitting { return .terminateLater }
        if model.busy {
            let alert = NSAlert()
            alert.messageText = "Runner operation in progress"
            alert.informativeText = "Wait for the current operation to finish before quitting Runner Desk."
            alert.runModal()
            return .terminateCancel
        }

        quitting = true
        Task {
            defer { quitting = false }
            do {
                let active = try await model.manager.activeSessionRunners()
                if !active.isEmpty {
                    let alert = NSAlert()
                    alert.messageText = "Stop local runners and quit?"
                    alert.informativeText = "Quitting stops \(active.map(\.name).joined(separator: ", ")). Any active jobs on these runners may be interrupted."
                    alert.addButton(withTitle: "Cancel")
                    alert.addButton(withTitle: "Stop and Quit")
                    guard alert.runModal() == .alertSecondButtonReturn else {
                        sender.reply(toApplicationShouldTerminate: false)
                        return
                    }
                    for runner in active { try await model.manager.stop(runner.id) }
                }
                sender.reply(toApplicationShouldTerminate: true)
            } catch {
                let alert = NSAlert()
                alert.messageText = "Could not verify that session runners stopped"
                alert.informativeText = error.localizedDescription
                alert.addButton(withTitle: "Cancel")
                alert.addButton(withTitle: "Quit")
                sender.reply(toApplicationShouldTerminate: alert.runModal() == .alertSecondButtonReturn)
            }
        }
        return .terminateLater
    }
}
