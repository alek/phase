import PhaseCore
import SwiftUI

/// The Notes tab's sheet view: one track as a lead sheet, wrapped into lines of bars like printed music,
/// with the chords written above the notation (or the chords alone, as a chart). It follows
/// the playhead from line to line, opens at the playhead, and a click moves the playhead.
struct SheetView: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var model: AppModel
    @Environment(\.colorScheme) private var scheme
    /// "sheet" (chords over notes), "notes" or "chords".
    @AppStorage("sheetMode") private var mode = "sheet"
    /// "song": the chords of every track together; "part": this track's own.
    @AppStorage("sheetChords") private var chordSource = "song"
    @AppStorage("sheetGap") private var gap: Double = 8
    @AppStorage("followPlayhead") private var follow = true
    /// A track id to keep showing; empty follows the selected track.
    @AppStorage("sheetTrack") private var pinned = ""
    /// The Notes tab's "piano roll | sheet" switch.
    var viewSwitch: AnyView? = nil

    var body: some View {
        let p = studio.project
        let pitched = p.tracks.filter(ScoreMetrics.pitched)
        let chosen = pitched.first { $0.id == pinned } ?? studio.selectedTrack.flatMap { t in ScoreMetrics.pitched(t) ? t : nil } ?? pitched.first
        // A part sitting mostly below the bass staff is written an octave (or two) up, marked 8vb.
        let shift = chosen.map(SheetLayout.octaveShift) ?? 0
        let track = chosen.map { t -> Track in
            guard shift != 0 else { return t }
            var d = t
            for c in d.clips.indices { for n in d.clips[c].notes.indices { d.clips[c].notes[n].pitch += shift } }
            return d
        }
        VStack(spacing: 0) {
            header(track: track, pitched: pitched)
            Hairline()
            if let track {
                GeometryReader { geo in
                    let layout = SheetLayout(project: p, track: track, width: geo.size.width, g: CGFloat(gap), mode: mode)
                    let reading = chordSource == "part" ? ChordCache.shared.track(track, in: p) : ChordCache.shared.song(p)
                    let staffs = mode == "chords" ? [] : ScoreStaff.make(track, form: ScoreForm(p), end: layout.end).2
                    ScrollViewReader { proxy in
                        ScrollView(.vertical) {
                            LazyVStack(spacing: 0) {
                                ForEach(layout.systems, id: \.index) { sys in
                                    SheetSystemView(layout: layout, system: sys, track: track, staffs: staffs, reading: reading,
                                                    sections: p.sectionList, keys: layout.keys, octaveShift: shift, dark: scheme == .dark)
                                        .equatable()
                                        .overlay(SheetCursor(layout: layout, system: sys))
                                        .contentShape(Rectangle())
                                        .onClicks(single: { loc in click(loc, sys, layout) }, double: { loc in open(loc, sys, layout, track) })
                                        .id(sys.index)
                                }
                            }
                            .padding(.vertical, 12)
                            .background(SheetFollower(starts: layout.systems.map(\.start), proxy: proxy, follow: follow))
                        }
                    }
                }
                .background(Theme.surface)
            } else {
                VStack(spacing: 8) {
                    Text("Nothing to show").font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.ink)
                    Text("Add a pitched track with notes: its lead sheet shows here.").font(Theme.label(12)).foregroundStyle(Theme.ink2)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Theme.body)
    }

    private func header(track: Track?, pitched: [Track]) -> some View {
        HStack(spacing: 14) {
            if let viewSwitch { viewSwitch }
            Menu {
                Button("Follow the Selected Track") { pinned = "" }
                Divider()
                ForEach(pitched, id: \.id) { t in
                    Button(t.name) { pinned = t.id }
                }
            } label: {
                HStack(spacing: 6) {
                    if let track { Circle().fill(Theme.track(track.colorIndex)).frame(width: 8, height: 8) }
                    Text(track?.name ?? "No track").font(Theme.title(13)).foregroundStyle(Theme.ink)
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.ink3)
                }
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help(pinned.isEmpty ? "Showing the selected track. Pick one to keep it on the sheet." : "Pinned to this track")
            Segmented(items: ["sheet", "notes", "chords"], selection: mode, title: { $0 == "sheet" ? "lead sheet" : $0 }) { mode = $0 }
                .fixedSize()
                .help("Lead sheet: chords over the notation. Notes: notation only. Chords: a chord chart.")
            if mode != "notes" {
                Segmented(items: ["song", "part"], selection: chordSource, title: { $0 == "song" ? "song chords" : "this part" }) { chordSource = $0 }
                    .fixedSize()
                    .help("Song chords: what every track plays together. This part: the chords in this track's own notes.")
            }
            Button { follow.toggle() } label: {
                HStack(spacing: 5) {
                    Image(systemName: follow ? "arrow.down.forward.circle.fill" : "arrow.down.forward.circle")
                    Text("follow")
                }
                .font(Theme.label(12)).foregroundStyle(follow ? Theme.accent : Theme.ink2)
            }
            .buttonStyle(.plain)
            .help("Keep the line with the playhead in view while playing (View › Follow Playhead)")
            Spacer(minLength: 0)
            Text("Click to move the playhead · double-click to edit the notes")
                .font(Theme.label(11)).foregroundStyle(Theme.ink3).lineLimit(1).layoutPriority(-1)
            BarFader(value: gap, mapping: ValueMapping(min: 5, max: 12, log: false), defaultValue: 8, height: 12) { gap = $0 }
                .frame(width: 80)
                .help("Size")
        }
        .padding(.horizontal, 14).frame(height: 40)
    }

    private func click(_ loc: CGPoint, _ sys: SheetLayout.System, _ layout: SheetLayout) {
        studio.seek(layout.beat(at: loc.x, in: sys))
    }

    private func open(_ loc: CGPoint, _ sys: SheetLayout.System, _ layout: SheetLayout, _ track: Track) {
        let beat = layout.beat(at: loc.x, in: sys)
        studio.selectedTrackID = track.id
        if let c = track.clips.first(where: { $0.audio == nil && $0.start <= beat && $0.end > beat }) {
            studio.selectedClipID = c.id
            model.editorTab = .notes
        }
    }
}

/// How the song wraps into lines of bars at a width.
struct SheetLayout {
    struct System: Equatable {
        let index: Int
        let start: Double
        let end: Double
        /// Bar starts in the line, with their numbers (1-based).
        let bars: [(beat: Double, number: Int)]
        static func == (a: Self, b: Self) -> Bool { a.index == b.index && a.start == b.start && a.end == b.end }
    }

    let width: CGFloat
    let g: CGFloat
    let mode: String
    let metrics: ScoreMetrics
    let inset: CGFloat
    let rightPad: CGFloat = 18
    let chordRow: CGFloat
    let height: CGFloat
    let end: Double
    let systems: [System]
    let keys: ScoreKeys
    let beatsPerBar: Int
    let beatUnit: Int

    init(project p: Project, track: Track, width: CGFloat, g: CGFloat, mode: String) {
        self.width = width
        self.g = g
        self.mode = mode
        beatsPerBar = p.beatsPerBar; beatUnit = p.beatUnit
        let meter = p.meterMap
        let bar = Double(p.beatsPerBar)
        let last = max(p.songEnd, track.clips.map(\.end).max() ?? 0, bar * 4)
        let bars = meter.bars(from: 0, to: last - 1e-6)
        end = bars.last.map { b in meter.bars(from: b.beat, to: b.beat + 64).dropFirst().first?.beat ?? b.beat + bar } ?? bar * 4
        let form = ScoreForm(p)
        keys = form.keys(for: track, end: end)
        let staves = Notation.staves(for: track)
        metrics = ScoreMetrics(g: g, staves: mode == "chords" ? .single(.treble) : staves)
        let most = keys.regions.map { abs(Notation.keySignature(for: $0.scale).count) }.max() ?? 0
        inset = mode == "chords" ? g * 2 : g * (7.6 + 1.15 * CGFloat(most))
        chordRow = mode == "notes" ? g * 2.6 : (mode == "chords" ? g * 2 : g * 4.2)
        height = mode == "chords" ? chordRow + g * 5 : chordRow + metrics.height
        // Bars per line: as many as fit at a comfortable width, at most eight.
        let usable = max(100, width - inset - rightPad)
        let perBar = mode == "chords" ? max(110, g * 16) : max(150, g * 26)
        let per = max(1, min(8, Int(usable / perBar)))
        var out: [System] = []
        var i = 0
        while i < bars.count {
            let chunk = Array(bars[i..<min(i + per, bars.count)])
            let s = chunk[0].beat
            let e = i + per < bars.count ? bars[i + per].beat : end
            out.append(System(index: out.count, start: s, end: e, bars: chunk.map { ($0.beat, $0.index + 1) }))
            i += per
        }
        systems = out
    }

    func ppb(_ s: System) -> Double { Double(width - inset - rightPad) / max(s.end - s.start, 1e-6) }
    func x(_ beat: Double, _ s: System) -> CGFloat { inset + CGFloat((beat - s.start) * ppb(s)) }

    /// The beat under x in a line, on a 16th-note grid.
    func beat(at x: CGFloat, in s: System) -> Double {
        let raw = s.start + Double(max(0, x - inset)) / ppb(s)
        return min(max(s.start, (raw * 4).rounded() / 4), s.end)
    }

    /// How far to write a low part up: the octaves its middle note sits below the bass staff.
    static func octaveShift(_ t: Track) -> Int {
        let ps = t.clips.flatMap { $0.notes.map(\.pitch) }.sorted()
        guard !ps.isEmpty else { return 0 }
        let mid = ps[ps.count / 2]
        if mid < 31 { return 24 }
        if mid < 41 { return 12 }
        return 0
    }

    func system(at beat: Double) -> Int {
        systems.lastIndex { $0.start <= beat + 1e-6 } ?? 0
    }
}

/// One line of the sheet. Equatable so playback ticks don't redraw it.
struct SheetSystemView: View, Equatable {
    let layout: SheetLayout
    let system: SheetLayout.System
    let track: Track
    let staffs: [ScoreStaff]
    let reading: ChordCache.Reading
    let sections: [SongSection]
    let keys: ScoreKeys
    var octaveShift = 0
    let dark: Bool

    static func == (a: Self, b: Self) -> Bool {
        a.octaveShift == b.octaveShift && a.system == b.system && a.track == b.track && a.layout.width == b.layout.width && a.layout.g == b.layout.g
            && a.layout.mode == b.layout.mode && a.reading.spans == b.reading.spans && a.reading.key == b.reading.key
            && a.sections == b.sections && a.dark == b.dark
    }

    var body: some View {
        let L = layout, sys = system, g = L.g
        Canvas { ctx, size in
            ctx.clip(to: Path(CGRect(origin: .zero, size: size)))
            let r = ScoreRenderer(ctx: ctx, g: g, ink: track.mute ? Theme.ink3 : Theme.ink, faint: Theme.ink3)
            func x(_ b: Double) -> CGFloat { L.x(b, sys) }
            let right = x(sys.end)
            let top = L.chordRow

            // Bar number at the start of the line, section names where sections begin.
            ctx.draw(Text("\(sys.bars.first?.number ?? 1)").font(Theme.value(10)).foregroundColor(Theme.ink3),
                     at: CGPoint(x: 4, y: 8), anchor: .leading)
            for s in sections where s.start >= sys.start - 1e-6 && s.start < sys.end - 1e-6 {
                let sx = s.start == sys.start ? L.inset : x(s.start)
                let label = Text(s.name.uppercased()).font(.system(size: 9.5, weight: .bold)).foregroundColor(Theme.accent)
                ctx.draw(label, at: CGPoint(x: sx, y: 8), anchor: .leading)
            }

            // Chords: each where it starts; one carried over from the line before, faintly at the start.
            if L.mode != "notes" {
                let cy = L.mode == "chords" ? top + g * 2.5 : top - g * 1.25
                let fs = L.mode == "chords" ? max(15, g * 2.3) : max(12, g * 1.65)
                for (k, sp) in reading.spans.enumerated() where sp.end > sys.start + 1e-6 && sp.start < sys.end - 1e-6 {
                    let carried = sp.start < sys.start - 1e-6
                    let cx = carried ? L.inset + 2 : x(sp.start) + 2
                    // Don't let a carried chord collide with one starting right at the line's start.
                    if carried, k + 1 < reading.spans.count, abs(reading.spans[k + 1].start - sys.start) < 0.5 { continue }
                    var t = ctx.resolve(ChordText.styled(reading.symbol(sp.chord), size: fs))
                    t.shading = .color(carried ? Theme.ink3 : Theme.ink)
                    ctx.draw(t, at: CGPoint(x: cx, y: cy), anchor: .leading)
                }
            }

            if L.mode == "chords" {
                // A chord chart: bar boxes with a slash per beat.
                let y0 = top + g * 0.6, y1 = top + g * 4.4
                for b in sys.bars + [(sys.end, 0)] {
                    ctx.fill(Path(CGRect(x: x(b.beat) - 0.5, y: y0, width: 1, height: y1 - y0)), with: .color(Theme.ink2))
                }
                ctx.fill(Path(CGRect(x: L.inset, y: y1, width: right - L.inset, height: 0.75)), with: .color(Theme.line))
                // A slash per beat, except where a chord symbol is written.
                let marked = Set(reading.spans.filter { $0.start >= sys.start - 1e-6 && $0.start < sys.end }.map { Int(($0.start - sys.start).rounded(.down)) } + [0])
                var beat = sys.start
                while beat < sys.end - 1e-6 {
                    defer { beat += 1 }
                    if marked.contains(Int((beat - sys.start).rounded(.down))) { continue }
                    let bx = x(beat + 0.5)
                    var sl = Path()
                    sl.move(to: CGPoint(x: bx - g * 0.45, y: y1 - g * 0.9)); sl.addLine(to: CGPoint(x: bx + g * 0.45, y: y1 - g * 1.9))
                    ctx.stroke(sl, with: .color(Theme.ink3), lineWidth: max(1.2, g * 0.22))
                }
                return
            }

            // Staves.
            let bottoms = L.metrics.bottoms.map { $0 + top }
            let scale = keys.scale(at: sys.start)
            let key = Notation.keySignature(for: scale)
            for (k, staff) in staffs.enumerated() {
                let bottom = bottoms[k]
                r.staffLines(from: g * 0.3, to: right, bottom: bottom)
                r.clef(staff.clef, x: g * 0.6, bottom: bottom)
                r.keySignature(key, clef: staff.clef, x: g * 3.9, bottom: bottom)
                if octaveShift != 0 && k == staffs.count - 1 {
                    ctx.draw(Text(octaveShift >= 24 ? "15mb" : "8vb").font(.system(size: max(8, g * 1.05), weight: .semibold).italic()).foregroundColor(Theme.ink2),
                             at: CGPoint(x: g * 1.9, y: bottom + g * 1.6), anchor: .center)
                }
                if sys.index == 0 {
                    r.timeSignature(L.beatsPerBar, unit: L.beatUnit, x: g * (3.9 + 1.15 * CGFloat(abs(key.count)) + 1.7), bottom: bottom)
                }
            }
            let staffTop = bottoms[0] - 4 * g, staffLow = bottoms.last!
            if staffs.count > 1 {
                ctx.fill(Path(CGRect(x: g * 0.3, y: staffTop, width: 1, height: staffLow - staffTop)), with: .color(Theme.ink2))
            }
            for b in sys.bars where b.beat > sys.start + 1e-6 {
                ctx.fill(Path(CGRect(x: x(b.beat) - 0.5, y: staffTop, width: 1, height: staffLow - staffTop)), with: .color(Theme.ink2))
            }
            let final = abs(sys.end - L.end) < 1e-6
            ctx.fill(Path(CGRect(x: right - (final ? 2.5 : 1), y: staffTop, width: final ? 2.5 : 1, height: staffLow - staffTop)), with: .color(Theme.ink2))
            // A double bar where a section starts inside the line.
            for s in sections where s.start > sys.start + 1e-6 && s.start < sys.end - 1e-6 {
                ctx.fill(Path(CGRect(x: x(s.start) - 3.5, y: staffTop, width: 1, height: staffLow - staffTop)), with: .color(Theme.ink2))
            }
            for (k, staff) in staffs.enumerated() {
                r.staff(staff, bottom: bottoms[k], x: x, ppb: L.ppb(sys), range: x(sys.start)...right, selectedClip: nil, exact: true)
            }
        }
        .frame(height: L.height + g * 1.5)
    }
}

/// The playhead on a line: the bar it's in, tinted, and a line through the staff.
struct SheetCursor: View {
    @EnvironmentObject var live: LiveState
    let layout: SheetLayout
    let system: SheetLayout.System

    var body: some View {
        let b = live.beat
        Canvas { ctx, size in
            guard b >= system.start - 1e-6 && b < system.end - 1e-6 else { return }
            let barStart = system.bars.last { $0.beat <= b + 1e-6 }?.beat ?? system.start
            let barEnd = system.bars.first { $0.beat > b + 1e-6 }?.beat ?? system.end
            let x0 = layout.x(barStart, system), x1 = layout.x(barEnd, system)
            ctx.fill(Path(roundedRect: CGRect(x: x0, y: 2, width: x1 - x0, height: size.height - 4), cornerRadius: 5),
                     with: .color(Theme.accent.opacity(0.07)))
            let px = layout.x(b, system)
            ctx.fill(Path(CGRect(x: px - 0.75, y: 4, width: 1.5, height: size.height - 8)), with: .color(Theme.accent))
        }
        .allowsHitTesting(false)
    }
}

/// Scrolls the sheet to the line with the playhead: when the tab opens, and whenever the
/// playhead moves to another line (playing, or moved from anywhere) while following.
private struct SheetFollower: View {
    @EnvironmentObject var live: LiveState
    let starts: [Double]
    let proxy: ScrollViewProxy
    let follow: Bool

    var body: some View {
        let line = starts.lastIndex { $0 <= live.beat + 1e-6 } ?? 0
        Color.clear
            .onAppear {
                // After the lazy stack has laid out.
                DispatchQueue.main.async { proxy.scrollTo(line, anchor: UnitPoint(x: 0.5, y: 0.2)) }
            }
            .onValueChange(of: line) { l in
                guard follow else { return }
                withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(l, anchor: UnitPoint(x: 0.5, y: 0.2)) }
            }
            .onValueChange(of: starts.count) { _ in
                proxy.scrollTo(line, anchor: UnitPoint(x: 0.5, y: 0.2))
            }
    }
}
