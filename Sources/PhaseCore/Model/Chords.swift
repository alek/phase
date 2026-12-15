import Foundation

/// A chord as a musician writes it: root, quality with extensions and alterations ("m9",
/// "maj7(#11)", "7(b9)", "6/9"), and a bass note when it isn't the root ("/E").
public struct ChordName: Equatable, Hashable, Sendable {
    public var root: Int
    public var quality: String
    /// Pitch class in the bass, when it isn't the root.
    public var bass: Int?

    public init(root: Int, quality: String, bass: Int? = nil) {
        self.root = root; self.quality = quality; self.bass = bass
    }

    /// The symbol with note names spelled in `scale` (D♭ in F minor, C♯ in A major).
    public func symbol(in scale: HarmonicSpace.Scale? = nil) -> String {
        var s = HarmonicSpace.name(root, in: scale) + quality
        if let b = bass { s += "/" + HarmonicSpace.name(b, in: scale) }
        return s
    }
}

/// A stretch of the song under one chord.
public struct ChordSpan: Equatable, Sendable {
    public var start: Double
    public var end: Double
    public var chord: ChordName
    /// Pitch classes that last through the span (bit n = pitch class n).
    public var mask: Int

    public init(start: Double, end: Double, chord: ChordName, mask: Int = 0) {
        self.start = start; self.end = end; self.chord = chord; self.mask = mask
    }
}

/// Names chords from notes, and reads the chords of a song or a part over time.
public enum Chords {
    static func pc(_ p: Int) -> Int { ((p % 12) + 12) % 12 }

    /// The chord a set of pitches spells, or nil when they don't make one (fewer than three
    /// pitch classes, other than a bare fifth). `weights` (per pitch, e.g. how long it sounds)
    /// lets brief passing notes count for less; the lowest pitch is the bass.
    public static func name(_ pitches: [Int], weights: [Double]? = nil) -> ChordName? {
        guard let low = pitches.min() else { return nil }
        var w = [Double](repeating: 0, count: 12)
        // How long each pitch class sounds (doubling it on other tracks doesn't make it more of
        // a chord tone).
        for (i, p) in pitches.enumerated() { w[pc(p)] = max(w[pc(p)], weights?[i] ?? 1) }
        let top = w.max() ?? 0
        // Notes sounding for a small share of the time are passing tones, not chord tones.
        let present = (0..<12).filter { w[$0] > 0 && w[$0] >= top * 0.35 }
        let bass = pc(low)
        guard present.count >= 2 else { return nil }
        if present.count == 2 {
            let i = pc(present[1] - present[0])
            if i == 7 { return ChordName(root: present[0], quality: "5") }
            if i == 5 { return ChordName(root: present[1], quality: "5") }
            return nil
        }
        var best: (score: Double, name: ChordName)?
        for root in present {
            guard let (quality, score) = spell(Set(present.map { pc($0 - root) })) else { continue }
            var s = score + (root == bass ? 2.2 : 0) + w[root] / max(top, 1e-9) * 0.3
            if root != bass && !present.contains(bass) { s -= 1 }
            let name = ChordName(root: root, quality: quality, bass: root == bass || !present.contains(bass) ? nil : bass)
            if best == nil || s > best!.score { best = (s, name) }
        }
        return best?.name
    }

    /// The quality for a set of intervals above a root, and how plausible that reading is.
    /// Every note must be accounted for: one the name doesn't explain counts against it, and
    /// each alteration costs more than the last (C#m(b13,add11) is F#m9 over C#).
    static func spell(_ iv: Set<Int>) -> (String, Double)? {
        let maj3 = iv.contains(4), min3 = iv.contains(3)
        let p5 = iv.contains(7), b5 = iv.contains(6), s5 = iv.contains(8)
        let b7 = iv.contains(10), maj7 = iv.contains(11), d7 = iv.contains(9)
        let n9 = iv.contains(2), b9 = iv.contains(1)
        let p4 = iv.contains(5)
        var score = 0.0
        var alts: [String] = []
        var used: Set<Int> = [0]
        func use(_ i: Int...) { for x in i where iv.contains(x) { used.insert(x) } }
        func finish(_ q: String) -> (String, Double) {
            let unexplained = iv.subtracting(used).count
            return (alts.isEmpty ? q : q + "(" + alts.joined(separator: ",") + ")", score - 0.7 * Double(alts.count) - 0.6 * Double(max(0, alts.count - 1)) - 1.5 * Double(unexplained))
        }

        if maj3 {
            use(4, 7)
            if min3 { alts.append("#9"); use(3) }
            if b9 { alts.append("b9"); use(1) }
            score += 1 + (p5 ? 0.5 : 0)
            if b5 && p5 { alts.append("#11"); use(6) }
            if s5 && p5 { alts.append("b13"); use(8) }
            let aug = s5 && !p5, flat5 = b5 && !p5
            if aug { use(8) }
            if flat5 { use(6) }
            if b7 || maj7 {
                score += 0.6
                use(10, 11, 2, 9)
                var q: String
                if maj7 {
                    q = d7 ? "maj13" : (n9 ? "maj9" : "maj7")
                    if b7 { alts.append("b7") }
                    if p4 { alts.append("11"); use(5) }
                } else {
                    q = d7 ? "13" : (p4 && n9 ? "11" : (n9 ? "9" : "7"))
                    if p4 { use(5); if !n9 && !d7 { alts.append("11") } }
                }
                if aug { q += "#5" }
                if flat5 { alts.append("b5") }
                return finish(q)
            }
            if d7 {
                use(9, 2)
                if flat5 || aug { score -= 1 }
                // A sixth chord with an eleventh is nearly always another chord over this bass.
                if p4 { alts.append("add11"); use(5); score -= 1 }
                return finish(n9 ? "6/9" : "6")
            }
            if p4 { score -= 0.4; alts.append("add11"); use(5) }
            use(2)
            if aug { return finish(n9 ? "aug(add9)" : "aug") }
            if flat5 { return finish("(b5)") }
            return finish(n9 ? "add9" : "")
        }
        if min3 {
            use(3, 7)
            score += 1 + (p5 ? 0.5 : 0)
            if b9 { alts.append("b9"); use(1) }
            // Diminished family.
            if b5 && !p5 {
                use(6)
                if d7 && !b7 { use(9); return finish("dim7") }
                if b7 { score += 0.6; use(10, 2, 5); return finish(n9 ? "m9b5" : (p4 ? "m11b5" : "m7b5")) }
                return finish("dim")
            }
            if s5 && p5 { alts.append("b13"); use(8) }
            // A minor third and a sharp fifth with no fifth is a major triad over its third.
            if s5 && !p5 { use(8); score -= (b7 || maj7) ? 0.8 : 2.5 }
            if b5 && p5 { alts.append("#11"); use(6) }
            if b7 || maj7 {
                score += 0.6
                use(10, 11, 2, 5, 9)
                let q: String
                if maj7 && !b7 {
                    q = n9 ? "m(maj9)" : "m(maj7)"
                    if p4 { alts.append("11") }
                    if d7 { alts.append("13") }
                } else {
                    q = d7 ? "m13" : (p4 ? "m11" : (n9 ? "m9" : "m7"))
                }
                return finish(q)
            }
            if d7 { use(9, 2); if p4 { alts.append("add11"); use(5) }; return finish(n9 ? "m6/9" : "m6") }
            if p4 { alts.append("add11"); use(5) }
            use(2)
            return finish(n9 ? "m(add9)" : "m")
        }
        // No third: suspended, or a bare stack.
        guard p5 || b7 else { return nil }
        use(7, 10)
        if p4 {
            score += 0.6
            use(5, 2, 9)
            if b7 { return finish(d7 ? "13sus4" : (n9 ? "9sus4" : "7sus4")) }
            if d7 { score -= 0.5 }
            return finish(n9 ? "sus4(add9)" : "sus4")
        }
        if n9 {
            score += 0.5
            use(2)
            if b7 { return finish("9sus4") }
            return finish("sus2")
        }
        if b7 && p5 { score -= 0.5; return finish("7(no3)") }
        return nil
    }

    /// The chords the given tracks play together over [from, to), one reading per beat (a bar
    /// when a beat alone is too thin to name), merged where they stay the same.
    public static func spans(_ tracks: [Track], from: Double, to: Double, meter: MeterMap) -> [ChordSpan] {
        guard to > from else { return [] }
        // Every sounding note, sorted by start.
        var notes: [(start: Double, end: Double, pitch: Int)] = []
        // Audio tracks count through the notes transcribed into their clips (transcribe_audio_clip).
        for t in tracks where t.patch.engine != .drums {
            for c in t.clips where c.end > from && c.start < to {
                notes += HarmonicSpace.sounding(c).filter { $0.end > from && $0.start < to }
            }
        }
        guard !notes.isEmpty else { return [] }
        notes.sort { $0.start < $1.start }

        func reading(_ a: Double, _ b: Double) -> (ChordName, Int)? {
            var ps: [Int] = [], ws: [Double] = []
            for n in notes {
                if n.start >= b { break }
                guard n.end > a else { continue }
                ps.append(n.pitch); ws.append(min(n.end, b) - max(n.start, a))
            }
            guard let c = name(ps, weights: ws) else { return nil }
            // Only the notes that last count toward what the chord adds.
            let top = ws.max() ?? 0
            return (c, HarmonicSpace.mask(zip(ps, ws).filter { $0.1 >= top * 0.35 }.map(\.0)))
        }

        var out: [ChordSpan] = []
        var masks: [Int] = []
        func add(_ a: Double, _ b: Double, _ r: (ChordName, Int)?) {
            guard let (c, m) = r else { return }
            if var last = out.last, last.chord == c, abs(last.end - a) < 1e-6 {
                last.end = b; out[out.count - 1] = last
                masks[masks.count - 1] |= m
            } else {
                out.append(ChordSpan(start: a, end: b, chord: c)); masks.append(m)
            }
        }
        let bars = meter.bars(from: from, to: to).map(\.beat) + [to]
        for (a, b) in zip(bars, bars.dropFirst()) where b > a {
            let barStart = max(a, from), barEnd = min(b, to)
            let whole = reading(barStart, barEnd)
            // Beat by beat; a beat too thin to name takes the bar's chord.
            var beat = barStart
            var beats: [(Double, Double, (ChordName, Int)?)] = []
            while beat < barEnd - 1e-6 {
                let e = min(beat + 1, barEnd)
                beats.append((beat, e, reading(beat, e)))
                beat = e
            }
            let named = beats.filter { $0.2 != nil }.count
            if named == 0 {
                add(barStart, barEnd, whole)
            } else {
                for (s, e, c) in beats { add(s, e, c ?? whole) }
            }
        }
        // A chord lasting a beat or less that only adds a note or two to the one before (a bass
        // walking to the next chord, a melody's passing tone) belongs to that chord.
        var i = 1
        while i < out.count {
            let short = out[i].end - out[i].start <= 1 + 1e-6
            let prev = masks[i - 1], extra = (masks[i] & ~prev).nonzeroBitCount
            let keeps = (masks[i] & prev).nonzeroBitCount
            if short && extra <= 1 && keeps >= 3 && abs(out[i - 1].end - out[i].start) < 1e-6 {
                out[i - 1].end = out[i].end
                out.remove(at: i); masks.remove(at: i)
                if i < out.count && out[i].chord == out[i - 1].chord && abs(out[i - 1].end - out[i].start) < 1e-6 {
                    out[i - 1].end = out[i].end
                    masks[i - 1] |= masks[i]
                    out.remove(at: i); masks.remove(at: i)
                }
            } else {
                i += 1
            }
        }
        for i in out.indices { out[i].mask = masks[i] }
        return out
    }
}

public extension HarmonicSpace {
    /// The chord among the ones the map knows that best stands for `span`, keeping its root:
    /// Bm9 → Bm7, Dmaj9/C# → Dmaj7.
    static func chord(of span: ChordSpan) -> Chord? {
        let m = span.mask != 0 ? span.mask : (chord(span.chord.symbol()).map(\.mask) ?? 0)
        guard m != 0 else { return nil }
        var best: Chord?, bestScore = -Double.infinity
        for c in allChords where c.root == span.chord.root {
            let matched = (m & c.mask).nonzeroBitCount
            let score = Double(matched) - 1.2 * Double(c.quality.intervals.count - matched) - 0.7 * Double(m.nonzeroBitCount - matched) - Double(c.priority) * 0.01
            if score > bestScore { bestScore = score; best = c }
        }
        return best
    }
}

public extension Project {
    /// The chords of the song: every audible pitched track together (soloed ones when any are),
    /// or one track's own chords.
    func chordSpans(track id: String? = nil, from: Double = 0, to: Double? = nil) -> [ChordSpan] {
        let soloing = tracks.contains { $0.solo }
        let chosen = id.map { i in tracks.filter { $0.id == i } } ?? tracks.filter { !$0.mute && (!soloing || $0.solo) }
        let end = to ?? (chosen.flatMap(\.clips).map(\.end).max() ?? 0)
        return Chords.spans(chosen, from: from, to: end, meter: meterMap)
    }
}
