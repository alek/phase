import Foundation

/// Writes a harmony part against a melody, in the key at each moment of the song (section keys,
/// following key changes), and keeps entered notes in key.
public enum Harmonizer {
    public enum Style: String, CaseIterable, Sendable {
        case thirdAbove = "third_above", thirdBelow = "third_below", sixthBelow = "sixth_below", sixthAbove = "sixth_above"
        case fifthBelow = "fifth_below", octaveBelow = "octave_below", chords, counter

        public var title: String {
            switch self {
            case .thirdAbove: return "Thirds above"
            case .thirdBelow: return "Thirds below"
            case .sixthBelow: return "Sixths below"
            case .sixthAbove: return "Sixths above"
            case .fifthBelow: return "Fifths below"
            case .octaveBelow: return "Octave below"
            case .chords: return "Chords under the melody"
            case .counter: return "Counter-melody"
            }
        }
        /// Scale steps from the melody for the parallel styles.
        var steps: Int? {
            switch self {
            case .thirdAbove: return 2
            case .thirdBelow: return -2
            case .sixthBelow: return -5
            case .sixthAbove: return 5
            case .fifthBelow: return -4
            case .octaveBelow: return nil
            case .chords, .counter: return nil
            }
        }
    }

    static func pc(_ p: Int) -> Int { ((p % 12) + 12) % 12 }

    /// The scale tone nearest `pitch` (ties go up; `down` prefers below).
    public static func snap(_ pitch: Int, to scale: HarmonicSpace.Scale?, down: Bool = false) -> Int {
        guard let scale else { return pitch }
        let m = scale.mask
        if m & (1 << pc(pitch)) != 0 { return pitch }
        for d in 1...6 {
            let first = down ? pitch - d : pitch + d, second = down ? pitch + d : pitch - d
            if m & (1 << pc(first)) != 0 { return first }
            if m & (1 << pc(second)) != 0 { return second }
        }
        return pitch
    }

    /// Whether `pitch` is in `scale` (always true without one).
    public static func inKey(_ pitch: Int, _ scale: HarmonicSpace.Scale?) -> Bool {
        guard let scale else { return true }
        return scale.mask & (1 << pc(pitch)) != 0
    }

    /// `pitch` moved `steps` scale degrees (a chromatic note keeps its offset from the scale tone below it).
    public static func shift(_ pitch: Int, steps: Int, in scale: HarmonicSpace.Scale) -> Int {
        let base = snap(pitch, to: scale, down: true)
        let alter = pitch - base
        var p = base, left = steps
        while left != 0 {
            let dir = left > 0 ? 1 : -1
            repeat { p += dir } while scale.mask & (1 << pc(p)) == 0
            left -= dir
        }
        return p + alter
    }

    struct Line { var start: Double; var end: Double; var pitch: Int; var velocity: Double }

    /// The melody's top line as it sounds: overlapping notes keep the highest.
    static func melody(_ track: Track) -> [Line] {
        var notes: [Line] = []
        for c in track.clips {
            let vel = Dictionary(c.notes.map { ($0.pitch * 100_000 + Int(($0.start * 1000).rounded()), $0.velocity) }, uniquingKeysWith: { a, _ in a })
            for n in HarmonicSpace.sounding(c) {
                let v = vel[n.pitch * 100_000 + Int(((n.start - c.start) * 1000).rounded())] ?? 0.8
                notes.append(Line(start: n.start, end: n.end, pitch: n.pitch, velocity: v))
            }
        }
        notes.sort { $0.start != $1.start ? $0.start < $1.start : $0.pitch > $1.pitch }
        var out: [Line] = []
        for n in notes {
            if let last = out.last, abs(last.start - n.start) < 1e-6 { continue }
            out.append(n)
        }
        return out
    }

    /// Harmony notes (song beats) for `melody` in `style`, using `key(at:)` for each note.
    public static func harmonize(_ melodyTrack: Track, style: Style, key: (Double) -> HarmonicSpace.Scale?) -> [(start: Double, duration: Double, pitch: Int, velocity: Double)] {
        let line = melody(melodyTrack)
        guard !line.isEmpty else { return [] }
        let fallback = HarmonicSpace.keys(of: melodyTrack, limit: 1).first?.scale
        func scale(_ b: Double) -> HarmonicSpace.Scale? { key(b) ?? fallback }
        var out: [(Double, Double, Int, Double)] = []
        switch style {
        case .chords:
            // One chord per beat (or per longer note): the diatonic triad holding the melody note,
            // preferring the primary chords, voiced close below the melody.
            var b = (line[0].start).rounded(.down)
            let end = line.map(\.end).max()!
            var prev: [Int]? = nil
            while b < end - 1e-6 {
                let next = b + 1
                guard let n = line.last(where: { $0.start <= b + 1e-6 && $0.end > b + 1e-6 }) ?? line.first(where: { $0.start >= b && $0.start < next }),
                      let s = scale(n.start) else { b = next; continue }
                let chord = chordFor(n.pitch, in: s)
                let stop = line.first(where: { $0.start > b + 1e-6 && $0.start >= next - 1e-6 })?.start ?? max(next, n.end)
                let len = max(0.25, min(stop, max(next, n.end)) - b)
                var voicing = HarmonicSpace.voice(chord, from: prev)
                // Keep the chord under the melody.
                while (voicing.max() ?? 0) >= n.pitch { voicing = voicing.map { $0 - 12 } }
                while (voicing.max() ?? 0) < n.pitch - 12 { voicing = voicing.map { $0 + 12 } }
                if let p = prev, p == voicing, let lastIdx = out.indices.last, out[lastIdx].0 + out[lastIdx].1 >= b - 1e-6 {
                    // Same chord again: hold it.
                    for i in out.indices.suffix(voicing.count) { out[i].1 = b + len - out[i].0 }
                } else {
                    for p in voicing { out.append((b, len, p, n.velocity * 0.75)) }
                }
                prev = voicing
                b += len
            }
        case .counter:
            // Consonant intervals below (3rd, 6th, 10th, octave), moving against the melody
            // with the smallest leaps.
            var prev: Int?
            var prevMel: Int?
            for n in line {
                guard let s = scale(n.start) else { continue }
                let candidates = [-2, -5, -9, -7].map { shift(n.pitch, steps: $0, in: s) }.filter { n.pitch - $0 >= 3 }
                let up = prevMel.map { n.pitch > $0 } ?? true
                let pick = candidates.min { a, b in
                    func cost(_ c: Int) -> Double {
                        guard let p = prev else { return Double(abs(n.pitch - 9 - c)) }
                        let leap = Double(abs(c - p))
                        let contrary = (c - p) == 0 ? 0.5 : ((c > p) != up ? 0 : 2)
                        return leap + contrary * 2
                    }
                    return cost(a) < cost(b)
                } ?? shift(n.pitch, steps: -2, in: s)
                out.append((n.start, n.end - n.start, pick, n.velocity * 0.85))
                prev = pick
                prevMel = n.pitch
            }
        case .octaveBelow:
            for n in line { out.append((n.start, n.end - n.start, n.pitch - 12, n.velocity * 0.85)) }
        default:
            let steps = style.steps!
            for n in line {
                guard let s = scale(n.start) else { continue }
                out.append((n.start, n.end - n.start, shift(n.pitch, steps: steps, in: s), n.velocity * 0.85))
            }
        }
        return out.map { (start: $0.0, duration: $0.1, pitch: min(127, max(0, $0.2)), velocity: $0.3) }
    }

    /// The diatonic triad holding `pitch` in `scale`: tonic, subdominant and dominant first.
    static func chordFor(_ pitch: Int, in scale: HarmonicSpace.Scale) -> HarmonicSpace.Chord {
        let degrees = scale.pitchClasses
        let order = [0, 3, 4, 5, 1, 2, 6].filter { $0 < degrees.count }
        for d in order {
            let tones = [0, 2, 4].map { degrees[(d + $0) % degrees.count] }
            guard tones.contains(pc(pitch)) else { continue }
            if let c = HarmonicSpace.identify(tones.map { $0 + 60 }), c.pitchClasses.count == 3 { return c }
        }
        return HarmonicSpace.identify([pitch, shift(pitch, steps: -2, in: scale), shift(pitch, steps: -4, in: scale)]) ?? HarmonicSpace.tonic(of: scale)!
    }
}

extension Project {
    /// The pitch a note entered on `track` at `beat` becomes: unchanged, or the nearest note in
    /// the key there when the track is locked to its key.
    public func constrain(_ pitch: Int, at beat: Double, track: Track) -> Int {
        guard track.scaleLock == true, track.patch.engine != .drums else { return pitch }
        return Harmonizer.snap(pitch, to: key(at: beat, track: track))
    }
}

extension Project {
    /// Spans of [from, to) with the key in effect for `track` in each (changing at section starts).
    public func keyRegions(from: Double, to: Double, track: Track) -> [(start: Double, end: Double, scale: HarmonicSpace.Scale?)] {
        var cuts = [from] + sectionList.map(\.start).filter { $0 > from + 1e-9 && $0 < to - 1e-9 } + [to]
        cuts = Array(Set(cuts)).sorted()
        var out: [(Double, Double, HarmonicSpace.Scale?)] = []
        for (a, b) in zip(cuts, cuts.dropFirst()) {
            let s = key(at: a, track: track)
            if let last = out.last, last.2 == s { out[out.count - 1].1 = b } else { out.append((a, b, s)) }
        }
        return out.map { (start: $0.0, end: $0.1, scale: $0.2) }
    }
}
