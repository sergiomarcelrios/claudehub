import SwiftUI
import AppKit

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: alpha)
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255,
                  alpha: alpha)
    }
}

/// Design tokens from the approved mockup.
struct Theme {
    let bg, border, divider, text, secondary, tertiary, track, hoverRow: Color
    let green, blue, amber, red, accent: Color
    let needsTint: Color

    static let dark = Theme(
        bg: Color(hex: 0x1E1E20), border: Color(hex: 0x3A3A3D), divider: Color(hex: 0x2C2C2F),
        text: Color(hex: 0xE8E6E1), secondary: Color(hex: 0xA8A6A1), tertiary: Color(hex: 0x8D8B86),
        track: Color(hex: 0x2E2E31), hoverRow: Color(hex: 0x2A2A2D),
        green: Color(hex: 0x6BBF7A), blue: Color(hex: 0x6D9BD1), amber: Color(hex: 0xD9A441),
        red: Color(hex: 0xE0705A), accent: Color(hex: 0xD97757),
        needsTint: Color(hex: 0xE0705A, alpha: 0.10))

    static let light = Theme(
        bg: Color(hex: 0xFBFAF7), border: Color(hex: 0xD9D6CF), divider: Color(hex: 0xE6E3DC),
        text: Color(hex: 0x2B2A27), secondary: Color(hex: 0x6B6963), tertiary: Color(hex: 0x8A877F),
        track: Color(hex: 0xE8E5DE), hoverRow: Color(hex: 0xEFECE5),
        green: Color(hex: 0x3F8A4F), blue: Color(hex: 0x3F74B5), amber: Color(hex: 0xC48A1C),
        red: Color(hex: 0xCF5A44), accent: Color(hex: 0xD97757),
        needsTint: Color(hex: 0xE0705A, alpha: 0.10))

    static func of(_ scheme: ColorScheme) -> Theme { scheme == .dark ? dark : light }

    func color(for state: SessionState) -> Color {
        switch state {
        case .working: return amber
        case .needs_input: return red
        case .done: return green
        case .idle: return tertiary
        }
    }

    /// Color for a "→ P% at this pace" projection.
    func paceColor(_ projected: Double) -> Color {
        if projected > 100 { return red }
        if projected > 85 { return amber }
        return green
    }
}

private struct ThemeKey: EnvironmentKey { static let defaultValue = Theme.dark }
extension EnvironmentValues {
    var theme: Theme {
        get { self[ThemeKey.self] }
        set { self[ThemeKey.self] = newValue }
    }
}

/// Status-bar colors (fixed, from spec).
enum BarColors {
    static let amber = NSColor(hex: 0xD9A441)
    static let red = NSColor(hex: 0xE0705A)
}
