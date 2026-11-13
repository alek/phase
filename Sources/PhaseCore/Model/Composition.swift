import Foundation

// Tools for through-composed instrumental writing: developing a motif, metronomic pulses and
// ostinatos, and ready-made ensembles to write for.

// MARK: Motif development

public enum Motif {
    /// A pitch space for transposition and inversion: chromatic, or the steps of a scale.
    public struct Space {
        let root: Int
        let intervals: [Int]?

        public init(scale: (Int, [Int])?) { root = scale?.0 ?? 0; intervals = scale?.1 }

        /// Scale degree (or semitone) index of `pitch`, after snapping it into the scale.
        func index(_ pitch: Int) -> Int {
            guard let iv = intervals else { return pitch }
            let p = MusicTheory.snap(pitch, root: root, intervals: iv)
            let rel = p - root
            let oct = Int(floor(Double(rel) / 12))
            let pc = rel - oct * 12
            return oct * iv.count + (iv.firstIndex(of: pc) ?? 0)
        }

        func pitch(_ index: Int) -> Int {
            guard let iv = intervals else { return index }
            let n = iv.count
            let oct = Int(floor(Double(index) / Double(n)))
            return root + oct * 12 + iv[index - oct * n]
        }

        func move(_ pitch: Int, by steps: Int) -> Int { self.pitch(index(pitch) + steps) }
    }

    /// One development step. Variations chain them with "+", e.g. "invert+transpose:-2".
    public enum Op: Equatable {
        case transpose(Int), octave(Int), invert, retrograde, augment(Double), fragment(Int, Int), sequence(Int, Int), repeatN(Int)

        static let help = """
            original | transpose:N (semitones, or scale steps when scale is set) | octave:N | invert (mirror around the first note) | \
            retrograde | retrograde_inversion | augment[:F] (durations ×F, default 2) | diminish (×0.5) | fragment:N (first N notes) or \
            fragment:A:B (notes A..B, 1-based) | sequence:N:STEP (N copies, each STEP further) | repeat:N
            """

        public static func parse(_ text: String) throws -> [Op] {
            var out: [Op] = []
            for raw in text.lowercased().split(separator: "+") {
                let parts = raw.trimmingCharacters(in: .whitespaces).split(separator: ":").map(String.init)
                guard let name = parts.first else { continue }
                let nums = parts.dropFirst().compactMap { Double($0.replacingOccurrences(of: " ", with: "")) }
                func int(_ i: Int, _ d: Int) -> Int { i < nums.count ? Int(nums[i]) : d }
                switch name {
                case "original", "": break
                case "transpose": out.append(.transpose(int(0, 0)))
                case "octave": out.append(.octave(int(0, 1)))
                case "invert", "inversion": out.append(.invert)
                case "retrograde", "reverse": out.append(.retrograde)
                case "retrograde_inversion", "ri": out += [.invert, .retrograde]
                case "augment", "augmentation": out.append(.augment(nums.first ?? 2))
                case "diminish", "diminution": out.append(.augment(1 / (nums.first ?? 2)))
                case "fragment": out.append(nums.count >= 2 ? .fragment(int(0, 1), int(1, 1)) : .fragment(1, int(0, 2)))
                case "sequence": out.append(.sequence(max(1, int(0, 3)), int(1, 2)))
                case "repeat": out.append(.repeatN(max(1, int(0, 2))))
                default: throw ParamError("Unknown motif operation '\(name)'. Use: \(help)")
                }
            }
            return out
        }
    }

    /// Applies `ops` to `notes` (starts relative to the motif's start, sorted by time).
    public static func develop(_ notes: [Note], _ ops: [Op], space: Space) -> [Note] {
        var cur = normalized(notes)
        for op in ops {
            let len = span(cur)
            switch op {
            case let .transpose(n):
                cur = cur.map { var x = $0; x.pitch = space.intervals == nil ? x.pitch + n : space.move(x.pitch, by: n); return x }
            case let .octave(n):
                cur = cur.map { var x = $0; x.pitch += 12 * n; return x }
            case .invert:
                guard let first = cur.first else { break }
                let axis = space.index(first.pitch)
                cur = cur.map { var x = $0; x.pitch = space.pitch(2 * axis - space.index(x.pitch)); return x }
            case .retrograde:
                cur = cur.map { var x = $0; x.start = len - (x.start + x.duration); return x }
            case let .augment(f):
                cur = cur.map { var x = $0; x.start *= f; x.duration *= f; return x }
            case let .fragment(a, b):
                let lo = max(1, a), hi = min(cur.count, b)
                cur = lo <= hi ? Array(cur[(lo - 1)..<hi]) : []
            case let .sequence(n, step):
                var out: [Note] = []
                for k in 0..<n {
                    out += cur.map { var x = $0; x.start += Double(k) * len
                        x.pitch = space.intervals == nil ? x.pitch + k * step : space.move(x.pitch, by: k * step); return x }
                }
                cur = out
            case let .repeatN(n):
                cur = (0..<n).flatMap { k in cur.map { var x = $0; x.start += Double(k) * len; return x } }
            }
            cur = normalized(cur)
        }
        return cur.map { var x = $0; x.pitch = min(127, max(0, x.pitch)); return x }
    }

    /// Length of a phrase: from 0 to its last note's end, rounded up to a 16th.
    public static func span(_ notes: [Note]) -> Double {
        let end = notes.map { $0.start + $0.duration }.max() ?? 0
        return (end * 4).rounded(.up) / 4
    }

    static func normalized(_ notes: [Note]) -> [Note] {
        let first = notes.map(\.start).min() ?? 0
        return notes.map { var x = $0; x.start = max(0, x.start - first); return x }.sorted { ($0.start, $0.pitch) < ($1.start, $1.pitch) }
    }
}

// MARK: Pulse and ostinato

public enum Pulse {
    public enum Process: String, CaseIterable, Sendable {
        /// The figure repeats as written.
        case `static`
        /// Glass-style additive: 1, 1 2, 1 2 3 … then the whole figure.
        case additive
        /// The reverse: the whole figure, then dropping its last element each time.
        case subtractive
    }

    public struct Spec {
        /// Each step is one pitch or a chord; the figure cycles.
        public var figure: [[Int]]
        public var start = 0.0
        public var length = 8.0
        /// Beats between pulses, optionally changing linearly to `rateEnd` (metric acceleration).
        public var rate = 0.5
        public var rateEnd: Double?
        /// Step accents: X accent, x normal, o ghost, . rest (cycles). Or groups like "3+3+2".
        public var accents = "x"
        /// Fraction of the pulse each note sounds (0.5 detached, 0.95 sustained).
        public var articulation = 0.5
        /// Velocity at the start and end (crescendo or diminuendo).
        public var velocity = (0.7, 0.7)
        public var process = Process.static
        /// Times each stage of an additive or subtractive process repeats.
        public var repeats = 2

        public init(figure: [[Int]]) { self.figure = figure }
    }

    /// Expands an accent string: "3+3+2" → "X..X..X.", otherwise the pattern as written.
    static func accentPattern(_ s: String) -> [Character] {
        let groups = s.split(separator: "+").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        if groups.count >= 2 || (groups.count == 1 && s.allSatisfy(\.isNumber)) {
            return groups.flatMap { g in ["X"] + Array(repeating: Character("x"), count: max(0, g - 1)) }
        }
        let chars = s.filter { "Xxo.-".contains($0) }
        return chars.isEmpty ? ["x"] : Array(chars)
    }

    /// The order the figure's steps play in, after the process.
    static func stepOrder(_ count: Int, _ process: Process, repeats: Int) -> [Int] {
        guard count > 0 else { return [] }
        let full = Array(0..<count)
        switch process {
        case .static: return full
        case .additive:
            return (1...count).flatMap { n in Array(repeating: Array(0..<n), count: max(1, repeats)).flatMap { $0 } }
        case .subtractive:
            return (1...count).reversed().flatMap { n in Array(repeating: Array(0..<n), count: max(1, repeats)).flatMap { $0 } }
        }
    }

    public static func generate(_ s: Spec) -> [Note] {
        let accents = accentPattern(s.accents)
        let order = stepOrder(s.figure.count, s.process, repeats: s.repeats)
        guard !order.isEmpty, s.length > 0 else { return [] }
        var notes: [Note] = []
        var t = 0.0, i = 0
        while t < s.length - 1e-9 {
            let frac = t / s.length
            let rate = max(0.03125, s.rateEnd.map { s.rate + ($0 - s.rate) * frac } ?? s.rate)
            let accent = accents[i % accents.count]
            if accent != "." && accent != "-" {
                let base = s.velocity.0 + (s.velocity.1 - s.velocity.0) * frac
                let v = accent == "X" ? min(1, base + 0.2) : accent == "o" ? base * 0.55 : base
                let step = s.figure[order[i % order.count]]
                let dur = min(rate * s.articulation, s.length - t)
                for p in step { notes.append(Note(pitch: min(127, max(0, p)), start: s.start + t, duration: max(0.01, dur), velocity: clampD(v, 0.01, 1))) }
            }
            t += rate; i += 1
        }
        return notes
    }
}

// MARK: Ensembles

public enum Ensembles {
    public struct Part: Sendable {
        public let name: String
        public let preset: String
        public let pan: Double
        public let volumeDb: Double
        /// Hall reverb mix for its place in the room (0 = dry).
        public let reverb: Double
        public let role: String
    }

    public struct Ensemble: Sendable {
        public let id: String
        public let name: String
        public let summary: String
        public let parts: [Part]
    }

    public static let all: [Ensemble] = [
        Ensemble(id: "industrial_chamber", name: "Industrial chamber",
                 summary: "Brass pulse, prepared and grand piano, scraped and bowed strings, struck and bowed steel, timpani, drone",
                 parts: [
                    Part(name: "Low Brass", preset: "Low Brass", pan: -0.2, volumeDb: -8, reverb: 0.25, role: "Chorale and sustained motif statements"),
                    Part(name: "Horns", preset: "French Horns", pan: -0.45, volumeDb: -10, reverb: 0.3, role: "Motif in the middle register, swells"),
                    Part(name: "Brass Pulse", preset: "Brass Pulse", pan: 0.2, volumeDb: -9, reverb: 0.2, role: "Metronomic driving pulse"),
                    Part(name: "Piano", preset: "Grand Piano", pan: -0.3, volumeDb: -8, reverb: 0.22, role: "Motif, low octaves, clusters"),
                    Part(name: "Prepared Piano", preset: "Prepared Piano (Bolts)", pan: 0.35, volumeDb: -9, reverb: 0.18, role: "Mechanical ostinato, construction noise"),
                    Part(name: "Cellos", preset: "Cello Section", pan: 0.4, volumeDb: -10, reverb: 0.3, role: "Sustained lines and pedal tones"),
                    Part(name: "Scraped Strings", preset: "Scraped Strings", pan: 0.55, volumeDb: -14, reverb: 0.25, role: "Texture, tension under the pulse"),
                    Part(name: "Steel", preset: "Steel Beam", pan: -0.55, volumeDb: -12, reverb: 0.3, role: "Struck steel accents on downbeats"),
                    Part(name: "Metal Tapping", preset: "Metal Tapping", pan: 0.6, volumeDb: -14, reverb: 0.15, role: "Insistent metallic subdivision"),
                    Part(name: "Bowed Steel", preset: "Bowed Steel", pan: -0.1, volumeDb: -14, reverb: 0.4, role: "Long metallic drones and swells"),
                    Part(name: "Timpani", preset: "Timpani", pan: 0, volumeDb: -9, reverb: 0.3, role: "Low accents, rolls"),
                    Part(name: "Drone", preset: "Dark Drone", pan: 0, volumeDb: -14, reverb: 0.35, role: "Floor under the whole cue"),
                 ]),
        Ensemble(id: "brass_choir", name: "Brass choir",
                 summary: "Trumpets, horns, low brass, swells and timpani",
                 parts: [
                    Part(name: "Trumpet", preset: "Trumpet", pan: -0.3, volumeDb: -9, reverb: 0.3, role: "Top line"),
                    Part(name: "Muted Trumpet", preset: "Muted Trumpet", pan: 0.3, volumeDb: -11, reverb: 0.3, role: "Second voice, colour"),
                    Part(name: "Horns", preset: "French Horns", pan: -0.15, volumeDb: -9, reverb: 0.35, role: "Inner voices"),
                    Part(name: "Low Brass", preset: "Low Brass", pan: 0.15, volumeDb: -8, reverb: 0.3, role: "Bass and chorale foundation"),
                    Part(name: "Brass Swell", preset: "Brass Swell", pan: 0, volumeDb: -12, reverb: 0.35, role: "Crescendo pads"),
                    Part(name: "Timpani", preset: "Timpani", pan: 0, volumeDb: -10, reverb: 0.3, role: "Punctuation"),
                 ]),
        Ensemble(id: "string_orchestra", name: "String orchestra",
                 summary: "Violins, violas, cellos, basses, with col legno and scraped textures",
                 parts: [
                    Part(name: "Violins", preset: "Violins", pan: -0.45, volumeDb: -10, reverb: 0.3, role: "Melody, high sustains"),
                    Part(name: "Violas", preset: "Violas", pan: 0.1, volumeDb: -11, reverb: 0.3, role: "Inner harmony"),
                    Part(name: "Cellos", preset: "Cello Section", pan: 0.4, volumeDb: -10, reverb: 0.3, role: "Bass-tenor line"),
                    Part(name: "Basses", preset: "Bowed Bass", pan: 0.25, volumeDb: -10, reverb: 0.3, role: "Foundation"),
                    Part(name: "Col Legno", preset: "Col Legno", pan: -0.2, volumeDb: -12, reverb: 0.2, role: "Percussive pulse"),
                    Part(name: "Scraped Strings", preset: "Scraped Strings", pan: 0.5, volumeDb: -15, reverb: 0.25, role: "Texture"),
                 ]),
        Ensemble(id: "minimalist", name: "Minimalist ensemble",
                 summary: "Two pianos, mallets, reed and strings for pulse and process music",
                 parts: [
                    Part(name: "Piano I", preset: "Grand Piano", pan: -0.4, volumeDb: -9, reverb: 0.2, role: "Ostinato"),
                    Part(name: "Piano II", preset: "Felt Piano", pan: 0.4, volumeDb: -9, reverb: 0.2, role: "Ostinato, phased or additive"),
                    Part(name: "Marimba", preset: "Marimba", pan: -0.15, volumeDb: -10, reverb: 0.2, role: "Pulse"),
                    Part(name: "Reed", preset: "Hollow Reed", pan: 0.2, volumeDb: -11, reverb: 0.3, role: "Long tones, melody"),
                    Part(name: "Cellos", preset: "Cello Section", pan: 0.3, volumeDb: -11, reverb: 0.3, role: "Bass, slow harmony"),
                 ]),
    ]

    public static func named(_ s: String) -> Ensemble? {
        let key = s.lowercased().replacingOccurrences(of: " ", with: "_")
        return all.first { $0.id == key || $0.name.lowercased() == s.lowercased() }
    }
}
