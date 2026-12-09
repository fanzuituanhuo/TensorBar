import SwiftUI

enum TBTypography {
    static let windowTitle = Font.system(size: 20, weight: .semibold, design: .default)
    static let sectionTitle = Font.system(size: 13, weight: .semibold, design: .default)
    static let cardTitle = Font.system(size: 13, weight: .medium, design: .default)
    static let body = Font.system(size: 12.5, weight: .regular, design: .default)
    static let label = Font.system(size: 11.5, weight: .medium, design: .default)
    static let caption = Font.system(size: 11, weight: .regular, design: .default)
    static let micro = Font.system(size: 10, weight: .medium, design: .default)

    static let metricLarge = Font.system(size: 22, weight: .semibold, design: .default).monospacedDigit()
    static let metricMedium = Font.system(size: 14, weight: .semibold, design: .default).monospacedDigit()
    static let metricSmall = Font.system(size: 11.5, weight: .medium, design: .default).monospacedDigit()
    static let monoCode = Font.system(size: 11, weight: .regular, design: .monospaced)
}
