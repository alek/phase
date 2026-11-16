import PhaseCore
import SwiftUI

/// The selected track's instrument as a fretboard, marking every note that fits the harmony:
/// chord tones to land on, scale tones to pass through, and avoid notes that clash when held.
struct FretboardView: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var live: LiveState
    @EnvironmentObject var space: HarmonyModel

    var body: some View {
        if let inst = space.instrument(studio) {
            let tuning = space.tuning(for: inst.track)
            VStack(alignment: .leading, spacing: 0) {
                HarmonyNotesHeader()
                GeometryReader { geo in
                    let layout = FretLayout(size: geo.size, strings: tuning.strings.count)
                    board(layout: layout, tuning: tuning, held: live.heldPitches[inst.track.id] ?? [])
                        .onClicks(single: { loc in
                            guard let (row, fret) = layout.hit(loc) else { return }
                            space.play(pitch: tuning.strings[layout.string(atRow: row)] + fret, studio: studio)
                        })
                }
                .padding(.horizontal, 10).padding(.bottom, 8)
            }
        } else {
            VStack(spacing: 8) {
                Text("No instrument").font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.ink)
                Text("Add a pitched track to see where its notes sit.").font(Theme.label(12)).foregroundStyle(Theme.ink2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func board(layout l: FretLayout, tuning: Tuning, held: Set<Int>) -> some View {
        let chord = space.center, scale = space.fretScale
        let names = HS.spelling(for: scale, chord: chord), intervals = HS.intervalNames(for: chord)
        let showScale = space.showScaleTones, labels = space.fretLabels
        let familyColor = chord.quality.family.color
        return Canvas { ctx, size in
            // Wood, frets and inlays.
            let boardRect = CGRect(x: l.nutX, y: l.y(0) - l.spacing / 2, width: l.x(l.frets) - l.nutX, height: l.y(l.rows - 1) - l.y(0) + l.spacing)
            ctx.fill(Path(roundedRect: boardRect, cornerRadius: 3), with: .color(Theme.inset.opacity(0.7)))
            for f in [3, 5, 7, 9, 15, 17, 19, 21] where f <= l.frets {
                let c = CGPoint(x: l.noteX(f), y: boardRect.midY)
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8)), with: .color(Theme.line))
            }
            if l.frets >= 12 {
                for dy in [-l.spacing, l.spacing] where l.rows > 2 {
                    let c = CGPoint(x: l.noteX(12), y: boardRect.midY + dy * (l.rows > 4 ? 1 : 0.5))
                    ctx.fill(Path(ellipseIn: CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8)), with: .color(Theme.line))
                }
            }
            for f in 1...l.frets {
                ctx.fill(Path(CGRect(x: l.x(f) - 1, y: boardRect.minY, width: 2, height: boardRect.height)), with: .color(Theme.ink3.opacity(0.55)))
                if [3, 5, 7, 9, 12, 15, 17, 19, 21].contains(f) {
                    ctx.draw(Text("\(f)").font(Theme.value(10)).foregroundColor(Theme.ink3), at: CGPoint(x: l.noteX(f), y: boardRect.maxY + 11))
                }
            }
            ctx.fill(Path(CGRect(x: l.nutX - 2.5, y: boardRect.minY, width: 5, height: boardRect.height)), with: .color(Theme.ink2))

            // Strings, thickest at the bottom like a tab, with their open notes at the left edge.
            for row in 0..<l.rows {
                let s = l.string(atRow: row), y = l.y(row)
                let weight = 0.8 + Double(tuning.strings.count - 1 - s) * 0.35
                ctx.fill(Path(CGRect(x: l.openX - 14, y: y - weight / 2, width: l.x(l.frets) - l.openX + 14, height: weight)), with: .color(Theme.ink3))
                ctx.draw(Text(MusicTheory.noteName(tuning.strings[s]).dropLast().description).font(Theme.label(11)).foregroundColor(Theme.ink2),
                         at: CGPoint(x: 10, y: y), anchor: .leading)
            }

            // Notes.
            let r = l.dotRadius
            for row in 0..<l.rows {
                let open = tuning.strings[l.string(atRow: row)]
                for f in 0...l.frets {
                    let pitch = open + f
                    let role = HS.role(of: pitch, chord: chord, scale: scale)
                    if role == .outside || (!showScale && (role == .scale || role == .avoid)) { continue }
                    let c = CGPoint(x: l.noteX(f), y: l.y(row))
                    let dot = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
                    let text: Color
                    switch role {
                    case .root:
                        ctx.fill(dot, with: .color(Theme.ink)); text = Theme.onInk
                    case .chord:
                        ctx.fill(dot, with: .color(familyColor)); text = .white
                    case .scale:
                        ctx.fill(dot, with: .color(Theme.surface))
                        ctx.stroke(dot, with: .color(Theme.ink2), lineWidth: 1.2); text = Theme.ink
                    default:
                        ctx.fill(dot, with: .color(Theme.surface.opacity(0.8)))
                        ctx.stroke(dot, with: .color(Theme.ink3), style: StrokeStyle(lineWidth: 1, dash: [2, 2])); text = Theme.ink3
                    }
                    if held.contains(pitch) {
                        let ring = Path(ellipseIn: CGRect(x: c.x - r - 3.5, y: c.y - r - 3.5, width: 2 * r + 7, height: 2 * r + 7))
                        ctx.stroke(ring, with: .color(Theme.accent), lineWidth: 2.5)
                    }
                    let label = labels == .intervals ? intervals[((pitch - chord.root) % 12 + 12) % 12]
                                                     : names[pitch % 12]
                    ctx.draw(Text(label).font(.system(size: max(8, min(11, r * 0.85)), weight: .semibold)).foregroundColor(text), at: c)
                }
            }
        }
    }
}

/// Above the fretboard and the keyboard: the chord, the scale it's read in, and the legend.
struct HarmonyNotesHeader: View {
    @EnvironmentObject var space: HarmonyModel
    /// The keyboard also marks the chord's voicing.
    var showsVoicing = false

    var body: some View {
        let chord = space.center
        HStack(spacing: 10) {
            Text("over").font(Theme.label(11)).foregroundStyle(Theme.ink3)
            HStack(spacing: 6) {
                Circle().fill(chord.quality.family.color).frame(width: 8, height: 8)
                Text(chord.symbol(in: space.fretScale)).font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.ink)
            }
            if let scale = space.fretScale {
                Text("in").font(Theme.label(11)).foregroundStyle(Theme.ink3)
                Text(scale.spelledName).font(Theme.title(13)).foregroundStyle(Theme.ink)
                Text(space.lens != nil ? "chosen" : space.fretScale == space.chartScale ? "track chart"
                     : (space.fretScale == space.trackKey ? (space.keyFromSection ? "section key" : "track key") : "from the song"))
                    .font(Theme.label(10)).foregroundStyle(Theme.ink3)
                    .padding(.horizontal, 6).frame(height: 16)
                    .background(Capsule().stroke(Theme.line, lineWidth: 1))
            }
            Spacer(minLength: 8)
            legend
        }
        .padding(.horizontal, 16).frame(height: 44)
    }

    private var legend: some View {
        let color = space.center.quality.family.color
        return HStack(spacing: 12) {
            legendItem("root") { Circle().fill(Theme.ink).overlay(Circle().stroke(Theme.ink3, lineWidth: 0.5)) }
            legendItem("chord") { Circle().fill(color) }
            if space.showScaleTones {
                legendItem("scale") { Circle().fill(Theme.surface).overlay(Circle().stroke(Theme.ink2, lineWidth: 1.2)) }
                legendItem("avoid") { Circle().stroke(Theme.ink3, style: StrokeStyle(lineWidth: 1, dash: [2, 2])) }
            }
            if showsVoicing { legendItem("voicing") { Capsule().fill(Theme.accent).frame(height: 4) } }
        }
        .layoutPriority(-1)
    }

    private func legendItem<S: View>(_ title: String, @ViewBuilder _ swatch: () -> S) -> some View {
        HStack(spacing: 5) {
            swatch().frame(width: 10, height: 10)
            Text(title).font(Theme.label(11)).foregroundStyle(Theme.ink2)
        }
        .fixedSize()
    }
}

/// Geometry of the fretboard: frets spaced like a real neck, highest string on top.
struct FretLayout {
    let size: CGSize
    let rows: Int
    let frets: Int
    let openX: CGFloat
    let nutX: CGFloat
    let endX: CGFloat
    let top: CGFloat
    let spacing: CGFloat

    init(size: CGSize, strings: Int) {
        self.size = size
        rows = strings
        openX = 46
        nutX = openX + 22
        endX = size.width - 12
        frets = min(22, max(12, Int((endX - nutX) / 46)))
        let bottom: CGFloat = 26
        top = 18
        spacing = rows > 1 ? min(46, (size.height - top - bottom) / CGFloat(rows - 1) * 0.92) : 30
    }

    /// Position of fret wire `f` (0 = nut), spaced by the equal-tempered rule of eighteen.
    func x(_ f: Int) -> CGFloat {
        let full = 1 - pow(2, -Double(frets) / 12)
        return nutX + (endX - nutX) * CGFloat((1 - pow(2, -Double(f) / 12)) / full)
    }

    /// Where a note at fret `f` is drawn: between its wires, or left of the nut when open.
    func noteX(_ f: Int) -> CGFloat { f == 0 ? openX : (x(f - 1) + x(f)) / 2 }

    func y(_ row: Int) -> CGFloat {
        let used = spacing * CGFloat(rows - 1)
        return top + (size.height - 26 - top - used) / 2 + spacing * CGFloat(row)
    }

    /// Row 0 is the highest string, which is the last one in the tuning.
    func string(atRow row: Int) -> Int { rows - 1 - row }

    var dotRadius: CGFloat {
        let narrowest = x(frets) - x(frets - 1)
        return max(7, min(13, spacing * 0.38, narrowest * 0.4))
    }

    func hit(_ p: CGPoint) -> (row: Int, fret: Int)? {
        let row = Int(((p.y - y(0)) / spacing).rounded())
        guard (0..<rows).contains(row), abs(p.y - y(row)) < spacing / 2 else { return nil }
        if p.x < nutX { return p.x > openX - 20 ? (row, 0) : nil }
        guard let f = (1...frets).first(where: { p.x < x($0) }) else { return nil }
        return (row, f)
    }
}
