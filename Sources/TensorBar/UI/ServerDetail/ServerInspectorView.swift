import SwiftUI
import TensorBarCore

/// Right-hand inspector with three explicit contexts:
/// Host (nothing selected) → GPU → Process. A breadcrumb shows the path back.
struct ServerInspectorView: View {
    let snapshot: ServerSnapshot
    let selectedGPU: GPUInfo?
    let selectedProcess: GPUProcessInfo?
    let matchedJob: RemoteJobRecord?
    var runningJobs: [RemoteJobRecord] = []
    var recentAlerts: [GPUWatchRecord] = []
    let refreshIntervalSeconds: Int
    let onSelectHost: () -> Void
    let onSelectGPU: (Int) -> Void
    let onSelectProcess: (GPUProcessInfo) -> Void
    let onCopy: (String) -> Void
    let onMessage: (String) -> Void
    let onRefresh: () -> Void
    let onLaunchJob: (Set<Int>?) -> Void
    let onViewJobLog: (RemoteJobRecord) -> Void
    let onKillProcess: (RemoteProcessIdentity, RemoteProcessSignal) async throws -> Void

    @State private var pendingKillSignal: RemoteProcessSignal?
    @State private var isKillingProcess: Bool = false
    @State private var killErrorMessage: String?

    private enum Context {
        case host, gpu, process
    }

    private var context: Context {
        if selectedProcess != nil { return .process }
        if selectedGPU != nil { return .gpu }
        return .host
    }

    var body: some View {
        VStack(spacing: 0) {
            contextBar
            Divider().overlay(TBColors.subtleBorder)
            ScrollView {
                VStack(alignment: .leading, spacing: TBSpacing.lg) {
                    switch context {
                    case .host:
                        hostHeader
                        hostSummarySection
                        hostRunningJobsSection
                        hostRecentAlertsSection
                        hostGPUListSection
                        hostQuickActionsSection
                        connectionSection
                    case .gpu:
                        if let gpu = selectedGPU {
                            gpuHeader(gpu)
                            telemetrySection(gpu)
                            gpuProcessesSection(gpu)
                            quickActionsSection(gpu)
                        }
                    case .process:
                        if let process = selectedProcess {
                            processInspector(process)
                        }
                    }
                }
                .padding(TBSpacing.lg)
            }
        }
        .background(TBColors.background)
        .onChange(of: selectedProcess?.id) { _, _ in
            killErrorMessage = nil
        }
        .confirmationDialog(
            pendingKillSignal == .kill
                ? "Force kill PID \(selectedProcess?.pid ?? 0)?"
                : "Stop PID \(selectedProcess?.pid ?? 0)?",
            isPresented: Binding(
                get: { pendingKillSignal != nil && selectedProcess != nil },
                set: { if !$0 { pendingKillSignal = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let signal = pendingKillSignal, let process = selectedProcess {
                Button(signal.label, role: .destructive) {
                    performKill(process: process, signal: signal)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let process = selectedProcess, let signal = pendingKillSignal {
                Text("Send \(signal.rawValue) to \(process.displayName) (PID \(process.pid)) on \(snapshot.config.displayName).")
            }
        }
    }

    // MARK: - Context bar

    private var contextBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(contextTitle)
                    .font(TBTypography.micro)
                    .foregroundStyle(TBColors.textTertiary)
                Spacer()
                if let back = backAction {
                    Button(action: back.action) {
                        Label(back.title, systemImage: "chevron.backward")
                            .font(TBTypography.caption)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(TBColors.accent)
                    .keyboardShortcut(.escape, modifiers: [])
                }
            }

            HStack(spacing: 4) {
                crumb(
                    snapshot.config.displayName,
                    icon: "server.rack",
                    isCurrent: context == .host,
                    action: onSelectHost
                )
                if let gpuIndex = selectedGPU?.index ?? selectedProcess?.gpuIndex {
                    crumbSeparator
                    crumb(
                        "GPU \(gpuIndex)",
                        icon: "cpu",
                        isCurrent: context == .gpu,
                        action: { onSelectGPU(gpuIndex) }
                    )
                }
                if let process = selectedProcess {
                    crumbSeparator
                    crumb("PID \(process.pid)", icon: "terminal", isCurrent: true, action: {})
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, TBSpacing.lg)
        .padding(.vertical, TBSpacing.md)
        .background(TBColors.surface.opacity(0.6))
    }

    private var contextTitle: String {
        switch context {
        case .host: return "HOST INSPECTOR"
        case .gpu: return "GPU INSPECTOR"
        case .process: return "PROCESS INSPECTOR"
        }
    }

    private var backAction: (title: String, action: () -> Void)? {
        switch context {
        case .host:
            return nil
        case .gpu:
            return ("Host", onSelectHost)
        case .process:
            if let gpuIndex = selectedProcess?.gpuIndex {
                return ("GPU \(gpuIndex)", { onSelectGPU(gpuIndex) })
            }
            return ("Host", onSelectHost)
        }
    }

    private var crumbSeparator: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(TBColors.textTertiary)
    }

    private func crumb(_ title: String, icon: String, isCurrent: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .medium))
                Text(title)
                    .font(TBTypography.label)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .foregroundStyle(isCurrent ? TBColors.textPrimary : TBColors.accent)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(
                isCurrent ? TBColors.surfaceSelected : Color.clear,
                in: RoundedRectangle(cornerRadius: TBSpacing.pillRadius, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isCurrent)
    }

    // MARK: - Host context

    private var hostHeader: some View {
        VStack(alignment: .leading, spacing: TBSpacing.sm) {
            HStack {
                Text("HOST")
                    .font(TBTypography.caption)
                    .foregroundStyle(TBColors.textTertiary)
                Spacer()
                statusBadge(text: hostStatusText, color: hostStatusColor)
            }
            Text(snapshot.config.displayName)
                .font(TBTypography.sectionTitle)
                .foregroundStyle(TBColors.textPrimary)
            Text(snapshot.config.port.map { "\(snapshot.config.sshHost):\($0)" } ?? snapshot.config.sshHost)
                .font(TBTypography.monoCode)
                .foregroundStyle(TBColors.textTertiary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(TBSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardBackground()
    }

    private var hostSummarySection: some View {
        section("SUMMARY") {
            inspectorRow(
                "Available GPUs",
                value: snapshot.isStale || snapshot.totalCount == 0 ? "—" : "\(snapshot.freeCount) / \(snapshot.totalCount)",
                valueColor: !snapshot.isStale && snapshot.freeCount > 0 ? TBColors.available : TBColors.textPrimary
            )
            rowDivider
            inspectorRow(
                "VRAM Free",
                value: snapshot.totalMemoryGiB > 0
                    ? String(format: "%.0f / %.0f GB", snapshot.totalMemoryFreeGiB, snapshot.totalMemoryGiB)
                    : "Unknown"
            )
            rowDivider
            inspectorRow("Avg Temp", value: snapshot.averageTemperatureC.map { "\($0) °C" } ?? "—")
            rowDivider
            inspectorRow("Power", value: snapshot.totalPowerDrawW.map { "\(Int($0.rounded())) W" } ?? "—")
            rowDivider
            inspectorRow("Processes", value: processSummary)
        }
    }

    private var processSummary: String {
        guard snapshot.processQueryStatus.isAvailable else { return "Unavailable" }
        let total = Set(snapshot.processes.map(\.pid)).count
        let mine = Set(snapshot.processes.filter { $0.isOwnedByLoginUser == true }.map(\.pid)).count
        return mine > 0 ? "\(total) · \(mine) mine" : "\(total)"
    }

    @ViewBuilder
    private var hostRunningJobsSection: some View {
        if !runningJobs.isEmpty {
            section("RUNNING JOBS") {
                ForEach(Array(runningJobs.prefix(5).enumerated()), id: \.element.id) { offset, job in
                    if offset > 0 { rowDivider }
                    Button {
                        onViewJobLog(job)
                    } label: {
                        HStack(spacing: TBSpacing.sm) {
                            Circle()
                                .fill(TBColors.available)
                                .frame(width: 6, height: 6)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(job.name)
                                    .font(TBTypography.caption)
                                    .foregroundStyle(TBColors.textPrimary)
                                    .lineLimit(1)
                                Text(QuickSSHLauncher.relativeTimeString(from: job.startedAt))
                                    .font(TBTypography.micro)
                                    .foregroundStyle(TBColors.textTertiary)
                            }
                            Spacer()
                            Image(systemName: "doc.text")
                                .font(.system(size: 10))
                                .foregroundStyle(TBColors.accent)
                        }
                        .padding(.horizontal, TBSpacing.md)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("View job log")
                }
            }
        }
    }

    @ViewBuilder
    private var hostRecentAlertsSection: some View {
        if !recentAlerts.isEmpty {
            section("RECENT ALERTS") {
                ForEach(Array(recentAlerts.prefix(3).enumerated()), id: \.element.id) { offset, alert in
                    if offset > 0 { rowDivider }
                    HStack(alignment: .top, spacing: TBSpacing.sm) {
                        Image(systemName: alert.kind.iconName)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(alert.kind.tint)
                            .frame(width: 14)
                            .padding(.top, 1)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(alert.title)
                                .font(TBTypography.caption)
                                .foregroundStyle(TBColors.textPrimary)
                                .lineLimit(1)
                            Text(QuickSSHLauncher.relativeTimeString(from: alert.date))
                                .font(TBTypography.micro)
                                .foregroundStyle(TBColors.textTertiary)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, TBSpacing.md)
                    .padding(.vertical, 6)
                }
            }
        }
    }

    @ViewBuilder
    private var hostGPUListSection: some View {
        if !snapshot.gpus.isEmpty {
            section("GPUS") {
                ForEach(Array(snapshot.gpus.enumerated()), id: \.element.id) { offset, gpu in
                    if offset > 0 { rowDivider }
                    Button {
                        onSelectGPU(gpu.index)
                    } label: {
                        HStack(spacing: TBSpacing.sm) {
                            Circle()
                                .fill(snapshot.isStale ? TBColors.textTertiary : TBColors.availabilityColor(for: gpu.availability))
                                .frame(width: 6, height: 6)
                            Text("GPU \(gpu.index)")
                                .font(TBTypography.caption)
                                .foregroundStyle(TBColors.textPrimary)
                            Spacer()
                            Text(gpu.utilizationPercent.map { "\($0)%" } ?? "—")
                                .font(TBTypography.metricSmall)
                                .foregroundStyle(TBColors.textSecondary)
                            Text(gpu.memoryFreeGiB.map { String(format: "%.0f GB free", $0) } ?? "—")
                                .font(TBTypography.metricSmall)
                                .foregroundStyle(TBColors.textTertiary)
                                .frame(minWidth: 64, alignment: .trailing)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(TBColors.textTertiary)
                        }
                        .padding(.horizontal, TBSpacing.md)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var hostQuickActionsSection: some View {
        VStack(alignment: .leading, spacing: TBSpacing.sm) {
            sectionTitle("QUICK ACTIONS")
            VStack(spacing: TBSpacing.xs) {
                actionButton(
                    title: "Run Background Job (nohup)",
                    subtitle: snapshot.isStale ? "Disabled while host is offline" : "Launch detached command with log capture",
                    icon: "play.fill",
                    isDisabled: snapshot.isStale
                ) {
                    onLaunchJob(nil)
                }
                if let freeCmd = snapshot.cudaVisibleDevicesCommand {
                    actionButton(title: "Copy All Available GPUs", subtitle: freeCmd, icon: "sparkles") {
                        onCopy(freeCmd)
                    }
                }
                sshActionButton
            }
        }
    }

    private var connectionSection: some View {
        VStack(alignment: .leading, spacing: TBSpacing.sm) {
            sectionTitle("CONNECTION")

            VStack(spacing: 0) {
                inspectorRow("SSH Host", value: snapshot.config.sshHost)
                rowDivider
                inspectorRow("Latency", value: snapshot.latencyMs.map { "\($0) ms" } ?? "—")
                rowDivider
                inspectorRow("Interval", value: "\(refreshIntervalSeconds)s")
                rowDivider
                inspectorRow(
                    "Last Synced",
                    value: snapshot.lastUpdated.map { QuickSSHLauncher.relativeTimeString(from: $0) } ?? "Never"
                )
                rowDivider
                inspectorRow("Status", value: hostStatusText, valueColor: hostStatusColor)
            }
            .cardBackground()

            if let error = snapshot.state.errorMessage {
                Text(error)
                    .font(TBTypography.caption)
                    .foregroundStyle(TBColors.critical)
                    .fixedSize(horizontal: false, vertical: true)
            }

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

    private var hostStatusText: String {
        if snapshot.isStale { return "Unknown (Offline)" }
        if snapshot.state.isConnected { return "Connected" }
        if snapshot.state.isLoading { return "Connecting" }
        return "Idle"
    }

    private var hostStatusColor: Color {
        if snapshot.isStale { return TBColors.critical }
        if snapshot.state.isConnected { return TBColors.available }
        return TBColors.textSecondary
    }

    // MARK: - GPU context

    private func gpuHeader(_ gpu: GPUInfo) -> some View {
        VStack(alignment: .leading, spacing: TBSpacing.sm) {
            HStack {
                Text("GPU \(gpu.index)")
                    .font(TBTypography.caption)
                    .foregroundStyle(TBColors.textTertiary)
                Spacer()
                if snapshot.isStale {
                    statusBadge(text: "Unknown (Stale)", color: TBColors.warning)
                } else {
                    statusBadge(
                        text: availabilityText(gpu.availability),
                        color: TBColors.availabilityColor(for: gpu.availability)
                    )
                }
            }

            Text(gpu.name)
                .font(TBTypography.sectionTitle)
                .foregroundStyle(TBColors.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(TBSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardBackground()
    }

    private func telemetrySection(_ gpu: GPUInfo) -> some View {
        section("TELEMETRY") {
            inspectorRow("Utilization", value: gpu.utilizationPercent.map { "\($0)%" } ?? "Unknown")
            rowDivider
            inspectorRow(
                "VRAM Used",
                value: gpu.memoryUsedGiB.flatMap { used in
                    gpu.memoryTotalGiB.map { String(format: "%.2f / %.2f GB", used, $0) }
                } ?? "Unknown"
            )
            rowDivider
            inspectorRow(
                "VRAM Free",
                value: gpu.memoryFreeGiB.map { String(format: "%.2f GB", $0) } ?? "Unknown",
                valueColor: gpu.isAvailable ? TBColors.available : TBColors.textPrimary
            )
            rowDivider
            inspectorRow("Temperature", value: gpu.temperatureC.map { "\($0) °C" } ?? "—")
            rowDivider
            inspectorRow("Power", value: formatPower(gpu))
        }
    }

    @ViewBuilder
    private func gpuProcessesSection(_ gpu: GPUInfo) -> some View {
        let processes = snapshot.processes.filter { $0.gpuIndex == gpu.index }
        VStack(alignment: .leading, spacing: TBSpacing.sm) {
            sectionTitle("PROCESSES ON GPU \(gpu.index)")
            if !snapshot.processQueryStatus.isAvailable {
                placeholder("Process listing unavailable on this host.")
            } else if processes.isEmpty {
                placeholder("No compute processes.")
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(processes.enumerated()), id: \.element.id) { offset, process in
                        if offset > 0 { rowDivider }
                        Button {
                            onSelectProcess(process)
                        } label: {
                            HStack(spacing: TBSpacing.sm) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(process.displayName)
                                        .font(TBTypography.caption)
                                        .foregroundStyle(TBColors.textPrimary)
                                        .lineLimit(1)
                                    Text("\(process.username ?? "unknown") · PID \(process.pid)")
                                        .font(TBTypography.micro)
                                        .foregroundStyle(process.isOwnedByLoginUser == true ? TBColors.accent : TBColors.textTertiary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Text(process.usedMemoryGiB.map { String(format: "%.1f GB", $0) } ?? "—")
                                    .font(TBTypography.metricSmall)
                                    .foregroundStyle(TBColors.textSecondary)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(TBColors.textTertiary)
                            }
                            .padding(.horizontal, TBSpacing.md)
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .cardBackground()
            }
        }
    }

    private func quickActionsSection(_ gpu: GPUInfo) -> some View {
        VStack(alignment: .leading, spacing: TBSpacing.sm) {
            sectionTitle("QUICK ACTIONS")

            VStack(spacing: TBSpacing.xs) {
                actionButton(
                    title: "Run Job on GPU \(gpu.index)",
                    subtitle: snapshot.isStale ? "Disabled while host is offline" : "nohup with CUDA_VISIBLE_DEVICES=\(gpu.index)",
                    icon: "play.fill",
                    isDisabled: snapshot.isStale
                ) {
                    onLaunchJob([gpu.index])
                }

                actionButton(
                    title: "Copy GPU \(gpu.index) Env",
                    subtitle: snapshot.isStale ? "Disabled while host is offline" : gpu.cudaVisibleDevicesCommand,
                    icon: "doc.on.doc",
                    isDisabled: snapshot.isStale
                ) {
                    onCopy(gpu.cudaVisibleDevicesCommand)
                }

                if let freeCmd = snapshot.cudaVisibleDevicesCommand {
                    actionButton(title: "Copy All Available GPUs", subtitle: freeCmd, icon: "sparkles") {
                        onCopy(freeCmd)
                    }
                }

                sshActionButton
            }
        }
    }

    // MARK: - Process context

    private func processInspector(_ process: GPUProcessInfo) -> some View {
        VStack(alignment: .leading, spacing: TBSpacing.lg) {
            VStack(alignment: .leading, spacing: TBSpacing.sm) {
                HStack {
                    Text("PROCESS")
                        .font(TBTypography.caption)
                        .foregroundStyle(TBColors.textTertiary)
                    Spacer()
                    if process.isOwnedByLoginUser == true {
                        statusBadge(text: "Mine", color: TBColors.accent)
                    }
                }
                Text(process.displayName)
                    .font(TBTypography.sectionTitle)
                    .foregroundStyle(TBColors.textPrimary)
                    .lineLimit(2)
            }
            .padding(TBSpacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardBackground()

            VStack(spacing: 0) {
                inspectorRow("PID", value: "\(process.pid)")
                rowDivider
                inspectorRow("User", value: process.username ?? "Unknown")
                rowDivider
                inspectorRow("GPU", value: process.gpuIndex.map(String.init) ?? "—")
                rowDivider
                inspectorRow("Elapsed", value: process.elapsedLabel ?? "Unknown")
                rowDivider
                inspectorRow(
                    "VRAM",
                    value: process.usedMemoryGiB.map { String(format: "%.2f GB", $0) } ?? "—"
                )
            }
            .cardBackground()

            VStack(alignment: .leading, spacing: TBSpacing.sm) {
                sectionTitle("COMMAND")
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

            VStack(alignment: .leading, spacing: TBSpacing.sm) {
                sectionTitle("ACTIONS")

                if let matchedJob {
                    Button {
                        onViewJobLog(matchedJob)
                    } label: {
                        Label("View Job Log", systemImage: "doc.text")
                            .font(TBTypography.caption)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                let canVerifyIdentity = process.startTimeToken != nil

                HStack(spacing: TBSpacing.xs) {
                    Button(role: .destructive) {
                        pendingKillSignal = .term
                    } label: {
                        Label("Stop (TERM)", systemImage: "stop.circle")
                            .font(TBTypography.caption)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(snapshot.isStale || isKillingProcess || !canVerifyIdentity)

                    Button(role: .destructive) {
                        pendingKillSignal = .kill
                    } label: {
                        Label("Kill (-9)", systemImage: "xmark.octagon")
                            .font(TBTypography.caption)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(snapshot.isStale || isKillingProcess || !canVerifyIdentity)
                }

                if isKillingProcess {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Sending signal…")
                            .font(TBTypography.micro)
                            .foregroundStyle(TBColors.textSecondary)
                    }
                }

                if let killErrorMessage {
                    Text(killErrorMessage)
                        .font(TBTypography.micro)
                        .foregroundStyle(TBColors.critical)
                        .fixedSize(horizontal: false, vertical: true)
                } else if !canVerifyIdentity {
                    Text("Process start time unavailable on this host — stopping is disabled to prevent PID reuse mismatches.")
                        .font(TBTypography.micro)
                        .foregroundStyle(TBColors.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if process.isOwnedByLoginUser == false {
                    Text("Owned by \(process.username ?? "another user") — stopping may fail without permissions.")
                        .font(TBTypography.micro)
                        .foregroundStyle(TBColors.textTertiary)
                }
            }
        }
    }

    private func performKill(process: GPUProcessInfo, signal: RemoteProcessSignal) {
        killErrorMessage = nil
        isKillingProcess = true
        let identity = RemoteProcessIdentity(
            pid: process.pid,
            bootID: snapshot.lastSample?.hostBootID,
            procStartTicks: nil,
            startTimeToken: process.startTimeToken
        )
        Task {
            defer { isKillingProcess = false }
            do {
                try await onKillProcess(identity, signal)
                onMessage("Sent \(signal.rawValue) to PID \(process.pid)")
            } catch {
                killErrorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Building blocks

    private var sshActionButton: some View {
        actionButton(
            title: "Connect via SSH",
            subtitle: QuickSSHLauncher.sshCommand(for: snapshot.config) ?? "Invalid SSH host",
            icon: "terminal",
            isDisabled: QuickSSHLauncher.sshCommand(for: snapshot.config) == nil
        ) {
            QuickSSHLauncher.openTerminalSSH(for: snapshot.config)
        }
    }

    private var rowDivider: some View {
        Divider().overlay(TBColors.subtleBorder)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(TBTypography.micro)
            .foregroundStyle(TBColors.textTertiary)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: TBSpacing.sm) {
            sectionTitle(title)
            VStack(spacing: 0) { content() }
                .cardBackground()
        }
    }

    private func placeholder(_ text: String) -> some View {
        Text(text)
            .font(TBTypography.caption)
            .foregroundStyle(TBColors.textTertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(TBSpacing.md)
            .cardBackground()
    }

    private func statusBadge(text: String, color: Color) -> some View {
        Text(text)
            .font(TBTypography.micro)
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(color.opacity(0.14), in: Capsule())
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

private extension View {
    func cardBackground() -> some View {
        background(TBColors.surface, in: RoundedRectangle(cornerRadius: TBSpacing.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: TBSpacing.cardRadius, style: .continuous)
                    .stroke(TBColors.border, lineWidth: 1)
            )
    }
}
