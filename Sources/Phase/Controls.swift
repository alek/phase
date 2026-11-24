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
        return v >= 1000 ? String(format: "%.1f kHz", v / 1000) : String(format: v < 10 ? "%.2f Hz" : "%.0f Hz", v)
    case "s":
        return v < 1 ? String(format: "%.0f ms", v * 1000) : String(format: "%.2f s", v)
    case "ms": return String(format: "%.0f ms", v)
    case "dB": return String(format: "%+.1f dB", v)
    case "ct", "st", "oct": return String(format: "%+.1f %@", v, unit)
    case "beats": return String(format: "%.3g beats", v)
    default: return abs(v) < 10 ? String(format: "%.2f", v) : String(format: "%.1f", v)
    }
}

/// Encoder: a solid colored disk with a white indicator, ringed by a thin value arc.
/// Drag vertically (⌥ for fine control); double-click resets.
struct Knob: View {
    let label: String
    let value: Double
    let mapping: ValueMapping
    var unit = ""
    var integer = false
    var defaultValue: Double?
    var color = Theme.blue
    var size: CGFloat = 32
    var showsLabel = true
    let onChange: (Double) -> Void

    @State private var dragStart: Double?
    @State private var hovering = false

    private let sweep = 280.0

    var body: some View {
        let n = mapping.norm(value)
        let bipolar = mapping.min < 0 && mapping.max > 0
        let zero = bipolar ? mapping.norm(0) : 0
        let active = dragStart != nil || hovering
        VStack(spacing: 5) {
            ZStack {
                Arc(from: 0, to: 1, sweep: sweep).stroke(Theme.inset, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                Arc(from: min(zero, n), to: max(zero, n), sweep: sweep)
                    .stroke(Theme.ink, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                Circle().fill(color).padding(size * 0.17)
                Capsule().fill(Color.white)
                    .frame(width: 2.5, height: size * 0.2)
                    .offset(y: -size * 0.19)
                    .rotationEffect(.degrees(-sweep / 2 + sweep * n))
            }
            .frame(width: size, height: size)
            .scaleEffect(dragStart != nil ? 1.06 : 1)
            .animation(.snappy(duration: 0.15), value: dragStart != nil)
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        if dragStart == nil { dragStart = n }
                        let fine = NSEvent.modifierFlags.contains(.option) ? 0.2 : 1
                        var v = mapping.value(dragStart! - g.translation.height / 180 * fine)
                        if integer { v = v.rounded() }
                        onChange(v)
                    }
                    .onEnded { _ in dragStart = nil }
            )
            .simultaneousGesture(TapGesture(count: 2).onEnded { if let d = defaultValue { onChange(d) } })
            .onHover { hovering = $0 }
            if showsLabel {
                Text(active ? formatValue(value, unit: unit, integer: integer) : label.lowercased())
                    .font(active ? Theme.value(10) : Theme.label(10))
                    .foregroundStyle(active ? Theme.ink : Theme.ink2)
                    .lineLimit(1)
                    .frame(width: max(size + 24, 58))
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
        p.addArc(center: CGPoint(x: rect.midX, y: rect.midY), radius: rect.width / 2 - 1.5,
                 startAngle: .degrees(start + sweep * from), endAngle: .degrees(start + sweep * to), clockwise: false)
        return p
    }
}

/// Flat horizontal fader: thin inset track with an ink fill and a round thumb.
struct BarFader: View {
    let value: Double
    let mapping: ValueMapping
    var defaultValue: Double?
    var bipolar = false
    var color: Color = Theme.ink
    var height: CGFloat = 16
    let onChange: (Double) -> Void
    @State private var dragging = false

    var body: some View {
        GeometryReader { geo in
            let n = mapping.norm(value)
            let zero = bipolar ? mapping.norm(0) : 0
            let w = geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.inset).frame(height: 4)
                Capsule().fill(color)
                    .frame(width: max(4, abs(n - zero) * w), height: 4)
                    .offset(x: min(n, zero) * w)
                Circle().fill(Theme.surface)
                    .overlay(Circle().stroke(Theme.ink, lineWidth: 1.5))
                    .frame(width: dragging ? 12 : 10, height: dragging ? 12 : 10)
                    .offset(x: n * (w - 10))
            }
            .frame(height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in dragging = true; onChange(mapping.value(g.location.x / w)) }
                .onEnded { _ in dragging = false })
            .simultaneousGesture(TapGesture(count: 2).onEnded { if let d = defaultValue { onChange(d) } })
        }
        .frame(height: height)
    }
}

/// A number you edit by dragging (e.g. tempo).
struct DragNumber: View {
    let value: Double
    let range: ClosedRange<Double>
    var step = 1.0
    var format = "%.0f"
    var font = Theme.value(13)
    let onChange: (Double) -> Void
    @State private var start: Double?

    var body: some View {
        Text(String(format: format, value))
            .font(font)
            .foregroundStyle(start != nil ? Theme.accent : Theme.ink)
            // An AppKit surface takes the drag: in the hidden title bar a SwiftUI drag also moves the window.
            .overlay(DragSurface { phase, dx, dy in
                switch phase {
                case .began: start = value
                case .changed:
                    guard let start else { return }
                    let delta = (dx - dy) / 4 * step
                    onChange(min(max((start + delta / step).rounded() * step, range.lowerBound), range.upperBound))
                case .ended: start = nil
                }
            })
            .help("Drag to change")
    }
}

/// Reports mouse drags (in points from where the drag started, y down) without ever moving the window.
private struct DragSurface: NSViewRepresentable {
    enum Phase { case began, changed, ended }
    let onDrag: (Phase, CGFloat, CGFloat) -> Void

    func makeNSView(context: Context) -> SurfaceView { SurfaceView() }
    func updateNSView(_ view: SurfaceView, context: Context) { view.onDrag = onDrag }

    final class SurfaceView: NSView {
        var onDrag: ((Phase, CGFloat, CGFloat) -> Void)?
        private var origin: NSPoint?

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeUpDown) }

        override func mouseDown(with event: NSEvent) {
            origin = NSEvent.mouseLocation
            onDrag?(.began, 0, 0)
        }
        override func mouseDragged(with event: NSEvent) {
            guard let origin else { return }
            let p = NSEvent.mouseLocation
            onDrag?(.changed, p.x - origin.x, origin.y - p.y)
        }
        override func mouseUp(with event: NSEvent) {
            origin = nil
            onDrag?(.ended, 0, 0)
        }
    }
}

struct LevelMeter: View {
    let level: Float
    var vertical = false

    var body: some View {
        GeometryReader { geo in
            let db = 20 * log10(max(Double(level), 1e-5))
            let n = max(0, min(1, (db + 54) / 54))
            let color = db > -1 ? Theme.red : (db > -9 ? Theme.orange : Theme.green)
            ZStack(alignment: vertical ? .bottom : .leading) {
                Capsule().fill(Theme.inset)
                Capsule().fill(color)
                    .frame(width: vertical ? nil : geo.size.width * n, height: vertical ? geo.size.height * n : nil)
            }
        }
    }
}

/// Small round latching toggle (mute, solo).
struct RoundToggle: View {
    let title: String
    let on: Bool
    var onColor = Theme.ink
    var onText = Theme.onInk
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10, weight: .bold))
                .frame(width: 20, height: 20)
                .foregroundStyle(on ? onText : Theme.ink2)
                .background(Circle().fill(on ? onColor : Theme.inset))
        }
        .buttonStyle(.plain)
    }
}

/// Capsule latch with a label (loop, on/off).
struct PillToggle: View {
    let title: String
    let on: Bool
    var onColor = Theme.ink
    var onText = Theme.onInk
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Theme.label(11))
                .padding(.horizontal, 10).frame(height: 22)
                .foregroundStyle(on ? onText : Theme.ink2)
                .background(Capsule().fill(on ? onColor : Theme.inset))
        }
        .buttonStyle(.plain)
    }
}

/// White card with a lowercase title and a function-color dot.
struct PanelSection<Content: View>: View {
    let title: String
    var accent: Color = Theme.grey
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Circle().fill(accent).frame(width: 7, height: 7)
                Text(title.lowercased()).font(Theme.title(12)).foregroundStyle(Theme.ink)
            }
            content
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.line, lineWidth: 1))
    }
}

/// Compact dropdown shown as a value with its label beneath, matching the encoders.
struct PanelMenu: View {
    let label: String
    let value: String
    let options: [String]
    let onSelect: (String) -> Void

    var body: some View {
        VStack(spacing: 5) {
            Menu {
                ForEach(options, id: \.self) { o in Button(o) { onSelect(o) } }
            } label: {
                Text(value).font(Theme.label(11)).foregroundStyle(Theme.ink).lineLimit(1)
                    .frame(maxWidth: .infinity)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(height: 32)
            .padding(.horizontal, 4)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.inset))
            Text(label.lowercased()).font(Theme.label(10)).foregroundStyle(Theme.ink2)
        }
        .frame(width: 70)
    }
}

/// Apple-style segmented control.
struct Segmented<T: Hashable>: View {
    let items: [T]
    let selection: T
    let title: (T) -> String
    var help: (T) -> String = { _ in "" }
    let onSelect: (T) -> Void
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items, id: \.self) { item in
                let on = item == selection
                Button { onSelect(item) } label: {
                    Text(title(item))
                        .font(Theme.label(12))
                        .foregroundStyle(on ? Theme.ink : Theme.ink2)
                        .padding(.horizontal, 12).frame(height: 24)
                        .background {
                            if on {
                                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.surface)
                                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Theme.line, lineWidth: 1))
                                    .matchedGeometryEffect(id: "seg", in: ns)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(help(item))
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.inset))
        .animation(.snappy(duration: 0.2), value: selection)
    }
}

/// Circular icon button used in the transport.
struct CircleButton: View {
    let symbol: String
    var size: CGFloat = 30
    var filled = false
    var fill: Color = Theme.ink
    var glyph: Color = Theme.onInk
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.36, weight: .semibold))
                .foregroundStyle(filled ? glyph : Theme.ink)
                .frame(width: size, height: size)
                .background(Circle().fill(filled ? fill : Theme.inset))
        }
        .buttonStyle(.plain)
    }
}

/// A level meter that follows the engine on its own, so the view around it doesn't redraw with it.
struct LiveMeter: View {
    enum Source { case master, track(String), bus(String) }
    @EnvironmentObject var meters: MeterState
    let source: Source

    var body: some View {
        switch source {
        case .master: LevelMeter(level: meters.masterLevel)
        case .track(let id): LevelMeter(level: meters.trackLevels[id] ?? 0)
        case .bus(let id): LevelMeter(level: meters.busLevels[id] ?? 0)
        }
    }
}

/// The master scope, redrawing on its own.
struct LiveScope: View {
    @EnvironmentObject var meters: MeterState
    var body: some View { Scope(samples: meters.scope) }
}
