import AppKit
import SwiftUI
import TensorBarCore

enum TBColors {
    // Core surfaces & borders (Dark: #151619 / #202227 / #34373F)
    static let background = adaptive(dark: 0x151619, light: 0xF5F6F8)
    static let surface = adaptive(dark: 0x202227, light: 0xFFFFFF)
    static let surfaceHover = adaptive(dark: 0x262930, light: 0xF0F2F6)
    static let surfaceSelected = adaptive(dark: 0x2A2E38, light: 0xE8EEF9)
    static let border = adaptive(dark: 0x34373F, light: 0xE2E5EC)
    static let subtleBorder = adaptive(dark: 0x2A2D34, light: 0xEBEEF3)

    // Semantic accents (Dark: #91A8ED / #A88CE8 / #64C99B / #E5B873)
    static let accent = adaptive(dark: 0x91A8ED, light: 0x4A66C2)
    static let vram = adaptive(dark: 0xA88CE8, light: 0x7A5BC7)
    static let available = adaptive(dark: 0x64C99B, light: 0x268B5F)
    static let warning = adaptive(dark: 0xE5B873, light: 0xB87E29)
    static let critical = adaptive(dark: 0xDF7A7A, light: 0xC44545)

    // Typography hierarchy
    static let textPrimary = adaptive(dark: 0xECEEF2, light: 0x16181D)
    static let textSecondary = adaptive(dark: 0x9A9FA9, light: 0x5E6470)
    static let textTertiary = adaptive(dark: 0x6D727E, light: 0x8B919E)

    static func availabilityColor(for availability: GPUAvailability) -> Color {
        switch availability {
        case .available: return available
        case .light: return warning
        case .busy: return accent
        case .unknown: return textTertiary
        }
    }

    private static func adaptive(dark: UInt32, light: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return nsColor(hex: isDark ? dark : light)
        })
    }

    private static func nsColor(hex: UInt32) -> NSColor {
        let r = CGFloat((hex >> 16) & 0xFF) / 255.0
        let g = CGFloat((hex >> 8) & 0xFF) / 255.0
        let b = CGFloat(hex & 0xFF) / 255.0
        return NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
    }
}

extension AppTheme {
    var preferredColorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .dark: return .dark
        case .light: return .light
        }
    }
}
