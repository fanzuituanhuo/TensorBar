import SwiftUI
import TensorBarCore

struct GPUCard: View {
    let gpu: GPUInfo
    let isSelected: Bool
    var isStale: Bool = false
    /// Briefly pulses the border, e.g. after jumping here from an alert.
    var isHighlighted: Bool = false
    let onSelect: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: TBSpacing.sm) {
                // Header row: status dot + GPU index (left) and model name (right)
                HStack(alignment: .firstTextBaseline, spacing: TBSpacing.sm) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 7, height: 7)

                        Text("GPU \(gpu.index)")
                            .font(TBTypography.cardTitle)
                            .foregroundStyle(TBColors.textPrimary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: TBSpacing.xs)

                    Text(gpu.shortName)
                        .font(TBTypography.caption)
                        .foregroundStyle(TBColors.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                // Primary compute utilization headline
                HStack(alignment: .firstTextBaseline, spacing: TBSpacing.xs) {
                    if let utilization = gpu.utilizationPercent {
                        HStack(alignment: .firstTextBaseline, spacing: 2) {
                            Text("\(utilization)")
                                .font(TBTypography.metricLarge)
                                .foregroundStyle(TBColors.textPrimary)
                            Text("%")
                                .font(TBTypography.label)
                                .foregroundStyle(TBColors.textSecondary)
                        }
                    } else {
                        Text("—")
                            .font(TBTypography.metricLarge)
                            .foregroundStyle(TBColors.textTertiary)
                    }

                    Spacer()

                    if gpu.isAvailable {
                        Text("Available")
                            .font(TBTypography.label)
                            .foregroundStyle(TBColors.available)
                    } else if gpu.availability == .unknown {
                        Text("Unknown")
                            .font(TBTypography.label)
                            .foregroundStyle(TBColors.textTertiary)
                    }
                }

                // Compute utilization bar
                VStack(alignment: .leading, spacing: TBSpacing.xs) {
                    Text("Compute utilization")
                        .font(TBTypography.caption)
                        .foregroundStyle(TBColors.textSecondary)

                    progressBar(ratio: computeRatio, color: computeBarColor)
                }

                // VRAM utilization bar
                VStack(alignment: .leading, spacing: TBSpacing.xs) {
                    HStack(alignment: .firstTextBaseline, spacing: TBSpacing.xs) {
                        Text("VRAM")
                            .font(TBTypography.caption)
                            .foregroundStyle(TBColors.textSecondary)

                        Spacer()

                        if let used = gpu.memoryUsedGiB, let total = gpu.memoryTotalGiB, let free = gpu.memoryFreeGiB {
                            Text(String(format: "%.1f / %.0f GB", used, total))
                                .font(TBTypography.metricSmall)
                                .foregroundStyle(TBColors.textSecondary)
                            Text(String(format: "· %.1f free", free))
                                .font(TBTypography.metricSmall)
                                .foregroundStyle(isStale ? TBColors.textTertiary : TBColors.available)
                        } else {
                            Text("Unknown")
                                .font(TBTypography.metricSmall)
                                .foregroundStyle(TBColors.textTertiary)
                        }
                    }

                    progressBar(ratio: gpu.memoryRatio, color: TBColors.vram)
                }

                Rectangle()
                    .fill(TBColors.subtleBorder)
                    .frame(height: 1)
                    .padding(.top, 2)

                // Footer metrics: Temp (left) and Power (right)
                HStack(spacing: TBSpacing.sm) {
                    if let temp = gpu.temperatureC {
                        HStack(spacing: 4) {
                            Image(systemName: "thermometer.medium")
                                .font(.system(size: 11, weight: .medium))
                            Text("\(temp)°C")
                                .font(TBTypography.metricSmall)
                        }
                        .foregroundStyle(temp >= 78 ? TBColors.warning : TBColors.textSecondary)
                    } else {
                        HStack(spacing: 4) {
                            Image(systemName: "thermometer.medium")
                                .font(.system(size: 11, weight: .medium))
                            Text("—")
                                .font(TBTypography.metricSmall)
                        }
                        .foregroundStyle(TBColors.textTertiary)
                    }

                    Spacer()

                    if let power = gpu.powerDrawW {
                        HStack(spacing: 4) {
                            Image(systemName: "bolt")
                                .font(.system(size: 11, weight: .medium))
                            Text("\(Int(power.rounded())) W")
                                .font(TBTypography.metricSmall)
                        }
                        .foregroundStyle(TBColors.textSecondary)
                    } else {
                        HStack(spacing: 4) {
                            Image(systemName: "bolt")
                                .font(.system(size: 11, weight: .medium))
                            Text("—")
                                .font(TBTypography.metricSmall)
                        }
                        .foregroundStyle(TBColors.textTertiary)
                    }
                }
            }
            .padding(TBSpacing.md)
            .background(
                RoundedRectangle(cornerRadius: TBSpacing.cardRadius, style: .continuous)
                    .fill(backgroundColor)
            )
            .overlay(
                RoundedRectangle(cornerRadius: TBSpacing.cardRadius, style: .continuous)
                    .stroke(isSelected ? TBColors.accent : TBColors.border, lineWidth: isSelected ? 1.5 : 1)
            )
            .overlay {
                if isHighlighted {
                    RoundedRectangle(cornerRadius: TBSpacing.cardRadius, style: .continuous)
                        .stroke(TBColors.warning, lineWidth: 2.5)
                        .phaseAnimator([0.25, 1.0]) { ring, phase in
                            ring.opacity(phase)
                        } animation: { _ in
                            .easeInOut(duration: 0.55)
                        }
                        .allowsHitTesting(false)
                }
            }
            .opacity(isStale ? 0.65 : 1.0)
            .animation(TBSpacing.transition, value: isSelected)
            .animation(TBSpacing.transition, value: isHovering)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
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

    private var backgroundColor: Color {
        if isSelected { return TBColors.surfaceSelected }
        if isHovering { return TBColors.surfaceHover }
        return TBColors.surface
    }

    private var statusColor: Color {
        TBColors.availabilityColor(for: gpu.availability)
    }

    private var computeBarColor: Color {
        switch gpu.availability {
        case .available: return TBColors.available
        case .light: return TBColors.warning
        case .busy: return TBColors.accent
        case .unknown: return TBColors.textTertiary
        }
    }
}
