import SwiftUI
import TensorBarCore

enum SidebarSelection: Hashable {
    case overview
    case server(UUID)
    case settings
}

struct WorkspaceView: View {
    let store: GPUStore

    @State private var selection: SidebarSelection? = .overview
    @State private var selectedGPUIndex: Int? = 0
    @State private var selectedRange: ChartTimeRange = .oneHour
    @State private var searchText: String = ""
    @State private var toastMessage: String?
    @State private var toastTask: Task<Void, Never>?
    @State private var hostWindow: NSWindow?
    @State private var isFullScreen: Bool = false

    var body: some View {
        NavigationSplitView {
            sidebarView
                .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 280)
        } content: {
            centerContentView
                .navigationSplitViewColumnWidth(min: 460, ideal: 680)
        } detail: {
            inspectorColumnView
                .navigationSplitViewColumnWidth(min: 250, ideal: 290, max: 360)
        }
        .navigationSplitViewStyle(.balanced)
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
        .searchable(text: $searchText, placement: .toolbar, prompt: "Filter hosts or GPUs")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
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

                if let activeServer = activeServerSnapshot {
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
        .overlay(alignment: .bottom) {
            if let toastMessage {
                Text(toastMessage)
                    .font(TBTypography.label)
                    .foregroundStyle(TBColors.background)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(TBColors.available, in: Capsule())
                    .padding(.bottom, 36)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(TBSpacing.transition, value: toastMessage)
        .onAppear {
            if case .overview = selection, store.servers.count == 1, let first = store.servers.first {
                selection = .server(first.id)
            }
        }
        .onChange(of: selection) { _, newValue in
            if case .server(let id) = newValue,
               let snapshot = store.snapshots.first(where: { $0.id == id }) {
                selectedGPUIndex = snapshot.gpus.first?.index
            }
        }
        .preferredColorScheme(store.theme.preferredColorScheme)
    }

    // MARK: - Sidebar

    private var sidebarView: some View {
        List(selection: $selection) {
            Section("WORKSPACE") {
                NavigationLink(value: SidebarSelection.overview) {
                    Label("Overview", systemImage: "square.grid.2x2")
                        .font(TBTypography.body)
                }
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
                    selection = .settings
                } label: {
                    Label("Add Host", systemImage: "plus")
                        .font(TBTypography.caption)
                        .foregroundStyle(TBColors.textSecondary)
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
                    OverviewView(
                        store: store,
                        searchText: searchText,
                        onSelectServer: { serverID, gpuIndex in
                            selection = .server(serverID)
                            if let gpuIndex {
                                selectedGPUIndex = gpuIndex
                            }
                        },
                        onOpenSettings: {
                            selection = .settings
                        },
                        onCopy: showToast
                    )
                case .server(let serverID):
                    if let snapshot = store.snapshots.first(where: { $0.id == serverID }) {
                        ServerDetailView(
                            store: store,
                            snapshot: snapshot,
                            selectedGPUIndex: $selectedGPUIndex,
                            selectedRange: $selectedRange,
                            searchText: searchText,
                            onCopy: showToast
                        )
                    } else {
                        OverviewView(
                            store: store,
                            searchText: searchText,
                            onSelectServer: { serverID, gpuIndex in
                                selection = .server(serverID)
                                if let gpuIndex { selectedGPUIndex = gpuIndex }
                            },
                            onOpenSettings: { selection = .settings },
                            onCopy: showToast
                        )
                    }
                case .settings:
                    SettingsView(store: store, compact: false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()
            statusBarView
        }
        .background(TBColors.background)
    }

    // MARK: - Right Inspector Column

    @ViewBuilder
    private var inspectorColumnView: some View {
        if let snapshot = activeServerSnapshot {
            let gpu = selectedGPU(in: snapshot)
            GPUInspectorView(
                snapshot: snapshot,
                selectedGPU: gpu,
                refreshIntervalSeconds: store.refreshIntervalSeconds,
                onCopy: showToast,
                onRefresh: {
                    Task { await store.refresh(serverID: snapshot.id) }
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
        return store.enabledSnapshots.first
    }

    private func selectedGPU(in snapshot: ServerSnapshot) -> GPUInfo? {
        if let idx = selectedGPUIndex, let match = snapshot.gpus.first(where: { $0.index == idx }) {
            return match
        }
        return snapshot.gpus.first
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
        toastTask?.cancel()
        toastMessage = "Copied \(text)"
        toastTask = Task {
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled else { return }
            toastMessage = nil
        }
    }
}
