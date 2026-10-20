import AppKit
import SwiftUI

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: alpha)
    }

    /// A color that follows the window's light/dark appearance.
    init(light: UInt32, dark: UInt32) {
        func ns(_ h: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat((h >> 16) & 0xFF) / 255, green: CGFloat((h >> 8) & 0xFF) / 255, blue: CGFloat(h & 0xFF) / 255, alpha: 1)
        }
        self.init(nsColor: NSColor(name: nil) { a in
            a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? ns(dark) : ns(light)
        })
    }
}

/// Aluminum-and-ink palette: a quiet neutral body, hairline structure, and four solid
/// "encoder" colors that code controls by function.
enum Theme {
    // Surfaces
    static let body = Color(light: 0xEDEDEA, dark: 0x141414)     // window
    static let surface = Color(light: 0xFFFFFF, dark: 0x1E1E1E)  // cards, rows
    static let inset = Color(light: 0xE4E4E0, dark: 0x0E0E0E)    // wells, tracks of faders
    static let line = Color(light: 0xD9D9D4, dark: 0x2C2C2C)     // hairlines
    static let hover = Color(light: 0xF6F6F4, dark: 0x242424)

    // Ink
    static let ink = Color(light: 0x111111, dark: 0xF2F2EF)
    static let ink2 = Color(light: 0x6E6E6A, dark: 0x9A9A96)     // secondary
    static let ink3 = Color(light: 0xA6A6A1, dark: 0x5E5E5B)     // tertiary / numbering
    static let onInk = Color(light: 0xFFFFFF, dark: 0x111111)

    // Encoder colors (function coding)
    static let blue = Color(hex: 0x2F5BFF)
    static let green = Color(hex: 0x14A86B)
    static let orange = Color(hex: 0xFF5B1F)
    static let grey = Color(light: 0xB9B9B4, dark: 0x6B6B68)
    static let red = Color(hex: 0xF0383B)

    static let accent = orange

    static let trackColors: [Color] = [
        Color(hex: 0xFF5B1F), Color(hex: 0x2F5BFF), Color(hex: 0x14A86B), Color(hex: 0xFFB800),
        Color(hex: 0xFF5FA2), Color(hex: 0x7C5CFF), Color(hex: 0x10B5C4), Color(hex: 0x8C8C86),
    ]

    static func track(_ i: Int) -> Color { trackColors[((i % 8) + 8) % 8] }

    /// Encoder color for a synth panel section, TE-style: source blue, filter green,
    /// envelopes orange, modulation & voice grey.
    static func sectionColor(_ section: String, isEngine: Bool) -> Color {
        if isEngine { return blue }
        switch section {
        case "Filter": return green
        case "Amp Envelope", "Mod Envelope": return orange
        default: return grey
        }
    }

    // Type: SF Pro throughout; figures are tabular wherever values change.
    static func label(_ size: CGFloat = 11) -> Font { .system(size: size, weight: .medium) }
    static func title(_ size: CGFloat = 13) -> Font { .system(size: size, weight: .semibold) }
    static func value(_ size: CGFloat = 11) -> Font { .system(size: size, weight: .medium).monospacedDigit() }
    static func display(_ size: CGFloat = 30) -> Font { .system(size: size, weight: .light).monospacedDigit() }
}

/// Hairline divider.
struct Hairline: View {
    var vertical = false
    var body: some View {
        Rectangle().fill(Theme.line).frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
    }
}
