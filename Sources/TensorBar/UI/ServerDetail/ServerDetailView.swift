import SwiftUI
import TensorBarCore

struct ServerDetailView: View {
    let store: GPUStore
    let snapshot: ServerSnapshot
    @Binding var selectedGPUIndex: Int?
    @Binding var selectedProcessID: String?
    @Binding var selectedRange: ChartTimeRange
    let searchText: String
    let onCopy: (String) -> Void

    private let kpiColumns = [
        GridItem(.flexible(), spacing: TBSpacing.md),
        GridItem(.flexible(), spacing: TBSpacing.md),
        GridItem(.flexible(), spacing: TBSpacing.md),
        GridItem(.flexible(), spacing: TBSpacing.md)
    ]

    private let gpuColumns = [
        GridItem(.adaptive(minimum: 225), spacing: TBSpacing.md)
    ]

    var body: some View {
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
                        LazyVGrid(columns: gpuColumns, spacing: TBSpacing.md) {
                            ForEach(displayedGPUs) { gpu in
                                GPUCard(
                                    gpu: gpu,
                                    isSelected: activeGPU?.index == gpu.index,
                                    isStale: snapshot.isStale
                                ) {
                                    selectedGPUIndex = gpu.index
                                    selectedProcessID = nil
                                }
                            }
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

                // Live Utilization Chart for Selected GPU
                if let gpu = activeGPU {
                    // One reference time for both the sample window and the chart domain.
                    let now = Date()
                    let samples = store.history(
                        for: snapshot.id,
                        gpuID: gpu.historyKey,
                        range: selectedRange,
                        now: now
                    )
                    MetricChart(
                        title: "GPU \(gpu.index) utilization",
                        samples: samples,
                        selectedRange: $selectedRange,
                        currentValue: gpu.utilizationPercent,
                        now: now
                    )
                }
            }
            .padding(TBSpacing.xl)
        }
        .background(TBColors.background)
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

    private var activeGPU: GPUInfo? {
        if let idx = selectedGPUIndex, let match = snapshot.gpus.first(where: { $0.index == idx }) {
            return match
        }
        return snapshot.gpus.first
    }
}
