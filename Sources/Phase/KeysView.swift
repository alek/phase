import PhaseCore
import SwiftUI

/// The harmony on a piano keyboard: every key marked by its role over the chord (root, chord
/// tone, scale tone, avoid note), the chord's voicing underlined, and notes the track is holding
/// ringed. Click a key to hear it.
struct KeysView: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var live: LiveState
    @EnvironmentObject var space: HarmonyModel

    var body: some View {
        let inst = space.instrument(studio)
        VStack(alignment: .leading, spacing: 0) {
            HarmonyNotesHeader(showsVoicing: true)
            GeometryReader { geo in
                let layout = KeyLayout(size: geo.size, center: centerPitch(inst?.track))
                board(layout, held: inst.map { live.heldPitches[$0.track.id] ?? [] } ?? [])
                    .onClicks(single: { loc in
                        if let p = layout.hit(loc) { space.play(pitch: p, studio: studio) }
                    })
            }
            .padding(.horizontal, 14).padding(.bottom, 10)
        }
    }

    /// Where the keyboard centres: between the track's notes and the chord's voicing, so both show.
    private func centerPitch(_ track: Track?) -> Int {
        let pitches = (track?.clips.flatMap { $0.notes.map(\.pitch) } ?? []) + space.voicing
        guard let lo = pitches.min(), let hi = pitches.max() else { return 60 }
        return (lo + hi) / 2
    }

    private func board(_ l: KeyLayout, held: Set<Int>) -> some View {
        let chord = space.center, scale = space.fretScale
        let showScale = space.showScaleTones, labels = space.fretLabels
        let family = chord.quality.family.color
        let voicing = Set(space.voicing)
        let names = HS.spelling(for: scale, chord: chord), intervals = HS.intervalNames(for: chord)
        return Canvas { ctx, _ in
            // Keys: whites, then blacks on top.
            for p in l.low...l.high where !KeyLayout.isBlack(p) {
                let r = l.rect(p)
                ctx.fill(Path(roundedRect: r, cornerRadius: 3), with: .color(Color(hex: 0xFBFBF9)))
                ctx.stroke(Path(roundedRect: r, cornerRadius: 3), with: .color(Theme.line), lineWidth: 1)
                if p % 12 == 0 {
                    ctx.draw(Text(MusicTheory.noteName(p)).font(Theme.value(9)).foregroundColor(Color(hex: 0x96958F)),
                             at: CGPoint(x: r.midX, y: r.maxY - 9))
                }
            }
            for p in l.low...l.high where KeyLayout.isBlack(p) {
                ctx.fill(Path(roundedRect: l.rect(p), cornerRadius: 2), with: .color(Color(hex: 0x1C1C1B)))
            }

            for p in l.low...l.high {
                let r = l.rect(p)
                let black = KeyLayout.isBlack(p)
                // The chord as voiced: a bar near the top of the key's visible part (below the
                // black keys on a white one).
                if voicing.contains(p) {
                    let y = black ? r.minY + 4 : r.minY + l.height * 0.62 + 6
                    ctx.fill(Path(roundedRect: CGRect(x: r.minX + 3, y: y, width: r.width - 6, height: 4), cornerRadius: 2),
                             with: .color(Theme.accent))
                }
                let role = HS.role(of: p, chord: chord, scale: scale)
                if role == .outside || (!showScale && (role == .scale || role == .avoid)) { continue }
                let rad = max(5, min(11, l.whiteWidth * 0.36))
                let c = CGPoint(x: r.midX, y: black ? r.maxY - rad - 6 : r.maxY - rad - 20)
                let dot = Path(ellipseIn: CGRect(x: c.x - rad, y: c.y - rad, width: 2 * rad, height: 2 * rad))
                let text: Color
                switch role {
                case .root:
                    // Keys are light or dark whatever the theme, so the root uses fixed colours.
                    ctx.fill(dot, with: .color(black ? Color.white : Color(hex: 0x1C1C1B))); text = black ? Color(hex: 0x1C1C1B) : .white
                case .chord:
                    ctx.fill(dot, with: .color(family)); text = .white
                case .scale:
                    ctx.fill(dot, with: .color(black ? Color(hex: 0x1C1C1B) : Color(hex: 0xFBFBF9)))
                    ctx.stroke(dot, with: .color(black ? Color.white.opacity(0.8) : Color(hex: 0x63625D)), lineWidth: 1.2)
                    text = black ? .white : Color(hex: 0x1C1C1B)
                default:
                    ctx.stroke(dot, with: .color(black ? Color.white.opacity(0.5) : Color(hex: 0x96958F)), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                    text = black ? Color.white.opacity(0.6) : Color(hex: 0x96958F)
                }
                if held.contains(p) {
                    let ring = Path(ellipseIn: CGRect(x: c.x - rad - 3.5, y: c.y - rad - 3.5, width: 2 * rad + 7, height: 2 * rad + 7))
                    ctx.stroke(ring, with: .color(Theme.accent), lineWidth: 2.5)
                }
                if rad >= 7 {
                    let label = labels == .intervals ? intervals[((p - chord.root) % 12 + 12) % 12] : names[p % 12]
                    ctx.draw(Text(label).font(.system(size: max(7, min(10, rad * 0.85)), weight: .semibold)).foregroundColor(text), at: c)
                }
            }
        }
    }
}

/// Geometry of the keyboard: as many octaves as fit at a playable key width, centred on a pitch.
struct KeyLayout {
    let size: CGSize
    let low: Int
    let high: Int
    let whiteWidth: CGFloat
    let height: CGFloat

    static func isBlack(_ p: Int) -> Bool { [1, 3, 6, 8, 10].contains(((p % 12) + 12) % 12) }

    init(size: CGSize, center: Int) {
        self.size = size
        // 14–30 pt white keys; between 2 and 7 octaves, inside the piano's range.
        let octaves = max(2, min(7, Int(size.width / (7 * 22))))
        var lowC = (center / 12 - octaves / 2) * 12
        lowC = max(12, min(lowC, 108 - octaves * 12))
        low = lowC
        high = lowC + octaves * 12
        let whites = (low...high).filter { !KeyLayout.isBlack($0) }.count
        whiteWidth = size.width / CGFloat(whites)
        height = min(size.height - 6, max(80, whiteWidth * 6.5))
    }

    private func whiteIndex(_ p: Int) -> Int { (low..<p).filter { !KeyLayout.isBlack($0) }.count }

    func rect(_ p: Int) -> CGRect {
        let top = (size.height - height) / 2
        if KeyLayout.isBlack(p) {
            let w = whiteWidth * 0.6
            let x = CGFloat(whiteIndex(p)) * whiteWidth - w / 2
            return CGRect(x: x, y: top, width: w, height: height * 0.62)
        }
        return CGRect(x: CGFloat(whiteIndex(p)) * whiteWidth, y: top, width: whiteWidth, height: height)
    }

    /// The key under a point: black keys first, since they sit on top.
    func hit(_ pt: CGPoint) -> Int? {
        if let b = (low...high).first(where: { KeyLayout.isBlack($0) && rect($0).contains(pt) }) { return b }
        return (low...high).first { !KeyLayout.isBlack($0) && rect($0).contains(pt) }
    }
}
