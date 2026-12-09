import SwiftUI

enum TBStatusTone {
    case online
    case warning
    case offline
    case loading

    var color: Color {
        switch self {
        case .online: return TBColors.available
        case .warning: return TBColors.warning
        case .offline: return TBColors.critical
        case .loading: return TBColors.accent
        }
    }
}

struct StatusIndicator: View {
    let tone: TBStatusTone
    let label: String?
    var compact: Bool = false

    init(tone: TBStatusTone, label: String? = nil, compact: Bool = false) {
        self.tone = tone
        self.label = label
        self.compact = compact
    }

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(tone.color)
                .frame(width: compact ? 6 : 7, height: compact ? 6 : 7)

            if let label {
                Text(label)
                    .font(compact ? TBTypography.caption : TBTypography.label)
                    .foregroundStyle(TBColors.textSecondary)
            }
        }
    }
}
