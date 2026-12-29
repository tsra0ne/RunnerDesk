import AppKit
import SwiftUI

struct SetupView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var form: SetupForm
    let submit: (RunnerDraft) -> Void

    init(parent: URL, submit: @escaping (RunnerDraft) -> Void) {
        _form = StateObject(wrappedValue: SetupForm(parent: parent))
        self.submit = submit
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "desktopcomputer")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(RunnerTheme.accent)
                    .frame(width: 36, height: 36)
                    .background(RunnerTheme.accentWash, in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityHidden(true)
                Text("Add Runner")
                    .font(RunnerTheme.heading(33))
                    .tracking(-0.5)
                    .accessibilityAddTraits(.isHeader)
            }
            .padding(.horizontal, 26)
            .padding(.top, 21)
            .padding(.bottom, 16)

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    githubFields
                    RunnerTheme.rule()
                    localFields
                }
                .padding(.horizontal, 26)
                .padding(.vertical, 2)
            }

            if let error = form.error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(RunnerTheme.warning)
                    .padding(.horizontal, 26)
                    .padding(.vertical, 9)
            }

            RunnerTheme.rule()
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .buttonStyle(RunnerButtonStyle(kind: .quiet))
                    .keyboardShortcut(.cancelAction)
                Button("Set Up Runner", action: validate)
                    .buttonStyle(RunnerButtonStyle(kind: .primary))
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.vertical, 13)
            .padding(.horizontal, 26)
        }
        .frame(width: 550, height: 520)
        .foregroundStyle(RunnerTheme.ink)
        .background(RunnerTheme.paper)
    }

    private var githubFields: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("GitHub").font(RunnerTheme.heading(22)).accessibilityAddTraits(.isHeader)

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 9) {
                GridRow {
                    Text("Register with")
                    Picker("Register with", selection: $form.draft.kind) {
                        ForEach(ScopeKind.allCases) { kind in Text(kind.rawValue).tag(kind) }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .tint(RunnerTheme.accentButton)
                }
                field(form.draft.kind.rawValue, text: $form.draft.scope,
                      prompt: form.draft.kind == .repository ? "owner/repository" : "organization")
                field("Runner name", text: $form.draft.name, prompt: "mac-mini")
                field("Custom labels", text: $form.draft.labels, prompt: "mac-local, swift")
            }
            .font(.callout)

            Text("Separate labels with commas. GitHub adds operating system and architecture labels.")
                .font(.caption)
                .foregroundStyle(RunnerTheme.muted)
        }
    }

    private var localFields: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("Local Mac").font(RunnerTheme.heading(22)).accessibilityAddTraits(.isHeader)

            LabeledContent("Parent folder") {
                HStack(spacing: 9) {
                    Text((form.draft.parent.path as NSString).abbreviatingWithTildeInPath)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(RunnerTheme.muted)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .help(form.draft.parent.path)
                    Button("Choose…", action: chooseFolder)
                        .buttonStyle(RunnerButtonStyle(kind: .secondary, compact: true))
                }
            }
            .font(.callout)

            Picker("Start runner", selection: $form.draft.startup) {
                ForEach(RunnerStartup.allCases) { startup in
                    Text(startup.title).tag(startup)
                }
            }
            .pickerStyle(.menu)
            .font(.callout)
            Text(form.draft.startup == .boot
                 ? "Runs as your macOS user before sign-in. Administrator approval is required."
                 : "Each runner gets a dedicated folder for its package, logs, and workflow files.")
                .font(.caption)
                .foregroundStyle(RunnerTheme.muted)
        }
    }

    private func field(_ title: String, text: Binding<String>, prompt: String) -> some View {
        GridRow {
            Text(title).accessibilityHidden(true)
            TextField(title, text: text, prompt: Text(prompt).foregroundStyle(RunnerTheme.muted))
                .labelsHidden()
                .textFieldStyle(.plain)
                .accessibilityLabel(title)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background { RunnerTheme.panel(radius: 7) }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = form.draft.parent
        panel.prompt = "Choose Folder"
        if panel.runModal() == .OK, let url = panel.url { form.draft.parent = url }
    }

    private func validate() {
        do {
            _ = try form.draft.validated()
            submit(form.draft)
        } catch {
            form.error = error.localizedDescription
        }
    }
}

@MainActor
private final class SetupForm: ObservableObject {
    @Published var draft: RunnerDraft
    @Published var error: String?

    init(parent: URL) { draft = RunnerDraft(parent: parent) }
}
