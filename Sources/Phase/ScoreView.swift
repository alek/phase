import PhaseCore
import SwiftUI

/// The arrangement as a score: each pitched track on a staff (or a grand staff), time-aligned
/// with the ruler. Drum and audio tracks keep their timeline lanes.
enum ArrangeMode: String, CaseIterable {
    case timeline, score
}

/// View › Score: switches the arrangement between clips and staff notation.
struct ScoreModeToggle: View {
    @AppStorage("arrangeMode") private var mode = ArrangeMode.timeline.rawValue
    var body: some View {
        Toggle("Show Score", isOn: Binding(get: { mode == ArrangeMode.score.rawValue },
                                          set: { mode = ($0 ? ArrangeMode.score : .timeline).rawValue }))
            .keyboardShortcut("e", modifiers: [.command, .option])
    }
}

/// "timeline | score" in the column header.
struct ArrangeModePicker: View {
    @AppStorage("arrangeMode") private var mode = ArrangeMode.timeline.rawValue

    var body: some View {
        HStack(spacing: 1) {
            ForEach(ArrangeMode.allCases, id: \.self) { m in
                let on = (ProcessInfo.processInfo.environment["PHASE_ARRANGE"] ?? mode) == m.rawValue
                Button { mode = m.rawValue } label: {
                    Text(m.rawValue).font(Theme.label(10))
                        .foregroundStyle(on ? Theme.ink : Theme.ink3)
                        .padding(.horizontal, 7).frame(height: 18)
                        .background { if on { RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.surface) } }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(m == .score ? "Show pitched tracks as staff notation (⌥⌘E)" : "Show tracks as clips (⌥⌘E)")
            }
        }
        .padding(1.5)
        .background(RoundedRectangle(cornerRadius: 6.5, style: .continuous).fill(Theme.inset))
        .fixedSize()
    }
}

/// Sizes of the score: staff line gap `g` follows the track-height zoom.
struct ScoreMetrics {
    let g: CGFloat
    let staves: Notation.Staves

    static func gap(rowHeight: Double) -> CGFloat { CGFloat(max(5, min(11, rowHeight / 8.5))) }

    /// Room above and below a staff for ledger lines.
    var pad: CGFloat { 4.5 * g }
    var staffGap: CGFloat { 5.5 * g }
    var height: CGFloat { staves == .grand ? pad * 2 + 8 * g + staffGap : pad * 2 + 4 * g }
    /// y of each staff's bottom line, top staff first.
    var bottoms: [CGFloat] { staves == .grand ? [pad + 4 * g, pad + 8 * g + staffGap] : [pad + 4 * g] }

    static func pitched(_ t: Track) -> Bool { t.patch.engine != .drums && !t.isAudio }

    /// Width before bar 1 for clef, key and time signatures, the same on every staff so they line up.
    static func inset(for tracks: [Track], g: CGFloat) -> CGFloat {
        let most = tracks.filter(pitched).map { abs(Notation.keySignature(for: scale(of: $0)).count) }.max() ?? 0
        return g * (8.2 + 1.15 * CGFloat(most))
    }

    /// The key a track's staff is written in: the first one its key names.
    static func scale(of t: Track) -> HarmonicSpace.Scale? {
        let first = (t.key ?? "").components(separatedBy: CharacterSet(charactersIn: "→,;/()")).first ?? ""
        return HarmonicSpace.scale(first.replacingOccurrences(of: "then ", with: "").trimmingCharacters(in: .whitespaces))
            ?? HarmonicSpace.keys(of: t, limit: 1).first?.scale
    }
}

/// Everything drawn for one staff of a track.
struct ScoreStaff {
    let clef: Notation.Clef
    let events: [Notation.Event]
    let accidentals: [[Int?]]
    /// Staff position of each pitch of each event.
    let positions: [[Int]]
    let beams: [[Int]]
    let beamOf: [Int: Int]

    static func make(_ track: Track, form: ScoreForm, end: Double) -> (Notation.Staves, HarmonicSpace.Scale?, [ScoreStaff]) {
        let notes = Notation.sounding(track)
        let staves = Notation.staves(for: notes.map(\.pitch))
        let keys = form.keys(for: track, end: end)
        let meter = form.meter
        let staffs = staves.clefs.map { clef -> ScoreStaff in
            let mine = staves == .grand ? notes.filter { ($0.pitch >= Notation.grandSplit) == (clef == .treble) } : notes
            let events = Notation.events(mine, from: 0, to: end, meter: meter)
            let beams = Notation.beamGroups(events)
            var beamOf: [Int: Int] = [:]
            for (k, g) in beams.enumerated() { for i in g { beamOf[i] = k } }
            return ScoreStaff(clef: clef, events: events,
                              accidentals: Notation.accidentals(events, meter: meter) { keys.scale(at: $0) },
                              positions: events.map { e in e.pitches.map { Notation.position(Notation.written($0, in: keys.scale(at: e.start)), clef: clef) } },
                              beams: beams, beamOf: beamOf)
        }
        return (staves, keys.scale(at: 0), staffs)
    }
}

/// What the score needs from the song's form: its meters and the sections' keys.
struct ScoreForm: Equatable {
    var beatsPerBar: Int
    var beatUnit: Int
    var sections: [SongSection]

    init(_ p: Project) { beatsPerBar = p.beatsPerBar; beatUnit = p.beatUnit; sections = p.sectionList }

    private func project(_ track: Track? = nil) -> Project {
        var p = Project()
        p.beatsPerBar = beatsPerBar; p.beatUnit = beatUnit; p.sections = sections
        if let track { p.tracks = [track] }
        return p
    }

    var meter: MeterMap { MeterMap(project()) }

    /// The key of the track's staff along the song: the sections' keys, else the track's.
    func keys(for track: Track, end: Double) -> ScoreKeys {
        let p = project(track)
        let fallback = ScoreMetrics.scale(of: track)
        return ScoreKeys(regions: p.keyRegions(from: 0, to: max(end, 1) + 1e6, track: track).map { ($0.start, $0.scale ?? fallback) })
    }
}

struct ScoreKeys {
    let regions: [(start: Double, scale: HarmonicSpace.Scale?)]
    func scale(at b: Double) -> HarmonicSpace.Scale? { regions.last { $0.start <= b + 1e-6 }?.scale ?? regions.first?.scale }
    /// Where the key changes after the start, with the new key.
    var changes: [(start: Double, scale: HarmonicSpace.Scale?)] {
        Array(regions.dropFirst())
    }
}

/// A pitched track's row in score mode.
struct ScoreLane: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var model: AppModel
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var horizontal: HorizontalOffset
    let track: Track
    let index: Int
    let ppb: Double
    let totalBeats: Double
    let inset: CGFloat
    let metrics: ScoreMetrics

    var body: some View {
        let p = studio.project
        let bar = Double(p.beatsPerBar)
        let end = max(bar, ceil(max(p.songEnd, track.clips.map(\.end).max() ?? 0) / bar - 1e-9) * bar)
        // Redrawn when the view scrolls into another 1500 pt stretch, not on every scroll step.
        let chunk = Int(horizontal.x / 1500)
        ScoreCanvas(track: track, ppb: ppb, form: ScoreForm(p), end: end, totalBeats: totalBeats, inset: inset,
                    metrics: metrics, selectedClip: studio.selectedClipID, chunk: chunk, dark: scheme == .dark)
            .equatable()
            .frame(width: totalBeats * ppb + inset, height: metrics.height)
            .contentShape(Rectangle())
            .onClicks(single: { loc in click(loc, end: end) })
            .overlay(alignment: .topLeading) {
                // Once bar 1 scrolls away, the clef and key stay at the left edge.
                if horizontal.x > inset {
                    StickyClef(scale: ScoreForm(p).keys(for: track, end: end).scale(at: (horizontal.x - inset) / ppb), metrics: metrics)
                        .offset(x: horizontal.x)
                        .allowsHitTesting(false)
                }
            }
            .background(Theme.surface.opacity(studio.selectedTrackID == track.id ? 1 : 0.55))
            .overlay(alignment: .bottom) { Hairline() }
            .help("Click a note to edit its clip in the piano roll; click elsewhere to move the playhead")
    }

    /// A click on a note opens its clip in the piano roll; elsewhere it selects the track and
    /// moves the playhead, as on the timeline.
    private func click(_ loc: CGPoint, end: Double) {
        studio.selectedTrackID = track.id
        let beat = (loc.x - inset) / ppb
        let (_, _, staffs) = ScoreStaff.make(track, form: ScoreForm(studio.project), end: end)
        let hit = staffs.flatMap(\.events).filter { !$0.isRest && $0.clip != nil }
            .min { abs($0.start - beat) < abs($1.start - beat) }
        if let hit, abs((hit.start - beat) * ppb) < max(8, metrics.g * 1.6), loc.x >= inset {
            studio.selectedClipID = hit.clip
            model.editorTab = .notes
        } else if loc.x >= inset {
            studio.seek(max(0, (beat * 4).rounded() / 4))
        }
    }
}

/// The clef and key signature pinned to the left edge while scrolled.
private struct StickyClef: View {
    /// The key at the left edge.
    let scale: HarmonicSpace.Scale?
    let metrics: ScoreMetrics

    var body: some View {
        let staves = metrics.staves
        let key = Notation.keySignature(for: scale)
        let width = metrics.g * (4.6 + 1.15 * CGFloat(abs(key.count)))
        Canvas { ctx, size in
            let r = ScoreRenderer(ctx: ctx, g: metrics.g, ink: Theme.ink, faint: Theme.ink3)
            for (k, clef) in staves.clefs.enumerated() {
                let bottom = metrics.bottoms[k]
                r.staffLines(from: 0, to: size.width, bottom: bottom)
                r.clef(clef, x: metrics.g * 0.6, bottom: bottom)
                r.keySignature(key, clef: clef, x: metrics.g * 3.9, bottom: bottom)
            }
        }
        .frame(width: width, height: metrics.height)
        .background(LinearGradient(colors: [Theme.surface, Theme.surface, Theme.surface.opacity(0)], startPoint: .leading, endPoint: .trailing))
    }
}

/// The staff drawing. Equatable so scrolling within a stretch doesn't redraw it.
private struct ScoreCanvas: View, Equatable {
    let track: Track
    let ppb: Double
    let form: ScoreForm
    let end: Double
    let totalBeats: Double
    let inset: CGFloat
    let metrics: ScoreMetrics
    let selectedClip: String?
    let chunk: Int
    let dark: Bool

    static func == (a: Self, b: Self) -> Bool {
        a.track == b.track && a.ppb == b.ppb && a.form == b.form && a.end == b.end && a.totalBeats == b.totalBeats
            && a.inset == b.inset && a.metrics.g == b.metrics.g && a.metrics.staves == b.metrics.staves
            && a.selectedClip == b.selectedClip && a.chunk == b.chunk && a.dark == b.dark
    }

    var body: some View {
        let (staves, scale, staffs) = ScoreStaff.make(track, form: form, end: end)
        let keys = form.keys(for: track, end: end)
        let meter = form.meter
        let beatsPerBar = form.beatsPerBar, beatUnit = form.beatUnit
        let g = metrics.g
        let color = Theme.track(track.colorIndex)
        let ink = track.mute ? Theme.ink3 : Theme.ink
        // Only what's on screen (plus a margin) is drawn.
        let visible = (CGFloat(chunk - 1) * 1500)...(CGFloat(chunk + 1) * 1500 + 4000)
        Canvas { ctx, size in
            func x(_ beat: Double) -> CGFloat { inset + beat * ppb }
            // Clip spans, the selected one marked.
            for clip in track.clips where clip.audio == nil {
                let r = CGRect(x: x(clip.start), y: 0, width: clip.length * ppb, height: size.height)
                guard r.maxX >= visible.lowerBound, r.minX <= visible.upperBound else { continue }
                let selected = clip.id == selectedClip
                ctx.fill(Path(r), with: .color((selected ? Theme.accent : color).opacity(selected ? 0.10 : 0.06)))
                ctx.fill(Path(CGRect(x: r.minX, y: 0, width: r.width, height: 2)), with: .color(color.opacity(selected ? 1 : 0.55)))
                if r.width > 30 {
                    ctx.draw(Text(clip.name).font(Theme.label(9)).foregroundColor(Theme.ink3), at: CGPoint(x: r.minX + 4, y: 9), anchor: .leading)
                }
            }
            let r = ScoreRenderer(ctx: ctx, g: g, ink: ink, faint: Theme.ink3)
            let key = Notation.keySignature(for: scale)
            let from = max(0, visible.lowerBound), to = min(size.width, visible.upperBound)
            for (k, staff) in staffs.enumerated() {
                let bottom = metrics.bottoms[k]
                r.staffLines(from: from, to: to, bottom: bottom)
                if from <= inset {
                    r.clef(staff.clef, x: g * 0.6, bottom: bottom)
                    r.keySignature(key, clef: staff.clef, x: g * 3.9, bottom: bottom)
                    r.timeSignature(beatsPerBar, unit: beatUnit, x: g * (3.9 + 1.15 * CGFloat(abs(key.count)) + 1.7), bottom: bottom)
                }
            }
            // Bar lines, through both staves of a grand staff.
            let top = metrics.bottoms[0] - 4 * g, low = metrics.bottoms.last!
            for (b, _) in meter.bars(from: 0, to: end) + [(end, -1)] {
                let bx = x(b)
                if bx >= from - 2 && bx <= to + 2 {
                    ctx.fill(Path(CGRect(x: bx - 0.5, y: top, width: b == end ? 2.5 : 1, height: low - top)), with: .color(Theme.ink2))
                }
            }
            // Key and meter changes at sections: a double bar, then the new signatures.
            var changes: [Double: (key: HarmonicSpace.Scale??, meter: (Int, Int)?)] = [:]
            for c in keys.changes where c.start < end { changes[c.start, default: (nil, nil)].key = .some(c.scale) }
            for s in form.sections where s.beatsPerBar != nil && s.start > 0 && s.start < end { changes[s.start, default: (nil, nil)].meter = (s.beatsPerBar!, s.beatUnit ?? 4) }
            for (b, c) in changes {
                let bx = x(b)
                guard bx >= from - 60 && bx <= to + 2 else { continue }
                ctx.fill(Path(CGRect(x: bx - 3.5, y: top, width: 1, height: low - top)), with: .color(Theme.ink2))
                var cx = bx + g * 0.7
                for (k, staff) in staffs.enumerated() {
                    var kx = cx
                    if let sc = c.key {
                        let sig = Notation.keySignature(for: sc)
                        r.keySignature(sig, clef: staff.clef, x: kx, bottom: metrics.bottoms[k])
                        kx += 1.15 * g * CGFloat(abs(sig.count)) + g * 0.6
                    }
                    if let m = c.meter { r.timeSignature(m.0, unit: m.1, x: kx + g * 0.6, bottom: metrics.bottoms[k]) }
                    if k == staffs.count - 1 { cx = kx }
                }
                if let sc = c.key {
                    ctx.draw(Text(sc?.spelledName ?? "no key").font(Theme.label(9)).foregroundColor(Theme.accent),
                             at: CGPoint(x: bx + 2, y: top - 2.4 * g), anchor: .leading)
                }
            }
            if staves == .grand {
                ctx.fill(Path(CGRect(x: inset - 1, y: top, width: 1, height: low - top)), with: .color(Theme.ink2))
                r.brace(x: 1, top: top, bottom: low)
            }
            for (k, staff) in staffs.enumerated() {
                r.staff(staff, bottom: metrics.bottoms[k], x: x, ppb: ppb, range: from...to, selectedClip: selectedClip)
            }
        }
    }
}

/// Paths for noteheads, stems, beams, flags, rests, accidentals and clefs.
struct ScoreRenderer {
    let ctx: GraphicsContext
    let g: CGFloat
    let ink: Color
    let faint: Color

    func y(_ pos: Int, _ bottom: CGFloat) -> CGFloat { bottom - CGFloat(pos) * g / 2 }

    func staffLines(from: CGFloat, to: CGFloat, bottom: CGFloat) {
        for l in 0..<5 {
            ctx.fill(Path(CGRect(x: from, y: bottom - CGFloat(l) * g - 0.4, width: max(0, to - from), height: 0.8)), with: .color(faint))
        }
    }

    func clef(_ c: Notation.Clef, x: CGFloat, bottom: CGFloat) {
        // Apple Symbols has both clefs; the treble's curl circles the G line, the bass's dots the F line.
        let size = c == .treble ? g * 6.3 : g * 4.1
        let glyph = Text(c == .treble ? "\u{1D11E}" : "\u{1D122}").font(.custom("Apple Symbols", size: size)).foregroundColor(ink)
        let anchorY = c == .treble ? bottom - 1.15 * g : bottom - 2.55 * g
        ctx.draw(glyph, at: CGPoint(x: x, y: anchorY), anchor: .leading)
    }

    func keySignature(_ k: Notation.KeySignature, clef: Notation.Clef, x: CGFloat, bottom: CGFloat) {
        for (i, pos) in k.positions(clef: clef).enumerated() {
            accidental(k.count > 0 ? 1 : -1, x: x + CGFloat(i) * g * 1.15 + g * 0.45, y: y(pos, bottom))
        }
    }

    func timeSignature(_ beats: Int, unit: Int, x: CGFloat, bottom: CGFloat) {
        let font = Font.system(size: g * 2.5, weight: .heavy)
        ctx.draw(Text("\(beats)").font(font).foregroundColor(ink), at: CGPoint(x: x, y: bottom - 3 * g), anchor: .center)
        ctx.draw(Text("\(unit)").font(font).foregroundColor(ink), at: CGPoint(x: x, y: bottom - g), anchor: .center)
    }

    func brace(x: CGFloat, top: CGFloat, bottom: CGFloat) {
        var p = Path()
        p.addRoundedRect(in: CGRect(x: x, y: top, width: 2.5, height: bottom - top), cornerSize: CGSize(width: 1, height: 1))
        ctx.fill(p, with: .color(ink))
    }

    /// Sharp (1), flat (−1), natural (0), double sharp (2) or double flat (−2) centered at (x, y).
    func accidental(_ a: Int, x: CGFloat, y: CGFloat) {
        var p = Path()
        let w = g * 0.42
        switch a {
        case 1, 2:
            if a == 2 {
                let s = g * 0.38
                p.move(to: CGPoint(x: x - s, y: y - s)); p.addLine(to: CGPoint(x: x + s, y: y + s))
                p.move(to: CGPoint(x: x + s, y: y - s)); p.addLine(to: CGPoint(x: x - s, y: y + s))
                ctx.stroke(p, with: .color(ink), lineWidth: g * 0.22)
                return
            }
            for dx in [-w * 0.45, w * 0.45] {
                p.move(to: CGPoint(x: x + dx, y: y - g * 1.25)); p.addLine(to: CGPoint(x: x + dx, y: y + g * 1.25))
            }
            ctx.stroke(p, with: .color(ink), lineWidth: max(0.8, g * 0.11))
            var bars = Path()
            for dy in [-g * 0.4, g * 0.4] {
                bars.move(to: CGPoint(x: x - w, y: y + dy + g * 0.18)); bars.addLine(to: CGPoint(x: x + w, y: y + dy - g * 0.18))
            }
            ctx.stroke(bars, with: .color(ink), lineWidth: g * 0.26)
        case 0:
            p.move(to: CGPoint(x: x - w * 0.5, y: y - g * 1.2)); p.addLine(to: CGPoint(x: x - w * 0.5, y: y + g * 0.45))
            p.move(to: CGPoint(x: x + w * 0.5, y: y - g * 0.45)); p.addLine(to: CGPoint(x: x + w * 0.5, y: y + g * 1.2))
            ctx.stroke(p, with: .color(ink), lineWidth: max(0.8, g * 0.11))
            var bars = Path()
            for dy in [-g * 0.33, g * 0.33] {
                bars.move(to: CGPoint(x: x - w * 0.5, y: y + dy + g * 0.12)); bars.addLine(to: CGPoint(x: x + w * 0.5, y: y + dy - g * 0.12))
            }
            ctx.stroke(bars, with: .color(ink), lineWidth: g * 0.24)
        default:
            for i in 0..<(a == -2 ? 2 : 1) {
                let ox = x - CGFloat(i) * g * 0.75 + (a == -2 ? g * 0.35 : 0)
                var f = Path()
                f.move(to: CGPoint(x: ox - w * 0.55, y: y - g * 1.5)); f.addLine(to: CGPoint(x: ox - w * 0.55, y: y + g * 0.5))
                ctx.stroke(f, with: .color(ink), lineWidth: max(0.8, g * 0.11))
                var bowl = Path()
                bowl.move(to: CGPoint(x: ox - w * 0.55, y: y + g * 0.5))
                bowl.addCurve(to: CGPoint(x: ox - w * 0.55, y: y - g * 0.15),
                              control1: CGPoint(x: ox + w * 1.3, y: y - g * 0.05), control2: CGPoint(x: ox + w * 0.6, y: y - g * 0.75))
                ctx.stroke(bowl, with: .color(ink), lineWidth: g * 0.17)
            }
        }
    }

    private func head(at c: CGPoint, hollow: Bool, whole: Bool, color: Color) {
        let w = g * (whole ? 1.55 : 1.3), h = g * 0.95
        let t = CGAffineTransform(translationX: c.x, y: c.y)
        if whole {
            var p = Path(ellipseIn: CGRect(x: -w / 2, y: -h / 2, width: w, height: h))
            p.addPath(Path(ellipseIn: CGRect(x: -w * 0.2, y: -h * 0.36, width: w * 0.4, height: h * 0.72))
                .applying(CGAffineTransform(rotationAngle: 0.9)))
            ctx.fill(p.applying(t), with: .color(color), style: FillStyle(eoFill: true))
            return
        }
        let r = CGAffineTransform(rotationAngle: -0.35)
        var p = Path(ellipseIn: CGRect(x: -w / 2, y: -h / 2, width: w, height: h)).applying(r)
        if hollow {
            p.addPath(Path(ellipseIn: CGRect(x: -w * 0.4, y: -h * 0.2, width: w * 0.8, height: h * 0.4)).applying(r))
        }
        ctx.fill(p.applying(t), with: .color(color), style: FillStyle(eoFill: true))
    }

    private func ledgers(_ pos: Int, x: CGFloat, bottom: CGFloat, color: Color) {
        let w = g * 1.0
        var l = -2
        while l >= pos { ctx.fill(Path(CGRect(x: x - w, y: y(l, bottom) - 0.5, width: 2 * w, height: 1)), with: .color(color)); l -= 2 }
        l = 10
        while l <= pos { ctx.fill(Path(CGRect(x: x - w, y: y(l, bottom) - 0.5, width: 2 * w, height: 1)), with: .color(color)); l += 2 }
    }

    private func flags(_ n: Int, stemX: CGFloat, tipY: CGFloat, down: Bool, color: Color) {
        for k in 0..<n {
            let y0 = tipY + (down ? -1 : 1) * CGFloat(k) * g * 0.8
            var f = Path()
            f.move(to: CGPoint(x: stemX, y: y0))
            f.addCurve(to: CGPoint(x: stemX + g * 0.9, y: y0 + (down ? -1 : 1) * g * 2.2),
                       control1: CGPoint(x: stemX + g * 0.1, y: y0 + (down ? -1 : 1) * g * 0.9),
                       control2: CGPoint(x: stemX + g * 1.2, y: y0 + (down ? -1 : 1) * g * 1.2))
            ctx.stroke(f, with: .color(color), lineWidth: g * 0.2)
        }
    }

    private func rest(_ e: Notation.Event, x: CGFloat, width: CGFloat, bottom: CGFloat) {
        let mid = y(4, bottom)
        if e.wholeBar || e.base >= 4 {
            let cx = e.wholeBar ? x + width / 2 : x + g
            ctx.fill(Path(CGRect(x: cx - g * 0.6, y: y(6, bottom), width: g * 1.2, height: g * 0.5)), with: .color(ink))
            return
        }
        let cx = x + g * 0.8
        switch e.base {
        case 2:
            ctx.fill(Path(CGRect(x: cx - g * 0.6, y: mid - g * 0.5, width: g * 1.2, height: g * 0.5)), with: .color(ink))
        case 1:
            var p = Path()
            p.move(to: CGPoint(x: cx - g * 0.2, y: mid - g * 1.5))
            p.addLine(to: CGPoint(x: cx + g * 0.35, y: mid - g * 0.75))
            p.addLine(to: CGPoint(x: cx - g * 0.25, y: mid - g * 0.05))
            p.addLine(to: CGPoint(x: cx + g * 0.35, y: mid + g * 0.7))
            ctx.stroke(p, with: .color(ink), style: StrokeStyle(lineWidth: g * 0.28, lineCap: .round, lineJoin: .round))
            var hook = Path()
            hook.move(to: CGPoint(x: cx + g * 0.35, y: mid + g * 0.7))
            hook.addQuadCurve(to: CGPoint(x: cx + g * 0.1, y: mid + g * 1.4), control: CGPoint(x: cx - g * 0.6, y: mid + g * 0.7))
            ctx.stroke(hook, with: .color(ink), style: StrokeStyle(lineWidth: g * 0.2, lineCap: .round))
        default:
            let n = e.base <= 0.25 ? 2 : 1
            var stem = Path()
            stem.move(to: CGPoint(x: cx + g * 0.45, y: mid - g * 0.8))
            stem.addLine(to: CGPoint(x: cx - g * 0.05, y: mid + g * (n == 2 ? 1.6 : 1.0)))
            ctx.stroke(stem, with: .color(ink), lineWidth: g * 0.16)
            for k in 0..<n {
                let dy = CGFloat(k) * g
                ctx.fill(Path(ellipseIn: CGRect(x: cx - g * 0.45 - CGFloat(k) * g * 0.2, y: mid - g * 0.9 + dy, width: g * 0.5, height: g * 0.5)), with: .color(ink))
                var arm = Path()
                arm.move(to: CGPoint(x: cx - g * 0.2 - CGFloat(k) * g * 0.2, y: mid - g * 0.5 + dy))
                arm.addQuadCurve(to: CGPoint(x: cx + g * 0.45 - CGFloat(k) * g * 0.2, y: mid - g * 0.8 + dy),
                                 control: CGPoint(x: cx + g * 0.1, y: mid - g * 0.35 + dy))
                ctx.stroke(arm, with: .color(ink), lineWidth: g * 0.14)
            }
        }
        if e.dotted { ctx.fill(Path(ellipseIn: CGRect(x: cx + g * 0.8, y: mid - g * 0.7, width: g * 0.3, height: g * 0.3)), with: .color(ink)) }
    }

    /// Notes, rests, beams and ties of one staff within `range`.
    /// `exact` draws only events starting inside `range` (a line of a wrapped sheet), not a margin past it.
    func staff(_ s: ScoreStaff, bottom: CGFloat, x: (Double) -> CGFloat, ppb: Double, range: ClosedRange<CGFloat>, selectedClip: String?, exact: Bool = false) {
        let headW = g * 1.3
        let stemLen = g * 3.4
        // Head center, stem side and stem tip for each note event.
        struct Laid { let cx: CGFloat; let down: Bool; let stemX: CGFloat; var tipY: CGFloat; let farY: CGFloat }
        var laid: [Int: Laid] = [:]
        // Beamed groups share one stem direction.
        var groupDown: [Int: Bool] = [:]
        for (k, grp) in s.beams.enumerated() { groupDown[k] = Notation.stemDown(grp.flatMap { s.positions[$0] }) }

        for (i, e) in s.events.enumerated() {
            let ex = x(e.start)
            if exact {
                guard ex >= range.lowerBound - 0.5, ex < range.upperBound - 0.5 else { continue }
            } else {
                guard ex + e.value * ppb >= range.lowerBound - 40, ex <= range.upperBound + 40 else { continue }
            }
            if e.isRest { rest(e, x: ex, width: e.value * ppb, bottom: bottom); continue }
            let color = e.clip == selectedClip && selectedClip != nil ? Theme.accent : ink
            let pos = s.positions[i]
            let down = s.beamOf[i].flatMap { groupDown[$0] } ?? Notation.stemDown(pos)
            let cx = ex + headW / 2 + g * 0.35
            let stemX = down ? cx - headW / 2 + 0.5 : cx + headW / 2 - 0.5
            let ys = pos.map { y($0, bottom) }
            let near = down ? ys.min()! : ys.max()!, far = down ? ys.max()! : ys.min()!
            let tip = down ? far + stemLen : far - stemLen
            laid[i] = Laid(cx: cx, down: down, stemX: stemX, tipY: tip, farY: near)
            // Heads (a second apart sits on the other side of the stem), ledgers, accidentals, dots.
            var prev: Int?
            for (j, p) in pos.enumerated() {
                var hx = cx
                if let q = prev, p - q == 1 { hx += down ? -headW + 1 : headW - 1; prev = nil } else { prev = p }
                ledgers(p, x: hx, bottom: bottom, color: color)
                head(at: CGPoint(x: hx, y: y(p, bottom)), hollow: e.base >= 2, whole: e.base >= 4, color: color)
                if let a = s.accidentals[i][j] { accidental(a, x: cx - headW / 2 - g * 0.75, y: y(p, bottom)) }
                if e.dotted {
                    let dy = p % 2 == 0 ? y(p + 1, bottom) : y(p, bottom)
                    ctx.fill(Path(ellipseIn: CGRect(x: cx + headW / 2 + g * 0.3, y: dy - g * 0.17, width: g * 0.34, height: g * 0.34)), with: .color(color))
                }
            }
            // Ties curve away from the stem, to the next event.
            if e.tie, i + 1 < s.events.count {
                let nx = x(s.events[i + 1].start) + headW / 2 + g * 0.35
                for yy in ys {
                    let off = (down ? -1 : 1) * g * 0.6
                    var t = Path()
                    t.move(to: CGPoint(x: cx + headW * 0.45, y: yy + off))
                    t.addQuadCurve(to: CGPoint(x: nx - headW * 0.45, y: yy + off), control: CGPoint(x: (cx + nx) / 2, y: yy + off * 2.6))
                    ctx.stroke(t, with: .color(color), lineWidth: max(1, g * 0.14))
                }
            }
            if e.base < 4 && s.beamOf[i] == nil {
                var st = Path()
                st.move(to: CGPoint(x: stemX, y: near)); st.addLine(to: CGPoint(x: stemX, y: tip))
                ctx.stroke(st, with: .color(color), lineWidth: max(0.9, g * 0.13))
                if e.base < 1 { flags(e.base <= 0.25 ? 2 : 1, stemX: stemX, tipY: tip, down: down, color: color) }
            }
        }

        // Beams: a straight line from the first stem tip to the last, stems drawn up to it.
        for grp in s.beams {
            guard let first = grp.first.flatMap({ laid[$0] }), let last = grp.last.flatMap({ laid[$0] }) else { continue }
            let down = first.down
            // Tips far enough from every head in the group.
            var y0 = first.tipY, y1 = last.tipY
            let slope = max(-g * 0.5, min(g * 0.5, y1 - y0))
            y1 = y0 + slope
            func beamY(_ sx: CGFloat) -> CGFloat {
                last.stemX == first.stemX ? y0 : y0 + (y1 - y0) * (sx - first.stemX) / (last.stemX - first.stemX)
            }
            var shift: CGFloat = 0
            for i in grp { if let l = laid[i] { shift = down ? max(shift, l.farY + stemLen - beamY(l.stemX)) : min(shift, l.farY - stemLen - beamY(l.stemX)) } }
            y0 += shift; y1 += shift
            let color = s.events[grp[0]].clip == selectedClip && selectedClip != nil ? Theme.accent : ink
            let thick = g * 0.5, dir: CGFloat = down ? -1 : 1
            for i in grp {
                guard let l = laid[i] else { continue }
                var st = Path()
                st.move(to: CGPoint(x: l.stemX, y: l.farY)); st.addLine(to: CGPoint(x: l.stemX, y: beamY(l.stemX)))
                ctx.stroke(st, with: .color(color), lineWidth: max(0.9, g * 0.13))
            }
            func beam(_ xa: CGFloat, _ xb: CGFloat, level: Int) {
                let off = dir * CGFloat(level) * g * 0.8
                var b = Path()
                b.move(to: CGPoint(x: xa, y: beamY(xa) + off))
                b.addLine(to: CGPoint(x: xb, y: beamY(xb) + off))
                b.addLine(to: CGPoint(x: xb, y: beamY(xb) + off + dir * thick))
                b.addLine(to: CGPoint(x: xa, y: beamY(xa) + off + dir * thick))
                b.closeSubpath()
                ctx.fill(b, with: .color(color))
            }
            beam(first.stemX, last.stemX, level: 0)
            // Second beam between neighboring sixteenths; a stub for a lone one.
            for (k, i) in grp.enumerated() where s.events[i].base <= 0.25 {
                guard let l = laid[i] else { continue }
                if k + 1 < grp.count, s.events[grp[k + 1]].base <= 0.25, let n = laid[grp[k + 1]] {
                    beam(l.stemX, n.stemX, level: 1)
                } else if k == 0 || s.events[grp[k - 1]].base > 0.25 {
                    let stub = g * 1.1
                    if k + 1 < grp.count { beam(l.stemX, l.stemX + stub, level: 1) } else { beam(l.stemX - stub, l.stemX, level: 1) }
                }
            }
        }
    }
}
