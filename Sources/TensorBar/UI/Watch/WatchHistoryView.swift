import SwiftUI
import TensorBarCore

/// Recent GPU Watch alerts, including ones silenced by quiet hours.
struct WatchHistoryView: View {
    let store: GPUStore
    @Binding var selectedAlertID: UUID?
    let onOpen: (GPUWatchRecord) -> Void
    let onOpenSettings: () -> Void

    @State private var isConfirmingClear = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: TBSpacing.xl) {
                header
                statusBanner

                if store.watchHistory.isEmpty {
                    emptyState
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(store.watchHistory.enumerated()), id: \.element.id) { offset, record in
                            if offset > 0 { Divider().overlay(TBColors.subtleBorder) }
                            row(record)
                        }
                    }
                    .background(TBColors.surface, in: RoundedRectangle(cornerRadius: TBSpacing.cardRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: TBSpacing.cardRadius, style: .continuous)
                            .stroke(TBColors.border, lineWidth: 1)
                    )
                }
            }
            .padding(TBSpacing.xl)
        }
        .background(TBColors.background)
        .confirmationDialog("Clear all recent alerts?", isPresented: $isConfirmingClear) {
            Button("Clear Alerts", role: .destructive) {
                selectedAlertID = nil
                store.clearWatchHistory()
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Recent Alerts")
                    .font(TBTypography.windowTitle)
                    .foregroundStyle(TBColors.textPrimary)
                Text("The last \(GPUStore.maxWatchHistoryCount) GPU Watch alerts. Click to inspect, double-click to jump to its host and GPU.")
                    .font(TBTypography.caption)
                    .foregroundStyle(TBColors.textSecondary)
            }
            Spacer()
            Button("Rules…", action: onOpenSettings)
                .buttonStyle(.bordered)
                .controlSize(.small)
            Button("Clear") { isConfirmingClear = true }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(store.watchHistory.isEmpty)
        }
    }

    @ViewBuilder
    private var statusBanner: some View {
        let settings = store.watchSettings
        if !settings.isEnabled {
            banner(icon: "bell.slash", text: "GPU Watch is off. New alerts will not be recorded.", color: TBColors.textSecondary)
        } else if settings.quietHours.contains(Date()) {
            banner(
                icon: "moon.fill",
                text: "Quiet hours (\(settings.quietHours.rangeLabel)): alerts are recorded here without banners.",
                color: TBColors.vram
            )
        }
    }

    private func banner(icon: String, text: String, color: Color) -> some View {
        HStack(spacing: TBSpacing.sm) {
            Image(systemName: icon)
            Text(text)
                .font(TBTypography.caption)
            Spacer()
        }
        .foregroundStyle(color)
        .padding(TBSpacing.md)
        .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: TBSpacing.controlRadius, style: .continuous))
    }

    private var emptyState: some View {
        VStack(spacing: TBSpacing.sm) {
            Image(systemName: "bell")
                .font(.system(size: 26))
                .foregroundStyle(TBColors.textTertiary)
            Text("No alerts yet")
                .font(TBTypography.cardTitle)
                .foregroundStyle(TBColors.textSecondary)
            Text("When a GPU Watch rule fires, it shows up here even if you missed the banner.")
                .font(TBTypography.caption)
                .foregroundStyle(TBColors.textTertiary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }

    private func row(_ record: GPUWatchRecord) -> some View {
        let hostExists = store.servers.contains { $0.id == record.serverID }
        let isSelected = selectedAlertID == record.id
        return HStack(alignment: .top, spacing: TBSpacing.md) {
            Image(systemName: record.kind.iconName)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(record.kind.tint)
                .frame(width: 22, height: 22)
                .background(record.kind.tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(record.title)
                        .font(TBTypography.cardTitle)
                        .foregroundStyle(TBColors.textPrimary)
                        .lineLimit(1)
                    if record.wasSilenced {
                        Label("Quiet hours", systemImage: "moon.fill")
                            .font(TBTypography.micro)
                            .foregroundStyle(TBColors.vram)
                            .help("Recorded during quiet hours; no banner was shown")
                    }
                }
                Text(record.body)
                    .font(TBTypography.caption)
                    .foregroundStyle(TBColors.textSecondary)
                    .lineLimit(2)
                if !hostExists {
                    Text("Host removed")
                        .font(TBTypography.micro)
                        .foregroundStyle(TBColors.textTertiary)
                }
            }

            Spacer(minLength: TBSpacing.sm)

            VStack(alignment: .trailing, spacing: 2) {
                Text(
                    record.date,
                    format: Calendar.current.isDateInToday(record.date)
                        ? .dateTime.hour().minute()
                        : .dateTime.month(.abbreviated).day().hour().minute()
                )
                    .font(TBTypography.metricSmall)
                    .foregroundStyle(TBColors.textSecondary)
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    Text(QuickSSHLauncher.relativeTimeString(from: record.date, now: context.date))
                        .font(TBTypography.micro)
                        .foregroundStyle(TBColors.textTertiary)
                }
            }
        }
        .padding(.horizontal, TBSpacing.md)
        .padding(.vertical, TBSpacing.sm + 2)
        .background(isSelected ? TBColors.surfaceSelected : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            if hostExists { onOpen(record) }
        }
        .simultaneousGesture(
            TapGesture(count: 1).onEnded {
                selectedAlertID = (selectedAlertID == record.id) ? nil : record.id
            }
        )
    }
}
