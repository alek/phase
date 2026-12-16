import PhaseCore
import SwiftUI

struct SynthEditorView: View {
    @EnvironmentObject var studio: Studio

    var body: some View {
        if let i = studio.selectedTrackIndex {
            SynthPanel(index: i, track: studio.project.tracks[i])
        } else {
            Text("Select a track to design its sound").font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.ink2)
                .frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.body)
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
            HStack(spacing: 14) {
                // Instrument plugins are picked from their own menu.
                Segmented(items: EngineKind.allCases.filter { $0 != .external }, selection: patch.engine, title: { $0.rawValue }, help: { $0.summary }) { e in
                    try? studio.setSynth(index, engine: e)
                }
                .fixedSize()
                Menu {
                    let groups = Dictionary(grouping: Presets.all, by: \.category).sorted { $0.key < $1.key }
                    ForEach(groups, id: \.key) { cat, list in
                        Section(cat) {
                            ForEach(list, id: \.name) { pr in
                                Button("\(pr.name) (\(pr.patch.engine.rawValue))") { try? studio.setSynth(index, preset: pr.name) }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text("Presets").font(Theme.label(12))
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
                    }
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, 12).frame(height: 28)
                    .background(Capsule().fill(Theme.surface))
                    .overlay(Capsule().stroke(Theme.line, lineWidth: 1))
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                InstrumentPluginMenu(index: index)
                Spacer()
                Text(patch.engine.summary).font(Theme.label(11)).foregroundStyle(Theme.ink3).lineLimit(1)
            }
            .padding(.horizontal, 14).frame(height: 46)

            if let route = track.midiOut {
                MIDIBanner(index: index, route: route, connected: studio.midiDestinations.contains { $0.name == route.device }) {
                    studio.setMIDIOut(index, nil)
                }
                .padding(.horizontal, 14).padding(.bottom, 10)
            }

            ScrollView(.vertical) {
                FlowStack(spacing: 10) {
                    if patch.engine == .external {
                        InstrumentPluginPanel(index: index, track: track, color: color)
                    }
                    if patch.engine == .sampler {
                        SamplerPanel(index: index, track: track, color: color)
                    }
                    ForEach(patch.engine == .external ? [] : SynthCatalog.sections(for: patch.engine), id: \.self) { section in
                        let params = SynthCatalog.params.filter { $0.section == section && ($0.engine == nil || $0.engine == patch.engine) }
                        let sectionColor = Theme.sectionColor(section, isEngine: params.first?.engine != nil)
                        PanelSection(title: section, accent: sectionColor) {
                            switch section {
                            case "Harmonics": Drawbars(index: index, values: patch.additive.harmonics, color: sectionColor)
                            case "Modulation": ModMatrix(index: index, patch: patch, color: sectionColor)
                            default: ParamGrid(index: index, trackID: track.id, params: params, json: json, color: sectionColor)
                            }
                        }
                    }
                }
                .padding(.horizontal, 14).padding(.bottom, 14)
            }

            Hairline()
            Keyboard(trackID: track.id, color: color, drums: patch.engine == .drums)
                .frame(height: 58)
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
        let cols = Array(repeating: GridItem(.fixed(62), spacing: 6), count: min(4, max(params.count, 1)))
        LazyVGrid(columns: cols, alignment: .leading, spacing: 14) {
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
                .frame(width: 62)
        case .toggle:
            let on = (lookup(spec.path, in: json) as? Bool) ?? false
            VStack(spacing: 5) {
                PillToggle(title: on ? "on" : "off", on: on, onColor: color, onText: .white) { set(!on) }
                    .frame(height: 32)
                Text(spec.label.lowercased()).font(Theme.label(10)).foregroundStyle(Theme.ink2)
            }
            .frame(width: 62)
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
        HStack(alignment: .bottom, spacing: 5) {
            ForEach(0..<16, id: \.self) { i in
                VStack(spacing: 2) {
                    GeometryReader { geo in
                        let v = i < values.count ? values[i] : 0
                        ZStack(alignment: .bottom) {
                            Capsule().fill(Theme.inset)
                            Capsule().fill(color).frame(height: max(geo.size.width, geo.size.height * v))
                                .opacity(v > 0.001 ? 1 : 0)
                        }
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                            let v = 1 - g.location.y / geo.size.height
                            try? studio.setSynth(index, params: ["additive.harmonics.\(i)": max(0, min(1, v))], coalesce: "drawbar-\(index)")
                        })
                    }
                    .frame(width: 12, height: 100)
                    Text("\(i + 1)").font(Theme.value(9)).foregroundStyle(Theme.ink3)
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
        VStack(alignment: .leading, spacing: 8) {
            ForEach(0..<SynthPatch.modSlotCount, id: \.self) { i in
                let slot = patch.mod[i]
                let active = slot.source != .none && slot.destination != .none
                HStack(spacing: 6) {
                    Text(String(format: "%02d", i + 1)).font(Theme.value(10)).foregroundStyle(active ? Theme.ink : Theme.ink3).frame(width: 18, alignment: .leading)
                    menu(slot.source.rawValue, ModSource.allCases.map(\.rawValue)) { v in
                        try? studio.setSynth(index, params: ["mod.\(i).source": v])
                    }
                    Image(systemName: "arrow.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.ink3)
                    menu(slot.destination.rawValue, ModDestination.allCases.map(\.rawValue)) { v in
                        try? studio.setSynth(index, params: ["mod.\(i).destination": v])
                    }
                    BarFader(value: slot.amount, mapping: ValueMapping(min: -1, max: 1, log: false), defaultValue: 0, bipolar: true, height: 12) { v in
                        try? studio.setSynth(index, params: ["mod.\(i).amount": v], coalesce: "mod-\(index)-\(i)")
                    }
                    .frame(width: 100)
                    Text(String(format: "%+.2f", slot.amount)).font(Theme.value(10)).foregroundStyle(active ? Theme.ink : Theme.ink3).frame(width: 38, alignment: .trailing)
                }
            }
        }
    }

    private func menu(_ value: String, _ options: [String], _ pick: @escaping (String) -> Void) -> some View {
        Menu {
            ForEach(options, id: \.self) { o in Button(o) { pick(o) } }
        } label: {
            Text(value).font(Theme.label(11)).foregroundStyle(value == "none" ? Theme.ink3 : Theme.ink)
                .frame(width: 104, alignment: .leading)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden)
        .padding(.horizontal, 8).frame(height: 24)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.inset))
        .fixedSize()
    }
}

/// Playable on-screen keyboard. Follows the musical-typing octave, labels the computer keys,
/// and lights up notes held from any live source (mouse, computer keyboard, MIDI in).
struct Keyboard: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var live: LiveState
    @EnvironmentObject var typing: MusicalTyping
    let trackID: String
    let color: Color
    let drums: Bool
    @State private var mouseHeld: Int?

    private static let blackClasses: Set<Int> = [1, 3, 6, 8, 10]

    var body: some View {
        let base = typing.base(drums: drums)
        let low = max(0, base - 12), high = min(127, low + 47)
        let held = live.heldPitches[trackID] ?? []
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Image(systemName: "keyboard").font(.system(size: 11))
                    Text(drums ? (MusicTheory.drumDisplayNames[base] ?? MusicTheory.noteName(base)) : MusicTheory.noteName(base))
                        .font(Theme.value(12))
                    Text("vel \(Int(typing.velocity * 127))").font(Theme.value(11)).foregroundStyle(Theme.ink2)
                }
                .foregroundStyle(Theme.ink)
                Text("Z X octave, C V velocity").font(Theme.label(10)).foregroundStyle(Theme.ink3)
                if !studio.midiInputs.isEmpty {
                    HStack(spacing: 4) {
                        Circle().fill(Theme.green).frame(width: 5, height: 5)
                        Text(studio.midiInputs.joined(separator: ", ")).lineLimit(1)
                    }
                    .font(Theme.label(10)).foregroundStyle(Theme.ink2)
                    .help("MIDI input plays the selected track")
                }
            }
            .frame(width: 150, alignment: .leading)

            GeometryReader { geo in
                let whites = (low...high).filter { !Keyboard.blackClasses.contains($0 % 12) }
                let w = geo.size.width / CGFloat(whites.count)
                Canvas { ctx, size in
                    for (i, p) in whites.enumerated() {
                        let r = CGRect(x: CGFloat(i) * w, y: 0, width: w - 2, height: size.height)
                        let on = held.contains(p) || mouseHeld == p
                        let path = Path(roundedRect: r, cornerRadius: 4, style: .continuous)
                        ctx.fill(path, with: .color(on ? color : Theme.surface))
                        ctx.stroke(path, with: .color(Theme.line), lineWidth: 1)
                        if let k = typing.letter(for: p, drums: drums) {
                            ctx.draw(Text(k).font(.system(size: 10, weight: .semibold)).foregroundColor(on ? .white : Theme.ink2),
                                     at: CGPoint(x: r.midX, y: size.height - 9))
                        } else if p % 12 == 0 {
                            ctx.draw(Text(MusicTheory.noteName(p)).font(Theme.label(9)).foregroundColor(Theme.ink3),
                                     at: CGPoint(x: r.midX, y: size.height - 9))
                        }
                    }
                    for (i, p) in whites.enumerated() where p + 1 <= high && Keyboard.blackClasses.contains((p + 1) % 12) {
                        let r = CGRect(x: CGFloat(i + 1) * w - w * 0.32 - 1, y: 0, width: w * 0.62, height: size.height * 0.6)
                        let on = held.contains(p + 1) || mouseHeld == p + 1
                        ctx.fill(Path(roundedRect: r, cornerRadius: 3, style: .continuous), with: .color(on ? color : Theme.ink.opacity(0.85)))
                        if let k = typing.letter(for: p + 1, drums: drums) {
                            ctx.draw(Text(k).font(.system(size: 9, weight: .semibold)).foregroundColor(on ? .white : Theme.onInk.opacity(0.8)),
                                     at: CGPoint(x: r.midX, y: r.maxY - 8))
                        }
                    }
                }
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        let p = pitch(at: g.location, whites: whites, w: w, h: geo.size.height, high: high)
                        if p != mouseHeld {
                            if let h = mouseHeld { studio.noteOff(track: trackID, pitch: h) }
                            if let p { studio.noteOn(track: trackID, pitch: p, velocity: 0.4 + 0.6 * Double(g.location.y / geo.size.height)) }
                            mouseHeld = p
                        }
                    }
                    .onEnded { _ in
                        if let h = mouseHeld { studio.noteOff(track: trackID, pitch: h) }
                        mouseHeld = nil
                    })
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
        .background(Theme.body)
    }

    private func pitch(at loc: CGPoint, whites: [Int], w: CGFloat, h: CGFloat, high: Int) -> Int? {
        guard loc.x >= 0, loc.y >= 0, loc.y <= h else { return nil }
        let i = Int(loc.x / w)
        guard whites.indices.contains(i) else { return nil }
        let p = whites[i]
        if loc.y < h * 0.6 {
            let frac = loc.x / w - CGFloat(i)
            if frac > 0.68, p + 1 <= high, Keyboard.blackClasses.contains((p + 1) % 12) { return p + 1 }
            if frac < 0.32, p > 0, Keyboard.blackClasses.contains((p - 1) % 12) { return p - 1 }
        }
        return p
    }
}

/// Wrapping layout for panel sections.
@available(macOS 13, *)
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

struct MIDIBanner: View {
    let index: Int
    let route: MIDIRoute
    let connected: Bool
    let disconnect: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "cable.connector").font(.system(size: 12, weight: .semibold))
                .foregroundStyle(connected ? Theme.blue : Theme.red)
            Text(connected
                 ? "Notes go to \(route.device) on channel \(route.channel). \(route.playInternal ? "The internal synth plays too." : "The internal synth is silent.")"
                 : "\(route.device) isn't connected, so the internal synth plays instead.")
                .font(Theme.label(12)).foregroundStyle(Theme.ink)
            Spacer()
            Menu { MIDIChannelMenu(index: index, route: route) } label: {
                HStack(spacing: 4) {
                    Text("Channel \(route.channel)")
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
                }
                .font(Theme.label(12)).foregroundStyle(Theme.ink)
                .padding(.horizontal, 10).frame(height: 22)
                .background(Capsule().fill(Theme.inset))
            }
            .labelMenuStyle().buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help("MIDI channel for this track")
            Button("Use internal synth", action: disconnect)
                .buttonStyle(.plain).font(Theme.label(12)).foregroundStyle(Theme.ink2)
        }
        .padding(.horizontal, 12).frame(height: 34)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.line, lineWidth: 1))
    }
}
