import Foundation

/// The neighborhood of a chord: every chord reachable by moving a few voices a few semitones
/// (voice-leading distance), how each voice moves, how the chords relate, and which scales hold them.
public enum HarmonicSpace {
    public static let rootNames = ["C", "Db", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B"]

    public enum Family: String, Sendable { case major, minor, dominant, diminished, suspended }

    public enum Tier: String, CaseIterable, Sendable {
        case triads, sevenths, all
    }

    public struct Quality: Hashable, Sendable {
        public let symbol: String
        public let intervals: [Int]
        public let family: Family
        /// Lowest tier that includes this quality.
        public let tier: Tier
    }

    /// Chord qualities in priority order: when two spellings name the same notes (C6 = Am7,
    /// Csus2 = Gsus4), the earlier quality wins.
    public static let qualities: [Quality] = [
        Quality(symbol: "", intervals: [0, 4, 7], family: .major, tier: .triads),
        Quality(symbol: "m", intervals: [0, 3, 7], family: .minor, tier: .triads),
        Quality(symbol: "7", intervals: [0, 4, 7, 10], family: .dominant, tier: .sevenths),
        Quality(symbol: "maj7", intervals: [0, 4, 7, 11], family: .major, tier: .sevenths),
        Quality(symbol: "m7", intervals: [0, 3, 7, 10], family: .minor, tier: .sevenths),
        Quality(symbol: "dim", intervals: [0, 3, 6], family: .diminished, tier: .triads),
        Quality(symbol: "m7b5", intervals: [0, 3, 6, 10], family: .diminished, tier: .sevenths),
        Quality(symbol: "dim7", intervals: [0, 3, 6, 9], family: .diminished, tier: .sevenths),
        Quality(symbol: "aug", intervals: [0, 4, 8], family: .major, tier: .triads),
        Quality(symbol: "sus4", intervals: [0, 5, 7], family: .suspended, tier: .triads),
        Quality(symbol: "sus2", intervals: [0, 2, 7], family: .suspended, tier: .triads),
        Quality(symbol: "6", intervals: [0, 4, 7, 9], family: .major, tier: .all),
        Quality(symbol: "m6", intervals: [0, 3, 7, 9], family: .minor, tier: .all),
        Quality(symbol: "mmaj7", intervals: [0, 3, 7, 11], family: .minor, tier: .all),
        Quality(symbol: "7sus4", intervals: [0, 5, 7, 10], family: .dominant, tier: .all),
        Quality(symbol: "add9", intervals: [0, 2, 4, 7], family: .major, tier: .all),
    ]

    public struct Chord: Hashable, Identifiable, Sendable {
        public let root: Int
        public let quality: Quality

        public init(root: Int, quality: Quality) { self.root = pc(root); self.quality = quality }

        public var id: String { symbol }
        public var symbol: String { HarmonicSpace.rootNames[root] + quality.symbol }
        public var pitchClasses: [Int] { quality.intervals.map { pc(root + $0) } }
        public var mask: Int { HarmonicSpace.mask(pitchClasses) }
        var priority: Int { HarmonicSpace.qualities.firstIndex(of: quality) ?? 99 }

        public func included(in tier: Tier) -> Bool {
            switch tier {
            case .triads: return quality.tier == .triads
            case .sevenths: return quality.tier != .all
            case .all: return true
            }
        }
    }

    /// One voice of a voice leading: `from` (a pitch or pitch class) moves by `delta` semitones.
    public struct Motion: Hashable, Sendable {
        public let from: Int
        public let delta: Int
        public var to: Int { from + delta }
    }

    public struct Neighbor: Identifiable, Sendable {
        public let chord: Chord
        /// Total semitones the voices move (the smallest possible).
        public let distance: Int
        public let motions: [Motion]
        public let commonTones: Int
        public let relations: [String]
        public var id: String { chord.id }
    }

    public struct ScaleType: Hashable, Sendable {
        public let name: String
        public let intervals: [Int]
    }

    public static let scaleTypes: [ScaleType] = [
        ScaleType(name: "major", intervals: [0, 2, 4, 5, 7, 9, 11]),
        ScaleType(name: "dorian", intervals: [0, 2, 3, 5, 7, 9, 10]),
        ScaleType(name: "phrygian", intervals: [0, 1, 3, 5, 7, 8, 10]),
        ScaleType(name: "lydian", intervals: [0, 2, 4, 6, 7, 9, 11]),
        ScaleType(name: "mixolydian", intervals: [0, 2, 4, 5, 7, 9, 10]),
        ScaleType(name: "minor", intervals: [0, 2, 3, 5, 7, 8, 10]),
        ScaleType(name: "locrian", intervals: [0, 1, 3, 5, 6, 8, 10]),
        ScaleType(name: "harmonic minor", intervals: [0, 2, 3, 5, 7, 8, 11]),
        ScaleType(name: "melodic minor", intervals: [0, 2, 3, 5, 7, 9, 11]),
        ScaleType(name: "lydian dominant", intervals: [0, 2, 4, 6, 7, 9, 10]),
        ScaleType(name: "phrygian dominant", intervals: [0, 1, 4, 5, 7, 8, 10]),
        ScaleType(name: "altered", intervals: [0, 1, 3, 4, 6, 8, 10]),
        ScaleType(name: "half-whole", intervals: [0, 1, 3, 4, 6, 7, 9, 10]),
        ScaleType(name: "whole tone", intervals: [0, 2, 4, 6, 8, 10]),
        ScaleType(name: "major pentatonic", intervals: [0, 2, 4, 7, 9]),
        ScaleType(name: "minor pentatonic", intervals: [0, 3, 5, 7, 10]),
        ScaleType(name: "blues", intervals: [0, 3, 5, 6, 7, 10]),
    ]

    public struct Scale: Hashable, Identifiable, Sendable {
        public let root: Int
        public let type: ScaleType

        public init(root: Int, type: ScaleType) { self.root = pc(root); self.type = type }

        public var id: String { name }
        public var name: String { "\(HarmonicSpace.rootNames[root]) \(type.name)" }
        public var pitchClasses: [Int] { type.intervals.map { pc(root + $0) } }
        public var mask: Int { HarmonicSpace.mask(pitchClasses) }
        public func contains(_ chord: Chord) -> Bool { chord.mask & mask == chord.mask }
    }

    // MARK: Basics

    static func pc(_ p: Int) -> Int { ((p % 12) + 12) % 12 }

    static func mask(_ pcs: [Int]) -> Int { pcs.reduce(0) { $0 | 1 << pc($1) } }

    /// Position of an interval on the circle of fifths: 0 = unison, 1 = a fifth up, 11 = a fifth down.
    public static func fifths(_ interval: Int) -> Int { pc(interval * 7) }

    /// Steps around the circle of fifths between two roots (0...6).
    static func fifthsDistance(_ a: Int, _ b: Int) -> Int {
        let f = fifths(b - a)
        return min(f, 12 - f)
    }

    /// Shortest signed move from a pitch to a pitch class (a tritone goes up).
    static func step(_ from: Int, to target: Int) -> Int {
        let d = pc(target - from)
        return d > 6 ? d - 12 : d
    }

    static let allChords: [Chord] = qualities.flatMap { q in (0..<12).map { Chord(root: $0, quality: q) } }

    public static func chord(_ symbol: String) -> Chord? {
        guard let pitches = try? MusicTheory.chordPitches(symbol) else { return nil }
        return identify(pitches)
    }

    // MARK: Voice leading

    /// The smallest total motion that takes the voices in `a` (pitches or pitch classes) onto the
    /// pitch classes of `b`. Every voice moves somewhere and every target is reached; when the
    /// chords differ in size, some voices split or merge.
    public static func voiceLeading(_ a: [Int], to b: [Int]) -> (cost: Int, motions: [Motion]) {
        var src = a
        if src.count > 7 { src = Array(Set(src.map(pc))).sorted() }
        let dst = Array(Set(b.map(pc))).sorted()
        guard !src.isEmpty, !dst.isEmpty else { return (0, []) }
        // Assign each element of the larger side to one of the smaller side, covering all of it.
        let forward = src.count >= dst.count
        let n = forward ? src.count : dst.count, m = forward ? dst.count : src.count
        func cost(_ i: Int, _ j: Int) -> Int { forward ? abs(step(src[i], to: dst[j])) : abs(step(src[j], to: dst[i])) }
        var idx = [Int](repeating: 0, count: n)
        var best = Int.max, bestIdx = idx
        let full = (1 << m) - 1
        while true {
            var covered = 0, total = 0
            for i in 0..<n { covered |= 1 << idx[i]; total += cost(i, idx[i]) }
            if covered == full && total < best { best = total; bestIdx = idx }
            var k = 0
            while k < n {
                idx[k] += 1
                if idx[k] < m { break }
                idx[k] = 0
                k += 1
            }
            if k == n { break }
        }
        let motions = (0..<n).map { i -> Motion in
            let (s, d) = forward ? (src[i], dst[bestIdx[i]]) : (src[bestIdx[i]], dst[i])
            return Motion(from: s, delta: step(s, to: d))
        }
        return (best, motions)
    }

    /// A playable voicing of `chord`, moved as little as possible from `previous` and kept near middle C.
    public static func voice(_ chord: Chord, from previous: [Int]?) -> [Int] {
        guard let previous, !previous.isEmpty else {
            let base = (chord.root <= 5 ? 60 : 48) + chord.root
            return chord.quality.intervals.map { base + $0 }
        }
        var out = Array(Set(voiceLeading(previous.sorted(), to: chord.pitchClasses).motions.map(\.to))).sorted()
        let center = Double(out.reduce(0, +)) / Double(out.count)
        if center > 72 { out = out.map { $0 - 12 } } else if center < 50 { out = out.map { $0 + 12 } }
        return out
    }

    // MARK: Neighborhood

    /// Every chord within `reach` semitones of voice motion from `center`, nearest first.
    /// Chords that share notes with another spelling (C6 = Am7) appear once.
    public static func neighbors(of center: Chord, reach: Int, tier: Tier, in scale: Scale? = nil) -> [Neighbor] {
        var byMask: [Int: Chord] = [:]
        for c in allChords where c.included(in: tier) && c.mask != center.mask && (scale?.contains(c) ?? true) {
            if let have = byMask[c.mask] {
                let key = (c.priority, fifthsDistance(center.root, c.root)), haveKey = (have.priority, fifthsDistance(center.root, have.root))
                if key < haveKey { byMask[c.mask] = c }
            } else {
                byMask[c.mask] = c
            }
        }
        return byMask.values.compactMap { c -> Neighbor? in
            let vl = voiceLeading(center.pitchClasses, to: c.pitchClasses)
            guard vl.cost <= reach else { return nil }
            return Neighbor(chord: c, distance: vl.cost, motions: vl.motions.filter { $0.delta != 0 },
                            commonTones: (center.mask & c.mask).nonzeroBitCount, relations: relations(from: center, to: c))
        }
        .sorted { ($0.distance, fifthsDistance(center.root, $0.chord.root), $0.chord.priority, $0.chord.root) < ($1.distance, fifthsDistance(center.root, $1.chord.root), $1.chord.priority, $1.chord.root) }
    }

    public static func neighbor(of center: Chord, _ target: Chord) -> Neighbor {
        let vl = voiceLeading(center.pitchClasses, to: target.pitchClasses)
        return Neighbor(chord: target, distance: vl.cost, motions: vl.motions.filter { $0.delta != 0 },
                        commonTones: (center.mask & target.mask).nonzeroBitCount, relations: relations(from: center, to: target))
    }

    /// Named relations from one chord to another: neo-Riemannian P/L/R, motion by fifth,
    /// secondary dominants, tritone substitution and chromatic mediants.
    public static func relations(from a: Chord, to b: Chord) -> [String] {
        let i = pc(b.root - a.root)
        let qa = a.quality.symbol, qb = b.quality.symbol
        var r: [String] = []
        if qa == "" && qb == "m" {
            if i == 0 { r.append("P parallel") }
            if i == 9 { r.append("R relative") }
            if i == 4 { r.append("L leading-tone") }
        } else if qa == "m" && qb == "" {
            if i == 0 { r.append("P parallel") }
            if i == 3 { r.append("R relative") }
            if i == 8 { r.append("L leading-tone") }
        }
        if i == 5 { r.append(a.quality.family == .dominant ? "resolves V → I" : "down a fifth") }
        if i == 7 { r.append("up a fifth") }
        if i == 6 && qa == "7" && qb == "7" { r.append("tritone sub") }
        if qb == "7" && i != 0 && i != 5 && i != 6 { r.append("V7 of \(rootNames[pc(b.root + 5)])") }
        if [3, 4, 8, 9].contains(i) && qa == qb && (qa == "" || qa == "m") { r.append("chromatic mediant") }
        if i == 0 && !r.contains("P parallel") { r.append("same root") }
        return r
    }

    /// Scales that contain every note of `chord`: those rooted on the chord first, then by
    /// distance around the circle of fifths.
    public static func scales(containing chord: Chord) -> [Scale] {
        var out: [Scale] = []
        for root in 0..<12 {
            for t in scaleTypes {
                let s = Scale(root: root, type: t)
                if s.contains(chord) { out.append(s) }
            }
        }
        func key(_ s: Scale) -> (Int, Int, Int) {
            (s.root == chord.root ? 0 : 1, fifthsDistance(chord.root, s.root), scaleTypes.firstIndex(of: s.type) ?? 0)
        }
        return out.sorted { key($0) < key($1) }
    }

    /// Parses "D dorian", "Bb harmonic minor", "A minor_pentatonic".
    public static func scale(_ s: String) -> Scale? {
        let parts = s.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1)
        guard parts.count == 2, let (root, rest) = MusicTheory.parsePitchClass(parts[0]), rest.isEmpty else { return nil }
        let name = parts[1].lowercased().replacingOccurrences(of: "_", with: " ")
        let aliases = ["ionian": "major", "aeolian": "minor", "natural minor": "minor"]
        guard let t = scaleTypes.first(where: { $0.name == (aliases[name] ?? name) }) else { return nil }
        return Scale(root: root, type: t)
    }

    // MARK: Reading harmony

    /// A clip's notes as the engine plays them, in song beats: notes starting outside the clip
    /// are silent, and notes running past its end are cut there.
    public static func sounding(_ clip: Clip) -> [(start: Double, end: Double, pitch: Int)] {
        clip.notes.compactMap { n in
            guard n.start >= 0, n.start < clip.length else { return nil }
            return (clip.start + n.start, clip.start + min(n.start + n.duration, clip.length), n.pitch)
        }
    }

    /// The catalog chord that best explains a set of pitches, preferring the bass note as root.
    public static func identify(_ pitches: [Int]) -> Chord? {
        let pcs = mask(pitches)
        guard pcs.nonzeroBitCount >= 2, let low = pitches.min() else { return nil }
        let bass = pc(low)
        var best: Chord?, bestScore = -Double.infinity
        for c in allChords {
            let matched = (pcs & c.mask).nonzeroBitCount
            let missing = c.quality.intervals.count - matched
            let extra = pcs.nonzeroBitCount - matched
            let score = Double(matched) - 1.2 * Double(missing) - 0.7 * Double(extra) + (c.root == bass ? 0.5 : 0) - Double(c.priority) * 0.01
            if score > bestScore { bestScore = score; best = c }
        }
        return best
    }

    /// Whether `chord` can describe `pitches`: always when fewer than three pitch classes sound,
    /// else when it shares at least two of them. A harmony chart written before the notes
    /// changed fails this, and the notes win.
    public static func agrees(_ chord: Chord, with pitches: [Int]) -> Bool {
        let m = mask(pitches)
        return m.nonzeroBitCount < 3 || (chord.mask & m).nonzeroBitCount >= 2
    }

    /// Pitches sounding at `beat` on audible, pitched tracks other than `excluding`. Falls back to
    /// notes that start within the next beat when fewer than two pitch classes are held right at `beat`.
    public static func pitches(in project: Project, at beat: Double, excluding: String? = nil) -> [Int] {
        let soloing = project.tracks.contains { $0.solo }
        func collect(_ from: Double, _ to: Double) -> [Int] {
            var out: [Int] = []
            for t in project.tracks where t.patch.engine != .drums && !t.mute && (!soloing || t.solo) && t.id != excluding {
                for c in t.clips where c.start < to && c.end > from {
                    for n in sounding(c) where n.start < to && n.end > from { out.append(n.pitch) }
                }
            }
            return out
        }
        let now = collect(beat, beat + 0.001)
        return mask(now).nonzeroBitCount >= 2 ? now : collect(beat, beat + 1)
    }

    /// How much each pitch class sounds (in beats) on pitched tracks within `radius` beats of
    /// `beat`, plus a lighter share of the whole song so the overall key settles notes the
    /// passage leaves out. Used to tell which key the song is in.
    public static func pitchWeights(in project: Project, around beat: Double, radius: Double = 8) -> [Double] {
        let soloing = project.tracks.contains { $0.solo }
        func collect(_ from: Double, _ to: Double) -> [Double] {
            var w = [Double](repeating: 0, count: 12)
            for t in project.tracks where t.patch.engine != .drums && !t.mute && (!soloing || t.solo) {
                for c in t.clips where c.start < to && c.end > from {
                    for n in sounding(c) {
                        let a = max(from, n.start), b = min(to, n.end)
                        if b > a { w[pc(n.pitch)] += b - a }
                    }
                }
            }
            return w
        }
        let near = collect(beat - radius, beat + radius), song = collect(-.infinity, .infinity)
        let songTotal = max(song.reduce(0, +), 1e-9), nearTotal = near.reduce(0, +)
        // Normalized so the passage counts three times as much as the song around it.
        return (0..<12).map { (nearTotal > 0 ? 3 * near[$0] / nearTotal : 0) + song[$0] / songTotal }
    }

    /// The seven-note scale holding `chord` that best matches the notes the song plays. Ties go
    /// to scales rooted on the chord, then to the more common modes.
    public static func bestScale(for chord: Chord, weights: [Double]) -> Scale? {
        let common = ["major", "minor", "dorian", "mixolydian", "lydian", "phrygian", "harmonic minor", "melodic minor", "locrian"]
        let candidates = scales(containing: chord)
            .filter { common.contains($0.type.name) }
            .sorted { ($0.root == chord.root ? 0 : 1, common.firstIndex(of: $0.type.name)!) < ($1.root == chord.root ? 0 : 1, common.firstIndex(of: $1.type.name)!) }
        var best: Scale?, bestScore = -Double.infinity
        for s in candidates {
            let m = s.mask
            let score = (0..<12).reduce(0.0) { $0 + (m & (1 << $1) != 0 ? weights[$1] : -1.5 * weights[$1]) }
            if score > bestScore + 1e-9 { bestScore = score; best = s }
        }
        return best
    }

    // MARK: Keys

    /// A key (scale) that explains a part, with the share of its sounding time inside the scale.
    public struct KeyFit: Identifiable, Sendable {
        public let scale: Scale
        public let fit: Double
        public var id: String { scale.id }
    }

    /// How long each pitch class sounds in a track's clips, in beats, between `from` and `to`.
    public static func pitchWeights(of track: Track, from: Double = -.infinity, to: Double = .infinity) -> [Double] {
        var w = [Double](repeating: 0, count: 12)
        for c in track.clips where c.start < to && c.end > from {
            for n in sounding(c) {
                let a = max(from, n.start), b = min(to, n.end)
                if b > a { w[pc(n.pitch)] += b - a }
            }
        }
        return w
    }

    /// Keys a track's own notes are in, best first. Pitch sets fit several modes equally
    /// (C major = A minor = D dorian…), so the tonic is read from emphasis: which pitch class
    /// sounds longest, starts and ends the part, and sits lowest.
    public static func keys(of track: Track, limit: Int = 3) -> [KeyFit] {
        guard track.patch.engine != .drums, !track.isAudio else { return [] }
        let notes = track.clips.flatMap(sounding).sorted { $0.start < $1.start }
        guard !notes.isEmpty else { return [] }
        let w = pitchWeights(of: track)
        let total = max(w.reduce(0, +), 1e-9)
        let lowest = notes.map(\.pitch).min().map(pc)
        let common: [String: Double] = ["major": 0, "minor": 0, "harmonic minor": 0.03, "dorian": 0.05, "mixolydian": 0.05,
                                        "melodic minor": 0.06, "lydian": 0.08, "phrygian": 0.08, "locrian": 0.2]
        var fits: [(KeyFit, Double)] = []
        for type in scaleTypes {
            guard let penalty = common[type.name] else { continue }
            for root in 0..<12 {
                let s = Scale(root: root, type: type)
                let m = s.mask
                let inside = (0..<12).reduce(0.0) { $0 + (m & (1 << $1) != 0 ? w[$1] : 0) } / total
                var tonic = (w[root] + 0.5 * w[pc(root + 7)]) / total
                if pc(notes.first!.pitch) == root { tonic += 0.15 }
                if pc(notes.last!.pitch) == root { tonic += 0.15 }
                if lowest == root { tonic += 0.15 }
                fits.append((KeyFit(scale: s, fit: inside), inside * 10 + tonic - penalty))
            }
        }
        return fits.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
    }

    /// The triad built on a scale's root from its own notes (Am for A minor, D for D mixolydian).
    public static func tonic(of scale: Scale) -> Chord? {
        let m = scale.mask
        let third = m & (1 << pc(scale.root + 4)) != 0 ? 4 : 3
        let fifth = m & (1 << pc(scale.root + 7)) != 0 ? 7 : 6
        return identify([scale.root + 48, scale.root + 48 + third, scale.root + 48 + fifth])
    }

    /// The chord a track itself plays around `beat` (looking a bar ahead), if it plays one.
    public static func chord(of track: Track, at beat: Double, span: Double = 4) -> Chord? {
        var pitches: [Int] = []
        for c in track.clips where c.start <= beat + span && c.end > beat {
            for n in sounding(c) where n.start < beat + span && n.end > beat { pitches.append(n.pitch) }
        }
        return mask(pitches).nonzeroBitCount >= 3 ? identify(pitches) : nil
    }

    /// Roman numeral of `chord` in `scale` ("vi", "V7", "♭VII"), cased by the chord's third.
    public static func numeral(of chord: Chord, in scale: Scale) -> String {
        let names = ["I", "♭II", "II", "♭III", "III", "IV", "♯IV", "V", "♭VI", "VI", "♭VII", "VII"]
        var n = names[pc(chord.root - scale.root)]
        if [.minor, .diminished].contains(chord.quality.family) { n = n.lowercased() }
        let suffix: [String: String] = ["": "", "m": "", "dim": "°", "m7": "7", "m7b5": "ø7", "dim7": "°7", "aug": "+", "m6": "6", "mmaj7": "maj7"]
        return n + (suffix[chord.quality.symbol] ?? chord.quality.symbol)
    }

    // MARK: Note roles

    public enum NoteRole: Sendable { case root, chord, scale, avoid, outside }

    /// Interval names above a chord root.
    public static let intervalNames = ["R", "♭2", "2", "♭3", "3", "4", "♭5", "5", "♭6", "6", "♭7", "7"]

    /// What a pitch class is over `chord` in `scale`: a chord tone, a scale tone, an avoid note
    /// (a scale tone a half step above a chord tone, which clashes when held) or outside both.
    public static func role(of pitchClass: Int, chord: Chord, scale: Scale?) -> NoteRole {
        let p = pc(pitchClass)
        if p == chord.root { return .root }
        if chord.mask & (1 << p) != 0 { return .chord }
        guard let scale, scale.mask & (1 << p) != 0 else { return .outside }
        return chord.mask & (1 << pc(p - 1)) != 0 ? .avoid : .scale
    }

    // MARK: Spelling

    private static let letters = ["C", "D", "E", "F", "G", "A", "B"]
    private static let letterPCs = [0, 2, 4, 5, 7, 9, 11]
    private static let sharpNames = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
    private static let flatNames = ["C", "Db", "D", "Eb", "E", "F", "Gb", "G", "Ab", "A", "Bb", "B"]

    private static func accidental(_ a: Int) -> String {
        a > 0 ? String(repeating: "#", count: a) : String(repeating: "b", count: -a)
    }

    /// The seven-note scale whose letters spell `scale`: itself, or the major or minor scale on
    /// its root for pentatonics, blues and the symmetric scales.
    private static func frame(of scale: Scale) -> [Int] {
        if scale.type.intervals.count == 7 { return scale.type.intervals }
        let minorish = scale.type.intervals.contains(3) && !scale.type.intervals.contains(4)
        return minorish ? [0, 2, 3, 5, 7, 8, 10] : [0, 2, 4, 5, 7, 9, 11]
    }

    /// Names for all twelve pitch classes in `scale`, each scale degree on its own letter
    /// (E major: F#, G#, C#, D#; F minor: Bb, Db, Eb). Notes outside the scale take the key's
    /// accidental. Without a scale, the usual mix (C#/Db as Db, F#/Gb as F#).
    public static func spelling(for scale: Scale?) -> [String] {
        guard let scale else { return rootNames }
        let steps = frame(of: scale)
        var best: (cost: Int, names: [String])?
        // The root on its own letter, or as a sharp or flat of a neighbor: keep the one that
        // needs the fewest accidentals (Db major over C# major, F# major over Gb major).
        for (li, lpc) in letterPCs.enumerated() {
            let rootAcc = step(lpc, to: scale.root)
            guard abs(rootAcc) <= 1 else { continue }
            var names = [String?](repeating: nil, count: 12)
            var cost = 0, sharps = 0, flats = 0
            for (d, iv) in steps.enumerated() {
                let pcv = pc(scale.root + iv), l = (li + d) % 7
                let a = step(letterPCs[l], to: pcv)
                cost += abs(a) == 1 ? 1 : abs(a) * 10
                if a > 0 { sharps += 1 } else if a < 0 { flats += 1 }
                names[pcv] = letters[l] + accidental(a)
            }
            // Notes outside the scale, by their degree above the tonic: ♭2, ♭3/3, ♯4, ♭6/6, ♭7/7
            // (A minor: C#, F#, G#, Bb; C major: Db, Eb, F#, Ab, Bb).
            let fill = sharps > flats ? sharpNames : flats > sharps ? flatNames : rootNames
            let degreeOf = [1: 1, 3: 2, 4: 2, 6: 3, 8: 5, 9: 5, 10: 6, 11: 6]
            let full = (0..<12).map { p -> String in
                if let n = names[p] { return n }
                if let d = degreeOf[pc(p - scale.root)] {
                    let l = (li + d) % 7, a = step(letterPCs[l], to: p)
                    if abs(a) == 1 { return letters[l] + accidental(a) }
                }
                return fill[p]
            }
            // Ties prefer the usual name of the root.
            let rank = cost * 2 + (rootNames[scale.root] == letters[li] + accidental(rootAcc) ? 0 : 1)
            if best == nil || rank < best!.cost { best = (rank, full) }
        }
        return best?.names ?? rootNames
    }

    /// Names in `scale` with `chord`'s notes spelled as the chord stacks them: in A minor the
    /// third of E is G#, not Ab. Chord tones the scale holds keep the scale's names.
    public static func spelling(for scale: Scale?, chord: Chord) -> [String] {
        var names = spelling(for: scale)
        let root = names[chord.root]
        guard let li = letters.firstIndex(of: String(root.prefix(1))) else { return names }
        let ivs = chord.quality.intervals
        // Letters above the root: 2nd, 3rd, 4th, 5th, 6th, 7th; dim7's 9 semitones is a 7th.
        let degree = [0: 0, 1: 1, 2: 1, 3: 2, 4: 2, 5: 3, 6: 4, 7: 4, 8: 4, 9: ivs == [0, 3, 6, 9] ? 6 : 5, 10: 6, 11: 6]
        for iv in ivs where iv != 0 {
            let p = pc(chord.root + iv)
            if let scale, scale.mask & (1 << p) != 0 { continue }
            let l = (li + degree[iv]!) % 7
            let a = step(letterPCs[l], to: p)
            if abs(a) <= (iv == 9 ? 2 : 1) { names[p] = letters[l] + accidental(a) }
        }
        return names
    }

    /// A pitch class's name in `scale`.
    public static func name(_ pitchClass: Int, in scale: Scale?) -> String { spelling(for: scale)[pc(pitchClass)] }

    /// A pitch with its octave, spelled in `scale` ("G#4" in E major, "Ab4" in F minor), and
    /// as `chord` stacks it when the scale doesn't hold it.
    public static func noteName(_ pitch: Int, in scale: Scale?, chord: Chord? = nil) -> String {
        // B# and Cb belong to the octave of the letter, not the pitch.
        let n = (chord.map { spelling(for: scale, chord: $0) } ?? spelling(for: scale))[pc(pitch)]
        let octave = pitch / 12 - 1 + (n.hasPrefix("B#") || n.hasPrefix("B##") ? -1 : n.hasPrefix("Cb") ? 1 : 0)
        return n + String(octave)
    }

    /// Interval names above a chord's root, spelled for the chord: the tritone is ♭5 over a
    /// chord without a perfect fifth and ♯4 over one with it; the minor sixth is ♯5 over an
    /// augmented chord.
    public static func intervalNames(for chord: Chord) -> [String] {
        var names = intervalNames
        let ivs = Set(chord.quality.intervals)
        if ivs.contains(7) && !ivs.contains(6) { names[6] = "♯4" }
        if ivs.contains(8) && !ivs.contains(7) { names[8] = "♯5" }
        return names
    }
}

extension HarmonicSpace.Chord {
    /// The chord's symbol with its root spelled in `scale` (C#m in A major, not Dbm).
    public func symbol(in scale: HarmonicSpace.Scale?) -> String { HarmonicSpace.name(root, in: scale) + quality.symbol }
    /// The chord's notes spelled in `scale`.
    public func noteNames(in scale: HarmonicSpace.Scale?) -> [String] {
        let names = HarmonicSpace.spelling(for: scale, chord: self)
        return pitchClasses.map { names[$0] }
    }
}

extension HarmonicSpace.Scale {
    /// The scale's name with its root spelled the way its notes are ("Db major", "G# minor").
    public var spelledName: String { "\(HarmonicSpace.name(root, in: self)) \(type.name)" }
}
