import AppKit
import SwiftUI
import TensorBarCore

struct MenuBarPopoverView: View {
    let store: GPUStore
    let onOpenDashboard: () -> Void

    @State private var selectedServerID: UUID?
    @State private var copiedToast: String?
    @State private var toastTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 0) {
            if let snapshot = activeSnapshot {
                serverHeader(snapshot)
                Divider().overlay(TBColors.subtleBorder)
                gpuListView(snapshot)
                Divider().overlay(TBColors.subtleBorder)
                quickActionsView(snapshot)
            } else {
                emptyPopoverView
                Divider().overlay(TBColors.subtleBorder)
                quickActionsView(nil)
            }
        }
        .frame(width: 316)
        .background(TBColors.background)
        .overlay(alignment: .top) {
            if let copiedToast {
                Text(copiedToast)
                    .font(TBTypography.micro)
                    .foregroundStyle(TBColors.background)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(TBColors.available, in: Capsule())
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(TBSpacing.transition, value: copiedToast)
        .preferredColorScheme(store.theme.preferredColorScheme)
    }

    // MARK: - Header

    private func serverHeader(_ snapshot: ServerSnapshot) -> some View {
        VStack(alignment: .leading, spacing: TBSpacing.sm) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(snapshot.config.displayName)
                        .font(TBTypography.sectionTitle)
                        .foregroundStyle(TBColors.textPrimary)

                    StatusIndicator(
                        tone: statusTone(for: snapshot),
                        label: statusLabel(for: snapshot),
                        compact: true
                    )
                }

                Spacer()

                Button {
                    Task { await store.refreshAll() }
                } label: {
                    if store.isRefreshing {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 14, height: 14)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(TBColors.textSecondary)
                    }
                }
                .buttonStyle(.plain)
                .help("Refresh")
                .disabled(store.isRefreshing)
            }

            // Compact host switcher when monitoring multiple servers
            if store.enabledSnapshots.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: TBSpacing.xs) {
                        ForEach(store.enabledSnapshots) { item in
                            let isCurrent = item.id == snapshot.id
                            Button {
                                withAnimation(TBSpacing.transition) {
                                    selectedServerID = item.id
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Circle()
                                        .fill(statusTone(for: item).color)
                                        .frame(width: 5, height: 5)
                                    Text(item.config.displayName)
                                        .font(TBTypography.micro)
                                }
                                .foregroundStyle(isCurrent ? TBColors.textPrimary : TBColors.textSecondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(
                                    isCurrent ? TBColors.surfaceSelected : TBColors.surface,
                                    in: RoundedRectangle(cornerRadius: TBSpacing.pillRadius, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: TBSpacing.pillRadius, style: .continuous)
                                        .stroke(isCurrent ? TBColors.accent.opacity(0.6) : TBColors.subtleBorder, lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, TBSpacing.md)
        .padding(.vertical, TBSpacing.md)
    }

    // MARK: - GPU List (Low-density, scannable)

    private func gpuListView(_ snapshot: ServerSnapshot) -> some View {
        VStack(spacing: TBSpacing.sm) {
            if let error = snapshot.state.errorMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(TBColors.critical)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(error)
                            .font(TBTypography.caption)
                            .foregroundStyle(TBColors.critical)
                            .lineLimit(2)
                        if let lastUpdated = snapshot.state.lastUpdated {
                            Text("Cached \(QuickSSHLauncher.relativeTimeString(from: lastUpdated)) · status unknown")
                                .font(TBTypography.micro)
                                .foregroundStyle(TBColors.textSecondary)
                        }
                    }
                    Spacer()
                }
                .padding(.horizontal, TBSpacing.sm)
                .padding(.vertical, 6)
                .background(TBColors.critical.opacity(0.10), in: RoundedRectangle(cornerRadius: TBSpacing.pillRadius, style: .continuous))
            }

            if snapshot.gpus.isEmpty {
                HStack(spacing: TBSpacing.sm) {
                    if snapshot.state.isLoading {
                        ProgressView().controlSize(.small)
                        Text("Connecting to \(snapshot.config.sshHost)…")
                            .font(TBTypography.caption)
                            .foregroundStyle(TBColors.textSecondary)
                    } else {
                        Text("No GPU data available")
                            .font(TBTypography.caption)
                            .foregroundStyle(TBColors.textSecondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, TBSpacing.sm)
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(snapshot.gpus) { gpu in
                            MenuBarGPURow(
                                gpu: gpu,
                                isStale: snapshot.isStale
                            ) {
                                guard !snapshot.isStale else { return }
                                copyCommand(gpu.cudaVisibleDevicesCommand)
                            }
                        }
                    }
                }
                .frame(maxHeight: 280)
            }
        }
        .padding(.horizontal, TBSpacing.md)
        .padding(.vertical, TBSpacing.md)
    }

    private var emptyPopoverView: some View {
        VStack(alignment: .leading, spacing: TBSpacing.sm) {
            Text("TensorBar")
                .font(TBTypography.sectionTitle)
                .foregroundStyle(TBColors.textPrimary)
            Text("No SSH hosts configured. Open Dashboard to add a remote GPU server.")
                .font(TBTypography.caption)
                .foregroundStyle(TBColors.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(TBSpacing.md)
    }

    // MARK: - Raycast-style Quick Actions

    private func quickActionsView(_ snapshot: ServerSnapshot?) -> some View {
        VStack(spacing: 2) {
            if let snapshot {
                MenuBarActionRow(
                    title: "Connect via SSH",
                    icon: "terminal",
                    shortcut: "⌘ ↵",
                    isEnabled: QuickSSHLauncher.sshCommand(for: snapshot.config) != nil
                ) {
                    QuickSSHLauncher.openTerminalSSH(for: snapshot.config)
                }
                .keyboardShortcut(.return, modifiers: .command)
            }

            MenuBarActionRow(
                title: "Open Dashboard",
                icon: "macwindow",
                shortcut: "⌘ D"
            ) {
                onOpenDashboard()
            }
            .keyboardShortcut("d", modifiers: .command)

            Divider()
                .overlay(TBColors.subtleBorder)
                .padding(.vertical, 4)

            HStack {
                if let updated = store.lastUpdatedAt {
                    TimelineView(.periodic(from: .now, by: 5)) { context in
                        Text("Updated \(QuickSSHLauncher.relativeTimeString(from: updated, now: context.date))")
                            .font(TBTypography.micro)
                            .foregroundStyle(TBColors.textTertiary)
                    }
                } else {
                    Text("Every \(store.refreshIntervalSeconds)s")
                        .font(TBTypography.micro)
                        .foregroundStyle(TBColors.textTertiary)
                }

                Spacer()

                Button("Quit") {
                    NSApplication.shared.terminate(nil)
                }
                .buttonStyle(.plain)
                .font(TBTypography.micro)
                .foregroundStyle(TBColors.textTertiary)
                .keyboardShortcut("q", modifiers: .command)
            }
            .padding(.horizontal, TBSpacing.sm)
            .padding(.top, 2)
            .padding(.bottom, 2)
        }
        .padding(.horizontal, TBSpacing.sm)
        .padding(.vertical, TBSpacing.sm)
    }

    // MARK: - Helpers

    private var activeSnapshot: ServerSnapshot? {
        if let id = selectedServerID,
           let match = store.enabledSnapshots.first(where: { $0.id == id }) {
            return match
        }
        return store.enabledSnapshots.first
    }

    private func statusTone(for snapshot: ServerSnapshot) -> TBStatusTone {
        if snapshot.isStale { return .offline }
        if snapshot.state.isConnected { return .online }
        if snapshot.state.isLoading { return .loading }
        return .offline
    }

    private func statusLabel(for snapshot: ServerSnapshot) -> String {
        if snapshot.isStale { return "Unknown (Offline)" }
        if snapshot.state.isConnected { return "Connected" }
        if snapshot.state.isLoading { return "Connecting…" }
        return "Idle"
    }

    private func copyCommand(_ cmd: String) {
        QuickSSHLauncher.copyToClipboard(cmd)
        toastTask?.cancel()
        copiedToast = "Copied \(cmd)"
        toastTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            copiedToast = nil
        }
    }
}

private struct MenuBarGPURow: View {
    let gpu: GPUInfo
    let isStale: Bool
    let onTap: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    HStack(spacing: 6) {
                        Text("GPU \(gpu.index)")
                            .font(TBTypography.label)
                            .foregroundStyle(TBColors.textPrimary)
                        Text(gpu.shortName)
                            .font(TBTypography.caption)
                            .foregroundStyle(TBColors.textSecondary)
                            .lineLimit(1)
                    }

                    Spacer()

                    Text(statusText)
                        .font(TBTypography.metricSmall)
                        .foregroundStyle(statusColor)
                }

                HStack(spacing: TBSpacing.sm) {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(TBColors.border.opacity(0.6))
                            if let ratio = gpu.memoryRatio {
                                Capsule()
                                    .fill(gpu.isAvailable ? TBColors.available : TBColors.accent)
                                    .frame(width: max(2, geo.size.width * ratio))
                            }
                        }
                    }
                    .frame(height: 4)

                    if let used = gpu.memoryUsedGiB, let total = gpu.memoryTotalGiB {
                        Text(String(format: "%.1f / %.0f GB", used, total))
                            .font(TBTypography.micro.monospacedDigit())
                            .foregroundStyle(TBColors.textSecondary)
                            .frame(width: 78, alignment: .trailing)
                    } else {
                        Text("VRAM —")
                            .font(TBTypography.micro.monospacedDigit())
                            .foregroundStyle(TBColors.textTertiary)
                            .frame(width: 78, alignment: .trailing)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: TBSpacing.controlRadius, style: .continuous)
                    .fill(isHovering ? TBColors.surfaceHover : TBColors.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: TBSpacing.controlRadius, style: .continuous)
                    .stroke(TBColors.subtleBorder, lineWidth: 1)
            )
            .opacity(isStale ? 0.65 : 1.0)
            .animation(TBSpacing.transition, value: isHovering)
        }
        .buttonStyle(.plain)
        .disabled(isStale)
        .onHover { isHovering = !isStale && $0 }
        .help(isStale ? "Host offline — stale reading, copy disabled" : "Click to copy \(gpu.cudaVisibleDevicesCommand)")
    }

    private var statusText: String {
        if isStale { return "Stale" }
        if gpu.isAvailable { return "Idle" }
        if let utilization = gpu.utilizationPercent { return "\(utilization)%" }
        return "Unknown"
    }

    private var statusColor: Color {
        if isStale { return TBColors.textTertiary }
        if gpu.isAvailable { return TBColors.available }
        if gpu.utilizationPercent == nil { return TBColors.textTertiary }
        return TBColors.textPrimary
    }
}

private struct MenuBarActionRow: View {
    let title: String
    let icon: String
    let shortcut: String
    var isEnabled: Bool = true
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: TBSpacing.sm) {
                Image(systemName: icon)
                    .font(.system(size: 12))
                    .foregroundStyle(TBColors.textSecondary)
                    .frame(width: 16)

                Text(title)
                    .font(TBTypography.body)
                    .foregroundStyle(TBColors.textPrimary)

                Spacer()

                Text(shortcut)
                    .font(TBTypography.micro.monospacedDigit())
                    .foregroundStyle(TBColors.textTertiary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(TBColors.surface, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .stroke(TBColors.subtleBorder, lineWidth: 1)
                    )
            }
            .padding(.horizontal, TBSpacing.sm)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: TBSpacing.pillRadius, style: .continuous)
                    .fill(isHovering ? TBColors.surfaceHover : Color.clear)
            )
            .animation(TBSpacing.transition, value: isHovering)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .onHover { isHovering = isEnabled && $0 }
    }
}
