import SwiftUI
import TensorBarCore

struct SettingsView: View {
    let store: GPUStore
    var compact: Bool = false
    var onHostAdded: ((ServerConfig) -> Void)? = nil

    @Environment(\.openWindow) private var openWindow
    @State private var isPresentingAddHost = false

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
        .preferredColorScheme(store.theme.preferredColorScheme)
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
