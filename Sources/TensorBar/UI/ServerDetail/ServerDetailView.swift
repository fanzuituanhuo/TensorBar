import SwiftUI
import TensorBarCore

struct ServerDetailView: View {
    let store: GPUStore
    let snapshot: ServerSnapshot
    @Binding var selectedGPUIndex: Int?
    @Binding var selectedProcessID: String?
    @Binding var selectedRange: ChartTimeRange
    let searchText: String
    var highlightedGPUIndexes: Set<Int> = []
    let onCopy: (String) -> Void
    let onMessage: (String) -> Void
    let onLaunchJob: (Set<Int>?, RemoteJobRecord?) -> Void
    let onViewJobLog: (RemoteJobRecord) -> Void
    let onBrowseProjects: () -> Void

    @AppStorage("tensorbar.gpuHistoryExpanded") private var isHistoryExpanded = true
    @State private var jobPendingStop: RemoteJobRecord?

    private let kpiColumns = [
        GridItem(.flexible(), spacing: TBSpacing.md),
        GridItem(.flexible(), spacing: TBSpacing.md),
        GridItem(.flexible(), spacing: TBSpacing.md),
        GridItem(.flexible(), spacing: TBSpacing.md)
    ]

    var body: some View {
        ScrollViewReader { proxy in
            content
                .task(id: highlightedGPUIndexes) {
                    guard let first = highlightedGPUIndexes.min() else { return }
                    // Let a freshly shown host lay out its cards before scrolling.
                    try? await Task.sleep(for: .milliseconds(150))
                    withAnimation(TBSpacing.transition) {
                        proxy.scrollTo(GPUCardGrid.cardID(first), anchor: .center)
                    }
                }
        }
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: TBSpacing.xl) {
                headerView

                if let error = snapshot.state.errorMessage {
                    errorBanner(error)
                }

                // Top KPI Metric Cards
                LazyVGrid(columns: kpiColumns, spacing: TBSpacing.md) {
                    MetricCard(
                        title: "GPU available",
                        value: snapshot.isStale ? "—" : "\(snapshot.freeCount) / \(snapshot.totalCount)",
                        subtitle: snapshot.isStale ? staleLastSyncLabel : nil,
                        accentColor: snapshot.isStale
                            ? TBColors.textSecondary
                            : (snapshot.freeCount > 0 ? TBColors.available : TBColors.warning)
                    )

                    MetricCard(
                        title: "VRAM used",
                        value: snapshot.gpus.compactMap(\.memoryUsedMiB).isEmpty
                            ? "—"
                            : String(format: "%.1f GB", snapshot.totalMemoryUsedGiB),
                        subtitle: vramSubtitle
                    )

                    MetricCard(
                        title: "Avg temp",
                        value: snapshot.averageTemperatureC.map { "\($0)°C" } ?? "—",
                        subtitle: snapshot.isStale && snapshot.averageTemperatureC != nil ? "Cached reading" : nil
                    )

                    MetricCard(
                        title: "Power draw",
                        value: snapshot.totalPowerDrawW.map { "\(Int($0.rounded())) W" } ?? "—",
                        subtitle: snapshot.isStale && snapshot.totalPowerDrawW != nil ? "Cached reading" : nil
                    )
                }

                // GPU Devices Section
                VStack(alignment: .leading, spacing: TBSpacing.md) {
                    HStack {
                        Text("GPU Devices")
                            .font(TBTypography.sectionTitle)
                            .foregroundStyle(TBColors.textPrimary)

                        if snapshot.state.isConnected {
                            Text("Live")
                                .font(TBTypography.micro)
                                .foregroundStyle(TBColors.available)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(TBColors.available.opacity(0.14), in: Capsule())
                        } else if snapshot.isStale {
                            Text("Stale · Unknown")
                                .font(TBTypography.micro)
                                .foregroundStyle(TBColors.warning)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(TBColors.warning.opacity(0.14), in: Capsule())
                        }

                        Spacer()

                        if let cmd = snapshot.cudaVisibleDevicesCommand {
                            Button {
                                onCopy(cmd)
                            } label: {
                                Label("Copy Free GPUs (\(snapshot.freeCount))", systemImage: "doc.on.doc")
                                    .font(TBTypography.caption)
                                    .foregroundStyle(TBColors.available)
                            }
                            .buttonStyle(.plain)
                            .help(cmd)
                        }

                        Button {
                            let preselect: Set<Int>? = activeGPU.map { [$0.index] }
                            onLaunchJob(preselect, nil)
                        } label: {
                            Label("Run Job", systemImage: "play.fill")
                                .font(TBTypography.caption)
                                .foregroundStyle(TBColors.accent)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(snapshot.isStale)
                        .help("Run a background nohup job on this host")
                    }

                    if displayedGPUs.isEmpty {
                        if snapshot.state.isLoading {
                            HStack(spacing: TBSpacing.sm) {
                                ProgressView().controlSize(.small)
                                Text("Querying \(snapshot.config.sshHost) via SSH…")
                                    .font(TBTypography.caption)
                                    .foregroundStyle(TBColors.textSecondary)
                            }
                            .padding(.vertical, TBSpacing.lg)
                        } else {
                            Text("No GPU devices found.")
                                .font(TBTypography.caption)
                                .foregroundStyle(TBColors.textSecondary)
                                .padding(.vertical, TBSpacing.md)
                        }
                    } else {
                        GPUCardGrid(
                            gpus: displayedGPUs,
                            selectedIndex: activeGPU?.index,
                            highlightedIndexes: highlightedGPUIndexes,
                            isStale: snapshot.isStale
                        ) { gpu in
                            // Clicking the selected card again returns to the host context.
                            selectedGPUIndex = (activeGPU?.index == gpu.index && selectedProcessID == nil) ? nil : gpu.index
                            selectedProcessID = nil
                        }
                    }
                }

                // Compute Processes Table
                if !snapshot.gpus.isEmpty || !snapshot.processes.isEmpty {
                    GPUProcessesTable(
                        processes: displayedProcesses,
                        processQueryStatus: snapshot.processQueryStatus,
                        gpus: snapshot.gpus,
                        selectedGPUIndex: activeGPU?.index,
                        selectedProcessID: selectedProcessID,
                        isStale: snapshot.isStale
                    ) { process in
                        if let gpuIndex = process.gpuIndex { selectedGPUIndex = gpuIndex }
                        selectedProcessID = (selectedProcessID == process.id) ? nil : process.id
                    }
                }

                // Background Jobs (nohup) launched from TensorBar
                let serverJobs = store.jobs(for: snapshot.id)
                if !serverJobs.isEmpty {
                    BackgroundJobsSection(
                        jobs: serverJobs,
                        snapshot: snapshot,
                        onLaunchNew: { onLaunchJob(activeGPU.map { [$0.index] }, nil) },
                        onViewLog: onViewJobLog,
                        onRerun: { job in onLaunchJob(nil, job) },
                        onRetryUnconfirmed: { job in
                            Task {
                                do {
                                    let confirmed = try await store.retryLaunchJob(id: job.id)
                                    let pidText = confirmed.pid.map { "PID \($0)" } ?? ""
                                    onMessage("Synced \(confirmed.name) \(pidText)".trimmingCharacters(in: .whitespaces))
                                } catch {
                                    onMessage(error.localizedDescription)
                                }
                            }
                        },
                        onStop: { job in jobPendingStop = job },
                        onRemove: { job in store.removeJobRecord(id: job.id) },
                        onClearFinished: { store.clearFinishedJobs(for: snapshot.id) }
                    )
                }

                // Utilization history: the selected GPU, or the host average
                if !snapshot.gpus.isEmpty {
                    // One reference time for both the sample window and the chart domain.
                    let now = Date()
                    if let gpu = activeGPU {
                        MetricChart(
                            title: "GPU \(gpu.index) utilization",
                            samples: store.history(for: snapshot.id, gpuID: gpu.historyKey, range: selectedRange, now: now),
                            selectedRange: $selectedRange,
                            currentValue: gpu.utilizationPercent,
                            now: now,
                            isExpanded: $isHistoryExpanded
                        )
                    } else {
                        MetricChart(
                            title: "Host average utilization",
                            samples: store.hostAverageHistory(for: snapshot.id, range: selectedRange, now: now),
                            selectedRange: $selectedRange,
                            currentValue: averageUtilization,
                            now: now,
                            isExpanded: $isHistoryExpanded
                        )
                    }
                }
            }
            .padding(TBSpacing.xl)
        }
        .background(TBColors.background)
        .confirmationDialog(
            "Stop background job?",
            isPresented: Binding(
                get: { jobPendingStop != nil },
                set: { if !$0 { jobPendingStop = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let job = jobPendingStop, let identity = job.processIdentity {
                Button("Stop (SIGTERM)", role: .destructive) {
                    Task {
                        do {
                            try await store.killProcess(identity: identity, signal: .term, on: snapshot.id)
                            onMessage("Sent SIGTERM to PID \(identity.pid)")
                        } catch {
                            onMessage(error.localizedDescription)
                        }
                    }
                }
                Button("Force Kill (SIGKILL)", role: .destructive) {
                    Task {
                        do {
                            try await store.killProcess(identity: identity, signal: .kill, on: snapshot.id)
                            onMessage("Sent SIGKILL to PID \(identity.pid)")
                        } catch {
                            onMessage(error.localizedDescription)
                        }
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let job = jobPendingStop {
                let targetScope = job.processGroupID != nil ? "process group \(job.pid ?? 0)" : "PID \(job.pid ?? 0)"
                Text("Send a termination signal to \"\(job.name)\" (\(targetScope)) on \(snapshot.config.displayName).")
            }
        }
    }

    private var headerView: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text(snapshot.config.displayName)
                    .font(TBTypography.windowTitle)
                    .foregroundStyle(TBColors.textPrimary)

                HStack(spacing: 6) {
                    Text("Remote server · \(snapshot.config.sshHost)")
                    if let latency = snapshot.latencyMs {
                        Text("· \(latency) ms")
                            .monospacedDigit()
                    }
                }
                .font(TBTypography.caption)
                .foregroundStyle(TBColors.textSecondary)
            }

            Spacer()

            Button {
                onBrowseProjects()
            } label: {
                Label("Browse Projects", systemImage: "folder")
                    .font(TBTypography.caption)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Browse folders on \(snapshot.config.displayName) and start runs from a project")

            StatusIndicator(
                tone: snapshot.isStale ? .offline : (snapshot.state.isConnected ? .online : .loading),
                label: snapshot.isStale ? "Unknown (Offline)" : (snapshot.state.isConnected ? "Online" : "Connecting")
            )
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(TBColors.surface, in: Capsule())
            .overlay(Capsule().stroke(TBColors.border, lineWidth: 1))
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: TBSpacing.sm) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(TBColors.critical)
            VStack(alignment: .leading, spacing: 2) {
                Text(message)
                    .font(TBTypography.caption)
                    .foregroundStyle(TBColors.critical)
                if let lastUpdated = snapshot.lastUpdated {
                    Text("Showing cached readings from \(QuickSSHLauncher.relativeTimeString(from: lastUpdated)); availability is unknown.")
                        .font(TBTypography.micro)
                        .foregroundStyle(TBColors.textSecondary)
                }
            }
            Spacer()
            Button("Retry") {
                Task { await store.refresh(serverID: snapshot.id) }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(TBSpacing.md)
        .background(TBColors.critical.opacity(0.10), in: RoundedRectangle(cornerRadius: TBSpacing.controlRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: TBSpacing.controlRadius, style: .continuous)
                .stroke(TBColors.critical.opacity(0.3), lineWidth: 1)
        )
    }

    private var vramSubtitle: String? {
        guard !snapshot.gpus.isEmpty else { return nil }
        if snapshot.isStale { return "Cached reading" }
        guard snapshot.totalMemoryGiB > 0 else { return "VRAM unknown" }
        let free = String(format: "%.0f GB free", snapshot.totalMemoryFreeGiB)
        return snapshot.hasUnknownMemoryMetrics
            ? String(format: "of %.0f GB · ", snapshot.totalMemoryGiB) + free + " · partial"
            : String(format: "of %.0f GB · ", snapshot.totalMemoryGiB) + free
    }

    private var staleLastSyncLabel: String {
        if let lastUpdated = snapshot.lastUpdated {
            return "Cached \(QuickSSHLauncher.relativeTimeString(from: lastUpdated))"
        }
        return "Status unknown"
    }

    private var displayedGPUs: [GPUInfo] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return snapshot.gpus }
        return snapshot.gpus.filter {
            $0.name.lowercased().contains(query) || "gpu \($0.index)".contains(query) || "#\($0.index)".contains(query)
        }
    }

    private var displayedProcesses: [GPUProcessInfo] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return snapshot.processes }
        return snapshot.processes.filter { process in
            if let user = process.username, user.lowercased().contains(query) { return true }
            if process.processName.lowercased().contains(query) { return true }
            if let command = process.command, command.lowercased().contains(query) { return true }
            if String(process.pid).contains(query) { return true }
            if let gpuIndex = process.gpuIndex,
               ("gpu \(gpuIndex)".contains(query) || "#\(gpuIndex)".contains(query) || String(gpuIndex) == query) {
                return true
            }
            return false
        }
    }

    /// `nil` means the host itself is the current context.
    private var activeGPU: GPUInfo? {
        guard let idx = selectedGPUIndex else { return nil }
        return snapshot.gpus.first { $0.index == idx }
    }

    private var averageUtilization: Int? {
        let values = snapshot.gpus.compactMap(\.utilizationPercent)
        guard !values.isEmpty, !snapshot.isStale else { return nil }
        return Int((Double(values.reduce(0, +)) / Double(values.count)).rounded())
    }
}
