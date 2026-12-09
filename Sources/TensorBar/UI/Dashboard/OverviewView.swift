import SwiftUI
import TensorBarCore

struct OverviewView: View {
    let store: GPUStore
    let searchText: String
    let onSelectServer: (UUID, Int?) -> Void
    let onOpenSettings: () -> Void
    let onCopy: (String) -> Void

    private let kpiColumns = [
        GridItem(.flexible(), spacing: TBSpacing.md),
        GridItem(.flexible(), spacing: TBSpacing.md),
        GridItem(.flexible(), spacing: TBSpacing.md),
        GridItem(.flexible(), spacing: TBSpacing.md)
    ]

    private let gpuColumns = [
        GridItem(.adaptive(minimum: 220), spacing: TBSpacing.md)
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: TBSpacing.xl) {
                headerView

                if store.enabledSnapshots.isEmpty {
                    emptyStateView
                } else {
                    LazyVGrid(columns: kpiColumns, spacing: TBSpacing.md) {
                        MetricCard(
                            title: "GPU Available",
                            value: store.totalGPUCount > 0 ? "\(store.freeGPUCount) / \(store.totalGPUCount)" : "—",
                            subtitle: OverviewSummary.availabilitySubtitle(
                                freeCount: store.freeGPUCount,
                                totalCount: store.totalGPUCount,
                                unknownCount: store.unknownGPUCount
                            ),
                            accentColor: availabilityAccent
                        )

                        MetricCard(
                            title: "VRAM Free",
                            value: String(format: "%.1f GB", store.measuredFreeMemoryGiB),
                            subtitle: OverviewSummary.memorySubtitle(
                                totalGiB: store.measuredTotalMemoryGiB,
                                hasGPUs: store.totalGPUCount > 0,
                                isComplete: store.isMemorySummaryComplete
                            )
                        )

                        MetricCard(
                            title: "SSH Hosts",
                            value: "\(onlineHostCount) / \(store.enabledSnapshots.count)",
                            subtitle: onlineHostCount == store.enabledSnapshots.count ? "All online" : "Check offline hosts"
                        )

                        MetricCard(
                            title: "Total Power",
                            value: totalPowerText,
                            subtitle: "Across active GPUs"
                        )
                    }

                    ForEach(filteredSnapshots) { snapshot in
                        serverSection(snapshot)
                    }
                }
            }
            .padding(TBSpacing.xl)
        }
        .background(TBColors.background)
    }

    private var headerView: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Overview")
                    .font(TBTypography.windowTitle)
                    .foregroundStyle(TBColors.textPrimary)
                Text("Remote GPU availability across your lab servers")
                    .font(TBTypography.caption)
                    .foregroundStyle(TBColors.textSecondary)
            }

            Spacer()

            StatusIndicator(
                tone: store.hasAnyConnectedServer ? .online : .offline,
                label: store.hasAnyConnectedServer ? "Live" : "Offline"
            )
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(TBColors.surface, in: Capsule())
            .overlay(Capsule().stroke(TBColors.border, lineWidth: 1))
        }
    }

    private func serverSection(_ snapshot: ServerSnapshot) -> some View {
        VStack(alignment: .leading, spacing: TBSpacing.md) {
            HStack(spacing: TBSpacing.sm) {
                Button {
                    onSelectServer(snapshot.id, snapshot.gpus.first?.index)
                } label: {
                    HStack(spacing: TBSpacing.sm) {
                        StatusIndicator(
                            tone: snapshot.state.errorMessage != nil ? .offline : (snapshot.freeCount > 0 ? .online : .warning),
                            compact: true
                        )
                        Text(snapshot.config.displayName)
                            .font(TBTypography.sectionTitle)
                            .foregroundStyle(TBColors.textPrimary)
                        if snapshot.isStale {
                            Text(staleSubtitle(for: snapshot))
                                .font(TBTypography.caption)
                                .foregroundStyle(TBColors.critical)
                        } else {
                            Text(OverviewSummary.serverCaption(
                                freeCount: snapshot.freeCount,
                                totalCount: snapshot.totalCount,
                                unknownCount: snapshot.unknownGPUCount
                            ))
                            .font(TBTypography.caption)
                            .foregroundStyle(TBColors.textSecondary)
                        }
                    }
                }
                .buttonStyle(.plain)

                Spacer()

                if let cmd = snapshot.cudaVisibleDevicesCommand {
                    Button {
                        onCopy(cmd)
                    } label: {
                        Label("Copy Free IDs", systemImage: "doc.on.doc")
                            .font(TBTypography.caption)
                            .foregroundStyle(TBColors.available)
                    }
                    .buttonStyle(.plain)
                }
            }

            if let error = snapshot.state.errorMessage {
                HStack(spacing: TBSpacing.sm) {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(TBColors.critical)
                    Text(error)
                        .font(TBTypography.caption)
                        .foregroundStyle(TBColors.critical)
                    Spacer()
                }
                .padding(TBSpacing.md)
                .background(TBColors.critical.opacity(0.08), in: RoundedRectangle(cornerRadius: TBSpacing.controlRadius, style: .continuous))
            }

            if !snapshot.gpus.isEmpty {
                LazyVGrid(columns: gpuColumns, spacing: TBSpacing.md) {
                    ForEach(snapshot.gpus) { gpu in
                        GPUCard(
                            gpu: gpu,
                            isSelected: false,
                            isStale: snapshot.state.errorMessage != nil
                        ) {
                            onSelectServer(snapshot.id, gpu.index)
                        }
                    }
                }
            }
        }
    }

    private var emptyStateView: some View {
        VStack(spacing: TBSpacing.md) {
            Image(systemName: "server.rack")
                .font(.system(size: 32))
                .foregroundStyle(TBColors.textTertiary)
            Text("No GPU servers configured")
                .font(TBTypography.sectionTitle)
                .foregroundStyle(TBColors.textPrimary)
            Text("Add an SSH host from ~/.ssh/config to monitor live GPU availability.")
                .font(TBTypography.caption)
                .foregroundStyle(TBColors.textSecondary)
            Button("Add SSH Host", action: onOpenSettings)
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
        .background(TBColors.surface, in: RoundedRectangle(cornerRadius: TBSpacing.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: TBSpacing.cardRadius, style: .continuous)
                .stroke(TBColors.border, lineWidth: 1)
        )
    }

    private var filteredSnapshots: [ServerSnapshot] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return store.enabledSnapshots }
        return store.enabledSnapshots.filter {
            $0.config.displayName.lowercased().contains(query)
                || $0.config.sshHost.lowercased().contains(query)
                || $0.gpus.contains { $0.name.lowercased().contains(query) }
        }
    }

    private func staleSubtitle(for snapshot: ServerSnapshot) -> String {
        if let lastUpdated = snapshot.state.lastUpdated {
            return "· status unknown (cached \(QuickSSHLauncher.relativeTimeString(from: lastUpdated)))"
        }
        return "· status unknown"
    }

    private var availabilityAccent: Color {
        if store.totalGPUCount == 0 || (store.freeGPUCount == 0 && store.unknownGPUCount > 0) {
            return TBColors.textSecondary
        }
        return store.freeGPUCount > 0 ? TBColors.available : TBColors.warning
    }

    private var onlineHostCount: Int {
        store.enabledSnapshots.filter { $0.state.isConnected }.count
    }

    private var totalPowerText: String {
        let powers = store.liveEnabledSnapshots.compactMap(\.totalPowerDrawW)
        guard !powers.isEmpty else { return "—" }
        return "\(Int(powers.reduce(0, +).rounded())) W"
    }
}
