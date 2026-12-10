import Charts
import SwiftUI
import TensorBarCore

struct MetricChart: View {
    let title: String
    let samples: [GPUMetricSample]
    @Binding var selectedRange: ChartTimeRange
    var currentValue: Int? = nil
    /// Shared reference time used both for filtering `samples` and pinning the
    /// x-axis domain, so the chart always spans "start … now".
    var now: Date = Date()
    @Binding var isExpanded: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: TBSpacing.md) {
            HStack(alignment: .center) {
                HStack(spacing: TBSpacing.sm) {
                    Button {
                        withAnimation(TBSpacing.transition) { isExpanded.toggle() }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(TBColors.textTertiary)
                                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            Text(title)
                                .font(TBTypography.sectionTitle)
                                .foregroundStyle(TBColors.textPrimary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(isExpanded ? "Collapse history" : "Expand history")

                    if let currentValue {
                        Text("\(currentValue)%")
                            .font(TBTypography.metricSmall)
                            .foregroundStyle(TBColors.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(TBColors.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                }

                Spacer()

                if isExpanded {
                    rangePicker
                }
            }

            if isExpanded {
                chartBody
            }
        }
        .padding(TBSpacing.lg)
        .background(TBColors.surface, in: RoundedRectangle(cornerRadius: TBSpacing.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: TBSpacing.cardRadius, style: .continuous)
                .stroke(TBColors.border, lineWidth: 1)
        )
    }

    private var rangePicker: some View {
        HStack(spacing: 2) {
            ForEach(ChartTimeRange.allCases) { range in
                Button {
                    withAnimation(TBSpacing.transition) {
                        selectedRange = range
                    }
                } label: {
                    Text(range.rawValue)
                        .font(TBTypography.micro)
                        .foregroundStyle(selectedRange == range ? TBColors.textPrimary : TBColors.textSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            selectedRange == range ? TBColors.surfaceSelected : Color.clear,
                            in: RoundedRectangle(cornerRadius: TBSpacing.pillRadius, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(TBColors.background, in: RoundedRectangle(cornerRadius: TBSpacing.controlRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: TBSpacing.controlRadius, style: .continuous)
                .stroke(TBColors.subtleBorder, lineWidth: 1)
        )
    }

    @ViewBuilder
    private var chartBody: some View {
        if samples.count >= 2 {
            Chart(samples) { sample in
                AreaMark(
                    x: .value("Time", sample.timestamp),
                    y: .value("Utilization", sample.utilizationPercent)
                )
                .interpolationMethod(.monotone)
                .foregroundStyle(
                    LinearGradient(
                        colors: [TBColors.accent.opacity(0.22), TBColors.accent.opacity(0.01)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

                LineMark(
                    x: .value("Time", sample.timestamp),
                    y: .value("Utilization", sample.utilizationPercent)
                )
                .interpolationMethod(.monotone)
                .lineStyle(StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
                .foregroundStyle(TBColors.accent)
            }
            .chartYScale(domain: 0...100)
            .chartXScale(domain: axisDomain)
            .chartXAxis(.hidden)
            .chartYAxis {
                AxisMarks(position: .leading, values: [0, 50, 100]) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                        .foregroundStyle(TBColors.border.opacity(0.6))
                    AxisValueLabel {
                        if let intVal = value.as(Int.self) {
                            Text("\(intVal)%")
                                .font(TBTypography.micro.monospacedDigit())
                                .foregroundStyle(TBColors.textTertiary)
                        }
                    }
                }
            }
            .frame(height: 128)
        } else {
            VStack(spacing: TBSpacing.xs) {
                Image(systemName: "waveform.path.ecg")
                    .font(.system(size: 18))
                    .foregroundStyle(TBColors.textTertiary)
                Text(samples.isEmpty ? "等待采样数据…" : "正在累积实时曲线（已采集 1 个采样点）")
                    .font(TBTypography.caption)
                    .foregroundStyle(TBColors.textSecondary)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 128)
        }

        HStack {
            Text(selectedRange.startLabel)
            Spacer()
            Text("Now")
        }
        .font(TBTypography.micro)
        .foregroundStyle(TBColors.textTertiary)
    }

    private var axisDomain: ClosedRange<Date> {
        let start = now.addingTimeInterval(-selectedRange.durationSeconds)
        return start...now
    }
}
