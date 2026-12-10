import SwiftUI
import TensorBarCore

struct SettingsView: View {
    let store: GPUStore
    var compact: Bool = false
    var onHostAdded: ((ServerConfig) -> Void)? = nil

    @Environment(\.openWindow) private var openWindow
    @State private var isPresentingAddHost = false
    @State private var ruleEditor: RuleEditorRequest?

    private struct RuleEditorRequest: Identifiable {
        let id = UUID()
        /// `nil` creates a new rule.
        let rule: GPUWatchRule?
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: TBSpacing.xl) {
                if !compact {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Settings")
                            .font(TBTypography.windowTitle)
                            .foregroundStyle(TBColors.textPrimary)
                        Text("Manage SSH hosts, polling interval, and workspace appearance")
                            .font(TBTypography.caption)
                            .foregroundStyle(TBColors.textSecondary)
                    }
                }

                // SSH Hosts Management
                settingsCard(title: "SSH HOSTS") {
                    VStack(alignment: .leading, spacing: TBSpacing.md) {
                        HStack(alignment: .center, spacing: TBSpacing.md) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Configured Hosts")
                                    .font(TBTypography.cardTitle)
                                    .foregroundStyle(TBColors.textPrimary)
                                Text("Import from ~/.ssh/config or enter an SSH target manually")
                                    .font(TBTypography.caption)
                                    .foregroundStyle(TBColors.textSecondary)
                            }

                            Spacer()

                            Button {
                                isPresentingAddHost = true
                            } label: {
                                Label("Add Host", systemImage: "plus")
                            }
                            .buttonStyle(.borderedProminent)
                        }

                        if store.servers.isEmpty {
                            Text("No SSH hosts configured yet.")
                                .font(TBTypography.caption)
                                .foregroundStyle(TBColors.textTertiary)
                        } else {
                            Divider().overlay(TBColors.subtleBorder)

                            VStack(spacing: TBSpacing.sm) {
                                ForEach(store.servers) { server in
                                    HStack(spacing: TBSpacing.md) {
                                        Toggle(
                                            "",
                                            isOn: Binding(
                                                get: { server.isEnabled },
                                                set: { _ in store.toggleServer(id: server.id) }
                                            )
                                        )
                                        .labelsHidden()
                                        .toggleStyle(.switch)
                                        .controlSize(.small)

                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(server.displayName)
                                                .font(TBTypography.cardTitle)
                                                .foregroundStyle(TBColors.textPrimary)
                                            Text(server.port.map { "\(server.sshHost):\($0)" } ?? server.sshHost)
                                                .font(TBTypography.monoCode)
                                                .foregroundStyle(TBColors.textTertiary)
                                        }

                                        Spacer()

                                        Button(role: .destructive) {
                                            store.removeServer(id: server.id)
                                        } label: {
                                            Image(systemName: "trash")
                                                .font(.system(size: 12))
                                                .foregroundStyle(TBColors.textSecondary)
                                        }
                                        .buttonStyle(.plain)
                                        .help("Remove host")
                                    }
                                    .padding(.horizontal, TBSpacing.md)
                                    .padding(.vertical, TBSpacing.sm)
                                    .background(TBColors.background, in: RoundedRectangle(cornerRadius: TBSpacing.controlRadius, style: .continuous))
                                }
                            }
                        }
                    }
                }

                // Polling & Appearance
                settingsCard(title: "POLLING & APPEARANCE") {
                    VStack(alignment: .leading, spacing: TBSpacing.md) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Refresh Interval")
                                    .font(TBTypography.cardTitle)
                                    .foregroundStyle(TBColors.textPrimary)
                                Text("How often TensorBar queries remote nvidia-smi")
                                    .font(TBTypography.caption)
                                    .foregroundStyle(TBColors.textSecondary)
                            }

                            Spacer()

                            Picker(
                                "Refresh Interval",
                                selection: Binding(
                                    get: { store.refreshIntervalSeconds },
                                    set: { store.setRefreshInterval($0) }
                                )
                            ) {
                                ForEach(GPUStore.availableRefreshIntervals, id: \.self) { sec in
                                    Text("\(sec)s").tag(sec)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(width: 240)
                        }

                        Divider().overlay(TBColors.subtleBorder)

                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Appearance")
                                    .font(TBTypography.cardTitle)
                                    .foregroundStyle(TBColors.textPrimary)
                                Text("Follow macOS system theme or override manually")
                                    .font(TBTypography.caption)
                                    .foregroundStyle(TBColors.textSecondary)
                            }

                            Spacer()

                            Picker(
                                "Appearance",
                                selection: Binding(
                                    get: { store.theme },
                                    set: { store.setTheme($0) }
                                )
                            ) {
                                ForEach(AppTheme.allCases) { theme in
                                    Text(theme.label).tag(theme)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(width: 240)
                        }

                        Divider().overlay(TBColors.subtleBorder)

                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Welcome Screen on Launch")
                                    .font(TBTypography.cardTitle)
                                    .foregroundStyle(TBColors.textPrimary)
                                Text("Show the TensorBar welcome screen each time the app launches")
                                    .font(TBTypography.caption)
                                    .foregroundStyle(TBColors.textSecondary)
                            }

                            Spacer()

                            Button("Preview") {
                                NSApp.setActivationPolicy(.regular)
                                openWindow(id: TensorBarApp.welcomeWindowID)
                                NSApp.activate(ignoringOtherApps: true)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Toggle(
                                "",
                                isOn: Binding(
                                    get: { store.showWelcomeOnLaunch },
                                    set: { store.setShowWelcomeOnLaunch($0) }
                                )
                            )
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                        }
                    }
                }

                // GPU Watch
                settingsCard(title: "GPU WATCH") { watchCard }

                // Availability Rules Reference
                settingsCard(title: "AVAILABILITY HEURISTIC") {
                    HStack(spacing: TBSpacing.lg) {
                        StatusIndicator(tone: .online, label: "Available: VRAM < 10% & Util < 15%", compact: true)
                        StatusIndicator(tone: .warning, label: "Light: VRAM < 35% & Util < 40%", compact: true)
                        StatusIndicator(tone: .loading, label: "Busy: Other", compact: true)
                    }
                }
            }
            .padding(compact ? TBSpacing.lg : TBSpacing.xl)
        }
        .background(TBColors.background)
        .sheet(isPresented: $isPresentingAddHost) {
            AddHostSheet(store: store) { added in
                onHostAdded?(added)
            }
        }
        .sheet(item: $ruleEditor) { editor in
            WatchRuleEditorSheet(store: store, rule: editor.rule) { saved in
                if editor.rule == nil {
                    store.addWatchRule(saved)
                } else {
                    store.updateWatchRule(saved)
                }
            }
        }
        .preferredColorScheme(store.theme.preferredColorScheme)
    }

    private var watch: GPUWatchSettings { store.watchSettings }

    private func updateWatch(_ change: (inout GPUWatchSettings) -> Void) {
        var next = store.watchSettings
        change(&next)
        store.setWatchSettings(next)
    }

    private func watchRow(
        title: String,
        subtitle: String,
        isOn: Binding<Bool>,
        disabled: Bool = false
    ) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(TBTypography.cardTitle)
                    .foregroundStyle(TBColors.textPrimary)
                Text(subtitle)
                    .font(TBTypography.caption)
                    .foregroundStyle(TBColors.textSecondary)
            }
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(disabled)
        }
        .opacity(disabled ? 0.5 : 1)
    }

    @ViewBuilder
    private var watchCard: some View {
        let notifier = WatchNotifier.shared
        VStack(alignment: .leading, spacing: TBSpacing.md) {
            watchRow(
                title: "Enable GPU Watch",
                subtitle: "Send a macOS notification when a rule below triggers",
                isOn: Binding(
                    get: { watch.isEnabled },
                    set: { on in
                        updateWatch { $0.isEnabled = on }
                        if on { Task { await notifier.requestAuthorizationIfNeeded() } }
                    }
                )
            )

            if watch.isEnabled, notifier.authorization == .denied {
                Text("Notifications are turned off for TensorBar. Enable them in System Settings → Notifications.")
                    .font(TBTypography.caption)
                    .foregroundStyle(TBColors.warning)
            } else if notifier.authorization == .unsupported {
                Text("Notifications need the packaged TensorBar.app.")
                    .font(TBTypography.caption)
                    .foregroundStyle(TBColors.warning)
            }

            Divider().overlay(TBColors.subtleBorder)

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Rules")
                        .font(TBTypography.cardTitle)
                        .foregroundStyle(TBColors.textPrimary)
                    Text("Each rule watches all hosts or one host, all GPUs or specific cards")
                        .font(TBTypography.caption)
                        .foregroundStyle(TBColors.textSecondary)
                }
                Spacer()
                Button {
                    ruleEditor = RuleEditorRequest(rule: nil)
                } label: {
                    Label("Add Rule", systemImage: "plus")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if watch.rules.isEmpty {
                Text("No rules yet. Add one to start receiving alerts.")
                    .font(TBTypography.caption)
                    .foregroundStyle(TBColors.textTertiary)
            } else {
                VStack(spacing: TBSpacing.sm) {
                    ForEach(watch.rules) { rule in
                        ruleRow(rule)
                    }
                }
                .opacity(watch.isEnabled ? 1 : 0.55)
            }

            Divider().overlay(TBColors.subtleBorder)

            quietHoursSection

            HStack {
                Text("Recent alerts are listed under Alerts in the sidebar.")
                    .font(TBTypography.caption)
                    .foregroundStyle(TBColors.textTertiary)
                Spacer()
                Button("Send Test Notification") {
                    Task { await notifier.sendTest() }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    private func ruleRow(_ rule: GPUWatchRule) -> some View {
        let serverName = rule.serverID.flatMap { id in store.servers.first { $0.id == id }?.displayName }
        return HStack(spacing: TBSpacing.md) {
            Toggle(
                "",
                isOn: Binding(
                    get: { rule.isEnabled },
                    set: { on in
                        var next = rule
                        next.isEnabled = on
                        store.updateWatchRule(next)
                    }
                )
            )
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)

            Image(systemName: rule.kind.iconName)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(rule.kind.tint)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 1) {
                Text(rule.triggerSummary)
                    .font(TBTypography.cardTitle)
                    .foregroundStyle(rule.isEnabled ? TBColors.textPrimary : TBColors.textSecondary)
                    .lineLimit(1)
                Text(rule.scopeSummary(serverName: serverName))
                    .font(TBTypography.caption)
                    .foregroundStyle(TBColors.textTertiary)
                    .lineLimit(1)
            }

            Spacer()

            Button {
                ruleEditor = RuleEditorRequest(rule: rule)
            } label: {
                Image(systemName: "pencil")
                    .font(.system(size: 12))
                    .foregroundStyle(TBColors.textSecondary)
            }
            .buttonStyle(.plain)
            .help("Edit rule")

            Button(role: .destructive) {
                store.removeWatchRule(id: rule.id)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 12))
                    .foregroundStyle(TBColors.textSecondary)
            }
            .buttonStyle(.plain)
            .help("Delete rule")
        }
        .padding(.horizontal, TBSpacing.md)
        .padding(.vertical, TBSpacing.sm)
        .background(TBColors.background, in: RoundedRectangle(cornerRadius: TBSpacing.controlRadius, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { ruleEditor = RuleEditorRequest(rule: rule) }
    }

    private var quietHoursSection: some View {
        VStack(alignment: .leading, spacing: TBSpacing.sm) {
            watchRow(
                title: "Quiet hours",
                subtitle: "Alerts in this window are only recorded in Recent Alerts, with no banner or sound",
                isOn: Binding(
                    get: { watch.quietHours.isEnabled },
                    set: { on in updateWatch { $0.quietHours.isEnabled = on } }
                )
            )

            HStack(spacing: TBSpacing.sm) {
                Text("From")
                    .font(TBTypography.caption)
                    .foregroundStyle(TBColors.textSecondary)
                DatePicker("From", selection: quietTimeBinding(\.startMinute), displayedComponents: .hourAndMinute)
                    .labelsHidden()
                    .datePickerStyle(.field)
                Text("to")
                    .font(TBTypography.caption)
                    .foregroundStyle(TBColors.textSecondary)
                DatePicker("To", selection: quietTimeBinding(\.endMinute), displayedComponents: .hourAndMinute)
                    .labelsHidden()
                    .datePickerStyle(.field)
                if watch.quietHours.endMinute <= watch.quietHours.startMinute, watch.quietHours.startMinute != watch.quietHours.endMinute {
                    Text("(next day)")
                        .font(TBTypography.caption)
                        .foregroundStyle(TBColors.textTertiary)
                }
                Spacer()
            }
            .disabled(!watch.quietHours.isEnabled)
            .opacity(watch.quietHours.isEnabled ? 1 : 0.5)
        }
    }

    /// Bridges minutes-after-midnight to a `Date` for `DatePicker`.
    private func quietTimeBinding(_ keyPath: WritableKeyPath<GPUWatchQuietHours, Int>) -> Binding<Date> {
        Binding(
            get: {
                let minute = watch.quietHours[keyPath: keyPath]
                return Calendar.current.date(
                    bySettingHour: minute / 60, minute: minute % 60, second: 0, of: Date()
                ) ?? Date()
            },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
                updateWatch { $0.quietHours[keyPath: keyPath] = minute }
            }
        )
    }

    private func settingsCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: TBSpacing.sm) {
            Text(title)
                .font(TBTypography.micro)
                .foregroundStyle(TBColors.textTertiary)

            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(TBSpacing.lg)
                .background(TBColors.surface, in: RoundedRectangle(cornerRadius: TBSpacing.cardRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: TBSpacing.cardRadius, style: .continuous)
                        .stroke(TBColors.border, lineWidth: 1)
                )
        }
    }
}
