import PhaseCore
import SwiftUI

/// A plugin's picture (its draw callback), on a dark screen so additive light reads as glow.
struct PluginPicture: View, Equatable {
    let marks: [PluginMark]
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            let side = min(size.width, size.height)
            let half = side / 2 * 0.94
            let cx = size.width / 2, cy = size.height / 2
            func pt(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: cx + x * half, y: cy - y * half) }
            ctx.blendMode = .plusLighter
            for m in marks {
                let tint = (m.hue.map { Color(hue: $0, saturation: 0.62, brightness: 1) } ?? color).opacity(m.alpha)
                switch m.kind {
                case .dot:
                    let r = max(0.6, m.size * half)
                    ctx.fill(Path(ellipseIn: CGRect(x: pt(m.x, m.y).x - r, y: pt(m.x, m.y).y - r, width: 2 * r, height: 2 * r)), with: .color(tint))
                case .line:
                    var p = Path()
                    p.move(to: pt(m.x, m.y)); p.addLine(to: pt(m.x2, m.y2))
                    ctx.stroke(p, with: .color(tint), style: StrokeStyle(lineWidth: max(0.5, m.size * half), lineCap: .round))
                case .ring:
                    let r = m.x2 * half
                    ctx.stroke(Path(ellipseIn: CGRect(x: pt(m.x, m.y).x - r, y: pt(m.x, m.y).y - r, width: 2 * r, height: 2 * r)),
                               with: .color(tint), lineWidth: max(0.5, m.size * half))
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(hex: 0x0D0D0F)))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// The picture of a track's instrument plugin, moving with the playhead.
struct LivePluginPicture: View {
    @EnvironmentObject var live: LiveState
    let plugin: NativePlugin
    let params: [String: Double]
    let color: Color

    var body: some View {
        PluginPicture(marks: plugin.draw(params, beat: live.beat, playing: live.isPlaying), color: color)
            .equatable()
    }
}

/// One plugin parameter: a knob, or a menu for a choice.
struct PluginParamControl: View {
    @EnvironmentObject var studio: Studio
    let index: Int
    let trackID: String
    let param: NativeParam
    let value: Double
    let color: Color

    var body: some View {
        let p = param
        Group {
            if !p.labels.isEmpty {
                let i = Int(((value - p.min) / max(p.step, 1)).rounded())
                PanelMenu(label: p.name, value: p.labels.indices.contains(i) ? p.labels[i] : "", options: p.labels) { o in
                    set(o)
                }
            } else {
                Knob(label: p.name, value: value, mapping: ValueMapping(min: p.min, max: p.max, log: p.log && p.min > 0),
                     unit: p.unit, integer: p.step >= 1, defaultValue: p.defaultValue, color: color) { set($0) }
            }
        }
        .help(InstrumentPluginPanel.help(p))
    }

    private func set(_ v: Any) {
        try? studio.setInstrumentParams(index, [param.id: v], coalesce: "\(trackID)-plugin-\(param.id)")
    }
}

/// An instrument plugin the size of the window: its picture as large as it fits, every parameter
/// by section, and a keyboard to hold notes. The transport stays above it.
struct PluginStageView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var studio: Studio
    let index: Int
    let track: Track
    let plugin: NativePlugin

    var body: some View {
        let color = Theme.track(track.colorIndex)
        let values = track.patch.external?.params ?? [:]
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Circle().fill(color).frame(width: 9, height: 9)
                Text(track.name).font(Theme.title(15)).foregroundStyle(Theme.ink)
                Text(plugin.name).font(Theme.title(15)).foregroundStyle(Theme.ink2)
                Text([plugin.vendor, plugin.version.isEmpty ? "" : "v\(plugin.version)"].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(Theme.label(11)).foregroundStyle(Theme.ink3)
                Spacer(minLength: 12)
                Text(plugin.summary).font(Theme.label(11)).foregroundStyle(Theme.ink3).lineLimit(1).truncationMode(.tail)
                Button { model.pluginStage = nil } label: {
                    Label("Compact", systemImage: "arrow.down.right.and.arrow.up.left").font(Theme.label(12)).foregroundStyle(Theme.ink)
                        .padding(.horizontal, 12).frame(height: 26)
                        .background(Capsule().fill(Theme.inset))
                }
                .buttonStyle(.plain).fixedSize()
                .keyboardShortcut(.escape, modifiers: [])
                .help("Back to the arrangement, with the plugin in the Synth tab (Esc)")
            }
            .padding(.horizontal, 16).frame(height: 48)
            Hairline()
            HStack(alignment: .top, spacing: 0) {
                LivePluginPicture(plugin: plugin, params: values, color: color)
                    .aspectRatio(1, contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(18)
                Hairline(vertical: true)
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(groups, id: \.self) { g in
                            PanelSection(title: g.isEmpty ? plugin.name : g, accent: color) {
                                KnobRows(spacing: 6, rowSpacing: 12) {
                                    ForEach(plugin.params.filter { $0.group == g }) { p in
                                        PluginParamControl(index: index, trackID: track.id, param: p, value: values[p.id] ?? p.defaultValue, color: color)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .padding(14)
                }
                .frame(width: 400)
            }
            Hairline()
            Keyboard(trackID: track.id, color: color, drums: false)
                .frame(height: 58)
        }
        .background(Theme.body)
    }

    /// Sections in the order the plugin lists its parameters.
    private var groups: [String] {
        var seen: [String] = []
        for p in plugin.params where !seen.contains(p.group) { seen.append(p.group) }
        return seen
    }
}
