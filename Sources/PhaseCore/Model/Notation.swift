import Foundation

/// Staff notation for a track: which clef, the key signature, how pitches sit on the staff, and
/// the notes and rests as written values (whole to 16th, dotted, tied over bar lines), so the
/// score view only has to draw. Beats are quarter notes; display is quantized to 16ths.
public enum Notation {
    typealias HS = HarmonicSpace

    public enum Clef: Sendable { case treble, bass }

    public enum Staves: Equatable, Sendable {
        case single(Clef)
        /// Treble over bass, split at middle C.
        case grand
        public var clefs: [Clef] { if case .single(let c) = self { return [c] }; return [.treble, .bass] }
    }

    /// Notes from middle C up go on the treble staff of a grand staff.
    public static let grandSplit = 60

    /// Clef for a part from its range: a grand staff when it reaches well into both.
    public static func staves(for pitches: [Int]) -> Staves {
        guard let lo = pitches.min(), let hi = pitches.max() else { return .single(.treble) }
        if lo <= 52 && hi >= 67 { return .grand }
        let sorted = pitches.sorted()
        return sorted[sorted.count / 2] >= 57 ? .single(.treble) : .single(.bass)
    }

    public static func staves(for track: Track) -> Staves {
        staves(for: track.clips.flatMap { HS.sounding($0).map(\.pitch) })
    }

    // MARK: Spelling and staff position

    /// A written pitch: letter (0 = C … 6 = B), accidental (+1 sharp, −1 flat) and octave.
    public struct Written: Equatable, Sendable {
        public let letter: Int
        public let accidental: Int
        public let octave: Int
        /// Diatonic steps from C-1: one per line or space.
        public var step: Int { octave * 7 + letter }
    }

    static let letterNames: [Character] = ["C", "D", "E", "F", "G", "A", "B"]

    /// How `pitch` is written in `scale` (G#4 in E major, Ab4 in F minor; E#4 in F# major).
    public static func written(_ pitch: Int, in scale: HarmonicSpace.Scale?) -> Written {
        written(pitch, name: HS.name(pitch, in: scale))
    }

    static func written(_ pitch: Int, name: String) -> Written {
        let letter = letterNames.firstIndex(of: name.first ?? "C") ?? 0
        let acc = name.dropFirst().reduce(0) { $0 + ($1 == "#" ? 1 : $1 == "b" ? -1 : 0) }
        // B# sounds in the octave above its letter, Cb in the one below.
        let natural = [0, 2, 4, 5, 7, 9, 11][letter]
        let octave = Int((Double(pitch - natural - acc) / 12).rounded()) - 1
        return Written(letter: letter, accidental: acc, octave: octave)
    }

    /// Staff position in half-spaces above the bottom line (0, 2, 4, 6, 8 are the lines).
    public static func position(_ w: Written, clef: Clef) -> Int {
        w.step - (clef == .treble ? 4 * 7 + 2 : 2 * 7 + 4) // E4 / G2 on the bottom line
    }

    // MARK: Key signature

    public struct KeySignature: Equatable, Sendable {
        /// Sharps (positive) or flats (negative).
        public let count: Int
        /// The accidental the signature gives each letter.
        public var accidentals: [Int] {
            var a = [Int](repeating: 0, count: 7)
            let order = count >= 0 ? KeySignature.sharpOrder : KeySignature.flatOrder
            for l in order.prefix(abs(count)) { a[l] = count >= 0 ? 1 : -1 }
            return a
        }
        /// Letters in the order the signature adds them: F C G D A E B, and B E A D G C F.
        public static let sharpOrder = [3, 0, 4, 1, 5, 2, 6]
        public static let flatOrder = [6, 2, 5, 1, 4, 0, 3]
        static let sharpTreble = [8, 5, 9, 6, 3, 7, 4]
        static let flatTreble = [4, 7, 3, 6, 2, 5, 1]

        /// Staff positions of the signature's sharps or flats, in order.
        public func positions(clef: Clef) -> [Int] {
            let t = (count >= 0 ? KeySignature.sharpTreble : KeySignature.flatTreble).prefix(abs(count))
            return t.map { clef == .treble ? $0 : $0 - 2 }
        }
    }

    /// The signature of the major key with the same notes as `scale` (D dorian: none; A harmonic
    /// minor: none, the G# written in). Scales that aren't a mode of major use their parent key.
    public static func keySignature(for scale: HarmonicSpace.Scale?) -> KeySignature {
        guard let scale else { return KeySignature(count: 0) }
        let major = HS.scaleTypes[0]
        var root: Int?
        if scale.type.intervals.count == 7 {
            root = (0..<12).first { HS.Scale(root: $0, type: major).mask == scale.mask }
        }
        if root == nil {
            let ivs = scale.type.intervals
            root = ivs.contains(3) && !ivs.contains(4) ? HS.pc(scale.root + 3) : scale.root
        }
        let key = HS.Scale(root: root!, type: major)
        let names = key.pitchClasses.map { HS.name($0, in: key) }
        let sharps = names.filter { $0.contains("#") }.count, flats = names.filter { $0.dropFirst().contains("b") }.count
        return KeySignature(count: sharps > 0 ? sharps : -flats)
    }

    // MARK: Rhythm

    public struct Event: Equatable, Sendable {
        /// Song beat where it starts.
        public let start: Double
        /// Written length in beats, dot included.
        public let value: Double
        /// Length without the dot: 4 whole, 2 half, 1 quarter, 0.5 eighth, 0.25 sixteenth.
        public let base: Double
        public let dotted: Bool
        /// Sounding pitches, low to high; empty for a rest.
        public let pitches: [Int]
        /// Tied into the next event.
        public var tie: Bool
        /// Continues a tie from the previous event.
        public var tiedIn: Bool
        /// A rest filling a whole bar (drawn as a whole rest whatever the meter).
        public let wholeBar: Bool
        /// Clip the notes come from.
        public let clip: String?
        public var isRest: Bool { pitches.isEmpty }
    }

    public struct Sounding: Sendable {
        public let start: Double
        public let end: Double
        public let pitch: Int
        public let clip: String
        public init(start: Double, end: Double, pitch: Int, clip: String) {
            self.start = start; self.end = end; self.pitch = pitch; self.clip = clip
        }
    }

    /// A track's notes as they sound, in song beats.
    public static func sounding(_ track: Track) -> [Sounding] {
        track.clips.flatMap { c in HS.sounding(c).map { Sounding(start: $0.start, end: $0.end, pitch: $0.pitch, clip: c.id) } }
    }

    static let grid = 0.25
    static let eps = 1e-6

    /// Written values that fit from `pos` beats into a bar of `barLength`, longest first: notes of
    /// a beat or more start on a beat (a dotted quarter on an eighth), shorter ones stay inside
    /// their beat so they can be beamed.
    /// Rests are never dotted, and a half rest sits on a half of the bar.
    static func pieces(from start: Double, to end: Double, barStart: Double, barLength: Double, rest: Bool = false) -> [(start: Double, value: Double, base: Double, dotted: Bool)] {
        let values: [(Double, Double, Bool)] = [(4, 4, false), (3, 2, true), (2, 2, false), (1.5, 1, true), (1, 1, false),
                                                (0.75, 0.5, true), (0.5, 0.5, false), (0.25, 0.25, false)]
        var out: [(Double, Double, Double, Bool)] = []
        var s = start
        while s < end - eps {
            let pos = s - barStart
            let onBeat = abs(pos - pos.rounded()) < eps
            let onEighth = abs(pos * 2 - (pos * 2).rounded()) < eps
            let pick = values.first { v, _, dot in
                guard v <= barLength + eps, s + v <= end + eps, !(rest && dot) else { return false }
                if rest && v == 2 { return abs(pos.truncatingRemainder(dividingBy: 2)) < eps }
                if v >= 2 { return onBeat }
                // On a beat, or on an off-beat eighth when it ends on a beat.
                if v == 1.5 { return onBeat || (onEighth && abs((pos + v) - (pos + v).rounded()) < eps) }
                if v == 1 { return onBeat }
                return floor(pos + eps) == floor(pos + v - eps)
            } ?? (grid, grid, false)
            out.append((s, pick.0, pick.1, pick.2))
            s += pick.0
        }
        return out
    }

    /// Notes and rests as written from `from` to `to` (whole bars), quantized to 16ths. Notes that
    /// start together share a stem; a note is cut short where the next one starts.
    public static func events(_ notes: [Sounding], from: Double, to: Double, beatsPerBar: Int) -> [Event] {
        var p = Project()
        p.beatsPerBar = beatsPerBar
        return events(notes, from: from, to: to, meter: MeterMap(p))
    }

    /// The same, with bars from a meter map (sections that change meter start new bars).
    public static func events(_ notes: [Sounding], from: Double, to: Double, meter: MeterMap) -> [Event] {
        func q(_ x: Double) -> Double { (x / grid).rounded() * grid }
        var byStart: [Double: [Sounding]] = [:]
        for n in notes {
            let s = q(n.start)
            guard s >= from - eps, s < to - eps else { continue }
            byStart[s, default: []].append(n)
        }
        let onsets = byStart.keys.sorted()
        // (start, end, pitches, clip); nil pitches = rest.
        var spans: [(Double, Double, [Int], String?)] = []
        var t = from
        for (i, s) in onsets.enumerated() {
            if s > t + eps { spans.append((t, s, [], nil)) }
            let group = byStart[s]!
            var e = group.map { max(q($0.end), s + grid) }.max()!
            if i + 1 < onsets.count { e = min(e, onsets[i + 1]) }
            e = min(e, to)
            spans.append((s, e, Array(Set(group.map(\.pitch))).sorted(), group[0].clip))
            t = e
        }
        if to > t + eps { spans.append((t, to, [], nil)) }

        var out: [Event] = []
        for (s, e, pitches, clip) in spans {
            var a = s
            var first = true
            while a < e - eps {
                let barStart = meter.barStart(at: a + eps)
                let barEnd = meter.nextBar(atOrAfter: a + eps)
                let bar = barEnd - barStart
                let b = min(e, barEnd)
                if pitches.isEmpty && abs(a - barStart) < eps && abs(b - barStart - bar) < eps {
                    out.append(Event(start: a, value: bar, base: bar, dotted: false, pitches: [], tie: false, tiedIn: false, wholeBar: true, clip: nil))
                } else {
                    for p in pieces(from: a, to: b, barStart: barStart, barLength: bar, rest: pitches.isEmpty) {
                        out.append(Event(start: p.start, value: p.value, base: p.base, dotted: p.dotted, pitches: pitches,
                                         tie: false, tiedIn: !pitches.isEmpty && !first, wholeBar: false, clip: clip))
                        first = false
                    }
                }
                first = false
                a = b
            }
            // Every piece of a note but the last ties into the next.
            if !pitches.isEmpty {
                var k = out.count - 1
                while k > 0, out[k].tiedIn { out[k - 1].tie = true; k -= 1 }
            }
        }
        return out
    }

    /// Runs of eighths and sixteenths inside one beat, to be beamed (indices into `events`).
    public static func beamGroups(_ events: [Event]) -> [[Int]] {
        var groups: [[Int]] = []
        var current: [Int] = []
        var beat = -1.0
        func flush() { if current.count >= 2 { groups.append(current) }; current = [] }
        for (i, e) in events.enumerated() {
            let b = floor(e.start + eps)
            if e.isRest || e.base >= 1 { flush(); beat = -1; continue }
            if b != beat { flush(); beat = b }
            current.append(i)
        }
        flush()
        return groups
    }

    /// The accidental to print before each note of each event (nil: none), given what the key
    /// signature and earlier notes in the bar already say. A note tied over a bar line keeps its
    /// accidental without repeating it.
    public static func accidentals(_ events: [Event], scale: HarmonicSpace.Scale?, beatsPerBar: Int) -> [[Int?]] {
        var p = Project()
        p.beatsPerBar = beatsPerBar
        return accidentals(events, meter: MeterMap(p)) { _ in scale }
    }

    /// The same, with bars from a meter map and the key changing along the song (`scale(at:)`).
    public static func accidentals(_ events: [Event], meter: MeterMap, scale: (Double) -> HarmonicSpace.Scale?) -> [[Int?]] {
        var bar = -1.0
        var state: [Int: Int] = [:]
        var current: HarmonicSpace.Scale?? = .none
        var key: [Int] = []
        var names: [String] = []
        return events.map { e in
            let b = meter.barStart(at: e.start + eps)
            if b != bar { bar = b; state = [:] }
            let sc = scale(e.start)
            if current == nil || current! != sc {
                current = .some(sc)
                key = keySignature(for: sc).accidentals
                names = HS.spelling(for: sc)
            }
            return e.pitches.map { p in
                let w = written(p, name: names[HS.pc(p)])
                let current = state[w.step] ?? key[w.letter]
                state[w.step] = w.accidental
                return w.accidental != current && !e.tiedIn ? w.accidental : nil
            }
        }
    }

    /// Stem goes down when the notes sit, on average, on or above the middle line.
    public static func stemDown(_ positions: [Int]) -> Bool {
        guard !positions.isEmpty else { return false }
        return Double(positions.reduce(0, +)) / Double(positions.count) >= 4
    }
}
