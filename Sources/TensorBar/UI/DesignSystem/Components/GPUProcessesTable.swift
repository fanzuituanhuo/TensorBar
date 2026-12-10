import SwiftUI
import TensorBarCore

struct GPUProcessesTable: View {
    let processes: [GPUProcessInfo]
    var processQueryStatus: GPUProcessQueryStatus = .available
    var gpus: [GPUInfo] = []
    let selectedGPUIndex: Int?
    var isStale: Bool = false
    let onSelectGPU: (Int) -> Void

    @State private var hoveredProcessID: String?
    @State private var filterToSelectedGPU = false
    @State private var isExpanded = false

    private static let collapsedLimit = 8

    private var visibleProcesses: [GPUProcessInfo] {
        guard filterToSelectedGPU, let idx = selectedGPUIndex else { return processes }
        return processes.filter { $0.gpuIndex == idx }
    }

    private var shownProcesses: [GPUProcessInfo] {
        let all = visibleProcesses
        if isExpanded || all.count <= Self.collapsedLimit { return all }
        return Array(all.prefix(Self.collapsedLimit))
    }

    private func totalMiB(for process: GPUProcessInfo) -> Int? {
        guard let idx = process.gpuIndex else { return nil }
        return gpus.first(where: { $0.index == idx })?.memoryTotalMiB
    }

    private func userColor(_ name: String) -> Color {
        var hash: UInt32 = 5381
        for b in name.utf8 { hash = hash &* 33 &+ UInt32(b) }
        return Color(hue: Double(hash % 360) / 360.0, saturation: 0.55, brightness: 0.85)
    }

    /// Fits the 460 pt content column after the detail view's 24 pt side insets.
    private enum Columns {
        static let gpu: CGFloat = 40
        static let userMin: CGFloat = 56
        static let pid: CGFloat = 64
        static let processMin: CGFloat = 64
        static let vram: CGFloat = 72
        static let spacing = TBSpacing.sm
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Card header
            HStack(alignment: .firstTextBaseline, spacing: TBSpacing.sm) {
                Text("GPU Processes")
                    .font(TBTypography.sectionTitle)
                    .foregroundStyle(TBColors.textPrimary)

                Spacer()

                if let idx = selectedGPUIndex, processQueryStatus == .available, !processes.isEmpty {
                    Button {
                        filterToSelectedGPU.toggle()
                        isExpanded = false
                    } label: {
                        Text(filterToSelectedGPU ? "GPU \(idx) only" : "All GPUs")
                            .font(TBTypography.micro)
                            .foregroundStyle(filterToSelectedGPU ? TBColors.accent : TBColors.textSecondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(
                                Capsule().fill(filterToSelectedGPU ? TBColors.accent.opacity(0.14) : TBColors.surfaceHover)
                            )
                    }
                    .buttonStyle(.plain)
                    .help("Toggle filtering to the selected GPU")
                    .onHover { inside in
                        if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
                    }
                }

                Text(processCountLabel)
                    .font(TBTypography.caption)
                    .foregroundStyle(TBColors.textSecondary)
            }
            .padding(.horizontal, TBSpacing.lg)
            .padding(.top, TBSpacing.lg)
            .padding(.bottom, TBSpacing.md)

            if processQueryStatus == .unavailable {
                // The query failed or timed out: an empty list here is unknown,
                // not evidence that nothing is running.
                Text("Process data unavailable")
                    .font(TBTypography.caption)
                    .foregroundStyle(TBColors.textTertiary)
                    .padding(.horizontal, TBSpacing.lg)
                    .padding(.bottom, TBSpacing.lg)
            } else if visibleProcesses.isEmpty {
                Text(filterToSelectedGPU ? "No processes on this GPU" : "No active compute processes")
                    .font(TBTypography.caption)
                    .foregroundStyle(TBColors.textTertiary)
                    .padding(.horizontal, TBSpacing.lg)
                    .padding(.bottom, TBSpacing.lg)
            } else {
                // Table header row
                HStack(spacing: Columns.spacing) {
                    Text("GPU")
                        .frame(width: Columns.gpu, alignment: .leading)
                    Text("User")
                        .frame(minWidth: Columns.userMin, maxWidth: .infinity, alignment: .leading)
                    Text("PID")
                        .frame(width: Columns.pid, alignment: .leading)
                    Text("Process")
                        .frame(minWidth: Columns.processMin, maxWidth: .infinity, alignment: .leading)
                    Text("VRAM")
                        .frame(width: Columns.vram, alignment: .trailing)
                }
                .font(TBTypography.micro)
                .textCase(.uppercase)
                .tracking(0.6)
                .foregroundStyle(TBColors.textTertiary)
                .padding(.horizontal, TBSpacing.lg)
                .padding(.bottom, TBSpacing.sm)

                Rectangle()
                    .fill(TBColors.subtleBorder)
                    .frame(height: 1)
                    .padding(.horizontal, TBSpacing.lg)

                // Process rows
                VStack(spacing: 0) {
                    let rows = shownProcesses
                    ForEach(Array(rows.enumerated()), id: \.element.id) { idx, process in
                        processRow(process, repeatsUser: idx > 0 && rows[idx - 1].username == process.username && process.username != nil)

                        if idx < rows.count - 1 {
                            Rectangle()
                                .fill(TBColors.subtleBorder.opacity(0.75))
                                .frame(height: 1)
                                .padding(.horizontal, TBSpacing.lg)
                        }
                    }
                }
                .padding(.bottom, visibleProcesses.count > Self.collapsedLimit ? 0 : TBSpacing.sm)

                if visibleProcesses.count > Self.collapsedLimit {
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) { isExpanded.toggle() }
                    } label: {
                        Text(isExpanded ? "Show less" : "Show \(visibleProcesses.count - Self.collapsedLimit) more")
                            .font(TBTypography.caption)
                            .foregroundStyle(TBColors.accent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: TBSpacing.cardRadius, style: .continuous)
                .fill(TBColors.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: TBSpacing.cardRadius, style: .continuous)
                .stroke(TBColors.border, lineWidth: 1)
        )
        .frame(maxWidth: .infinity, alignment: .leading)
        .opacity(isStale ? 0.65 : 1.0)
    }

    private func processRow(_ process: GPUProcessInfo, repeatsUser: Bool) -> some View {
        let isHovered = hoveredProcessID == process.id
        let isSelectedGPU = selectedGPUIndex != nil && process.gpuIndex == selectedGPUIndex

        return Button {
            if let gpuIndex = process.gpuIndex {
                onSelectGPU(gpuIndex)
            }
        } label: {
            HStack(spacing: Columns.spacing) {
                Text(process.gpuIndex.map(String.init) ?? "—")
                    .font(TBTypography.metricSmall)
                    .foregroundStyle(process.gpuIndex != nil ? TBColors.accent : TBColors.textTertiary)
                    .frame(width: Columns.gpu, alignment: .leading)

                HStack(spacing: 6) {
                    Circle()
                        .fill(process.username.map(userColor) ?? TBColors.textTertiary)
                        .frame(width: 6, height: 6)
                    Text(process.username ?? "—")
                        .font(TBTypography.body)
                        .foregroundStyle(process.username == nil ? TBColors.textTertiary
                                         : (repeatsUser ? TBColors.textSecondary : TBColors.textPrimary))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .opacity(repeatsUser ? 0.6 : 1)
                .frame(minWidth: Columns.userMin, maxWidth: .infinity, alignment: .leading)

                Text("\(process.pid)")
                    .font(TBTypography.metricSmall)
                    .foregroundStyle(TBColors.textSecondary)
                    .lineLimit(1)
                    .frame(width: Columns.pid, alignment: .leading)

                Text(process.shortProcessName)
                    .font(TBTypography.body)
                    .foregroundStyle(TBColors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(process.processName)
                    .frame(minWidth: Columns.processMin, maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .trailing, spacing: 3) {
                    Text(formatVRAM(process))
                        .font(TBTypography.metricSmall)
                        .foregroundStyle(process.usedMemoryMiB != nil ? TBColors.textPrimary : TBColors.textTertiary)
                        .lineLimit(1)
                    if let used = process.usedMemoryMiB, let total = totalMiB(for: process), total > 0 {
                        let fraction = min(max(Double(used) / Double(total), 0), 1)
                        Capsule()
                            .fill(TBColors.subtleBorder)
                            .frame(width: Columns.vram, height: 3)
                            .overlay(alignment: .leading) {
                                Capsule()
                                    .fill(TBColors.accent)
                                    .frame(width: max(3, Columns.vram * fraction), height: 3)
                            }
                    }
                }
                .frame(width: Columns.vram, alignment: .trailing)
            }
            .padding(.horizontal, TBSpacing.lg)
            .padding(.vertical, 10)
            .background(rowBackground(isHovered: isHovered, isSelectedGPU: isSelectedGPU))
            .overlay(alignment: .leading) {
                if isSelectedGPU {
                    Rectangle().fill(TBColors.accent).frame(width: 2)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(process.gpuIndex == nil)
        .onHover { hovering in
            hoveredProcessID = hovering ? process.id : (hoveredProcessID == process.id ? nil : hoveredProcessID)
            if process.gpuIndex != nil {
                if hovering { NSCursor.pointingHand.push() } else { NSCursor.pop() }
            }
        }
    }

    private func rowBackground(isHovered: Bool, isSelectedGPU: Bool) -> Color {
        if isHovered { return TBColors.surfaceHover }
        if isSelectedGPU { return TBColors.surfaceSelected.opacity(0.7) }
        return .clear
    }

    private var processCountLabel: String {
        guard processQueryStatus == .available else { return "—" }
        let n = visibleProcesses.count
        return n == 1 ? "1 compute process" : "\(n) compute processes"
    }

    private func formatVRAM(_ process: GPUProcessInfo) -> String {
        guard let mib = process.usedMemoryMiB else { return "—" }
        if mib >= 1024 {
            return String(format: "%.1f GB", Double(mib) / 1024.0)
        }
        return "\(mib) MB"
    }
}
