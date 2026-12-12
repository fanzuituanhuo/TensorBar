import AppKit
import SwiftUI
import TensorBarCore

/// Compact, live GPU overview panel for the contextual right inspector.
/// Uses existing `ServerSnapshot` data from `GPUStore` with no extra SSH polling.
struct CompactGPUOverview: View {
    let snapshot: ServerSnapshot?
    /// Optional multi-GPU selection binding keyed by `GPUInfo.cudaDeviceIdentifier` (UUID when available).
    var selectedGPUIDs: Binding<Set<String>>? = nil
    let onInspectGPU: (Int) -> Void
    let onViewServerDetails: (UUID) -> Void
    var onRefresh: ((UUID) -> Void)? = nil

    var body: some View {
        VStack(spacing: 0) {
            if let snapshot {
                headerBar(for: snapshot)
                Divider().overlay(TBColors.subtleBorder)

                ScrollView {
                    VStack(alignment: .leading, spacing: TBSpacing.md) {
                        overviewHeader(for: snapshot)

                        if snapshot.gpus.isEmpty {
                            emptyGPUsView(for: snapshot)
                        } else {
                            VStack(spacing: TBSpacing.sm) {
                                ForEach(snapshot.gpus) { gpu in
                                    CompactGPUCardRow(
                                        gpu: gpu,
                                        isSelected: isSelected(gpu),
                                        isStale: snapshot.isStale,
                                        isSelectable: selectedGPUIDs != nil,
                                        onClick: { isCommandPressed in
                                            handleClick(gpu: gpu, isCommandPressed: isCommandPressed)
                                        },
                                        onDoubleClick: {
                                            onInspectGPU(gpu.index)
                                        }
                                    )
                                }
                            }
                        }

                        if selectedGPUIDs != nil, !snapshot.gpus.isEmpty {
                            selectionHint(for: snapshot)
                        }
                    }
                    .padding(TBSpacing.lg)
                }

                Divider().overlay(TBColors.subtleBorder)
                footerBar(for: snapshot)
            } else {
                noHostHeader
                Divider().overlay(TBColors.subtleBorder)
                VStack(spacing: TBSpacing.sm) {
                    Image(systemName: "cpu")
                        .font(.system(size: 24))
                        .foregroundStyle(TBColors.textTertiary)
                    Text("No Host Selected")
                        .font(TBTypography.cardTitle)
                        .foregroundStyle(TBColors.textSecondary)
                    Text("Choose a host to monitor live GPU availability while browsing projects.")
                        .font(TBTypography.caption)
                        .foregroundStyle(TBColors.textTertiary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, TBSpacing.lg)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(TBColors.background)
    }

    // MARK: - Header

    private var noHostHeader: some View {
        HStack {
            Text("GPU OVERVIEW")
                .font(TBTypography.micro)
                .foregroundStyle(TBColors.textTertiary)
            Spacer()
        }
        .padding(.horizontal, TBSpacing.lg)
        .padding(.vertical, TBSpacing.md)
        .background(TBColors.surface.opacity(0.6))
    }

    private func headerBar(for snapshot: ServerSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: TBSpacing.xs) {
                Image(systemName: "server.rack")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(TBColors.textSecondary)
                Text(snapshot.config.displayName)
                    .font(TBTypography.cardTitle)
                    .foregroundStyle(TBColors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: TBSpacing.xs)
                StatusIndicator(
                    tone: statusTone(for: snapshot),
                    label: statusLabel(for: snapshot),
                    compact: true
                )
            }
            if snapshot.config.sshHost != snapshot.config.displayName {
                Text(snapshot.config.sshHost)
                    .font(TBTypography.monoCode)
                    .foregroundStyle(TBColors.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.horizontal, TBSpacing.lg)
        .padding(.vertical, TBSpacing.md)
        .background(TBColors.surface.opacity(0.6))
    }

    private func overviewHeader(for snapshot: ServerSnapshot) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text("GPU OVERVIEW")
                .font(TBTypography.micro)
                .foregroundStyle(TBColors.textTertiary)
            Spacer()
            if snapshot.isStale {
                Text("Unknown")
                    .font(TBTypography.micro)
                    .foregroundStyle(TBColors.warning)
            } else if snapshot.totalCount > 0 {
                Text("\(snapshot.freeCount)/\(snapshot.totalCount) Free")
                    .font(TBTypography.micro.monospacedDigit())
                    .foregroundStyle(snapshot.freeCount > 0 ? TBColors.available : TBColors.textSecondary)
            }
        }
    }

    // MARK: - Empty / Error State

    private func emptyGPUsView(for snapshot: ServerSnapshot) -> some View {
        VStack(alignment: .leading, spacing: TBSpacing.sm) {
            if snapshot.state.isLoading {
                HStack(spacing: TBSpacing.sm) {
                    ProgressView().controlSize(.small)
                    Text("Querying GPUs via SSH…")
                        .font(TBTypography.caption)
                        .foregroundStyle(TBColors.textSecondary)
                }
            } else if let error = snapshot.state.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(TBTypography.caption)
                    .foregroundStyle(TBColors.critical)
                    .fixedSize(horizontal: false, vertical: true)
                if let onRefresh {
                    Button("Retry") { onRefresh(snapshot.id) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            } else {
                Text("No GPU devices found on this host.")
                    .font(TBTypography.caption)
                    .foregroundStyle(TBColors.textTertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(TBSpacing.md)
        .background(TBColors.surface, in: RoundedRectangle(cornerRadius: TBSpacing.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: TBSpacing.cardRadius, style: .continuous)
                .stroke(TBColors.border, lineWidth: 1)
        )
    }

    // MARK: - Selection Hint & Footer

    @ViewBuilder
    private func selectionHint(for snapshot: ServerSnapshot) -> some View {
        let validSelected = currentValidSelection(in: snapshot)
        if !validSelected.isEmpty {
            HStack(spacing: TBSpacing.xs) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(TBColors.accent)
                Text("\(validSelected.map { "GPU \($0)" }.joined(separator: ", ")) selected")
                    .font(TBTypography.caption)
                    .foregroundStyle(TBColors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: TBSpacing.xs)
                Button("Clear") {
                    selectedGPUIDs?.wrappedValue = []
                }
                .buttonStyle(.plain)
                .font(TBTypography.micro)
                .foregroundStyle(TBColors.textTertiary)
            }
            .padding(.horizontal, TBSpacing.sm)
            .padding(.vertical, 6)
            .background(TBColors.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: TBSpacing.controlRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: TBSpacing.controlRadius, style: .continuous)
                    .stroke(TBColors.accent.opacity(0.35), lineWidth: 1)
            )
        } else {
            Text("Click a GPU to select for New Run · ⌘-click for multi-select · Double-click for details.")
                .font(TBTypography.micro)
                .foregroundStyle(TBColors.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func footerBar(for snapshot: ServerSnapshot) -> some View {
        HStack(spacing: TBSpacing.sm) {
            Button {
                onViewServerDetails(snapshot.id)
            } label: {
                HStack(spacing: TBSpacing.xs) {
                    Text("View GPU Details")
                        .font(TBTypography.caption)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 10, weight: .semibold))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, TBSpacing.lg)
        .padding(.vertical, TBSpacing.md)
        .background(TBColors.surface.opacity(0.6))
    }

    // MARK: - Selection Helpers

    private func isSelected(_ gpu: GPUInfo) -> Bool {
        selectedGPUIDs?.wrappedValue.contains(gpu.cudaDeviceIdentifier) == true
    }

    private func currentValidSelection(in snapshot: ServerSnapshot) -> [Int] {
        guard let selected = selectedGPUIDs?.wrappedValue, !selected.isEmpty else { return [] }
        return snapshot.gpus
            .filter { selected.contains($0.cudaDeviceIdentifier) }
            .map(\.index)
            .sorted()
    }

    private func handleClick(gpu: GPUInfo, isCommandPressed: Bool) {
        guard let binding = selectedGPUIDs else {
            onInspectGPU(gpu.index)
            return
        }
        binding.wrappedValue = GPUDeviceSelection.toggle(
            selectedIDs: binding.wrappedValue,
            deviceID: gpu.cudaDeviceIdentifier,
            multiSelect: isCommandPressed
        )
    }

    private func statusTone(for snapshot: ServerSnapshot) -> TBStatusTone {
        if snapshot.isStale || snapshot.state.errorMessage != nil { return .offline }
        if snapshot.state.isConnected { return snapshot.freeCount > 0 ? .online : .warning }
        if snapshot.state.isLoading { return .loading }
        return .offline
    }

    private func statusLabel(for snapshot: ServerSnapshot) -> String {
        if snapshot.isStale { return "Offline" }
        if snapshot.state.isConnected { return "Online" }
        if snapshot.state.isLoading { return "Syncing" }
        return "Idle"
    }
}

/// One compact GPU card inside `CompactGPUOverview`.
private struct CompactGPUCardRow: View {
    let gpu: GPUInfo
    let isSelected: Bool
    let isStale: Bool
    let isSelectable: Bool
    let onClick: (_ isCommandPressed: Bool) -> Void
    let onDoubleClick: () -> Void

    @State private var isHovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Top row: GPU index + model name + selection checkmark
            HStack(spacing: TBSpacing.xs) {
                Circle()
                    .fill(isStale ? TBColors.textTertiary : TBColors.availabilityColor(for: gpu.availability))
                    .frame(width: 6, height: 6)

                Text("GPU \(gpu.index)")
                    .font(TBTypography.label)
                    .foregroundStyle(TBColors.textPrimary)

                Text(gpu.shortName)
                    .font(TBTypography.micro)
                    .foregroundStyle(TBColors.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(TBColors.accent)
                }
            }

            // Middle row: Utilization bar + percentage
            HStack(spacing: TBSpacing.sm) {
                progressBar(ratio: computeRatio, color: barColor)

                Text(gpu.utilizationPercent.map { "\($0)%" } ?? "—")
                    .font(TBTypography.metricSmall)
                    .foregroundStyle(TBColors.textPrimary)
                    .frame(width: 34, alignment: .trailing)
            }

            // Bottom row: VRAM used / total + Free badge
            HStack(spacing: TBSpacing.xs) {
                if let used = gpu.memoryUsedGiB, let total = gpu.memoryTotalGiB {
                    Text(String(format: "%.1f / %.0f GB", used, total))
                        .font(TBTypography.micro.monospacedDigit())
                        .foregroundStyle(TBColors.textSecondary)
                } else {
                    Text("VRAM unknown")
                        .font(TBTypography.micro)
                        .foregroundStyle(TBColors.textTertiary)
                }

                Spacer(minLength: 4)

                if !isStale && gpu.isAvailable {
                    Text("Free")
                        .font(TBTypography.micro)
                        .foregroundStyle(TBColors.available)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(TBColors.available.opacity(0.14), in: Capsule())
                }
            }
        }
        .padding(.horizontal, TBSpacing.md)
        .padding(.vertical, TBSpacing.sm + 2)
        .background(
            RoundedRectangle(cornerRadius: TBSpacing.controlRadius, style: .continuous)
                .fill(backgroundColor)
        )
        .overlay(
            RoundedRectangle(cornerRadius: TBSpacing.controlRadius, style: .continuous)
                .stroke(isSelected ? TBColors.accent : TBColors.border, lineWidth: isSelected ? 1.5 : 1)
        )
        .opacity(isStale ? 0.65 : 1.0)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .gesture(
            TapGesture(count: 1).modifiers(.command)
                .onEnded {
                    onClick(true)
                }
                .exclusively(
                    before: TapGesture(count: 2)
                        .onEnded {
                            onDoubleClick()
                        }
                        .exclusively(
                            before: TapGesture(count: 1)
                                .onEnded {
                                    onClick(false)
                                }
                        )
                )
        )
        .animation(TBSpacing.transition, value: isSelected)
        .animation(TBSpacing.transition, value: isHovering)
        .help(isSelectable
            ? "Click to select · ⌘-click to multi-select · Double-click for GPU \(gpu.index) details"
            : "Click to view GPU \(gpu.index) details")
    }

    private func progressBar(ratio: Double?, color: Color) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(TBColors.border.opacity(0.65))
                if let ratio, ratio > 0 {
                    Capsule()
                        .fill(color)
                        .frame(width: max(3, geo.size.width * min(ratio, 1)))
                }
            }
        }
        .frame(height: 5)
    }

    private var computeRatio: Double? {
        guard let utilization = gpu.utilizationPercent else { return nil }
        return min(max(Double(utilization) / 100.0, 0), 1)
    }

    private var barColor: Color {
        if isStale { return TBColors.textTertiary }
        switch gpu.availability {
        case .available: return TBColors.available
        case .light: return TBColors.warning
        case .busy: return TBColors.accent
        case .unknown: return TBColors.textTertiary
        }
    }

    private var backgroundColor: Color {
        if isSelected { return TBColors.surfaceSelected }
        if isHovering { return TBColors.surfaceHover }
        return TBColors.surface
    }
}
