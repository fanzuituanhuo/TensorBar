import SwiftUI
import TensorBarCore

extension GPUWatchEventKind {
    var label: String {
        switch self {
        case .gpuIdle: return "GPU becomes idle"
        case .vramFree: return "Free VRAM reaches"
        case .processExit: return "My process exits"
        }
    }

    var shortLabel: String {
        switch self {
        case .gpuIdle: return "GPU idle"
        case .vramFree: return "VRAM free"
        case .processExit: return "Process exit"
        }
    }

    var iconName: String {
        switch self {
        case .gpuIdle: return "checkmark.circle"
        case .vramFree: return "memorychip"
        case .processExit: return "flag.checkered"
        }
    }

    var tint: Color {
        switch self {
        case .gpuIdle: return TBColors.available
        case .vramFree: return TBColors.vram
        case .processExit: return TBColors.accent
        }
    }
}

extension GPUWatchRule {
    var triggerSummary: String {
        switch kind {
        case .gpuIdle:
            return "GPU becomes idle"
        case .vramFree:
            return "Free VRAM ≥ \(vramFreeThresholdGiB) GB"
        case .processExit:
            return commandKeyword.isEmpty ? "My process exits" : "My process matching “\(commandKeyword)” exits"
        }
    }

    /// `serverName` is nil when the rule targets a host that is no longer configured.
    func scopeSummary(serverName: String?) -> String {
        let host = serverID == nil ? "All hosts" : (serverName ?? "Removed host")
        let gpus = gpuIndexes.isEmpty ? "all GPUs" : "GPU \(GPUWatchRule.formatIndexes(gpuIndexes))"
        let confirm = confirmSamples == 1 ? "fires on 1st refresh" : "\(confirmSamples) refreshes to confirm"
        return "\(host) · \(gpus) · \(confirm)"
    }
}

extension GPUWatchQuietHours {
    static func label(forMinute minute: Int) -> String {
        String(format: "%02d:%02d", minute / 60, minute % 60)
    }

    var rangeLabel: String {
        "\(Self.label(forMinute: startMinute))–\(Self.label(forMinute: endMinute))"
    }
}
