import SwiftUI
import TensorBarCore

struct BackgroundJobsSection: View {
    let jobs: [RemoteJobRecord]
    let snapshot: ServerSnapshot
    let onLaunchNew: () -> Void
    let onViewLog: (RemoteJobRecord) -> Void
    let onRerun: (RemoteJobRecord) -> Void
    let onRetryUnconfirmed: (RemoteJobRecord) -> Void
    let onStop: (RemoteJobRecord) -> Void
    let onRemove: (RemoteJobRecord) -> Void
    let onClearFinished: () -> Void

    private var hasFinishedJobs: Bool {
        jobs.contains { $0.status(in: snapshot).isTerminal }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: TBSpacing.sm) {
                Text("Background Jobs (nohup)")
                    .font(TBTypography.sectionTitle)
                    .foregroundStyle(TBColors.textPrimary)

                Text("\(jobs.count)")
                    .font(TBTypography.caption.monospacedDigit())
                    .foregroundStyle(TBColors.textSecondary)

                Spacer()

                if hasFinishedJobs {
                    Button("Clear Finished") {
                        onClearFinished()
                    }
                    .buttonStyle(.plain)
                    .font(TBTypography.caption)
                    .foregroundStyle(TBColors.textSecondary)
                }

                Button {
                    onLaunchNew()
                } label: {
                    Label("Run Job", systemImage: "play.fill")
                        .font(TBTypography.caption)
                        .foregroundStyle(TBColors.accent)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, TBSpacing.lg)
            .padding(.top, TBSpacing.lg)
            .padding(.bottom, TBSpacing.sm)

            Divider().overlay(TBColors.subtleBorder)

            VStack(spacing: 0) {
                ForEach(Array(jobs.enumerated()), id: \.element.id) { index, job in
                    if index > 0 {
                        Divider().overlay(TBColors.subtleBorder)
                    }
                    jobRow(job)
                }
            }
        }
        .background(
            TBColors.surface,
            in: RoundedRectangle(cornerRadius: TBSpacing.cardRadius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: TBSpacing.cardRadius, style: .continuous)
                .stroke(TBColors.border, lineWidth: 1)
        )
    }

    private func jobRow(_ job: RemoteJobRecord) -> some View {
        let status = job.status(in: snapshot)
        return HStack(spacing: TBSpacing.md) {
            if status == .launching {
                ProgressView().controlSize(.mini)
                    .frame(width: 7, height: 7)
            } else {
                Circle()
                    .fill(statusColor(for: status))
                    .frame(width: 7, height: 7)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(job.name)
                        .font(TBTypography.label)
                        .foregroundStyle(TBColors.textPrimary)
                        .lineLimit(1)

                    if !job.gpuIndexes.isEmpty {
                        Text("GPU \(job.gpuIndexes.map(String.init).joined(separator: ","))")
                            .font(TBTypography.micro.monospacedDigit())
                            .foregroundStyle(TBColors.accent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(TBColors.accent.opacity(0.12), in: Capsule())
                    }
                }

                HStack(spacing: 6) {
                    Text(job.pid.map { "PID \($0)" } ?? "PID pending")
                        .font(TBTypography.monoCode)
                    Text("· \(status.label)")
                        .foregroundStyle(statusTextColor(for: status))
                    Text("· \(QuickSSHLauncher.relativeTimeString(from: job.startedAt))")
                    Text("· \(job.logPath)")
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .font(TBTypography.micro)
                .foregroundStyle(TBColors.textTertiary)

                if status == .unconfirmed, let lastError = job.lastError {
                    Text(lastError)
                        .font(TBTypography.micro)
                        .foregroundStyle(TBColors.warning)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            Spacer(minLength: TBSpacing.sm)

            HStack(spacing: TBSpacing.xs) {
                if status == .unconfirmed {
                    Button {
                        onRetryUnconfirmed(job)
                    } label: {
                        Label("Retry / Sync", systemImage: "arrow.clockwise")
                            .font(TBTypography.caption)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .help("Reuse the same Job ID to recover an already-started process or launch if not started")
                }

                Button {
                    onViewLog(job)
                } label: {
                    Label("Log", systemImage: "doc.text")
                        .font(TBTypography.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                if job.launchState == .confirmed {
                    Button {
                        onRerun(job)
                    } label: {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Re-run as a new job with same settings")
                }

                if job.hasVerifiableIdentity && (status == .running || (status == .unknown && job.groupToken != nil)) {
                    Button(role: .destructive) {
                        onStop(job)
                    } label: {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 10))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help(job.processGroupID != nil ? "Stop or force kill process group" : "Stop process (SIGTERM)")
                } else if status != .launching {
                    Button {
                        onRemove(job)
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(TBColors.textTertiary)
                    .help("Remove from history")
                }
            }
        }
        .padding(.horizontal, TBSpacing.lg)
        .padding(.vertical, TBSpacing.sm)
    }

    private func statusColor(for status: RemoteJobStatus) -> Color {
        switch status {
        case .running, .succeeded:
            return TBColors.available
        case .failed:
            return TBColors.critical
        case .launching, .unconfirmed, .interrupted, .unknown:
            return TBColors.warning
        }
    }

    private func statusTextColor(for status: RemoteJobStatus) -> Color {
        switch status {
        case .succeeded:
            return TBColors.available
        case .failed:
            return TBColors.critical
        case .interrupted, .unconfirmed:
            return TBColors.warning
        default:
            return TBColors.textTertiary
        }
    }
}
