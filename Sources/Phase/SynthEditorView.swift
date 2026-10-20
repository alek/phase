import PhaseCore
import SwiftUI

struct SynthEditorView: View {
    @EnvironmentObject var studio: Studio

    var body: some View {
        if let i = studio.selectedTrackIndex {
            SynthPanel(index: i, track: studio.project.tracks[i])
        } else {
            Text("Select a track to design its sound").font(Theme.heading(16)).foregroundStyle(Theme.dim)
                .frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.well)
        }
    }
}

private let defaultPatchJSON = SynthPatch().jsonObject()

private func lookup(_ path: String, in obj: Any) -> Any? {
    var cur: Any? = obj
    for key in path.split(separator: ".") {
        if let d = cur as? [String: Any] { cur = d[String(key)] }
        else if let a = cur as? [Any], let i = Int(key), a.indices.contains(i) { cur = a[i] }
        else { return nil }
    }
    return cur
}

struct SynthPanel: View {
    @EnvironmentObject var studio: Studio
    let index: Int
    let track: Track

    var body: some View {
        let patch = track.patch
        let json = patch.jsonObject()
        let color = Theme.track(track.colorIndex)
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                HStack(spacing: 2) {
                    ForEach(EngineKind.allCases, id: \.self) { e in
                        Button {
                            try? studio.setSynth(index, engine: e)
                        } label: {
                            Text(e.label)
                                .font(Theme.heading(12))
                                .foregroundStyle(patch.engine == e ? Color.black.opacity(0.85) : Theme.dim)
                                .padding(.horizontal, 9).padding(.vertical, 4)
                                .background(RoundedRectangle(cornerRadius: 4).fill(patch.engine == e ? color : Theme.well))
                        }
                        .buttonStyle(.plain)
                        .help(e.summary)
                    }
                }
                Menu {
                    let groups = Dictionary(grouping: Presets.all, by: \.category).sorted { $0.key < $1.key }
                    ForEach(groups, id: \.key) { cat, list in
                        Section(cat) {
                            ForEach(list, id: \.name) { pr in
                                Button("\(pr.name)  ·  \(pr.patch.engine.label)") { try? studio.setSynth(index, preset: pr.name) }
                            }
                        }
                    }
                } label: {
                    Label("Presets", systemImage: "square.stack").font(Theme.heading(12))
                }
                .menuStyle(.borderlessButton).fixedSize()
                Spacer()
                Text(patch.engine.summary).font(.system(size: 11)).foregroundStyle(Theme.faint).lineLimit(1)
            }
            .padding(.horizontal, 10).frame(height: 36)

            ScrollView(.vertical) {
                FlowLayout(spacing: 8) {
                    ForEach(SynthCatalog.sections(for: patch.engine), id: \.self) { section in
                        let params = SynthCatalog.params.filter { $0.section == section && ($0.engine == nil || $0.engine == patch.engine) }
                        let isEngine = params.first?.engine != nil
                        PanelSection(title: section, accent: isEngine ? color : Theme.faint) {
                            switch section {
                            case "Harmonics": Drawbars(index: index, values: patch.additive.harmonics, color: color)
                            case "Modulation": ModMatrix(index: index, patch: patch, color: color)
                            default: ParamGrid(index: index, trackID: track.id, params: params, json: json, color: color)
                            }
                        }
                    }
                }
                .padding(10)
            }
            .background(Theme.well)

            Rectangle().fill(Theme.line).frame(height: 1)
            Keyboard(trackID: track.id, color: color, drums: patch.engine == .drums)
                .frame(height: 54)
        }
    }
}

struct ParamGrid: View {
    @EnvironmentObject var studio: Studio
    let index: Int
    let trackID: String
    let params: [ParamSpec]
    let json: [String: Any]
    let color: Color

    var body: some View {
        let cols = Array(repeating: GridItem(.fixed(58), spacing: 4), count: min(4, max(params.count, 1)))
        LazyVGrid(columns: cols, alignment: .leading, spacing: 8) {
            ForEach(params) { spec in control(spec) }
        }
    }

    @ViewBuilder
    private func control(_ spec: ParamSpec) -> some View {
        let set = { (v: Any) in try? studio.setSynth(index, params: [spec.path: v], coalesce: "\(trackID)-\(spec.path)") }
        switch spec.kind {
        case let .number(min, max, unit, log, integer):
            let v = (lookup(spec.path, in: json) as? NSNumber)?.doubleValue ?? min
            let d = (lookup(spec.path, in: defaultPatchJSON) as? NSNumber)?.doubleValue
            Knob(label: spec.label, value: v, mapping: ValueMapping(min: min, max: max, log: log), unit: unit, integer: integer,
                 defaultValue: d, color: color) { set($0) }
                .help(spec.help.isEmpty ? spec.label : spec.help)
        case let .choice(options):
            PanelMenu(label: spec.label, value: lookup(spec.path, in: json) as? String ?? "", options: options) { set($0) }
                .frame(width: 58)
                .scaleEffect(0.9)
        case .toggle:
            let on = (lookup(spec.path, in: json) as? Bool) ?? false
            VStack(spacing: 3) {
                LatchButton(title: on ? "On" : "Off", on: on, onColor: color) { set(!on) }
                Text(spec.label).font(Theme.legend(10)).foregroundStyle(Theme.dim)
            }
            .frame(width: 58, height: 52)
            .help(spec.help)
        }
    }
}

struct Drawbars: View {
    @EnvironmentObject var studio: Studio
    let index: Int
    let values: [Double]
    let color: Color

    var body: some View {
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(0..<16, id: \.self) { i in
                VStack(spacing: 2) {
                    GeometryReader { geo in
                        let v = i < values.count ? values[i] : 0
                        ZStack(alignment: .bottom) {
                            RoundedRectangle(cornerRadius: 2).fill(Theme.well)
                            RoundedRectangle(cornerRadius: 2).fill(color.opacity(0.85)).frame(height: geo.size.height * v)
                        }
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                            let v = 1 - g.location.y / geo.size.height
                            try? studio.setSynth(index, params: ["additive.harmonics.\(i)": max(0, min(1, v))], coalesce: "drawbar-\(index)")
                        })
                    }
                    .frame(width: 13, height: 96)
                    Text("\(i + 1)").font(Theme.legend(9)).foregroundStyle(Theme.dim)
                }
            }
        }
        .help("Drag to set partial levels")
    }
}

struct ModMatrix: View {
    @EnvironmentObject var studio: Studio
    let index: Int
    let patch: SynthPatch
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(0..<SynthPatch.modSlotCount, id: \.self) { i in
                let slot = patch.mod[i]
                let active = slot.source != .none && slot.destination != .none
                HStack(spacing: 6) {
                    Text("\(i + 1)").font(Theme.legend(10)).foregroundStyle(active ? color : Theme.faint).frame(width: 10)
                    menu(slot.source.rawValue, ModSource.allCases.map(\.rawValue)) { v in
                        try? studio.setSynth(index, params: ["mod.\(i).source": v])
                    }
                    Image(systemName: "arrow.right").font(.system(size: 9)).foregroundStyle(Theme.faint)
                    menu(slot.destination.rawValue, ModDestination.allCases.map(\.rawValue)) { v in
                        try? studio.setSynth(index, params: ["mod.\(i).destination": v])
                    }
                    Slider(value: Binding(get: { slot.amount }, set: { v in
                        try? studio.setSynth(index, params: ["mod.\(i).amount": v], coalesce: "mod-\(index)-\(i)")
                    }), in: -1...1)
                    .controlSize(.mini).frame(width: 90)
                    Text(String(format: "%+.2f", slot.amount)).font(Theme.readout(9)).foregroundStyle(active ? Theme.phosphor : Theme.faint).frame(width: 36)
                }
            }
        }
    }

    private func menu(_ value: String, _ options: [String], _ pick: @escaping (String) -> Void) -> some View {
        Menu {
            ForEach(options, id: \.self) { o in Button(o) { pick(o) } }
        } label: {
            Text(value).font(Theme.legend(11)).foregroundStyle(value == "none" ? Theme.faint : Theme.text)
                .frame(width: 104, alignment: .leading)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden)
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 4).fill(Theme.well))
        .fixedSize()
    }
}

/// Playable on-screen keyboard (C2–B5) for auditioning the selected track.
struct Keyboard: View {
    @EnvironmentObject var studio: Studio
    let trackID: String
    let color: Color
    let drums: Bool
    @State private var held: Int?
    private let low = 36, high = 83

    var body: some View {
        GeometryReader { geo in
            let whites = (low...high).filter { ![1, 3, 6, 8, 10].contains($0 % 12) }
            let w = geo.size.width / CGFloat(whites.count)
            Canvas { ctx, size in
                for (i, p) in whites.enumerated() {
                    let r = CGRect(x: CGFloat(i) * w, y: 0, width: w - 1, height: size.height)
                    ctx.fill(Path(roundedRect: r, cornerRadius: 2), with: .color(held == p ? color : Color(hex: 0xD9D4C8)))
                    if p % 12 == 0 {
                        ctx.draw(Text(drums ? (MusicTheory.drumDisplayNames[p] ?? "") : MusicTheory.noteName(p)).font(Theme.legend(9)).foregroundColor(Color(hex: 0x555B63)),
                                 at: CGPoint(x: r.midX, y: size.height - 8))
                    }
                }
                for (i, p) in whites.enumerated() where [0, 2, 5, 7, 9].contains(p % 12) && p + 1 <= high {
                    let r = CGRect(x: CGFloat(i + 1) * w - w * 0.3, y: 0, width: w * 0.6, height: size.height * 0.6)
                    ctx.fill(Path(roundedRect: r, cornerRadius: 2), with: .color(held == p + 1 ? color : Color(hex: 0x1A1E24)))
                }
            }
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in
                    let p = pitch(at: g.location, whites: whites, w: w, h: geo.size.height)
                    if p != held {
                        if let h = held { studio.noteOff(track: trackID, pitch: h) }
                        if let p { studio.noteOn(track: trackID, pitch: p, velocity: 0.4 + 0.6 * Double(g.location.y / geo.size.height)) }
                        held = p
                    }
                }
                .onEnded { _ in
                    if let h = held { studio.noteOff(track: trackID, pitch: h) }
                    held = nil
                })
        }
        .padding(6)
        .background(Theme.panel)
    }

    private func pitch(at loc: CGPoint, whites: [Int], w: CGFloat, h: CGFloat) -> Int? {
        guard loc.x >= 0, loc.y >= 0, loc.y <= h else { return nil }
        let i = Int(loc.x / w)
        guard whites.indices.contains(i) else { return nil }
        if loc.y < h * 0.6 {
            let frac = loc.x / w - CGFloat(i)
            let p = whites[i]
            if frac > 0.7, [0, 2, 5, 7, 9].contains(p % 12) { return p + 1 }
            if frac < 0.3, [2, 4, 7, 9, 11].contains(p % 12) { return p - 1 }
        }
        return whites[i]
    }
}

/// Wrapping layout for panel sections.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? 1000
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, widest: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > 0 && x + sz.width > maxW { x = 0; y += rowH + spacing; rowH = 0 }
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
            widest = max(widest, x)
        }
        return CGSize(width: min(widest, maxW), height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > bounds.minX && x + sz.width > bounds.maxX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz))
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
        }
    }
}
