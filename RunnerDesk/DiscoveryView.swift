import AppKit
import SwiftUI

struct DiscoveryView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var search = RunnerSearch()
    let manager: RunnerManager
    let submit: (DiscoveredRunner) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(RunnerTheme.accent)
                    .frame(width: 36, height: 36)
                    .background(RunnerTheme.accentWash, in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityHidden(true)
                Text("Find Runners")
                    .font(RunnerTheme.heading(33))
                    .accessibilityAddTraits(.isHeader)
            }
            .padding([.horizontal, .top], 24)
            .padding(.bottom, 9)

            Text("Search for GitHub Actions runners set up outside Runner Desk. Add a result to monitor it here.")
                .font(.callout)
                .foregroundStyle(RunnerTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 24)
                .padding(.bottom, 14)

            HStack(spacing: 8) {
                Button("Common Locations", systemImage: "arrow.clockwise") { scan(nil) }
                    .buttonStyle(RunnerButtonStyle(kind: .secondary, compact: true))
                Button("Choose Folder…", systemImage: "folder", action: chooseFolder)
                    .buttonStyle(RunnerButtonStyle(kind: .secondary, compact: true))
                Spacer()
            }
            .disabled(search.scanning)
            .padding(.horizontal, 24)
            .padding(.bottom, 11)

            RunnerTheme.rule()
            results
            RunnerTheme.rule()

            HStack {
                if let result = search.result, result.reachedLimit {
                    Text("Search limit reached. Choose a smaller folder to continue.")
                        .font(.caption).foregroundStyle(RunnerTheme.muted)
                }
                Spacer()
                Button("Done", role: .cancel) { dismiss() }
                    .buttonStyle(RunnerButtonStyle(kind: .quiet))
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
        }
        .frame(width: 585, height: 440)
        .foregroundStyle(RunnerTheme.ink)
        .background(RunnerTheme.paper)
        .task {
            if search.result == nil, !search.scanning { await search.run(in: nil, manager: manager) }
        }
    }

    @ViewBuilder
    private var results: some View {
        if search.scanning {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Searching for configured runners…").font(.callout)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error = search.error {
            Label(error, systemImage: "exclamationmark.triangle")
                .foregroundStyle(RunnerTheme.warning)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 24)
        } else if let result = search.result, !result.runners.isEmpty {
            ScrollView {
                LazyVStack(spacing: 9) {
                    ForEach(result.runners) { runner in
                        HStack(spacing: 13) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(runner.name).font(.headline)
                                Text(runner.scope.path).font(.callout).foregroundStyle(RunnerTheme.muted)
                                Text((runner.directory.path as NSString).abbreviatingWithTildeInPath)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(RunnerTheme.muted)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .help(runner.directory.path)
                            }
                            Spacer(minLength: 5)
                            Button("Monitor") { submit(runner) }
                                .buttonStyle(RunnerButtonStyle(kind: .secondary, compact: true))
                                .accessibilityLabel("Monitor \(runner.name)")
                        }
                        .padding(12)
                        .background { RunnerTheme.panel() }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
            }
        } else {
            VStack(spacing: 7) {
                Text("No new runners found").font(RunnerTheme.heading(23))
                Text("Choose the folder where you extracted or configured the runner.")
                    .font(.callout).foregroundStyle(RunnerTheme.muted)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func scan(_ folder: URL?) {
        Task { await search.run(in: folder, manager: manager) }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = "Search Folder"
        if panel.runModal() == .OK, let url = panel.url { scan(url) }
    }
}

@MainActor
private final class RunnerSearch: ObservableObject {
    @Published private(set) var result: DiscoveryResult?
    @Published private(set) var error: String?
    @Published private(set) var scanning = false

    func run(in folder: URL?, manager: RunnerManager) async {
        guard !scanning else { return }
        scanning = true
        defer { scanning = false }
        error = nil
        do {
            result = try await manager.discover(in: folder)
        } catch {
            self.error = error.localizedDescription
        }
    }
}
