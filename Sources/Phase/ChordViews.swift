import PhaseCore
import SwiftUI

/// The song's chords, read from the notes, kept until the tracks or the form change.
@MainActor
final class ChordCache {
    static let shared = ChordCache()

    struct Reading {
        let spans: [ChordSpan]
        let key: HarmonicSpace.Scale?
        func symbol(_ c: ChordName) -> String { c.symbol(in: key) }
        func span(at beat: Double) -> ChordSpan? { spans.last { $0.start <= beat + 1e-6 && $0.end > beat } }
    }

    private var lastTracks: [Track]?
    private var lastForm: (Int, [SongSection])?
    private var lastTrackID: String?
    private var cached: Reading?
    private var perTrack: [String: (Track, Reading)] = [:]

    /// The whole song's chords (audible pitched tracks together).
    func song(_ p: Project) -> Reading {
        let form = (p.beatsPerBar, p.sectionList)
        if let c = cached, lastTracks == p.tracks, let f = lastForm, f.0 == form.0, f.1 == form.1 { return c }
        let r = Reading(spans: p.chordSpans(), key: Self.songKey(p))
        cached = r; lastTracks = p.tracks; lastForm = form
        return r
    }

    /// One track's own chords, spelled in the song's key.
    func track(_ t: Track, in p: Project) -> Reading {
        if let (old, r) = perTrack[t.id], old == t { return r }
        let r = Reading(spans: p.chordSpans(track: t.id), key: song(p).key)
        perTrack[t.id] = (t, r)
        return r
    }

    static func songKey(_ p: Project) -> HarmonicSpace.Scale? {
        if let k = p.sectionList.first(where: { $0.key != nil })?.key, let s = HarmonicSpace.scale(k) { return s }
        var all = Track(id: "song", name: "song", colorIndex: 0)
        all.clips = p.tracks.filter { $0.patch.engine != .drums && !$0.isAudio && !$0.mute }.flatMap(\.clips)
        return HarmonicSpace.keys(of: all, limit: 1).first?.scale
    }
}

/// View › Show Chord Lane.
struct ChordLaneToggle: View {
    @AppStorage("showChordLane") private var show = true
    var body: some View {
        Toggle("Show Chord Lane", isOn: $show).keyboardShortcut("k", modifiers: [.command, .option])
    }
}

struct ChordHeaderCell: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 8) {
            Text("chords").font(Theme.label(11)).foregroundStyle(Theme.ink3)
            Spacer()
            Button {
                UserDefaults.standard.set("sheet", forKey: "notesView")
                model.editorTab = .notes
            } label: {
                Image(systemName: "music.note.list").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.ink2)
            }
            .buttonStyle(.plain)
            .help("Open the lead sheet: chords over the notation, following the playhead")
        }
        .padding(.horizontal, 12)
    }
}

/// The song's chords along the timeline. Click a chord to move the playhead to it.
struct ChordLane: View {
    @EnvironmentObject var studio: Studio
    let ppb: Double
    let height: CGFloat

    var body: some View {
        let reading = ChordCache.shared.song(studio.project)
        ZStack(alignment: .topLeading) {
            ChordStrip(reading: reading, ppb: ppb, origin: 0, height: height)
            ChordCursor(reading: reading, ppb: ppb, origin: 0, height: height)
        }
        .contentShape(Rectangle())
        .onClicks(single: { loc in
            let beat = loc.x / ppb
            if let s = reading.span(at: beat) { studio.seek(s.start) } else { studio.seek(max(0, (beat * 4).rounded() / 4)) }
        })
        .help(reading.spans.isEmpty ? "Chords show here once tracks play three or more notes together"
                                    : "The song's chords, read from every audible pitched track. Click one to play from it.")
    }
}

/// Chord symbols as boxes along a strip; `origin` is the beat at x = 0.
struct ChordStrip: View, Equatable {
    let reading: ChordCache.Reading
    let ppb: Double
    let origin: Double
    let height: CGFloat
    var fontSize: CGFloat = 12

    static func == (a: Self, b: Self) -> Bool {
        a.reading.spans == b.reading.spans && a.reading.key == b.reading.key && a.ppb == b.ppb && a.origin == b.origin && a.height == b.height
    }

    var body: some View {
        Canvas { ctx, size in
            for s in reading.spans {
                let x0 = (s.start - origin) * ppb, x1 = (s.end - origin) * ppb
                guard x1 >= 0, x0 <= size.width else { continue }
                ctx.fill(Path(CGRect(x: x0, y: 3, width: 1, height: size.height - 6)), with: .color(Theme.ink3.opacity(0.6)))
                let w = x1 - x0
                guard w > 14 else { continue }
                let text = ChordText.styled(reading.symbol(s.chord), size: fontSize)
                var resolved = ctx.resolve(text)
                resolved.shading = .color(Theme.ink)
                let tw = resolved.measure(in: CGSize(width: 400, height: size.height)).width
                if tw + 8 <= w {
                    ctx.draw(resolved, at: CGPoint(x: x0 + 5, y: size.height / 2), anchor: .leading)
                } else {
                    // Too narrow: the root alone.
                    let short = ctx.resolve(Text(HarmonicSpace.name(s.chord.root, in: reading.key)).font(.system(size: fontSize - 1, weight: .semibold)).foregroundColor(Theme.ink2))
                    ctx.draw(short, at: CGPoint(x: x0 + 4, y: size.height / 2), anchor: .leading)
                }
            }
        }
        .frame(height: height)
    }
}

/// Highlights the chord under the playhead.
struct ChordCursor: View {
    @EnvironmentObject var live: LiveState
    let reading: ChordCache.Reading
    let ppb: Double
    let origin: Double
    let height: CGFloat

    var body: some View {
        if let s = reading.span(at: live.beat) {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(Theme.accent.opacity(0.14))
                .frame(width: max(2, (s.end - s.start) * ppb - 2), height: height - 4)
                .offset(x: (s.start - origin) * ppb + 1, y: 2)
                .allowsHitTesting(false)
        }
    }
}

/// Chord symbols set the way lead sheets print them: the root large, the quality smaller and
/// raised, accidentals as ♭ and ♯.
enum ChordText {
    /// "Bbmaj7(#11)" → "B♭maj7(♯11)": a "b" after a note letter or before a number is a flat.
    static func pretty(_ s: String) -> String {
        let chars = Array(s)
        var out = ""
        for (i, ch) in chars.enumerated() {
            if ch == "#" { out.append("♯"); continue }
            if ch == "b" {
                let afterLetter = i > 0 && "ABCDEFG".contains(chars[i - 1])
                let beforeNumber = i + 1 < chars.count && chars[i + 1].isNumber
                if afterLetter || beforeNumber { out.append("♭"); continue }
            }
            out.append(ch)
        }
        return out
    }

    static func styled(_ symbol: String, size: CGFloat) -> Text {
        let s = pretty(symbol)
        // Root: letter plus accidental.
        var idx = s.startIndex
        if idx < s.endIndex { idx = s.index(after: idx) }
        while idx < s.endIndex, "♭♯".contains(s[idx]) { idx = s.index(after: idx) }
        let root = String(s[..<idx])
        var rest = String(s[idx...])
        var bass = ""
        if let slash = rest.lastIndex(of: "/"), !rest.hasSuffix("6/9") {
            bass = String(rest[slash...]); rest = String(rest[..<slash])
        }
        return Text(root).font(.system(size: size, weight: .semibold))
            + Text(rest).font(.system(size: size * 0.78, weight: .medium)).baselineOffset(size * 0.28)
            + Text(bass).font(.system(size: size * 0.9, weight: .medium))
    }
}
