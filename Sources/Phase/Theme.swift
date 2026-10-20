import SwiftUI

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: alpha)
    }
}

/// Instrument-panel palette: anodized graphite surfaces, warm legends, phosphor amber for live values.
enum Theme {
    static let panel = Color(hex: 0x1B2027)
    static let raised = Color(hex: 0x242B34)
    static let well = Color(hex: 0x12161B)
    static let line = Color(hex: 0x323B46)
    static let text = Color(hex: 0xE6E1D6)
    static let dim = Color(hex: 0x8A93A0)
    static let faint = Color(hex: 0x5A636F)
    static let phosphor = Color(hex: 0xFFB547)
    static let danger = Color(hex: 0xE5534B)
    static let ok = Color(hex: 0x7FB069)

    static let trackColors: [Color] = [
        Color(hex: 0xF2C14E), Color(hex: 0x5FB3B3), Color(hex: 0x9C89D9), Color(hex: 0xE86A92),
        Color(hex: 0x7FB069), Color(hex: 0x5B8DEF), Color(hex: 0xF08A4B), Color(hex: 0xC9CBA3),
    ]

    static func track(_ i: Int) -> Color { trackColors[((i % 8) + 8) % 8] }

    /// Engraved panel legend.
    static func legend(_ size: CGFloat = 10) -> Font { .custom("Avenir Next Condensed", size: size).weight(.medium) }
    static func heading(_ size: CGFloat = 12) -> Font { .custom("Avenir Next Condensed", size: size).weight(.semibold) }
    static func readout(_ size: CGFloat = 11) -> Font { .system(size: size, weight: .medium, design: .monospaced) }
}
