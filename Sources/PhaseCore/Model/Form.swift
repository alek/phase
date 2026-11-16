import Foundation

// MARK: Sections

/// A stretch of the song (Intro, Verse, Drop…) from `start` to the next section. Each setting
/// left nil carries on from the section before (or the project's own tempo and meter).
public struct SongSection: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    /// Beat where the section starts; always on a bar line.
    public var start: Double
    public var colorIndex: Int?
    /// Tempo at the section's start.
    public var tempo: Double?
    /// Tempo reached at the section's end: a linear ramp (accelerando or ritardando).
    public var rampTo: Double?
    public var beatsPerBar: Int?
    public var beatUnit: Int?
    public var groove: Groove?
    /// Key or scale of the section ("E major", "D dorian").
    public var key: String?
    /// Length in beats. Only the last section uses it; the others end where the next starts.
    public var length: Double?

    public init(id: String, name: String, start: Double, tempo: Double? = nil, rampTo: Double? = nil, beatsPerBar: Int? = nil,
                beatUnit: Int? = nil, groove: Groove? = nil, key: String? = nil, colorIndex: Int? = nil) {
        self.id = id; self.name = name; self.start = start; self.tempo = tempo; self.rampTo = rampTo
        self.beatsPerBar = beatsPerBar; self.beatUnit = beatUnit; self.groove = groove; self.key = key; self.colorIndex = colorIndex
    }
}

/// How notes sit against the grid: swing, a push or lay-back, accents and humanizing.
public struct Groove: Codable, Equatable, Sendable {
    /// Share of each pair of grid steps the first step takes: 0.5 straight, 0.667 triplet shuffle.
    public var swing: Double
    /// Grid step in beats: 0.5 swings 8ths, 0.25 swings 16ths.
    public var grid: Double
    /// Shift of every note in beats: negative pushes ahead, positive lays back.
    public var push: Double
    /// Random timing spread, 0…1 (1 = up to ±0.03 beats).
    public var humanize: Double
    /// Random velocity spread, 0…1 (1 = up to ±0.15).
    public var velocityHumanize: Double
    /// Velocity accent on the beat, 0…1; offbeats are softened as much.
    public var accent: Double

    public init(swing: Double = 0.5, grid: Double = 0.5, push: Double = 0, humanize: Double = 0, velocityHumanize: Double = 0, accent: Double = 0) {
        self.swing = swing; self.grid = grid; self.push = push; self.humanize = humanize
        self.velocityHumanize = velocityHumanize; self.accent = accent
    }

    public static let straight = Groove()

    /// Named feels, in menu order.
    public static let presets: [(name: String, groove: Groove)] = [
        ("Straight", Groove()),
        ("Light swing", Groove(swing: 0.56)),
        ("Swing", Groove(swing: 0.62)),
        ("Shuffle", Groove(swing: 2.0 / 3)),
        ("Hard shuffle", Groove(swing: 0.72)),
        ("16th swing", Groove(swing: 0.58, grid: 0.25)),
        ("MPC 54%", Groove(swing: 0.54, grid: 0.25)),
        ("MPC 62%", Groove(swing: 0.62, grid: 0.25)),
        ("MPC 71%", Groove(swing: 0.71, grid: 0.25)),
        ("Laid back", Groove(push: 0.03, humanize: 0.3, velocityHumanize: 0.2)),
        ("Pushed", Groove(push: -0.02, accent: 0.2)),
        ("Humanized", Groove(humanize: 0.6, velocityHumanize: 0.5)),
        ("Accented", Groove(accent: 0.5)),
        ("Swung & human", Groove(swing: 0.6, humanize: 0.4, velocityHumanize: 0.35, accent: 0.2)),
    ]

    public static func preset(_ name: String) -> Groove? {
        let n = name.lowercased().replacingOccurrences(of: "_", with: " ")
        return presets.first { $0.name.lowercased() == n }?.groove
    }

    /// The preset this groove matches, if any.
    public var presetName: String? { Groove.presets.first { $0.groove == self }?.name }

    public var isStraight: Bool { self == .straight }

    /// Where a note at `beat` lands: swing moves the second step of each grid pair later and
    /// stretches the time around it (piecewise linear, so 16ths inside swung 8ths move too).
    public func swung(_ beat: Double, from origin: Double = 0) -> Double {
        guard swing != 0.5, grid > 0 else { return beat }
        let pair = 2 * grid
        let rel = beat - origin
        let k = (rel / pair).rounded(.down)
        let x = rel - k * pair
        let s = min(max(swing, 0.25), 0.8)
        let y = x <= grid ? x / grid * s * pair : s * pair + (x - grid) / grid * (1 - s) * pair
        return origin + k * pair + y
    }
}

// MARK: Tempo and meter maps

/// Tempo over the song: constant or linear ramps (tempo linear in beats) between section starts.
public struct TempoMap: Equatable, Sendable {
    struct Segment: Equatable, Sendable {
        var start: Double
        var end: Double
        var t0: Double
        var t1: Double
        var slope: Double { end.isFinite && end > start ? (t1 - t0) / (end - start) : 0 }
        func tempo(at b: Double) -> Double { t0 + slope * (b - start) }
    }
    var segments: [Segment]

    public init(constant tempo: Double) {
        segments = [Segment(start: 0, end: .infinity, t0: max(tempo, 1), t1: max(tempo, 1))]
    }

    public init(_ p: Project) {
        let base = max(p.tempo, 1)
        let sections = p.sectionList
        guard !sections.isEmpty else { segments = [Segment(start: 0, end: .infinity, t0: base, t1: base)]; return }
        var segs: [Segment] = []
        var current = base
        if sections[0].start > 0 { segs.append(Segment(start: 0, end: sections[0].start, t0: base, t1: base)) }
        for (i, s) in sections.enumerated() {
            let t0 = max(s.tempo ?? current, 1)
            let isLast = i == sections.count - 1
            let end = isLast ? (s.rampTo != nil ? p.sectionEnd(s) : .infinity) : sections[i + 1].start
            let t1 = max(s.rampTo ?? t0, 1)
            segs.append(Segment(start: s.start, end: end, t0: t0, t1: t1))
            current = t1
        }
        if let last = segs.last, last.end.isFinite {
            segs.append(Segment(start: last.end, end: .infinity, t0: last.t1, t1: last.t1))
        }
        segments = segs
    }

    public var isConstant: Bool { segments.count == 1 }

    private func segment(at b: Double) -> Segment {
        var lo = 0, hi = segments.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if segments[mid].start <= b { lo = mid } else { hi = mid - 1 }
        }
        return segments[lo]
    }

    /// Beats per minute at `beat`.
    public func tempo(at beat: Double) -> Double { segment(at: max(0, beat)).tempo(at: max(0, beat)) }

    private static func seconds(in s: Segment, _ a: Double, _ b: Double) -> Double {
        let k = s.slope
        if abs(k) < 1e-12 { return (b - a) * 60 / s.t0 }
        return 60 / k * log(s.tempo(at: b) / s.tempo(at: a))
    }

    /// Seconds between two beats.
    public func seconds(from a: Double, to b: Double) -> Double {
        if b < a { return -seconds(from: b, to: a) }
        var t = 0.0, x = a
        for s in segments where s.end > a && s.start < b {
            let lo = max(x, s.start), hi = min(b, s.end)
            if hi > lo { t += TempoMap.seconds(in: s, lo, hi); x = hi }
        }
        return t
    }

    /// Seconds from the song's start to `beat`.
    public func time(at beat: Double) -> Double { seconds(from: 0, to: beat) }

    /// The beat `seconds` after `from`.
    public func beat(after from: Double, seconds: Double) -> Double {
        var left = seconds, b = from
        for s in segments where s.end > b {
            let lo = max(b, s.start)
            let span = s.end.isFinite ? TempoMap.seconds(in: s, lo, s.end) : .infinity
            if span >= left {
                let k = s.slope, t = s.tempo(at: lo)
                if abs(k) < 1e-12 { return lo + left * t / 60 }
                return s.start + (t * exp(k * left / 60) - s.t0) / k
            }
            left -= span
            b = s.end
        }
        return b
    }
}

/// Where bars fall: each section with a meter starts its own run of bars at its start.
public struct MeterMap: Sendable {
    struct Run: Sendable { var start: Double; var beatsPerBar: Int; var beatUnit: Int; var firstBar: Int }
    let runs: [Run]

    public init(_ p: Project) {
        var runs = [Run(start: 0, beatsPerBar: max(1, p.beatsPerBar), beatUnit: p.beatUnit, firstBar: 0)]
        for s in p.sectionList where s.beatsPerBar != nil && s.start > 0 {
            let r = runs[runs.count - 1]
            let bars = Int(((s.start - r.start) / Double(r.beatsPerBar)).rounded(.up))
            runs.append(Run(start: s.start, beatsPerBar: max(1, s.beatsPerBar!), beatUnit: s.beatUnit ?? r.beatUnit, firstBar: r.firstBar + bars))
        }
        if let first = p.sectionList.first, first.start == 0, let bpb = first.beatsPerBar {
            runs[0].beatsPerBar = max(1, bpb)
            runs[0].beatUnit = first.beatUnit ?? runs[0].beatUnit
        }
        self.runs = runs
    }

    private func run(at b: Double) -> Run { runs.last { $0.start <= b + 1e-9 } ?? runs[0] }

    public var isUniform: Bool { runs.count == 1 }
    public func beatsPerBar(at b: Double) -> Int { run(at: b).beatsPerBar }
    public func meter(at b: Double) -> (Int, Int) { let r = run(at: b); return (r.beatsPerBar, r.beatUnit) }

    /// Zero-based bar index at `b` and the beat in it.
    public func position(at b: Double) -> (bar: Int, beatInBar: Double) {
        let r = run(at: b)
        let k = ((b - r.start) / Double(r.beatsPerBar) + 1e-9).rounded(.down)
        return (r.firstBar + Int(k), b - r.start - k * Double(r.beatsPerBar))
    }

    /// Start beat of the bar containing `b`.
    public func barStart(at b: Double) -> Double {
        let r = run(at: b)
        return r.start + ((b - r.start) / Double(r.beatsPerBar) + 1e-9).rounded(.down) * Double(r.beatsPerBar)
    }

    /// The bar start at or after `b`.
    public func nextBar(atOrAfter b: Double) -> Double {
        let s = barStart(at: b)
        return s >= b - 1e-9 ? s : min(s + Double(beatsPerBar(at: b)), runs.first { $0.start > b + 1e-9 }?.start ?? .infinity)
    }

    /// Bar starts in [from, to] with their zero-based numbers.
    public func bars(from: Double, to: Double) -> [(beat: Double, index: Int)] {
        var out: [(Double, Int)] = []
        for (i, r) in runs.enumerated() {
            let end = i + 1 < runs.count ? runs[i + 1].start : .infinity
            guard end > from, r.start <= to else { continue }
            let bpb = Double(r.beatsPerBar)
            var k = max(0, ((from - r.start) / bpb).rounded(.down))
            while true {
                let b = r.start + k * bpb
                if b > to || b >= end - 1e-9 { break }
                if b >= from - 1e-9 { out.append((b, r.firstBar + Int(k))) }
                k += 1
                if out.count > 20000 { break }
            }
        }
        return out
    }
}

// MARK: Key graph

/// Which keys a song may move between: a state machine whose states are keys and whose
/// transitions are the modulations allowed. Sections are assigned keys along its paths.
public struct KeyGraph: Codable, Equatable, Sendable {
    public struct Node: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        /// Scale name, e.g. "A minor".
        public var key: String
        /// Position on the editor canvas, 0…1.
        public var x: Double
        public var y: Double
        public init(id: String, key: String, x: Double, y: Double) { self.id = id; self.key = key; self.x = x; self.y = y }
    }
    public struct Edge: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        public var from: String
        public var to: String
        /// Relative likelihood when walking the graph.
        public var weight: Double
        /// What the move is called; derived from the keys when empty.
        public var label: String?
        public init(id: String, from: String, to: String, weight: Double = 1, label: String? = nil) {
            self.id = id; self.from = from; self.to = to; self.weight = weight; self.label = label
        }
    }
    public var nodes: [Node]
    public var edges: [Edge]
    /// Node the song starts in.
    public var start: String?

    public init(nodes: [Node] = [], edges: [Edge] = [], start: String? = nil) {
        self.nodes = nodes; self.edges = edges; self.start = start
    }

    public func node(_ id: String) -> Node? { nodes.first { $0.id == id } }
    /// The node for a key name (matching notes, so "Db major" finds "C# major").
    public func node(key: String) -> Node? {
        guard let s = HarmonicSpace.scale(key) else { return nodes.first { $0.key == key } }
        return nodes.first { HarmonicSpace.scale($0.key) == s }
    }
    public func edges(from id: String) -> [Edge] { edges.filter { $0.from == id } }
    public func allows(from a: String, to b: String) -> Bool {
        guard let x = node(key: a), let y = node(key: b) else { return false }
        return x.id == y.id || edges.contains { $0.from == x.id && $0.to == y.id }
    }

    /// Keys along a walk of `count` steps from the start node: each step follows an outgoing
    /// edge picked by weight with a seeded random draw (the same seed gives the same walk).
    public func walk(count: Int, seed: UInt64 = 1, from startID: String? = nil) -> [String] {
        guard let first = (startID ?? start).flatMap { node($0) } ?? nodes.first else { return [] }
        var out = [first.key]
        var cur = first.id
        var rng = seed &* 0x9E3779B97F4A7C15 | 1
        func next() -> Double {
            rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17
            return Double(rng % 1_000_000) / 1_000_000
        }
        while out.count < count {
            let options = edges(from: cur).filter { $0.weight > 0 && node($0.to) != nil }
            guard !options.isEmpty else { out.append(out.last!); continue }
            var r = next() * options.reduce(0) { $0 + $1.weight }
            var pick = options[options.count - 1]
            for e in options { r -= e.weight; if r <= 0 { pick = e; break } }
            cur = pick.to
            out.append(node(cur)!.key)
        }
        return out
    }

    /// Common modulations from `key`, nearest first: relative, dominant, subdominant, parallel,
    /// relative of the dominant and subdominant, and the chromatic mediants.
    public static func neighbors(of key: String) -> [(key: String, label: String)] {
        guard let s = HarmonicSpace.scale(key) else { return [] }
        let minor = s.type.name == "minor" || s.type.name.contains("minor")
        func k(_ root: Int, _ type: String) -> String { HarmonicSpace.Scale(root: root, type: HarmonicSpace.scaleTypes.first { $0.name == type }!).spelledName }
        let r = s.root
        if minor {
            return [(k(r + 3, "major"), "relative major"), (k(r + 7, "minor"), "dominant"), (k(r + 5, "minor"), "subdominant"),
                    (k(r, "major"), "parallel major"), (k(r + 8, "major"), "♭VI"), (k(r + 10, "major"), "♭VII"),
                    (k(r + 7, "major"), "dominant major"), (k(r + 1, "minor"), "up a half step")]
        }
        return [(k(r + 9, "minor"), "relative minor"), (k(r + 7, "major"), "dominant"), (k(r + 5, "major"), "subdominant"),
                (k(r, "minor"), "parallel minor"), (k(r + 4, "minor"), "mediant (iii)"), (k(r + 2, "minor"), "supertonic (ii)"),
                (k(r + 8, "major"), "chromatic mediant ♭VI"), (k(r + 1, "major"), "up a half step"), (k(r + 2, "major"), "up a whole step")]
    }

    /// What moving from one key to another is: "relative minor", "dominant", "+2 semitones"…
    public static func relation(from a: String, to b: String) -> String {
        guard let x = HarmonicSpace.scale(a), let y = HarmonicSpace.scale(b) else { return "" }
        if let n = neighbors(of: a).first(where: { HarmonicSpace.scale($0.key) == y }) { return n.label }
        if x.root == y.root { return "same tonic, \(y.type.name)" }
        let d = HarmonicSpace.step(x.root, to: y.root)
        return d > 0 ? "up \(d) semitone\(d == 1 ? "" : "s")" : "down \(-d) semitone\(d == -1 ? "" : "s")"
    }

    /// Triads both keys hold, for pivoting from one to the other ("Am: vi → ii").
    public static func pivots(from a: String, to b: String) -> [String] {
        guard let x = HarmonicSpace.scale(a), let y = HarmonicSpace.scale(b) else { return [] }
        var out: [String] = []
        for c in HarmonicSpace.allChords where c.quality.tier == .triads && c.quality.family != .suspended && c.quality.symbol != "aug" {
            if x.contains(c) && y.contains(c) {
                out.append("\(c.symbol(in: x)): \(HarmonicSpace.numeral(of: c, in: x)) → \(HarmonicSpace.numeral(of: c, in: y))")
            }
        }
        return out
    }

    /// Transitions between consecutive sections that the graph doesn't allow.
    public func violations(in sections: [SongSection]) -> [(from: SongSection, to: SongSection)] {
        guard !nodes.isEmpty else { return [] }
        var out: [(SongSection, SongSection)] = []
        var prev: SongSection?
        for s in sections where s.key != nil {
            if let p = prev, p.key != s.key, !allows(from: p.key!, to: s.key!) { out.append((p, s)) }
            prev = s
        }
        return out
    }
}

// MARK: Project helpers

extension Project {
    /// Sections sorted by start.
    public var sectionList: [SongSection] { (sections ?? []).sorted { $0.start < $1.start } }

    public var tempoMap: TempoMap { TempoMap(self) }
    public var meterMap: MeterMap { MeterMap(self) }

    /// The section playing at `beat`.
    public func section(at beat: Double) -> SongSection? { sectionList.last { $0.start <= beat + 1e-9 } }

    /// The section's end: the next section's start, or the song's end.
    public func sectionEnd(_ s: SongSection) -> Double {
        if let next = sectionList.first(where: { $0.start > s.start + 1e-9 }) { return next.start }
        if let l = s.length, l > 0 { return s.start + l }
        // The last section runs to the end of the song, in whole bars of its meter.
        let bpb = Double(meterMap.beatsPerBar(at: s.start))
        return s.start + max(bpb, ((songEnd - s.start) / bpb).rounded(.up) * bpb)
    }

    /// Groove in effect at `beat`: the nearest section at or before it that sets one.
    public func groove(at beat: Double) -> (groove: Groove, origin: Double) {
        if let s = sectionList.last(where: { $0.start <= beat + 1e-9 && $0.groove != nil }) { return (s.groove!, s.start) }
        return (.straight, 0)
    }

    /// Key in effect at `beat`: the nearest section at or before it that names one.
    public func sectionKey(at beat: Double) -> String? {
        sectionList.last { $0.start <= beat + 1e-9 && $0.key != nil }?.key
    }

    /// The key a track's notes should be in at `beat`: the section's, else the track's own.
    public func key(at beat: Double, track: Track?) -> HarmonicSpace.Scale? {
        if let k = sectionKey(at: beat), let s = HarmonicSpace.scale(k) { return s }
        let first = track?.key?.components(separatedBy: CharacterSet(charactersIn: "→,;/()")).first ?? ""
        return HarmonicSpace.scale(first.replacingOccurrences(of: "then ", with: "").trimmingCharacters(in: .whitespaces))
    }

    /// Seconds from the song's start to `beat`, following tempo changes.
    public func seconds(at beat: Double) -> Double { tempoMap.time(at: beat) }
    public func seconds(from a: Double, to b: Double) -> Double { tempoMap.seconds(from: a, to: b) }
    public func tempo(at beat: Double) -> Double { tempoMap.tempo(at: beat) }
}

// MARK: Groove applied to notes

/// The sections' grooves, ready to move notes: where each note lands and how hard it plays.
public struct GrooveMap: Sendable {
    let runs: [(start: Double, groove: Groove)]
    let meter: MeterMap

    public init(_ p: Project) {
        var runs: [(Double, Groove)] = []
        for s in p.sectionList { if let g = s.groove { runs.append((s.start, g)) } }
        self.runs = runs
        meter = p.meterMap
    }

    public var isStraight: Bool { runs.allSatisfy { $0.groove.isStraight } }

    func groove(at b: Double) -> (start: Double, groove: Groove)? { runs.last { $0.start <= b + 1e-9 } }

    private static func noise(_ seed: UInt64) -> Double {
        var z = seed &+ 0x9E3779B97F4A7C15
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        z ^= z >> 31
        return Double(z % 2_000_001) / 1_000_000 - 1 // -1…1
    }

    /// A note's start, end and velocity after the groove, scaled by `amount` (the track's share).
    /// `seed` keeps humanizing the same from play to play.
    public func apply(start: Double, end: Double, velocity: Double, amount: Double, seed: UInt64) -> (start: Double, end: Double, velocity: Double) {
        guard amount > 0, let (origin, g) = groove(at: start), !g.isStraight else { return (start, end, velocity) }
        let jitter = GrooveMap.noise(seed) * 0.03 * g.humanize
        let shift = g.push + jitter
        let s = start + amount * (g.swung(start, from: origin) - start + shift)
        let e = end + amount * (g.swung(end, from: origin) - end + shift)
        var v = velocity
        if g.accent > 0 {
            let pos = meter.position(at: start).beatInBar
            let onBeat = abs(pos - pos.rounded()) < 0.02
            v += amount * g.accent * (pos < 0.02 ? 0.18 : onBeat ? 0.1 : -0.1)
        }
        v += amount * GrooveMap.noise(seed ^ 0x5555) * 0.15 * g.velocityHumanize
        return (max(0, s), max(max(0, s) + 0.01, e), min(1, max(0.02, v)))
    }
}
