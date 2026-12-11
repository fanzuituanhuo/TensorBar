import SwiftUI
import TensorBarCore

struct JobLogViewerSheet: View {
    let store: GPUStore
    let snapshot: ServerSnapshot
    let job: RemoteJobRecord
    let onCopy: (String) -> Void
    let onKilled: (String) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var logText: String = ""
    @State private var isLoading: Bool = false
    @State private var errorMessage: String?
    @State private var autoRefresh: Bool = true
    @State private var lineCount: Int = 120
    @State private var lastFetchedAt: Date?
    @State private var terminalLogLineCount: Int?
    @State private var pendingSignal: RemoteProcessSignal?
    @State private var isKilling: Bool = false

    private static let lineCountOptions = [80, 120, 300, 800]

    private var liveSnapshot: ServerSnapshot {
        store.snapshots.first(where: { $0.id == snapshot.id }) ?? snapshot
    }

    private var liveJob: RemoteJobRecord {
        store.remoteJobs.first(where: { $0.id == job.id }) ?? job
    }

    private var jobStatus: RemoteJobStatus {
        liveJob.status(in: liveSnapshot)
    }

    private var hasFinalLog: Bool {
        jobStatus.isTerminal && terminalLogLineCount == lineCount
    }

    var body: some View {
        VStack(alignment: .leading, spacing: TBSpacing.md) {
            // Header
            HStack(alignment: .top, spacing: TBSpacing.md) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: TBSpacing.sm) {
                        Text(job.name)
                            .font(TBTypography.sectionTitle)
                            .foregroundStyle(TBColors.textPrimary)
                            .lineLimit(1)
                        statusPill
                    }

                    HStack(spacing: 8) {
                        Text(liveJob.pid.map { "PID \($0)" } ?? "PID pending")
                            .font(TBTypography.monoCode)
                        if !liveJob.gpuIndexes.isEmpty {
                            Text("· GPU \(liveJob.gpuIndexes.map(String.init).joined(separator: ","))")
                                .font(TBTypography.monoCode)
                        }
                        Text("· \(liveJob.logPath)")
                            .font(TBTypography.monoCode)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .foregroundStyle(TBColors.textSecondary)
                }

                Spacer()

                Button {
                    onCopy(job.logPath)
                } label: {
                    Label("Copy Path", systemImage: "doc.on.doc")
                        .font(TBTypography.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            // Toolbar row
            HStack(spacing: TBSpacing.sm) {
                Toggle("Auto-refresh (3s)", isOn: $autoRefresh)
                    .toggleStyle(.checkbox)
                    .font(TBTypography.caption)

                Picker("Lines", selection: $lineCount) {
                    ForEach(Self.lineCountOptions, id: \.self) { count in
                        Text("Last \(count) lines").tag(count)
                    }
                }
                .pickerStyle(.menu)
                .controlSize(.small)
                .frame(width: 130)

                Spacer()

                if let lastFetchedAt {
                    Text("Updated \(QuickSSHLauncher.relativeTimeString(from: lastFetchedAt))")
                        .font(TBTypography.micro)
                        .foregroundStyle(TBColors.textTertiary)
                }

                Button {
                    Task { await loadLog() }
                } label: {
                    if isLoading {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Refresh", systemImage: "arrow.clockwise")
                            .font(TBTypography.caption)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isLoading)
            }

            // Log output panel
            Group {
                if let errorMessage {
                    VStack(alignment: .leading, spacing: TBSpacing.sm) {
                        Label("Unable to read log file", systemImage: "exclamationmark.triangle.fill")
                            .font(TBTypography.label)
                            .foregroundStyle(TBColors.critical)
                        Text(errorMessage)
                            .font(TBTypography.monoCode)
                            .foregroundStyle(TBColors.textSecondary)
                            .textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(TBSpacing.md)
                } else if logText.isEmpty && isLoading {
                    HStack(spacing: TBSpacing.sm) {
                        ProgressView().controlSize(.small)
                        Text("Fetching log via SSH…")
                            .font(TBTypography.caption)
                            .foregroundStyle(TBColors.textSecondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if logText.isEmpty {
                    Text("(Log file is currently empty)")
                        .font(TBTypography.monoCode)
                        .foregroundStyle(TBColors.textTertiary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(TBSpacing.md)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView([.vertical, .horizontal]) {
                            VStack(alignment: .leading, spacing: 0) {
                                Text(logText)
                                    .font(TBTypography.monoCode)
                                    .foregroundStyle(TBColors.textPrimary)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(TBSpacing.md)
                                Color.clear
                                    .frame(height: 1)
                                    .id("log-bottom")
                            }
                        }
                        .onChange(of: logText) { _, _ in
                            proxy.scrollTo("log-bottom", anchor: .bottom)
                        }
                        .onAppear {
                            proxy.scrollTo("log-bottom", anchor: .bottom)
                        }
                    }
                }
            }
            .background(
                TBColors.surface,
                in: RoundedRectangle(cornerRadius: TBSpacing.controlRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: TBSpacing.controlRadius, style: .continuous)
                    .stroke(TBColors.border, lineWidth: 1)
            )
            .frame(minHeight: 320)

            // Footer
            HStack(spacing: TBSpacing.sm) {
                if !jobStatus.isTerminal && liveJob.hasVerifiableIdentity {
                    Button(role: .destructive) {
                        pendingSignal = .term
                    } label: {
                        Label("Stop (SIGTERM)", systemImage: "stop.circle")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isKilling)

                    Button(role: .destructive) {
                        pendingSignal = .kill
                    } label: {
                        Label("Force Kill (-9)", systemImage: "xmark.octagon")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isKilling)
                }

                Spacer()

                if !logText.isEmpty {
                    Button {
                        onCopy(logText)
                    } label: {
                        Label("Copy Output", systemImage: "doc.on.doc")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Button("Close") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(TBSpacing.xl)
        .frame(width: 720, height: 520)
        .task(id: "\(autoRefresh)-\(lineCount)") {
            await loadLogWhenIdle()
            while autoRefresh && !Task.isCancelled && !hasFinalLog {
                try? await Task.sleep(for: .seconds(3))
                guard autoRefresh, !Task.isCancelled, !hasFinalLog else { return }
                await loadLog()
            }
        }
        .confirmationDialog(
            pendingSignal == .kill
                ? "Force kill PID \(liveJob.pid ?? 0)?"
                : "Stop PID \(liveJob.pid ?? 0)?",
            isPresented: Binding(
                get: { pendingSignal != nil },
                set: { if !$0 { pendingSignal = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let signal = pendingSignal {
                Button(signal.label, role: .destructive) {
                    performKill(signal)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            let targetScope = liveJob.processGroupID != nil ? "process group \(liveJob.pid ?? 0)" : "PID \(liveJob.pid ?? 0)"
            Text("Send \(pendingSignal?.rawValue ?? "TERM") signal to \"\(liveJob.name)\" (\(targetScope)) on \(snapshot.config.displayName).")
        }
    }

    private var statusPill: some View {
        let color: Color = {
            switch jobStatus {
            case .running, .succeeded:
                return TBColors.available
            case .failed:
                return TBColors.critical
            case .launching, .unconfirmed, .interrupted, .unknown:
                return TBColors.warning
            }
        }()
        return Text(jobStatus.label)
            .font(TBTypography.micro)
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
    }

    private func loadLog() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        if liveJob.exitCode == nil || (liveJob.groupToken != nil && liveJob.groupIsRunning != false) {
            _ = try? await store.reconcileJob(id: liveJob.id)
        }
        // Capture after reconciliation: a job found terminal here is already
        // finished on the host, so this fetch sees its complete log.
        let statusWhenFetching = jobStatus
        let requestedLineCount = lineCount
        do {
            try Task.checkCancellation()
            let text = try await store.fetchJobLog(path: liveJob.logPath, lines: requestedLineCount, on: snapshot.id)
            guard !Task.isCancelled, requestedLineCount == lineCount else { return }
            logText = text
            errorMessage = nil
            lastFetchedAt = Date()
            terminalLogLineCount = statusWhenFetching.isTerminal ? requestedLineCount : nil
        } catch {
            guard !Task.isCancelled, requestedLineCount == lineCount else { return }
            errorMessage = error.localizedDescription
        }
    }

    /// Wait for an overlapping refresh when starting a new polling task.
    private func loadLogWhenIdle() async {
        while isLoading && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(100))
        }
        if !Task.isCancelled {
            await loadLog()
        }
    }

    private func performKill(_ signal: RemoteProcessSignal) {
        guard let identity = liveJob.processIdentity else { return }
        isKilling = true
        Task {
            defer { isKilling = false }
            do {
                try await store.killProcess(identity: identity, signal: signal, on: snapshot.id)
                onKilled("Sent \(signal.rawValue) to PID \(identity.pid)")
                await loadLog()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
