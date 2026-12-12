import SwiftUI
import TensorBarCore

enum SidebarSelection: Hashable {
    case overview
    case projects
    case alerts
    case server(UUID)
    case settings
}

struct WorkspaceView: View {
    let store: GPUStore
    let projects: ProjectStore
    private let notifier = WatchNotifier.shared

    @State private var selection: SidebarSelection? = .overview
    /// `nil` keeps the host itself as the inspector context.
    @State private var selectedGPUIndex: Int?
    /// GPU to select once a pending sidebar change lands; `onChange(of: selection)` would otherwise reset it.
    @State private var pendingGPUIndex: Int??
    @State private var selectedProcessID: String?
    /// Stores `GPUInfo.cudaDeviceIdentifier` (UUID when available) so device reordering never preselects the wrong card.
    @State private var projectSelectedGPUIDs: Set<String> = []
    @State private var selectedAlertID: UUID?
    @State private var isInspectorPresented: Bool = true
    @State private var highlightedGPUIndexes: Set<Int> = []
    @State private var highlightTask: Task<Void, Never>?
    @State private var selectedRange: ChartTimeRange = .oneHour
    @State private var searchText: String = ""
    /// Kept apart from the GPU filter so switching pages restores each search.
    @State private var projectSearchText: String = ""
    @State private var toast: ToastMessage?
    @State private var isPresentingAddHost: Bool = false
    @State private var launchJobContext: LaunchJobContext?
    @State private var logViewerContext: LogViewerContext?
    @State private var hostWindow: NSWindow?
    @State private var isFullScreen: Bool = false

    private struct LaunchJobContext: Identifiable {
        let id = UUID()
        let snapshot: ServerSnapshot
        let initialGPUIndexes: Set<Int>?
        let templateJob: RemoteJobRecord?
        var projectDraft: ProjectRunDraft? = nil
    }

    private struct LogViewerContext: Identifiable {
        let id = UUID()
        let snapshot: ServerSnapshot
        let job: RemoteJobRecord
    }

    var body: some View {
        NavigationSplitView {
            sidebarView
                .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 280)
        } detail: {
            centerContentView
                .navigationSplitViewColumnWidth(min: 460, ideal: 680)
        }
        .navigationSplitViewStyle(.balanced)
        .inspector(isPresented: $isInspectorPresented) {
            inspectorColumnView
                .inspectorColumnWidth(min: 250, ideal: 290, max: 360)
        }
        .background(TBColors.background)
        .background(
            WindowFullScreenConfigurator(
                onWindowResolved: { window in
                    hostWindow = window
                },
                onFullScreenChanged: { fullScreen in
                    isFullScreen = fullScreen
                }
            )
        )
        .searchable(
            text: isProjectsPage ? $projectSearchText : $searchText,
            placement: .toolbar,
            prompt: isProjectsPage ? "搜索已加载文件" : "Filter hosts or GPUs"
        )
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if isProjectsPage {
                    Button {
                        projects.refresh()
                    } label: {
                        if projects.isLoadingRoot {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("Refresh", systemImage: "arrow.clockwise")
                        }
                    }
                    .help("Refresh the current directory (⌘R)")
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(projects.activeServerID == nil)
                } else {
                    Button {
                        Task { await store.refreshAll() }
                    } label: {
                        if store.isRefreshing {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("Refresh", systemImage: "arrow.clockwise")
                        }
                    }
                    .help("Refresh all hosts (⌘R)")
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(store.isRefreshing || store.enabledSnapshots.isEmpty)
                }

                if isProjectsPage {
                    let target = projects.activeServer?.displayName ?? "host"
                    Button {
                        openProjectRun()
                    } label: {
                        Label("New Run on \(target)", systemImage: "play.circle")
                    }
                    .help(projects.projectRoot == nil
                        ? "Open a project first"
                        : "Start a background run from \(projects.projectRoot ?? "") on \(target)")
                    .disabled(projectRunSnapshot == nil)
                }

                if let activeServer = activeServerSnapshot {
                    if !isProjectsPage {
                        Button {
                            let preselect: Set<Int>? = (selection == .server(activeServer.id))
                                ? selectedGPUIndex.map { [$0] }
                                : nil
                            launchJobContext = LaunchJobContext(
                                snapshot: activeServer,
                                initialGPUIndexes: preselect,
                                templateJob: nil
                            )
                        } label: {
                            Label("Run Job", systemImage: "play.circle")
                        }
                        .help("Run a background nohup job on \(activeServer.config.displayName)")
                        .disabled(activeServer.isStale)
                    }

                    Button {
                        QuickSSHLauncher.openTerminalSSH(for: activeServer.config)
                    } label: {
                        Label("Connect SSH", systemImage: "terminal")
                    }
                    .help("Connect via SSH (⌘↵)")
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(QuickSSHLauncher.sshCommand(for: activeServer.config) == nil)
                }

                Button {
                    FullScreenController.toggle(window: hostWindow)
                } label: {
                    Label(
                        isFullScreen ? "Exit Full Screen" : "Enter Full Screen",
                        systemImage: isFullScreen
                            ? "arrow.down.right.and.arrow.up.left"
                            : "arrow.up.left.and.arrow.down.right"
                    )
                }
                .help(isFullScreen ? "Exit Full Screen (⌃⌘F)" : "Enter Full Screen (⌃⌘F)")
            }
        }
        .toast($toast)
        .sheet(isPresented: $isPresentingAddHost) {
            AddHostSheet(store: store) { added in
                // Clear the sidebar filter before selecting. Otherwise a name that
                // does not match the current query stays hidden while the detail
                // column already shows the new host.
                searchText = ""
                navigate(to: added.id, gpuIndex: nil)
                toast = ToastMessage("Added \(added.displayName)")
            }
        }
        .sheet(item: $launchJobContext) { context in
            LaunchNohupJobSheet(
                store: store,
                snapshot: context.snapshot,
                initialGPUIndexes: context.initialGPUIndexes,
                templateJob: context.templateJob,
                projectDraft: context.projectDraft
            ) { record in
                let label = record.pid.map { "Started \(record.name) (PID \($0))" } ?? "Started \(record.name)"
                toast = ToastMessage(label)
            }
        }
        .sheet(item: $logViewerContext) { context in
            JobLogViewerSheet(
                store: store,
                snapshot: context.snapshot,
                job: context.job,
                onCopy: showToast,
                onKilled: showMessage
            )
        }
        .onAppear {
            if case .overview = selection, store.servers.count == 1, let first = store.servers.first {
                selection = .server(first.id)
            }
            if let request = notifier.pendingNavigation {
                handle(request)
            }
        }
        .onChange(of: store.servers, initial: true) { _, servers in
            if projects.activationError != nil {
                projects.retryActivation(servers: servers)
            } else {
                projects.reconcile(servers: servers)
            }
            if isProjectsPage { activateDefaultProjectHost() }
        }
        .onChange(of: notifier.pendingNavigation) { _, request in
            if let request { handle(request) }
        }
        .onChange(of: selection, initial: true) { _, newValue in
            selectedProcessID = nil
            selectedGPUIndex = pendingGPUIndex ?? nil
            pendingGPUIndex = nil
            if newValue != .alerts { selectedAlertID = nil }
            isInspectorPresented = (newValue != .settings)
            if newValue == .alerts { store.markWatchHistorySeen() }
            if newValue == .projects { activateDefaultProjectHost() }
        }
        .onChange(of: projects.activeServerID) { _, _ in
            projectSelectedGPUIDs = []
        }
        .onChange(of: activeProjectGPUIdentifiers) { _, newIDs in
            guard !projectSelectedGPUIDs.isEmpty, let newIDs, !newIDs.isEmpty else { return }
            if !projectSelectedGPUIDs.isSubset(of: newIDs) {
                projectSelectedGPUIDs = []
                if let hostName = projects.activeServer?.displayName {
                    toast = ToastMessage("GPU devices changed on \(hostName); selection cleared")
                }
            }
        }
        .onChange(of: store.watchHistory.first?.id) { _, _ in
            if selection == .alerts { store.markWatchHistorySeen() }
        }
        .preferredColorScheme(store.theme.preferredColorScheme)
    }

    // MARK: - Navigation

    private func navigate(to serverID: UUID, gpuIndex: Int?) {
        let target = SidebarSelection.server(serverID)
        if selection != target {
            pendingGPUIndex = .some(gpuIndex)
            selection = target
        }
        selectedProcessID = nil
        selectedGPUIndex = gpuIndex
    }

    private func handle(_ request: WatchNotifier.NavigationRequest) {
        notifier.consumeNavigation(request)
        open(request.target)
    }

    /// Jumps to an alert's host, selects its first GPU, and pulses every GPU it mentions.
    private func open(_ target: GPUWatchTarget) {
        guard store.servers.contains(where: { $0.id == target.serverID }) else {
            toast = ToastMessage("That host is no longer configured")
            return
        }
        searchText = ""
        navigate(to: target.serverID, gpuIndex: target.gpuIndexes.first)
        highlightTask?.cancel()
        highlightedGPUIndexes = Set(target.gpuIndexes)
        highlightTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            highlightedGPUIndexes = []
        }
    }

    // MARK: - Sidebar

    private var sidebarView: some View {
        List(selection: $selection) {
            Section("WORKSPACE") {
                NavigationLink(value: SidebarSelection.overview) {
                    Label("Overview", systemImage: "square.grid.2x2")
                        .font(TBTypography.body)
                }
                NavigationLink(value: SidebarSelection.projects) {
                    Label("Projects", systemImage: "folder")
                        .font(TBTypography.body)
                }
                NavigationLink(value: SidebarSelection.alerts) {
                    Label("Alerts", systemImage: store.watchSettings.isEnabled ? "bell" : "bell.slash")
                        .font(TBTypography.body)
                }
                .badge(store.unreadWatchCount)
            }

            Section("SSH HOSTS") {
                ForEach(filteredSnapshots) { snapshot in
                    NavigationLink(value: SidebarSelection.server(snapshot.id)) {
                        HStack(spacing: TBSpacing.sm) {
                            StatusIndicator(tone: statusTone(for: snapshot), compact: true)

                            Text(snapshot.config.displayName)
                                .font(TBTypography.body)
                                .lineLimit(1)

                            Spacer()

                            if snapshot.isStale {
                                Text("Unknown")
                                    .font(TBTypography.micro)
                                    .foregroundStyle(TBColors.critical)
                            } else if snapshot.totalCount > 0 {
                                Text("\(snapshot.freeCount)/\(snapshot.totalCount)")
                                    .font(TBTypography.micro.monospacedDigit())
                                    .foregroundStyle(snapshot.freeCount > 0 ? TBColors.available : TBColors.textTertiary)
                            }
                        }
                    }
                }

                Button {
                    isPresentingAddHost = true
                } label: {
                    Label("Add Host", systemImage: "plus")
                        .font(TBTypography.caption)
                        .foregroundStyle(TBColors.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.vertical, 2)
            }

            Section {
                NavigationLink(value: SidebarSelection.settings) {
                    Label("Settings", systemImage: "gearshape")
                        .font(TBTypography.body)
                }
            }
        }
        .listStyle(.sidebar)
    }

    // MARK: - Center Content

    @ViewBuilder
    private var centerContentView: some View {
        VStack(spacing: 0) {
            Group {
                switch selection ?? .overview {
                case .overview:
                    overviewView
                case .projects:
                    ProjectsView(
                        store: store,
                        projects: projects,
                        searchText: projectSearchText,
                        selectedGPUIDs: projectSelectedGPUIDs,
                        onNewRun: { draft in openProjectRun(draft) },
                        onViewJobLog: { snapshot, job in
                            logViewerContext = LogViewerContext(snapshot: snapshot, job: job)
                        },
                        onCopy: showToast,
                        onAddHost: { isPresentingAddHost = true }
                    )
                case .alerts:
                    WatchHistoryView(
                        store: store,
                        selectedAlertID: $selectedAlertID,
                        onOpen: { open($0.target) },
                        onOpenSettings: { selection = .settings }
                    )
                case .server(let serverID):
                    if let snapshot = store.snapshots.first(where: { $0.id == serverID }) {
                        ServerDetailView(
                            store: store,
                            snapshot: snapshot,
                            selectedGPUIndex: $selectedGPUIndex,
                            selectedProcessID: $selectedProcessID,
                            selectedRange: $selectedRange,
                            searchText: searchText,
                            highlightedGPUIndexes: highlightedGPUIndexes,
                            onCopy: showToast,
                            onMessage: showMessage,
                            onLaunchJob: { gpus, template in
                                launchJobContext = LaunchJobContext(
                                    snapshot: snapshot,
                                    initialGPUIndexes: gpus,
                                    templateJob: template
                                )
                            },
                            onViewJobLog: { job in
                                logViewerContext = LogViewerContext(snapshot: snapshot, job: job)
                            },
                            onBrowseProjects: { openProjects(serverID: snapshot.id) }
                        )
                    } else {
                        overviewView
                    }
                case .settings:
                    SettingsView(store: store, compact: false) { added in
                        toast = ToastMessage("Added \(added.displayName)")
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()
            statusBarView
        }
        .background(TBColors.background)
    }

    private var overviewView: some View {
        OverviewView(
            store: store,
            searchText: searchText,
            onSelectServer: { serverID, gpuIndex in
                navigate(to: serverID, gpuIndex: gpuIndex)
            },
            onAddHost: { isPresentingAddHost = true },
            onCopy: showToast
        )
    }

    // MARK: - Right Inspector Column

    @ViewBuilder
    private var inspectorColumnView: some View {
        switch selection ?? .overview {
        case .projects:
            CompactGPUOverview(
                snapshot: activeServerSnapshot,
                selectedGPUIDs: $projectSelectedGPUIDs,
                onInspectGPU: { index in
                    if let serverID = projects.activeServerID {
                        navigate(to: serverID, gpuIndex: index)
                    }
                },
                onViewServerDetails: { serverID in
                    navigate(to: serverID, gpuIndex: nil)
                },
                onRefresh: { serverID in
                    Task { await store.refresh(serverID: serverID) }
                }
            )
        case .alerts:
            AlertInspectorView(
                store: store,
                selectedAlert: store.watchHistory.first { $0.id == selectedAlertID },
                onOpenTarget: { open($0) },
                onOpenSettings: { selection = .settings },
                onClearSelection: { selectedAlertID = nil }
            )
        case .settings:
            EmptyView()
        case .overview, .server:
            if let snapshot = activeServerSnapshot {
                // GPU and process selections belong to the selected server only.
                let isSelectedServer = selection == .server(snapshot.id)
                let activeProcess = isSelectedServer ? snapshot.processes.first { $0.id == selectedProcessID } : nil
                let matchedJob = activeProcess.flatMap {
                    store.jobRecord(for: snapshot.id, matching: $0, hostBootID: snapshot.lastSample?.hostBootID)
                }
                let runningJobs = store.jobs(for: snapshot.id).filter { $0.status(in: snapshot) == .running }
                let recentAlerts = store.watchHistory.filter { $0.serverID == snapshot.id }
                ServerInspectorView(
                    snapshot: snapshot,
                    selectedGPU: isSelectedServer ? selectedGPU(in: snapshot) : nil,
                    selectedProcess: activeProcess,
                    matchedJob: matchedJob,
                    runningJobs: runningJobs,
                    recentAlerts: recentAlerts,
                    refreshIntervalSeconds: store.refreshIntervalSeconds,
                    onSelectHost: {
                        if isSelectedServer {
                            selectedGPUIndex = nil
                            selectedProcessID = nil
                        } else {
                            navigate(to: snapshot.id, gpuIndex: nil)
                        }
                    },
                    onSelectGPU: { index in navigate(to: snapshot.id, gpuIndex: index) },
                    onSelectProcess: { process in
                        navigate(to: snapshot.id, gpuIndex: process.gpuIndex)
                        selectedProcessID = process.id
                    },
                    onCopy: showToast,
                    onMessage: showMessage,
                    onRefresh: {
                        Task { await store.refresh(serverID: snapshot.id) }
                    },
                    onLaunchJob: { gpus in
                        launchJobContext = LaunchJobContext(
                            snapshot: snapshot,
                            initialGPUIndexes: gpus,
                            templateJob: nil
                        )
                    },
                    onViewJobLog: { job in
                        logViewerContext = LogViewerContext(snapshot: snapshot, job: job)
                    },
                    onKillProcess: { identity, signal in
                        try await store.killProcess(identity: identity, signal: signal, on: snapshot.id)
                    }
                )
            } else {
                VStack(spacing: TBSpacing.sm) {
                    Image(systemName: "cpu")
                        .font(.system(size: 24))
                        .foregroundStyle(TBColors.textTertiary)
                    Text("Select a server or GPU")
                        .font(TBTypography.cardTitle)
                        .foregroundStyle(TBColors.textSecondary)
                    Text("Detailed telemetry, VRAM usage, and quick CUDA commands appear here.")
                        .font(TBTypography.caption)
                        .foregroundStyle(TBColors.textTertiary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, TBSpacing.lg)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(TBColors.background)
            }
        }
    }

    // MARK: - Bottom Status Bar

    private var statusBarView: some View {
        HStack(spacing: TBSpacing.sm) {
            StatusIndicator(
                tone: overallStatusTone,
                label: overallStatusText,
                compact: true
            )

            Spacer()

            if let updated = store.lastUpdatedAt {
                TimelineView(.periodic(from: .now, by: 5)) { context in
                    Text("Updated \(QuickSSHLauncher.relativeTimeString(from: updated, now: context.date))")
                        .font(TBTypography.micro)
                        .foregroundStyle(TBColors.textTertiary)
                }
            } else {
                Text("Refresh every \(store.refreshIntervalSeconds)s")
                    .font(TBTypography.micro)
                    .foregroundStyle(TBColors.textTertiary)
            }
        }
        .padding(.horizontal, TBSpacing.lg)
        .padding(.vertical, TBSpacing.sm)
        .background(TBColors.surface.opacity(0.6))
    }

    // MARK: - Helpers

    private var filteredSnapshots: [ServerSnapshot] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return store.snapshots }
        return store.snapshots.filter { snapshot in
            snapshot.config.displayName.lowercased().contains(query)
                || snapshot.config.sshHost.lowercased().contains(query)
                || snapshot.gpus.contains { $0.name.lowercased().contains(query) }
        }
    }

    private var activeServerSnapshot: ServerSnapshot? {
        if case .server(let id) = selection {
            return store.snapshots.first(where: { $0.id == id })
        }
        if isProjectsPage {
            return projects.activeServerID.flatMap { id in store.snapshots.first { $0.id == id } }
        }
        return store.enabledSnapshots.first
    }

    private var isProjectsPage: Bool {
        selection == .projects
    }

    private var activeProjectGPUIdentifiers: Set<String>? {
        guard let id = projects.activeServerID,
              let snapshot = store.snapshots.first(where: { $0.id == id }),
              !snapshot.isStale
        else { return nil }
        return Set(snapshot.gpus.map(\.cudaDeviceIdentifier))
    }

    /// Snapshot a project run would target; `nil` while no project is open, directory failed to load, or GPU data is unusable.
    private var projectRunSnapshot: ServerSnapshot? {
        guard projects.isProjectDirectoryReadable,
              let id = projects.activeServerID,
              let snapshot = store.snapshots.first(where: { $0.id == id }),
              snapshot.config.isEnabled, !snapshot.isStale, snapshot.lastSample != nil
        else { return nil }
        return snapshot
    }

    private func openProjects(serverID: UUID?) {
        if let serverID {
            projects.activate(serverID: serverID)
        }
        selection = .projects
    }

    /// Restores the last valid host; with several hosts and no history the page asks the user to choose.
    private func activateDefaultProjectHost() {
        guard projects.activeServer == nil else { return }
        if let last = projects.lastServerID {
            projects.activate(serverID: last)
        } else if store.servers.count == 1, let only = store.servers.first {
            projects.activate(serverID: only.id)
        }
    }

    private func openProjectRun(_ draft: ProjectRunDraft? = nil) {
        guard let draft = draft ?? projects.makeRunDraft() else { return }
        guard let snapshot = store.snapshots.first(where: { $0.id == draft.serverID }) else {
            toast = ToastMessage("That host is no longer configured")
            return
        }
        guard !snapshot.isStale, snapshot.lastSample != nil else {
            toast = ToastMessage("GPU data for \(snapshot.config.displayName) is outdated; refresh before starting a run")
            return
        }
        let result = GPUDeviceSelection.reconcile(selectedIDs: projectSelectedGPUIDs, gpus: snapshot.gpus)
        if result.didInvalidate {
            projectSelectedGPUIDs = result.selectedIDs
            toast = ToastMessage("GPU devices changed on \(snapshot.config.displayName); please select GPUs again")
            return
        }
        launchJobContext = LaunchJobContext(
            snapshot: snapshot,
            initialGPUIndexes: result.matchedIndexes.isEmpty ? nil : result.matchedIndexes,
            templateJob: nil,
            projectDraft: draft
        )
    }

    private func selectedGPU(in snapshot: ServerSnapshot) -> GPUInfo? {
        guard let idx = selectedGPUIndex else { return nil }
        return snapshot.gpus.first { $0.index == idx }
    }

    private func statusTone(for snapshot: ServerSnapshot) -> TBStatusTone {
        if snapshot.state.errorMessage != nil { return .offline }
        if snapshot.state.isConnected {
            return snapshot.freeCount > 0 ? .online : .warning
        }
        if snapshot.state.isLoading { return .loading }
        return .offline
    }

    private var overallStatusTone: TBStatusTone {
        if store.enabledSnapshots.isEmpty { return .offline }
        if store.isRefreshing { return .loading }
        if store.hasAnyConnectedServer { return .online }
        return .offline
    }

    private var overallStatusText: String {
        if store.enabledSnapshots.isEmpty { return "No SSH hosts configured" }
        if store.isRefreshing { return "Syncing remote GPUs…" }
        if store.hasAnyConnectedServer { return "SSH connected" }
        return "SSH disconnected"
    }

    private func showToast(_ text: String) {
        QuickSSHLauncher.copyToClipboard(text)
        toast = ToastMessage("Copied \(text)")
    }

    private func showMessage(_ text: String) {
        toast = ToastMessage(text)
    }
}
