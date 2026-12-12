import SwiftUI
import TensorBarCore

/// Contextual right inspector for the Alerts page.
/// Shows the selected alert's full details and matching watch rule, or a summary of active watch rules.
struct AlertInspectorView: View {
    let store: GPUStore
    let selectedAlert: GPUWatchRecord?
    let onOpenTarget: (GPUWatchTarget) -> Void
    let onOpenSettings: () -> Void
    let onClearSelection: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().overlay(TBColors.subtleBorder)
            ScrollView {
                VStack(alignment: .leading, spacing: TBSpacing.lg) {
                    if let alert = selectedAlert {
                        alertDetailContent(alert)
                    } else {
                        watchSummaryContent
                    }
                }
                .padding(TBSpacing.lg)
            }
        }
        .background(TBColors.background)
    }

    // MARK: - Header

    private var headerBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(selectedAlert != nil ? "ALERT INSPECTOR" : "WATCH RULES")
                    .font(TBTypography.micro)
                    .foregroundStyle(TBColors.textTertiary)
                Spacer()
                if selectedAlert != nil {
                    Button {
                        onClearSelection()
                    } label: {
                        Label("All Rules", systemImage: "chevron.backward")
                            .font(TBTypography.caption)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(TBColors.accent)
                }
            }

            HStack(spacing: 6) {
                Image(systemName: selectedAlert?.kind.iconName ?? (store.watchSettings.isEnabled ? "bell.fill" : "bell.slash"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(selectedAlert?.kind.tint ?? (store.watchSettings.isEnabled ? TBColors.accent : TBColors.textTertiary))
                Text(selectedAlert?.title ?? (store.watchSettings.isEnabled ? "GPU Watch Active" : "GPU Watch Off"))
                    .font(TBTypography.label)
                    .foregroundStyle(TBColors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, TBSpacing.lg)
        .padding(.vertical, TBSpacing.md)
        .background(TBColors.surface.opacity(0.6))
    }

    // MARK: - Selected Alert Detail

    @ViewBuilder
    private func alertDetailContent(_ alert: GPUWatchRecord) -> some View {
        let server = store.servers.first { $0.id == alert.serverID }
        let matchingRules = store.watchSettings.rules.filter {
            $0.kind == alert.kind && $0.applies(toServer: alert.serverID)
        }

        // Alert message card
        VStack(alignment: .leading, spacing: TBSpacing.sm) {
            HStack {
                Text(alert.kind.shortLabel.uppercased())
                    .font(TBTypography.micro)
                    .foregroundStyle(alert.kind.tint)
                Spacer()
                if alert.wasSilenced {
                    Label("Quiet Hours", systemImage: "moon.fill")
                        .font(TBTypography.micro)
                        .foregroundStyle(TBColors.vram)
                }
            }
            Text(alert.title)
                .font(TBTypography.cardTitle)
                .foregroundStyle(TBColors.textPrimary)
            Text(alert.body)
                .font(TBTypography.caption)
                .foregroundStyle(TBColors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(TBSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle()

        // Metadata
        section("DETAILS") {
            row("Host", value: server?.displayName ?? alert.serverName)
            rowDivider
            row("GPUs", value: alert.gpuIndexes.isEmpty ? "All GPUs" : "GPU \(GPUWatchRule.formatIndexes(alert.gpuIndexes))")
            if let pid = alert.pid {
                rowDivider
                row("PID", value: "\(pid)")
            }
            rowDivider
            row("Trigger", value: alert.kind.label)
            rowDivider
            row(
                "Time",
                value: alert.date.formatted(date: .abbreviated, time: .shortened)
            )
            rowDivider
            row("Delivery", value: alert.wasSilenced ? "Silenced (Quiet hours)" : "Notification sent")
        }

        // Matching Rules
        if !matchingRules.isEmpty {
            section("RELATED RULES") {
                ForEach(Array(matchingRules.enumerated()), id: \.element.id) { index, rule in
                    if index > 0 { rowDivider }
                    ruleRow(rule)
                }
            }
        }

        // Actions
        VStack(spacing: TBSpacing.xs) {
            if server != nil {
                Button {
                    onOpenTarget(alert.target)
                } label: {
                    Label("Jump to Host & GPU", systemImage: "arrow.up.right.square")
                        .font(TBTypography.caption)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            Button {
                onOpenSettings()
            } label: {
                Label("Edit Watch Rules…", systemImage: "slider.horizontal.3")
                    .font(TBTypography.caption)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    // MARK: - Watch Rules Summary

    @ViewBuilder
    private var watchSummaryContent: some View {
        let settings = store.watchSettings

        section("STATUS") {
            row("GPU Watch", value: settings.isEnabled ? "Enabled" : "Off", valueColor: settings.isEnabled ? TBColors.available : TBColors.textTertiary)
            rowDivider
            row("Quiet Hours", value: settings.quietHours.isEnabled ? settings.quietHours.rangeLabel : "Off")
            rowDivider
            row("Active Rules", value: "\(settings.rules.filter(\.isEnabled).count) / \(settings.rules.count)")
        }

        VStack(alignment: .leading, spacing: TBSpacing.sm) {
            Text("CONFIGURED RULES")
                .font(TBTypography.micro)
                .foregroundStyle(TBColors.textTertiary)

            if settings.rules.isEmpty {
                Text("No watch rules configured yet.")
                    .font(TBTypography.caption)
                    .foregroundStyle(TBColors.textTertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(TBSpacing.md)
                    .cardStyle()
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(settings.rules.enumerated()), id: \.element.id) { index, rule in
                        if index > 0 { rowDivider }
                        ruleRow(rule)
                    }
                }
                .cardStyle()
            }
        }

        Button {
            onOpenSettings()
        } label: {
            Label("Manage Rules in Settings…", systemImage: "slider.horizontal.3")
                .font(TBTypography.caption)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private func ruleRow(_ rule: GPUWatchRule) -> some View {
        let serverName = rule.serverID.flatMap { id in store.servers.first { $0.id == id }?.displayName }
        return HStack(alignment: .top, spacing: TBSpacing.sm) {
            Image(systemName: rule.kind.iconName)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(rule.isEnabled ? rule.kind.tint : TBColors.textTertiary)
                .frame(width: 16, height: 16)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 2) {
                Text(rule.triggerSummary)
                    .font(TBTypography.label)
                    .foregroundStyle(rule.isEnabled ? TBColors.textPrimary : TBColors.textTertiary)
                    .lineLimit(2)
                Text(rule.scopeSummary(serverName: serverName))
                    .font(TBTypography.micro)
                    .foregroundStyle(TBColors.textTertiary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, TBSpacing.md)
        .padding(.vertical, TBSpacing.sm)
    }

    // MARK: - Building blocks

    private var rowDivider: some View {
        Divider().overlay(TBColors.subtleBorder)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: TBSpacing.sm) {
            Text(title)
                .font(TBTypography.micro)
                .foregroundStyle(TBColors.textTertiary)
            VStack(spacing: 0) { content() }
                .cardStyle()
        }
    }

    private func row(_ title: String, value: String, valueColor: Color = TBColors.textPrimary) -> some View {
        HStack {
            Text(title)
                .font(TBTypography.caption)
                .foregroundStyle(TBColors.textSecondary)
            Spacer(minLength: TBSpacing.sm)
            Text(value)
                .font(TBTypography.metricSmall)
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, TBSpacing.md)
        .padding(.vertical, TBSpacing.sm)
    }
}

private extension View {
    func cardStyle() -> some View {
        background(TBColors.surface, in: RoundedRectangle(cornerRadius: TBSpacing.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: TBSpacing.cardRadius, style: .continuous)
                    .stroke(TBColors.border, lineWidth: 1)
            )
    }
}
