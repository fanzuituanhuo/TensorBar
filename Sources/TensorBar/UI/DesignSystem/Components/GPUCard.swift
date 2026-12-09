import SwiftUI
import TensorBarCore

struct GPUCard: View {
    let gpu: GPUInfo
    let isSelected: Bool
    var isStale: Bool = false
    let onSelect: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: TBSpacing.sm) {
                // Header row: Name · index  +  Availability / Utilization
                HStack(alignment: .firstTextBaseline, spacing: TBSpacing.sm) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 7, height: 7)

                        Text("\(gpu.shortName) · \(gpu.index)")
                            .font(TBTypography.cardTitle)
                            .foregroundStyle(TBColors.textPrimary)
                            .lineLimit(1)
                    }

                    Spacer()

                    if gpu.isAvailable {
                        Text("Available")
                            .font(TBTypography.label)
                            .foregroundStyle(TBColors.available)
                    } else if let utilization = gpu.utilizationPercent {
                        Text("\(utilization)%")
                            .font(TBTypography.metricMedium)
                            .foregroundStyle(TBColors.textPrimary)
                    } else {
                        Text("Unknown")
                            .font(TBTypography.label)
                            .foregroundStyle(TBColors.textTertiary)
                    }
                }

                // VRAM utilization bar
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(TBColors.border.opacity(0.65))
                        if let ratio = gpu.memoryRatio {
                            Capsule()
                                .fill(barColor)
                                .frame(width: max(3, geo.size.width * ratio))
                        }
                    }
                }
                .frame(height: 5)

                // Footer metrics: VRAM, Temp, Power
                HStack(spacing: TBSpacing.sm) {
                    if let used = gpu.memoryUsedGiB, let total = gpu.memoryTotalGiB {
                        Text(String(format: "%.1f / %.0f GB", used, total))
                            .font(TBTypography.metricSmall)
                            .foregroundStyle(TBColors.textSecondary)
                    } else {
                        Text("VRAM unknown")
                            .font(TBTypography.metricSmall)
                            .foregroundStyle(TBColors.textTertiary)
                    }

                    Spacer()

                    if let temp = gpu.temperatureC {
                        Text("\(temp)°C")
                            .font(TBTypography.metricSmall)
                            .foregroundStyle(temp >= 78 ? TBColors.warning : TBColors.textSecondary)
                    }

                    if let power = gpu.powerDrawW {
                        Text("\(Int(power.rounded()))W")
                            .font(TBTypography.metricSmall)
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
            .opacity(isStale ? 0.65 : 1.0)
            .animation(TBSpacing.transition, value: isSelected)
            .animation(TBSpacing.transition, value: isHovering)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }

    private var backgroundColor: Color {
        if isSelected { return TBColors.surfaceSelected }
        if isHovering { return TBColors.surfaceHover }
        return TBColors.surface
    }

    private var statusColor: Color {
        TBColors.availabilityColor(for: gpu.availability)
    }

    private var barColor: Color {
        switch gpu.availability {
        case .available: return TBColors.available
        case .light: return TBColors.warning
        case .busy: return TBColors.accent
        case .unknown: return TBColors.textTertiary
        }
    }
}
