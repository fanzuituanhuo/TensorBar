import SwiftUI
import TensorBarCore

/// Creates or edits one GPU Watch rule.
struct WatchRuleEditorSheet: View {
    let store: GPUStore
    let onSave: (GPUWatchRule) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draft: GPUWatchRule
    @State private var watchesAllGPUs: Bool
    private let isNew: Bool

    init(store: GPUStore, rule: GPUWatchRule?, onSave: @escaping (GPUWatchRule) -> Void) {
        self.store = store
        self.onSave = onSave
        let initial = rule ?? GPUWatchRule(kind: .gpuIdle)
        self.isNew = rule == nil
        _draft = State(initialValue: initial)
        _watchesAllGPUs = State(initialValue: initial.gpuIndexes.isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: TBSpacing.lg) {
            VStack(alignment: .leading, spacing: 2) {
                Text(isNew ? "New Watch Rule" : "Edit Watch Rule")
                    .font(TBTypography.sectionTitle)
                    .foregroundStyle(TBColors.textPrimary)
                Text("Choose what to watch and when TensorBar should notify you.")
                    .font(TBTypography.caption)
                    .foregroundStyle(TBColors.textSecondary)
            }

            field("Trigger") {
                Picker("Trigger", selection: $draft.kind) {
                    ForEach(GPUWatchEventKind.allCases, id: \.self) { kind in
                        Text(kind.shortLabel).tag(kind)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                triggerParameters
            }

            field("Host") {
                Picker("Host", selection: $draft.serverID) {
                    Text("All hosts").tag(UUID?.none)
                    Divider()
                    ForEach(store.servers) { server in
                        Text(server.displayName).tag(UUID?.some(server.id))
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 280, alignment: .leading)
            }

            field("GPUs") {
                Toggle("All GPUs on the selected host(s)", isOn: $watchesAllGPUs)
                    .toggleStyle(.checkbox)
                    .font(TBTypography.caption)

                if !watchesAllGPUs {
                    gpuChips
                    if draft.gpuIndexes.isEmpty {
                        Text("Select at least one GPU.")
                            .font(TBTypography.micro)
                            .foregroundStyle(TBColors.warning)
                    }
                }
            }

            field("Debounce") {
                HStack {
                    Text("Condition must hold for")
                        .font(TBTypography.caption)
                        .foregroundStyle(TBColors.textSecondary)
                    Stepper(
                        "\(draft.confirmSamples) consecutive refresh\(draft.confirmSamples == 1 ? "" : "es")",
                        value: $draft.confirmSamples,
                        in: GPUWatchRule.confirmSampleRange
                    )
                    .font(TBTypography.metricSmall)
                    .fixedSize()
                }
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? "Add Rule" : "Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(!watchesAllGPUs && draft.gpuIndexes.isEmpty)
            }
        }
        .padding(TBSpacing.xl)
        .frame(width: 480)
        .background(TBColors.background)
        .onChange(of: draft.serverID) { _, _ in
            let options = Set(gpuOptions)
            draft.gpuIndexes = draft.gpuIndexes.filter(options.contains)
        }
    }

    @ViewBuilder
    private var triggerParameters: some View {
        switch draft.kind {
        case .gpuIdle:
            hint("Fires when a busy GPU becomes Available (VRAM < 10% and utilization < 15%).")
        case .vramFree:
            HStack {
                Text("Free VRAM at least")
                    .font(TBTypography.caption)
                    .foregroundStyle(TBColors.textSecondary)
                Stepper(
                    "\(draft.vramFreeThresholdGiB) GB",
                    value: $draft.vramFreeThresholdGiB,
                    in: GPUWatchRule.vramThresholdRange,
                    step: 2
                )
                .font(TBTypography.metricSmall)
                .fixedSize()
            }
            hint("Tip: about 20 GB suits a 24 GB RTX 4090; about 60 GB suits an 80 GB A100.")
        case .processExit:
            TextField("Command keyword (optional), e.g. train_llm.py", text: $draft.commandKeyword)
                .textFieldStyle(.roundedBorder)
                .font(TBTypography.body)
            hint("Watches processes owned by your SSH login user. Says \"exited\", not \"succeeded\".")
        }
    }

    private var gpuChips: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(64), spacing: 6), count: 6), alignment: .leading, spacing: 6) {
            ForEach(gpuOptions, id: \.self) { index in
                let isOn = draft.gpuIndexes.contains(index)
                Button {
                    var set = Set(draft.gpuIndexes)
                    if isOn { set.remove(index) } else { set.insert(index) }
                    draft.gpuIndexes = set.sorted()
                } label: {
                    Text("GPU \(index)")
                        .font(TBTypography.caption)
                        .foregroundStyle(isOn ? TBColors.textPrimary : TBColors.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(
                            isOn ? TBColors.accent.opacity(0.22) : TBColors.surface,
                            in: RoundedRectangle(cornerRadius: TBSpacing.pillRadius, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: TBSpacing.pillRadius, style: .continuous)
                                .stroke(isOn ? TBColors.accent : TBColors.border, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// GPU indexes of the chosen host, or a generic range covering every known host.
    private var gpuOptions: [Int] {
        if let id = draft.serverID,
           let gpus = store.snapshots.first(where: { $0.id == id })?.gpus,
           !gpus.isEmpty {
            return Array(Set(gpus.map(\.index) + draft.gpuIndexes)).sorted()
        }
        let maxCount = store.snapshots.map(\.gpus.count).max() ?? 0
        return Array(Set(Array(0..<max(8, maxCount)) + draft.gpuIndexes)).sorted()
    }

    private func save() {
        var rule = draft
        if watchesAllGPUs { rule.gpuIndexes = [] }
        // Re-run the initializer so trimming and clamping apply.
        onSave(GPUWatchRule(
            id: rule.id,
            isEnabled: rule.isEnabled,
            kind: rule.kind,
            serverID: rule.serverID,
            gpuIndexes: rule.gpuIndexes,
            vramFreeThresholdGiB: rule.vramFreeThresholdGiB,
            commandKeyword: rule.kind == .processExit ? rule.commandKeyword : "",
            confirmSamples: rule.confirmSamples
        ))
        dismiss()
    }

    private func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased())
                .font(TBTypography.micro)
                .foregroundStyle(TBColors.textTertiary)
            content()
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(TBTypography.micro)
            .foregroundStyle(TBColors.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
