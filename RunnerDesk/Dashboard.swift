import SwiftUI

struct Dashboard: View {
    @ObservedObject var model: DeskModel
    @StateObject private var presentation = DashboardPresentation()
    @FocusState private var focusedRunner: UUID?

    var body: some View {
        NavigationSplitView(columnVisibility: $presentation.columns) {
            sidebar
        } detail: {
            VStack(spacing: 0) {
                if let progress = model.progress {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(progress).font(.callout).fontWeight(.medium)
                        Spacer()
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 11)
                    .background(RunnerTheme.sidebar)
                    RunnerTheme.rule()
                }
                if let notice = model.notice {
                    NoticeView(notice: notice) { model.notice = nil }
                }
                if let record = model.selected {
                    RunnerDetail(
                        record: record, snapshot: model.snapshots[record.id], events: model.events,
                        logError: model.logError, busy: model.busy, action: { request($0, for: record) },
                        retry: { Task { await model.retrySetup(record) } },
                        refreshLogs: { Task { await model.refreshEvents() } },
                        changeStartup: { presentation.startupChange = DashboardPresentation.StartupChange(runner: record, startup: $0) },
                        forget: { Task { await model.forgetExternalRunner(record) } }
                    )
                } else {
                    emptyState
                }
            }
            .background(RunnerTheme.paper)
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    if !model.records.isEmpty {
                        Button { Task { await model.refresh() } } label: {
                            Label("Refresh Status", systemImage: "arrow.clockwise")
                        }
                        .help("Refresh local and GitHub status")
                        .keyboardShortcut("r", modifiers: .command)
                        .disabled(model.busy || model.refreshing)
                    }
                    if presentation.columns == .detailOnly {
                        Button { presentation.showingDiscovery = true } label: {
                            Label("Find Runners", systemImage: "magnifyingglass")
                        }
                        .disabled(model.busy)
                        Button { presentation.showingSetup = true } label: {
                            Label("Add Runner", systemImage: "plus")
                        }
                        .keyboardShortcut("n", modifiers: .command)
                        .disabled(model.busy)
                    }
                }
            }
            .toolbarBackground(RunnerTheme.paper, for: .windowToolbar)
        }
        .foregroundStyle(RunnerTheme.ink)
        .tint(RunnerTheme.accent)
        .task(id: model.selection) { await model.refreshEvents() }
        .sheet(isPresented: $presentation.showingSetup) {
            SetupView(parent: model.defaultParent) { draft in
                presentation.showingSetup = false
                Task { await model.add(draft) }
            }
            .tint(RunnerTheme.accent)
        }
        .sheet(isPresented: $presentation.showingDiscovery) {
            DiscoveryView(manager: model.manager) { candidate in
                presentation.showingDiscovery = false
                Task { await model.importRunner(candidate) }
            }
        }
        .confirmationDialog(
            "Change runner startup?",
            isPresented: Binding(get: { presentation.startupChange != nil }, set: { if !$0 { presentation.startupChange = nil } }),
            titleVisibility: .visible,
            presenting: presentation.startupChange
        ) { change in
            Button("Change Startup") { Task { await model.changeStartup(change.startup, for: change.runner) } }
            Button("Cancel", role: .cancel) {}
        } message: { change in
            Text(change.startup == .boot
                 ? "This starts a service at boot after administrator approval. Changing the startup mode can interrupt an active job."
                 : "Runner Desk will switch this runner to the new startup mode. This can interrupt an active job.")
        }
        .alert(presentation.pending.map { "\($0.action.rawValue) \($0.runner.name)?" } ?? "",
               isPresented: Binding(get: { presentation.pending != nil }, set: { if !$0 { presentation.pending = nil } }),
               presenting: presentation.pending) { request in
            Button(request.action.rawValue, role: request.action == .remove || request.action == .stop ? .destructive : nil) {
                Task { await model.action(request.action, on: request.runner) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { request in
            if request.action == .remove {
                Text("This deregisters the runner from GitHub and deletes its local working directory and logs. Any active job may be interrupted.")
            } else if model.snapshots[request.runner.id]?.github == .busy {
                Text("GitHub reports that this runner is busy. This action can interrupt its job.")
            } else {
                Text("Any job that started since the last GitHub refresh may be interrupted.")
            }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "terminal")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(RunnerTheme.accent)
                    .frame(width: 28, height: 28)
                    .background(RunnerTheme.accentWash, in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityHidden(true)
                Text("Runner Desk")
                    .font(RunnerTheme.heading(24))
                    .accessibilityAddTraits(.isHeader)
            }
            .padding(.horizontal, 17)
            .padding(.top, 17)
            .padding(.bottom, 17)

            Button { presentation.showingSetup = true } label: {
                HStack(spacing: 9) {
                    Image(systemName: "plus").foregroundStyle(RunnerTheme.accent)
                    Text("Add Runner")
                    Spacer(minLength: 0)
                }
            }
            .buttonStyle(RunnerButtonStyle(kind: .secondary))
            .keyboardShortcut("n", modifiers: .command)
            .disabled(model.busy)
            .padding(.horizontal, 14)
            .padding(.bottom, 4)

            Button { presentation.showingDiscovery = true } label: {
                HStack(spacing: 9) {
                    Image(systemName: "magnifyingglass").foregroundStyle(RunnerTheme.accent)
                    Text("Find Runners")
                    Spacer(minLength: 0)
                }
            }
            .buttonStyle(RunnerButtonStyle(kind: .quiet))
            .disabled(model.busy)
            .padding(.horizontal, 14)
            .padding(.bottom, 16)

            Text("Local runners")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(RunnerTheme.muted)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 17)
                .padding(.bottom, 6)

            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(model.records) { record in
                            let selected = model.selection == record.id
                            Button { selectRunner(record.id) } label: {
                                RunnerRow(record: record, snapshot: model.snapshots[record.id])
                            }
                            .buttonStyle(RunnerButtonStyle(kind: .sidebarRow(selected: selected), compact: true))
                            .focusable()
                            .focused($focusedRunner, equals: record.id)
                            .focusEffectDisabled()
                            .overlay {
                                if focusedRunner == record.id {
                                    RoundedRectangle(cornerRadius: 7)
                                        .strokeBorder(RunnerTheme.accent, lineWidth: 1.5)
                                        .allowsHitTesting(false)
                                }
                            }
                            .onKeyPress(.upArrow) {
                                moveSelection(by: -1)
                                return .handled
                            }
                            .onKeyPress(.downArrow) {
                                moveSelection(by: 1)
                                return .handled
                            }
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .id(record.id)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 2)
                }
                .frame(maxHeight: .infinity)
                .onChange(of: model.selection) { _, id in
                    if let id { scroll.scrollTo(id) }
                }
            }

            RunnerTheme.rule().padding(.horizontal, 15)

            Button { Task { await model.checkLogin() } } label: {
                Label("Check GitHub CLI Sign-In", systemImage: "person.crop.circle.badge.checkmark")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(RunnerButtonStyle(kind: .quiet, compact: true))
            .disabled(model.busy)
            .padding(12)
        }
        .background(RunnerTheme.sidebar)
        .navigationSplitViewColumnWidth(min: 205, ideal: 228, max: 300)
    }

    private var emptyState: some View {
        VStack(spacing: 0) {
            Image(systemName: "desktopcomputer")
                .font(.system(size: 26, weight: .medium))
                .foregroundStyle(RunnerTheme.accent)
                .frame(width: 58, height: 58)
                .background(RunnerTheme.accentWash, in: RoundedRectangle(cornerRadius: 16))
                .accessibilityHidden(true)
                .padding(.bottom, 20)

            Text("Run GitHub Actions on this Mac")
                .font(RunnerTheme.heading(41))
                .tracking(-0.8)
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 10)

            Text("Connect a repository or organization to set up and monitor a self-hosted runner.")
                .font(.system(size: 15))
                .foregroundStyle(RunnerTheme.muted)
                .lineSpacing(4)
                .frame(maxWidth: 370)
                .padding(.bottom, 24)

            Button { presentation.showingSetup = true } label: {
                Label("Set Up Your First Runner", systemImage: "plus")
            }
            .buttonStyle(RunnerButtonStyle(kind: .primary))
            .disabled(model.busy)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 35)
        .padding(.vertical, 30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func selectRunner(_ id: UUID) {
        model.selection = id
        focusedRunner = id
    }

    private func moveSelection(by offset: Int) {
        guard let first = model.records.first else { return }
        let current = focusedRunner ?? model.selection
        guard let index = model.records.firstIndex(where: { $0.id == current }) else {
            selectRunner(first.id)
            return
        }
        let next = index + offset
        if model.records.indices.contains(next) { selectRunner(model.records[next].id) }
    }

    private func request(_ action: RunnerAction, for runner: RunnerRecord) {
        if action == .start {
            Task { await model.action(action, on: runner) }
        } else {
            presentation.pending = DashboardPresentation.PendingAction(action: action, runner: runner)
        }
    }
}

@MainActor
private final class DashboardPresentation: ObservableObject {
    struct PendingAction {
        let action: RunnerAction
        let runner: RunnerRecord
    }

    struct StartupChange {
        let runner: RunnerRecord
        let startup: RunnerStartup
    }

    @Published var columns = NavigationSplitViewVisibility.all
    @Published var showingSetup = false
    @Published var showingDiscovery = false
    @Published var pending: PendingAction?
    @Published var startupChange: StartupChange?
}

private struct RunnerRow: View {
    let record: RunnerRecord
    let snapshot: RunnerSnapshot?

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "desktopcomputer")
                .font(.system(size: 14))
                .frame(width: 21)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(record.name).fontWeight(.medium).lineLimit(1)
                Text(record.scope.path).font(.caption).foregroundStyle(RunnerTheme.muted).lineLimit(1)
            }
            Spacer(minLength: 2)
            if let state = snapshot?.github {
                Circle().fill(state.tint).frame(width: 7, height: 7)
                    .help(state.rawValue)
                    .accessibilityLabel("GitHub \(state.rawValue)")
            }
        }
        .padding(.vertical, 5)
        .help(record.name + " · " + record.scope.path)
    }
}

private struct RunnerDetail: View {
    let record: RunnerRecord
    let snapshot: RunnerSnapshot?
    let events: [DiagnosticEvent]
    let logError: String?
    let busy: Bool
    let action: (RunnerAction) -> Void
    let retry: () -> Void
    let refreshLogs: () -> Void
    let changeStartup: (RunnerStartup) -> Void
    let forget: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                header
                status
                metadata
                logs
            }
            .frame(maxWidth: 780)
            .padding(.horizontal, 32)
            .padding(.vertical, 28)
            .frame(maxWidth: .infinity)
        }
        .id(record.id)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text(record.name)
                    .font(RunnerTheme.heading(41))
                    .tracking(-0.7)
                    .textSelection(.enabled)
                    .accessibilityAddTraits(.isHeader)
                    .lineLimit(2)
                Spacer(minLength: 6)
                Link(destination: githubSettings) {
                    Label("GitHub Settings", systemImage: "arrow.up.right")
                        .font(.callout)
                        .fixedSize()
                }
                .foregroundStyle(RunnerTheme.accent)
            }
            HStack(spacing: 7) {
                Image(systemName: record.scope.kind == .repository ? "book.closed" : "building.2")
                    .accessibilityHidden(true)
                Text(record.scope.path).textSelection(.enabled)
                Text("·").accessibilityHidden(true)
                Text(record.scope.kind.rawValue)
            }
            .font(.callout)
            .foregroundStyle(RunnerTheme.muted)

            operations.padding(.top, 6)
        }
    }

    private var githubSettings: URL {
        let base = record.scope.kind == .organization
            ? URL(string: "https://github.com/organizations")!.appending(path: record.scope.path)
            : record.scope.url
        return base.appending(path: "settings/actions/runners")
    }

    private var status: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                let local = snapshot?.local
                StatusCell(
                    title: "Local service", status: local?.title ?? "Checking…", symbol: "desktopcomputer",
                    tint: local?.isActive == true ? RunnerTheme.good : RunnerTheme.muted,
                    note: record.isExternal ? "External installation" : record.startupMode.serviceDescription
                )
                Rectangle().fill(RunnerTheme.line).frame(width: 1).accessibilityHidden(true)
                let remote = snapshot?.github
                StatusCell(
                    title: "GitHub Actions", status: remote?.rawValue ?? "Checking…", symbol: "point.3.connected.trianglepath.dotted",
                    tint: remote?.tint ?? RunnerTheme.muted,
                    note: snapshot.map { "Checked " + $0.checkedAt.formatted(date: .omitted, time: .standard) } ?? "Waiting for status"
                )
            }
            .fixedSize(horizontal: false, vertical: true)

            if let error = snapshot?.githubError {
                RunnerTheme.rule()
                Label(error, systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(RunnerTheme.warning)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
            }
        }
        .background { RunnerTheme.panel() }
    }

    private var operations: some View {
        HStack(spacing: 7) {
            if record.isExternal {
                Text("Monitoring external runner")
                    .font(.callout)
                    .foregroundStyle(RunnerTheme.muted)
                Spacer()
                Button("Forget", systemImage: "minus.circle", action: forget)
                    .buttonStyle(RunnerButtonStyle(kind: .quiet))
            } else if record.removing {
                Button("Retry Removal", systemImage: "arrow.clockwise") { action(.remove) }
                    .buttonStyle(RunnerButtonStyle(kind: .secondary))
            } else if record.remoteID == nil {
                Button("Retry Setup", systemImage: "arrow.clockwise", action: retry)
                    .buttonStyle(RunnerButtonStyle(kind: .primary))
            } else {
                Button("Start", systemImage: "play") { action(.start) }
                    .buttonStyle(RunnerButtonStyle(kind: .primary))
                    .disabled(snapshot?.local.isRunning == true || snapshot?.github == .missing)
                Button("Stop", systemImage: "stop") { action(.stop) }
                    .buttonStyle(RunnerButtonStyle(kind: .secondary))
                    .disabled(snapshot?.local == .stopped)
                Button("Restart", systemImage: "arrow.clockwise") { action(.restart) }
                    .buttonStyle(RunnerButtonStyle(kind: .secondary))
                    .disabled(snapshot?.local == .stopped || snapshot?.github == .missing)
            }
            if !record.isExternal && !record.removing {
                Spacer(minLength: 4)
                Button("Remove…", systemImage: "trash", role: .destructive) { action(.remove) }
                    .buttonStyle(RunnerButtonStyle(kind: .destructive))
            }
        }
        .disabled(busy)
    }

    private var metadata: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("Configuration").font(RunnerTheme.heading(23)).accessibilityAddTraits(.isHeader)

            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 20, verticalSpacing: 11) {
                GridRow {
                    Text("Labels").foregroundStyle(RunnerTheme.muted)
                    Text((snapshot?.labels ?? record.defaultLabels).joined(separator: "  ·  "))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                RunnerTheme.rule().gridCellColumns(2)
                GridRow {
                    Text("Local folder").foregroundStyle(RunnerTheme.muted)
                    Text(record.directory.path)
                        .font(.system(.caption, design: .monospaced))
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(record.directory.path)
                }
                RunnerTheme.rule().gridCellColumns(2)
                if !record.isExternal {
                    GridRow {
                        Text("Startup").foregroundStyle(RunnerTheme.muted)
                        Menu(record.startupMode.title) {
                            ForEach(RunnerStartup.allCases) { startup in
                                Button(startup.title) { changeStartup(startup) }
                                    .disabled(startup == record.startupMode)
                            }
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .disabled(busy || record.removing || record.remoteID == nil)
                        .accessibilityLabel("Runner startup")
                        .accessibilityValue(record.startupMode.title)
                    }
                    RunnerTheme.rule().gridCellColumns(2)
                }
            }
        }
        .font(.callout)
    }

    private var logs: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Recent runner logs").font(RunnerTheme.heading(23)).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(action: refreshLogs) {
                    Label("Refresh Logs", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                }
                .buttonStyle(RunnerButtonStyle(kind: .quiet, compact: true))
                .help("Refresh logs")
            }

            Group {
                if let logError {
                    Text(logError).foregroundStyle(RunnerTheme.warning)
                } else if events.isEmpty {
                    Label("Lifecycle events appear here as the runner connects and receives jobs.", systemImage: "text.alignleft")
                        .foregroundStyle(RunnerTheme.muted)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(Array(events.reversed())) { event in
                                HStack(alignment: .firstTextBaseline, spacing: 14) {
                                    Text(event.time)
                                        .font(.system(.caption, design: .monospaced))
                                        .foregroundStyle(RunnerTheme.muted)
                                    Text(event.message)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                    }
                    .frame(maxHeight: 147)
                }
            }
            .font(.callout)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(13)
            .background { RunnerTheme.panel() }
        }
    }
}

private struct StatusCell: View {
    let title: String
    let status: String
    let symbol: String
    let tint: Color
    let note: String

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(title, systemImage: symbol).font(.callout).foregroundStyle(RunnerTheme.muted)
            HStack(spacing: 8) {
                Circle().fill(tint).frame(width: 7, height: 7).accessibilityHidden(true)
                Text(status).font(.system(size: 23, weight: .medium))
            }
            Text(note).font(.caption).foregroundStyle(RunnerTheme.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .accessibilityElement(children: .combine)
    }
}

private struct NoticeView: View {
    let notice: DeskNotice
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: notice.kind == .success ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(notice.kind == .success ? RunnerTheme.good : RunnerTheme.warning)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(notice.title).fontWeight(.semibold)
                Text(notice.detail).font(.callout).foregroundStyle(RunnerTheme.muted).textSelection(.enabled)
            }
            Spacer()
            Button(action: dismiss) {
                Label("Dismiss Notice", systemImage: "xmark").labelStyle(.iconOnly)
            }
            .buttonStyle(RunnerButtonStyle(kind: .quiet, compact: true))
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 10)
        .background(notice.kind == .success ? RunnerTheme.sidebar : RunnerTheme.accentWash)
    }
}

private extension RemoteState {
    var tint: Color {
        switch self {
        case .idle: RunnerTheme.good
        case .busy: RunnerTheme.busy
        case .unavailable: RunnerTheme.warning
        case .offline, .missing, .unregistered: RunnerTheme.muted
        }
    }
}
