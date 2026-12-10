import SwiftUI
import TensorBarCore

struct GPUInspectorView: View {
    let snapshot: ServerSnapshot
    let selectedGPU: GPUInfo?
    var selectedProcess: GPUProcessInfo?
    var onCloseProcess: () -> Void = {}
    let refreshIntervalSeconds: Int
    let onCopy: (String) -> Void
    let onRefresh: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: TBSpacing.lg) {
                if let process = selectedProcess {
                    processInspector(process)
                } else if let gpu = selectedGPU {
                    gpuHeader(gpu)
                    telemetrySection(gpu)
                    quickActionsSection(gpu)
                }

                connectionSection
            }
            .padding(TBSpacing.lg)
        }
        .background(TBColors.background)
    }

    private func processInspector(_ process: GPUProcessInfo) -> some View {
        VStack(alignment: .leading, spacing: TBSpacing.lg) {
            VStack(alignment: .leading, spacing: TBSpacing.sm) {
                HStack {
                    Text("PROCESS")
                        .font(TBTypography.micro)
                        .foregroundStyle(TBColors.textTertiary)
                    Spacer()
                    Button(action: onCloseProcess) {
                        Label("Back to GPU", systemImage: "chevron.backward")
                            .font(TBTypography.caption)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(TBColors.accent)
                }
                Text(process.displayName)
                    .font(TBTypography.sectionTitle)
                    .foregroundStyle(TBColors.textPrimary)
                    .lineLimit(2)
            }
            .padding(TBSpacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(TBColors.surface, in: RoundedRectangle(cornerRadius: TBSpacing.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: TBSpacing.cardRadius, style: .continuous)
                    .stroke(TBColors.border, lineWidth: 1)
            )

            VStack(spacing: 0) {
                inspectorRow("PID", value: "\(process.pid)")
                Divider().overlay(TBColors.subtleBorder)
                inspectorRow("User", value: process.username ?? "Unknown")
                Divider().overlay(TBColors.subtleBorder)
                inspectorRow("GPU", value: process.gpuIndex.map(String.init) ?? "—")
                Divider().overlay(TBColors.subtleBorder)
                inspectorRow("Elapsed", value: process.elapsedLabel ?? "Unknown")
                Divider().overlay(TBColors.subtleBorder)
                inspectorRow(
                    "VRAM",
                    value: process.usedMemoryGiB.map { String(format: "%.2f GB", $0) } ?? "—"
                )
            }
            .background(TBColors.surface, in: RoundedRectangle(cornerRadius: TBSpacing.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: TBSpacing.cardRadius, style: .continuous)
                    .stroke(TBColors.border, lineWidth: 1)
            )

            VStack(alignment: .leading, spacing: TBSpacing.sm) {
                Text("COMMAND")
                    .font(TBTypography.micro)
                    .foregroundStyle(TBColors.textTertiary)
                Text(process.command ?? "Command line unavailable (insufficient permissions on the host)")
                    .font(TBTypography.monoCode)
                    .foregroundStyle(process.command == nil ? TBColors.textTertiary : TBColors.textPrimary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(TBSpacing.md)
                    .background(TBColors.surface, in: RoundedRectangle(cornerRadius: TBSpacing.controlRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: TBSpacing.controlRadius, style: .continuous)
                            .stroke(TBColors.border, lineWidth: 1)
                    )
                if let command = process.command {
                    Button {
                        onCopy(command)
                    } label: {
                        Label("Copy Command", systemImage: "doc.on.doc")
                            .font(TBTypography.caption)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                Text("Secret-looking values are masked.")
                    .font(TBTypography.micro)
                    .foregroundStyle(TBColors.textTertiary)
            }
        }
    }

    private func gpuHeader(_ gpu: GPUInfo) -> some View {
        VStack(alignment: .leading, spacing: TBSpacing.sm) {
            HStack {
                Text("GPU \(gpu.index)")
                    .font(TBTypography.caption)
                    .foregroundStyle(TBColors.textTertiary)
                Spacer()
                if snapshot.isStale {
                    Text("Unknown (Stale)")
                        .font(TBTypography.micro)
                        .foregroundStyle(TBColors.warning)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(TBColors.warning.opacity(0.14), in: Capsule())
                } else {
                    Text(availabilityText(gpu.availability))
                        .font(TBTypography.micro)
                        .foregroundStyle(TBColors.availabilityColor(for: gpu.availability))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            TBColors.availabilityColor(for: gpu.availability).opacity(0.14),
                            in: Capsule()
                        )
                }
            }

            Text(gpu.name)
                .font(TBTypography.sectionTitle)
                .foregroundStyle(TBColors.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(TBSpacing.md)
        .background(TBColors.surface, in: RoundedRectangle(cornerRadius: TBSpacing.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: TBSpacing.cardRadius, style: .continuous)
                .stroke(TBColors.border, lineWidth: 1)
        )
    }

    private func telemetrySection(_ gpu: GPUInfo) -> some View {
        VStack(alignment: .leading, spacing: TBSpacing.sm) {
            Text("TELEMETRY")
                .font(TBTypography.micro)
                .foregroundStyle(TBColors.textTertiary)

            VStack(spacing: 0) {
                inspectorRow("Utilization", value: gpu.utilizationPercent.map { "\($0)%" } ?? "Unknown")
                Divider().overlay(TBColors.subtleBorder)
                inspectorRow(
                    "VRAM Used",
                    value: gpu.memoryUsedGiB.flatMap { used in
                        gpu.memoryTotalGiB.map { String(format: "%.2f / %.2f GB", used, $0) }
                    } ?? "Unknown"
                )
                Divider().overlay(TBColors.subtleBorder)
                inspectorRow(
                    "VRAM Free",
                    value: gpu.memoryUsedGiB.flatMap { used in
                        gpu.memoryTotalGiB.map { String(format: "%.2f GB", max(0, $0 - used)) }
                    } ?? "Unknown",
                    valueColor: gpu.isAvailable ? TBColors.available : TBColors.textPrimary
                )
                Divider().overlay(TBColors.subtleBorder)
                inspectorRow("Temperature", value: gpu.temperatureC.map { "\($0) °C" } ?? "—")
                Divider().overlay(TBColors.subtleBorder)
                inspectorRow("Power", value: formatPower(gpu))
            }
            .background(TBColors.surface, in: RoundedRectangle(cornerRadius: TBSpacing.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: TBSpacing.cardRadius, style: .continuous)
                    .stroke(TBColors.border, lineWidth: 1)
            )
        }
    }

    private func quickActionsSection(_ gpu: GPUInfo) -> some View {
        VStack(alignment: .leading, spacing: TBSpacing.sm) {
            Text("QUICK ACTIONS")
                .font(TBTypography.micro)
                .foregroundStyle(TBColors.textTertiary)

            VStack(spacing: TBSpacing.xs) {
                actionButton(
                    title: "Copy GPU \(gpu.index) Env",
                    subtitle: snapshot.isStale ? "Disabled while host is offline" : gpu.cudaVisibleDevicesCommand,
                    icon: "doc.on.doc",
                    isDisabled: snapshot.isStale
                ) {
                    onCopy(gpu.cudaVisibleDevicesCommand)
                }

                if let freeCmd = snapshot.cudaVisibleDevicesCommand {
                    actionButton(
                        title: "Copy All Available GPUs",
                        subtitle: freeCmd,
                        icon: "sparkles"
                    ) {
                        onCopy(freeCmd)
                    }
                }

                actionButton(
                    title: "Connect via SSH",
                    subtitle: QuickSSHLauncher.sshCommand(for: snapshot.config) ?? "Invalid SSH host",
                    icon: "terminal",
                    isDisabled: QuickSSHLauncher.sshCommand(for: snapshot.config) == nil
                ) {
                    QuickSSHLauncher.openTerminalSSH(for: snapshot.config)
                }
            }
        }
    }

    private var connectionSection: some View {
        VStack(alignment: .leading, spacing: TBSpacing.sm) {
            Text("HOST CONNECTION")
                .font(TBTypography.micro)
                .foregroundStyle(TBColors.textTertiary)

            VStack(spacing: 0) {
                inspectorRow("SSH Host", value: snapshot.config.sshHost)
                Divider().overlay(TBColors.subtleBorder)
                inspectorRow("Latency", value: snapshot.latencyMs.map { "\($0) ms" } ?? "—")
                Divider().overlay(TBColors.subtleBorder)
                inspectorRow("Interval", value: "\(refreshIntervalSeconds)s")
                Divider().overlay(TBColors.subtleBorder)
                inspectorRow(
                    "Last Synced",
                    value: snapshot.lastUpdated.map { QuickSSHLauncher.relativeTimeString(from: $0) } ?? "Never"
                )
                Divider().overlay(TBColors.subtleBorder)
                inspectorRow(
                    "Status",
                    value: snapshot.isStale ? "Unknown (Offline)" : (snapshot.state.isConnected ? "Connected" : "Idle"),
                    valueColor: snapshot.isStale ? TBColors.critical : (snapshot.state.isConnected ? TBColors.available : TBColors.textSecondary)
                )
            }
            .background(TBColors.surface, in: RoundedRectangle(cornerRadius: TBSpacing.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: TBSpacing.cardRadius, style: .continuous)
                    .stroke(TBColors.border, lineWidth: 1)
            )

            Button {
                onRefresh()
            } label: {
                Label("Refresh Host Now", systemImage: "arrow.clockwise")
                    .font(TBTypography.caption)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    private func inspectorRow(_ title: String, value: String, valueColor: Color = TBColors.textPrimary) -> some View {
        HStack {
            Text(title)
                .font(TBTypography.caption)
                .foregroundStyle(TBColors.textSecondary)
            Spacer()
            Text(value)
                .font(TBTypography.metricSmall)
                .foregroundStyle(valueColor)
                .lineLimit(1)
        }
        .padding(.horizontal, TBSpacing.md)
        .padding(.vertical, TBSpacing.sm)
    }

    private func actionButton(
        title: String,
        subtitle: String,
        icon: String,
        isDisabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: TBSpacing.sm) {
                Image(systemName: icon)
                    .font(.system(size: 12))
                    .foregroundStyle(isDisabled ? TBColors.textTertiary : TBColors.accent)
                    .frame(width: 18)

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(TBTypography.label)
                        .foregroundStyle(isDisabled ? TBColors.textTertiary : TBColors.textPrimary)
                    Text(subtitle)
                        .font(TBTypography.monoCode)
                        .foregroundStyle(TBColors.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer()
            }
            .padding(.horizontal, TBSpacing.md)
            .padding(.vertical, TBSpacing.sm)
            .background(TBColors.surface, in: RoundedRectangle(cornerRadius: TBSpacing.controlRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: TBSpacing.controlRadius, style: .continuous)
                    .stroke(TBColors.border, lineWidth: 1)
            )
            .opacity(isDisabled ? 0.55 : 1.0)
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
    }

    private func availabilityText(_ availability: GPUAvailability) -> String {
        switch availability {
        case .available: return "Available"
        case .light: return "Light"
        case .busy: return "Busy"
        case .unknown: return "Unknown"
        }
    }

    private func formatPower(_ gpu: GPUInfo) -> String {
        switch (gpu.powerDrawW, gpu.powerLimitW) {
        case let (draw?, limit?):
            return "\(Int(draw.rounded())) / \(Int(limit.rounded())) W"
        case let (draw?, nil):
            return "\(Int(draw.rounded())) W"
        default:
            return "—"
        }
    }
}
