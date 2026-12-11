import SwiftUI
import TensorBarCore

struct LaunchNohupJobSheet: View {
    let store: GPUStore
    let snapshot: ServerSnapshot
    let initialGPUIndexes: Set<Int>?
    let templateJob: RemoteJobRecord?
    let onLaunched: (RemoteJobRecord) -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var isCommandFocused: Bool

    @State private var nameInput: String = ""
    @State private var selectedGPUIndexes: Set<Int> = []
    @State private var workingDirectoryInput: String = ""
    @State private var setupCommandInput: String = ""
    @State private var commandInput: String = ""
    @State private var logPathInput: String = ""
    @State private var isLaunching: Bool = false
    @State private var errorMessage: String?
    @State private var pendingJobID: UUID?
    @State private var isAdvancedExpanded: Bool = false

    private var sortedSelectedGPUs: [GPUInfo] {
        snapshot.gpus
            .filter { selectedGPUIndexes.contains($0.index) }
            .sorted { $0.index < $1.index }
    }

    private var resolvedLogPathPreview: String {
        let trimmed = logPathInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return RemoteJobRequest.defaultLogPath(name: nameInput, command: commandInput.isEmpty ? "job" : commandInput)
    }

    private var canLaunch: Bool {
        !isLaunching && !commandInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: TBSpacing.lg) {
            // Header
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Run Background Job (nohup)")
                        .font(TBTypography.sectionTitle)
                        .foregroundStyle(TBColors.textPrimary)
                    Text("Launch a detached command on \(snapshot.config.displayName) (\(snapshot.config.sshHost)).")
                        .font(TBTypography.caption)
                        .foregroundStyle(TBColors.textSecondary)
                }
                Spacer()
            }

            ScrollView {
                VStack(alignment: .leading, spacing: TBSpacing.md) {
                    // GPU Selection
                    if !snapshot.gpus.isEmpty {
                        VStack(alignment: .leading, spacing: TBSpacing.xs) {
                            HStack {
                                Text("GPUs (CUDA_VISIBLE_DEVICES)")
                                    .font(TBTypography.label)
                                    .foregroundStyle(TBColors.textSecondary)
                                Spacer()
                                if snapshot.freeCount > 0 {
                                    Button("Select Free (\(snapshot.freeCount))") {
                                        selectedGPUIndexes = Set(snapshot.gpus.filter(\.isAvailable).map(\.index))
                                    }
                                    .buttonStyle(.plain)
                                    .font(TBTypography.caption)
                                    .foregroundStyle(TBColors.available)
                                }
                                if !selectedGPUIndexes.isEmpty {
                                    Button("Clear") {
                                        selectedGPUIndexes = []
                                    }
                                    .buttonStyle(.plain)
                                    .font(TBTypography.caption)
                                    .foregroundStyle(TBColors.textTertiary)
                                }
                            }

                            LazyVGrid(
                                columns: [GridItem(.adaptive(minimum: 120, maximum: 180), spacing: TBSpacing.xs)],
                                alignment: .leading,
                                spacing: TBSpacing.xs
                            ) {
                                ForEach(snapshot.gpus) { gpu in
                                    gpuToggleChip(gpu)
                                }
                            }
                        }
                    }

                    // Command (required)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Command")
                            .font(TBTypography.label)
                            .foregroundStyle(TBColors.textSecondary)
                        TextField("e.g. python train.py --epochs 50", text: $commandInput, axis: .vertical)
                            .textFieldStyle(.roundedBorder)
                            .font(TBTypography.monoCode)
                            .lineLimit(2...5)
                            .focused($isCommandFocused)
                    }

                    // Working directory
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Working Directory (optional)")
                            .font(TBTypography.label)
                            .foregroundStyle(TBColors.textSecondary)
                        TextField("e.g. ~/projects/my-exp", text: $workingDirectoryInput)
                            .textFieldStyle(.roundedBorder)
                            .font(TBTypography.monoCode)
                    }

                    // Environment setup (optional)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Environment Setup (optional)")
                            .font(TBTypography.label)
                            .foregroundStyle(TBColors.textSecondary)
                        TextField(
                            "e.g. source ~/miniconda3/etc/profile.d/conda.sh && conda activate pt",
                            text: $setupCommandInput
                        )
                        .textFieldStyle(.roundedBorder)
                        .font(TBTypography.monoCode)
                        Text("Runs before your command in bash (useful for conda/venv activation).")
                            .font(TBTypography.micro)
                            .foregroundStyle(TBColors.textTertiary)
                    }

                    // Advanced options (collapsed by default)
                    DisclosureGroup(isExpanded: $isAdvancedExpanded) {
                        VStack(alignment: .leading, spacing: TBSpacing.md) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Job Label")
                                    .font(TBTypography.label)
                                    .foregroundStyle(TBColors.textSecondary)
                                TextField("Defaults to command", text: $nameInput)
                                    .textFieldStyle(.roundedBorder)
                                    .font(TBTypography.body)
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                Text("Log File Path")
                                    .font(TBTypography.label)
                                    .foregroundStyle(TBColors.textSecondary)
                                TextField(resolvedLogPathPreview, text: $logPathInput)
                                    .textFieldStyle(.roundedBorder)
                                    .font(TBTypography.monoCode)
                                Text("Leave empty to use the default path. Parent directory is created automatically; stdout & stderr are redirected here.")
                                    .font(TBTypography.micro)
                                    .foregroundStyle(TBColors.textTertiary)
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                Text("LAUNCH PREVIEW")
                                    .font(TBTypography.micro)
                                    .foregroundStyle(TBColors.textTertiary)
                                Text(previewText)
                                    .font(TBTypography.monoCode)
                                    .foregroundStyle(TBColors.textSecondary)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(TBSpacing.sm)
                                    .background(
                                        TBColors.surface,
                                        in: RoundedRectangle(cornerRadius: TBSpacing.controlRadius, style: .continuous)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: TBSpacing.controlRadius, style: .continuous)
                                            .stroke(TBColors.border, lineWidth: 1)
                                    )
                            }
                        }
                        .padding(.top, TBSpacing.sm)
                    } label: {
                        Text("Advanced options")
                            .font(TBTypography.label)
                            .foregroundStyle(TBColors.textSecondary)
                    }

                    if let errorMessage {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: TBSpacing.xs) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(TBColors.critical)
                                Text(errorMessage)
                                    .font(TBTypography.caption)
                                    .foregroundStyle(TBColors.critical)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if pendingJobID != nil {
                                Text("Job ID was saved before SSH. Clicking Retry / Sync reuses the same ID so it recovers the existing process if already started instead of launching a duplicate.")
                                    .font(TBTypography.micro)
                                    .foregroundStyle(TBColors.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(TBSpacing.sm)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            TBColors.critical.opacity(0.10),
                            in: RoundedRectangle(cornerRadius: TBSpacing.controlRadius, style: .continuous)
                        )
                    }
                }
            }

            Divider().overlay(TBColors.subtleBorder)

            // Footer buttons
            HStack {
                if isLaunching {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Launching via SSH…")
                            .font(TBTypography.caption)
                            .foregroundStyle(TBColors.textSecondary)
                    }
                }
                Spacer()
                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .disabled(isLaunching)

                Button {
                    launch()
                } label: {
                    Label(
                        pendingJobID == nil ? "Run in Background" : "Retry / Sync",
                        systemImage: pendingJobID == nil ? "play.fill" : "arrow.clockwise"
                    )
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!canLaunch)
            }
        }
        .padding(TBSpacing.xl)
        .frame(width: 640)
        .frame(minHeight: 460, maxHeight: 620)
        .onAppear {
            prefill()
            isCommandFocused = true
        }
    }

    private func gpuToggleChip(_ gpu: GPUInfo) -> some View {
        let isSelected = selectedGPUIndexes.contains(gpu.index)
        return Button {
            if isSelected {
                selectedGPUIndexes.remove(gpu.index)
            } else {
                selectedGPUIndexes.insert(gpu.index)
            }
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(snapshot.isStale ? TBColors.textTertiary : TBColors.availabilityColor(for: gpu.availability))
                    .frame(width: 6, height: 6)
                Text("GPU \(gpu.index)")
                    .font(TBTypography.label)
                    .foregroundStyle(isSelected ? TBColors.textPrimary : TBColors.textSecondary)
                Spacer(minLength: 0)
                if let free = gpu.memoryFreeGiB {
                    Text(String(format: "%.0fG", free))
                        .font(TBTypography.micro.monospacedDigit())
                        .foregroundStyle(TBColors.textTertiary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                isSelected ? TBColors.accent.opacity(0.16) : TBColors.surface,
                in: RoundedRectangle(cornerRadius: TBSpacing.controlRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: TBSpacing.controlRadius, style: .continuous)
                    .stroke(isSelected ? TBColors.accent : TBColors.border, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isLaunching)
    }

    private var previewText: String {
        var parts: [String] = []
        let wd = workingDirectoryInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !wd.isEmpty {
            parts.append("cd \(wd)")
        }
        let env = setupCommandInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !env.isEmpty {
            parts.append(env)
        }
        var cmdPart = ""
        if !sortedSelectedGPUs.isEmpty {
            let ids = sortedSelectedGPUs.map { String($0.index) }.joined(separator: ",")
            cmdPart += "CUDA_VISIBLE_DEVICES=\(ids) "
        }
        let cmd = commandInput.trimmingCharacters(in: .whitespacesAndNewlines)
        cmdPart += "nohup \(cmd.isEmpty ? "<command>" : cmd) >> \(resolvedLogPathPreview) 2>&1 &"
        parts.append(cmdPart)
        return parts.joined(separator: " && ")
    }

    private func prefill() {
        if let templateJob {
            nameInput = templateJob.name
            workingDirectoryInput = templateJob.workingDirectory
            setupCommandInput = templateJob.setupCommand
            commandInput = templateJob.command
            let validIndexes = Set(snapshot.gpus.map(\.index))
            selectedGPUIndexes = Set(templateJob.gpuIndexes).intersection(validIndexes)
            return
        }

        let defaults = store.latestJobDefaults(for: snapshot.id)
        workingDirectoryInput = defaults.workingDirectory
        setupCommandInput = defaults.setupCommand

        if let initialGPUIndexes {
            selectedGPUIndexes = initialGPUIndexes
        } else {
            let freeIndexes = snapshot.gpus.filter(\.isAvailable).map(\.index)
            if !freeIndexes.isEmpty {
                selectedGPUIndexes = Set(freeIndexes)
            }
        }
    }

    private func launch() {
        guard canLaunch else { return }
        errorMessage = nil
        isLaunching = true

        if let existingJobID = pendingJobID {
            Task {
                do {
                    let record = try await store.retryLaunchJob(id: existingJobID)
                    isLaunching = false
                    pendingJobID = nil
                    onLaunched(record)
                    dismiss()
                } catch {
                    handleLaunchFailure(error)
                }
            }
            return
        }

        let jobID = UUID()
        pendingJobID = jobID
        let gpus = sortedSelectedGPUs
        let request = RemoteJobRequest(
            jobID: jobID,
            name: nameInput,
            gpuIdentifiers: gpus.map(\.cudaDeviceIdentifier),
            gpuIndexes: gpus.map(\.index),
            workingDirectory: workingDirectoryInput,
            setupCommand: setupCommandInput,
            command: commandInput,
            logPath: logPathInput
        )

        Task {
            do {
                let record = try await store.launchNohupJob(request, on: snapshot.id)
                isLaunching = false
                pendingJobID = nil
                onLaunched(record)
                dismiss()
            } catch {
                handleLaunchFailure(error)
            }
        }
    }

    private func handleLaunchFailure(_ error: Error) {
        isLaunching = false
        if let remoteError = error as? RemoteActionError, remoteError.isDefinitePreLaunchFailure {
            pendingJobID = nil
        }
        if let remoteError = error as? RemoteActionError, case .logFileUnavailable = remoteError {
            isAdvancedExpanded = true
        }
        errorMessage = error.localizedDescription
    }
}
