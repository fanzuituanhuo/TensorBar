import SwiftUI
import TensorBarCore

enum GPUProcessFilter: String, CaseIterable, Identifiable {
    case all = "All Processes"
    case mine = "My Processes"
    case selectedGPU = "Selected GPU"
    var id: String { rawValue }
}

struct GPUProcessesTable: View {
    let processes: [GPUProcessInfo]
    var processQueryStatus: GPUProcessQueryStatus = .available
    var gpus: [GPUInfo] = []
    let selectedGPUIndex: Int?
    var selectedProcessID: String?
    var isStale: Bool = false
    let onSelectProcess: (GPUProcessInfo) -> Void

    @State private var hoveredProcessID: String?
    @State private var filter: GPUProcessFilter = .all
    @State private var isExpanded = false

    private static let collapsedLimit = 8

    /// "My Processes" needs the login user to be known for at least one process.
    private var canFilterMine: Bool {
        processes.contains { $0.isOwnedByLoginUser != nil }
    }

    private var visibleProcesses: [GPUProcessInfo] {
        switch filter {
        case .all:
            return processes
        case .mine:
            return processes.filter { $0.isOwnedByLoginUser == true }
        case .selectedGPU:
            guard let idx = selectedGPUIndex else { return [] }
            return processes.filter { $0.gpuIndex == idx }
        }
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

    private enum Columns {
        static let gpu: CGFloat = 36
        static let elapsed: CGFloat = 64
        static let vram: CGFloat = 72
        static let commandMin: CGFloat = 96
        static let spacing = TBSpacing.sm
    }

    private func tab(_ item: GPUProcessFilter) -> some View {
        let isOn = filter == item
        let disabled = (item == .mine && !canFilterMine) || (item == .selectedGPU && selectedGPUIndex == nil)
        return Button {
            filter = item
            isExpanded = false
        } label: {
            Text(item.rawValue)
                .font(TBTypography.caption)
                .foregroundStyle(isOn ? TBColors.textPrimary : TBColors.textSecondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Capsule().fill(isOn ? TBColors.surfaceSelected : .clear))
                .overlay(Capsule().stroke(isOn ? TBColors.accent.opacity(0.6) : .clear, lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.4 : 1)
        .help(disabled && item == .mine ? "Login user could not be determined on this host" : item.rawValue)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: TBSpacing.sm) {
                Text("GPU Processes")
                    .font(TBTypography.sectionTitle)
                    .foregroundStyle(TBColors.textPrimary)
                Spacer()
                Text(processCountLabel)
                    .font(TBTypography.caption)
                    .foregroundStyle(TBColors.textSecondary)
            }
            .padding(.horizontal, TBSpacing.lg)
            .padding(.top, TBSpacing.lg)
            .padding(.bottom, TBSpacing.sm)

            if processQueryStatus == .available, !processes.isEmpty {
                HStack(spacing: 4) {
                    ForEach(GPUProcessFilter.allCases) { tab($0) }
                }
                .padding(.horizontal, TBSpacing.md)
                .padding(.bottom, TBSpacing.sm)
            }

            if processQueryStatus == .unavailable {
                Text("Process data unavailable")
                    .font(TBTypography.caption)
                    .foregroundStyle(TBColors.textTertiary)
                    .padding(.horizontal, TBSpacing.lg)
                    .padding(.bottom, TBSpacing.lg)
            } else if visibleProcesses.isEmpty {
                Text(emptyLabel)
                    .font(TBTypography.caption)
                    .foregroundStyle(TBColors.textTertiary)
                    .padding(.horizontal, TBSpacing.lg)
                    .padding(.bottom, TBSpacing.lg)
            } else {
                HStack(spacing: Columns.spacing) {
                    Text("GPU")
                        .frame(width: Columns.gpu, alignment: .leading)
                    Text("Command")
                        .frame(minWidth: Columns.commandMin, maxWidth: .infinity, alignment: .leading)
                    Text("Elapsed")
                        .frame(width: Columns.elapsed, alignment: .leading)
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

                VStack(spacing: 0) {
                    let rows = shownProcesses
                    ForEach(Array(rows.enumerated()), id: \.element.id) { idx, process in
                        processRow(process)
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
        .onChange(of: canFilterMine) { _, ok in
            if !ok, filter == .mine { filter = .all }
        }
    }

    private var emptyLabel: String {
        switch filter {
        case .all: return "No active compute processes"
        case .mine: return "You have no processes on this host"
        case .selectedGPU: return "No processes on this GPU"
        }
    }

    private func processRow(_ process: GPUProcessInfo) -> some View {
        let isHovered = hoveredProcessID == process.id
        let isSelected = selectedProcessID == process.id
        let isSelectedGPU = selectedGPUIndex != nil && process.gpuIndex == selectedGPUIndex

        return Button {
            onSelectProcess(process)
        } label: {
            HStack(spacing: Columns.spacing) {
                Text(process.gpuIndex.map(String.init) ?? "—")
                    .font(TBTypography.metricSmall)
                    .foregroundStyle(process.gpuIndex != nil ? TBColors.accent : TBColors.textTertiary)
                    .frame(width: Columns.gpu, alignment: .leading)

                VStack(alignment: .leading, spacing: 2) {
                    Text(process.displayName)
                        .font(TBTypography.body)
                        .foregroundStyle(TBColors.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    HStack(spacing: 5) {
                        if let user = process.username {
                            Circle()
                                .fill(process.isOwnedByLoginUser == true ? TBColors.accent : userColor(user))
                                .frame(width: 6, height: 6)
                        }
                        Text(subtitle(for: process))
                            .font(TBTypography.micro)
                            .foregroundStyle(TBColors.textTertiary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if process.isOwnedByLoginUser == true {
                            Text("You")
                                .font(TBTypography.micro)
                                .foregroundStyle(TBColors.accent)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(TBColors.accent.opacity(0.14), in: Capsule())
                        }
                    }
                }
                .help(process.command ?? process.processName)
                .frame(minWidth: Columns.commandMin, maxWidth: .infinity, alignment: .leading)

                Text(process.elapsedLabel ?? "—")
                    .font(TBTypography.metricSmall)
                    .foregroundStyle(process.elapsedLabel != nil ? TBColors.textSecondary : TBColors.textTertiary)
                    .lineLimit(1)
                    .frame(width: Columns.elapsed, alignment: .leading)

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
            .background(rowBackground(isHovered: isHovered, isSelected: isSelected, isSelectedGPU: isSelectedGPU))
            .overlay(alignment: .leading) {
                if isSelected {
                    Rectangle().fill(TBColors.accent).frame(width: 2)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredProcessID = hovering ? process.id : (hoveredProcessID == process.id ? nil : hoveredProcessID)
            if hovering { NSCursor.pointingHand.push() } else { NSCursor.pop() }
        }
    }

    private func userColor(_ name: String) -> Color {
        var hash: UInt32 = 5381
        for b in name.utf8 { hash = hash &* 33 &+ UInt32(b) }
        return Color(hue: Double(hash % 360) / 360.0, saturation: 0.55, brightness: 0.85)
    }

    private func subtitle(for process: GPUProcessInfo) -> String {
        if let user = process.username { return "PID \(process.pid) · \(user)" }
        return "PID \(process.pid)"
    }

    private func rowBackground(isHovered: Bool, isSelected: Bool, isSelectedGPU: Bool) -> Color {
        if isHovered { return TBColors.surfaceHover }
        if isSelected { return TBColors.surfaceSelected }
        if isSelectedGPU { return TBColors.surfaceSelected.opacity(0.35) }
        return .clear
    }

    private var processCountLabel: String {
        guard processQueryStatus == .available else { return "—" }
        let n = visibleProcesses.count
        let total = processes.count
        if n != total { return "\(n) of \(total) processes" }
        return n == 1 ? "1 process" : "\(n) processes"
    }

    private func formatVRAM(_ process: GPUProcessInfo) -> String {
        guard let mib = process.usedMemoryMiB else { return "—" }
        if mib >= 1024 {
            return String(format: "%.1f GB", Double(mib) / 1024.0)
        }
        return "\(mib) MB"
    }
}
