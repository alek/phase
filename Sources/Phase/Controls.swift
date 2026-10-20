import PhaseCore
import SwiftUI

/// Maps between a value and a 0...1 control position (log or linear).
struct ValueMapping {
    let min: Double, max: Double, log: Bool

    func norm(_ v: Double) -> Double {
        let c = Swift.min(Swift.max(v, min), max)
        if log && min > 0 { return Foundation.log(c / min) / Foundation.log(max / min) }
        return max > min ? (c - min) / (max - min) : 0
    }

    func value(_ n: Double) -> Double {
        let c = Swift.min(Swift.max(n, 0), 1)
        if log && min > 0 { return min * pow(max / min, c) }
        return min + (max - min) * c
    }
}

func formatValue(_ v: Double, unit: String, integer: Bool = false) -> String {
    if integer { return "\(Int(v.rounded()))\(unit.isEmpty ? "" : " " + unit)" }
    switch unit {
    case "Hz":
        return v >= 1000 ? String(format: "%.1fk", v / 1000) : String(format: v < 10 ? "%.2f" : "%.0f", v)
    case "s":
        return v < 1 ? String(format: "%.0fms", v * 1000) : String(format: "%.2fs", v)
    case "ms": return String(format: "%.0fms", v)
    case "dB": return String(format: "%+.1f", v)
    case "ct", "st", "oct": return String(format: "%+.1f", v)
    case "beats": return String(format: "%.3g b", v)
    default: return abs(v) < 10 ? String(format: "%.2f", v) : String(format: "%.1f", v)
    }
}

/// Machined rotary knob. Drag vertically (hold ⌥ for fine control); double-click resets.
struct Knob: View {
    let label: String
    let value: Double
    let mapping: ValueMapping
    var unit = ""
    var integer = false
    var defaultValue: Double?
    var color = Theme.phosphor
    var size: CGFloat = 34
    var showsLabel = true
    let onChange: (Double) -> Void

    @State private var dragStart: Double?
    @State private var hovering = false

    private let sweep = 270.0

    var body: some View {
        let n = mapping.norm(value)
        let bipolar = mapping.min < 0 && mapping.max > 0
        let zero = bipolar ? mapping.norm(0) : 0
        VStack(spacing: 3) {
            ZStack {
                Circle().fill(Theme.well)
                Arc(from: 0, to: 1, sweep: sweep).stroke(Theme.line, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                Arc(from: min(zero, n), to: max(zero, n), sweep: sweep)
                    .stroke(color, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                Circle()
                    .fill(LinearGradient(colors: [Color(hex: 0x3A434F), Color(hex: 0x262D36)], startPoint: .top, endPoint: .bottom))
                    .padding(6)
                    .shadow(color: .black.opacity(0.5), radius: 1.5, y: 1)
                Capsule().fill(Theme.text)
                    .frame(width: 2, height: size * 0.2)
                    .offset(y: -size * 0.22)
                    .rotationEffect(.degrees(-sweep / 2 + sweep * n))
            }
            .frame(width: size, height: size)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        if dragStart == nil { dragStart = n }
                        let fine = NSEvent.modifierFlags.contains(.option) ? 0.2 : 1
                        var v = mapping.value(dragStart! - g.translation.height / 160 * fine)
                        if integer { v = v.rounded() }
                        onChange(v)
                    }
                    .onEnded { _ in dragStart = nil }
            )
            .simultaneousGesture(TapGesture(count: 2).onEnded { if let d = defaultValue { onChange(d) } })
            .onHover { hovering = $0 }
            if showsLabel {
            Text(dragStart != nil || hovering ? formatValue(value, unit: unit, integer: integer) : label)
                .font(dragStart != nil || hovering ? Theme.readout(9) : Theme.legend(10))
                .foregroundStyle(dragStart != nil || hovering ? Theme.phosphor : Theme.dim)
                .lineLimit(1)
                .frame(width: max(size + 22, 56))
            }
        }
        .help("\(label): \(formatValue(value, unit: unit, integer: integer))")
    }
}

struct Arc: Shape {
    var from: Double
    var to: Double
    var sweep: Double

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let start = 90 + (360 - sweep) / 2
        p.addArc(center: CGPoint(x: rect.midX, y: rect.midY), radius: rect.width / 2 - 2,
                 startAngle: .degrees(start + sweep * from), endAngle: .degrees(start + sweep * to), clockwise: false)
        return p
    }
}

/// A number you edit by dragging horizontally or vertically (e.g. tempo).
struct DragNumber: View {
    let value: Double
    let range: ClosedRange<Double>
    var step = 1.0
    var format = "%.0f"
    var suffix = ""
    let onChange: (Double) -> Void
    @State private var start: Double?

    var body: some View {
        Text(String(format: format, value) + suffix)
            .font(Theme.readout(12))
            .foregroundStyle(Theme.phosphor)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 4).fill(Theme.well))
            .gesture(DragGesture(minimumDistance: 1).onChanged { g in
                if start == nil { start = value }
                let delta = (g.translation.width - g.translation.height) / 4 * step
                onChange(min(max((start! + delta / step).rounded() * step, range.lowerBound), range.upperBound))
            }.onEnded { _ in start = nil })
            .help("Drag to change")
    }
}

struct LevelMeter: View {
    let level: Float
    var vertical = false

    var body: some View {
        GeometryReader { geo in
            let db = 20 * log10(max(Double(level), 1e-5))
            let n = max(0, min(1, (db + 54) / 54))
            let color = db > -1 ? Theme.danger : (db > -9 ? Theme.phosphor : Theme.ok)
            ZStack(alignment: vertical ? .bottom : .leading) {
                Rectangle().fill(Theme.well)
                Rectangle().fill(color.opacity(0.9))
                    .frame(width: vertical ? nil : geo.size.width * n, height: vertical ? geo.size.height * n : nil)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 1.5))
    }
}

/// Small latching button (mute, solo, loop…).
struct LatchButton: View {
    let title: String
    let on: Bool
    var onColor = Theme.phosphor
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Theme.heading(11))
                .frame(minWidth: 20, minHeight: 18)
                .padding(.horizontal, 3)
                .foregroundStyle(on ? Color.black.opacity(0.85) : Theme.dim)
                .background(RoundedRectangle(cornerRadius: 3).fill(on ? onColor : Theme.well))
        }
        .buttonStyle(.plain)
    }
}

/// Titled group on the synth panel.
struct PanelSection<Content: View>: View {
    let title: String
    var accent: Color = Theme.faint
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 1).fill(accent).frame(width: 3, height: 11)
                Text(title).font(Theme.heading(12)).foregroundStyle(Theme.text)
            }
            content
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.raised))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.line, lineWidth: 0.5))
    }
}

/// Compact dropdown styled for the panel.
struct PanelMenu: View {
    let label: String
    let value: String
    let options: [String]
    let onSelect: (String) -> Void

    var body: some View {
        VStack(spacing: 3) {
            Menu {
                ForEach(options, id: \.self) { o in Button(o) { onSelect(o) } }
            } label: {
                Text(value).font(Theme.legend(11)).foregroundStyle(Theme.phosphor).lineLimit(1)
                    .frame(maxWidth: .infinity)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .padding(.horizontal, 6).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 4).fill(Theme.well))
            .frame(width: 86)
            Text(label).font(Theme.legend(10)).foregroundStyle(Theme.dim)
        }
    }
}
