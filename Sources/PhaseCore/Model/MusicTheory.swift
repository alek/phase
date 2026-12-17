import Foundation

public enum MusicTheory {
    static let pitchClasses: [Character: Int] = ["C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11]
    static let sharpNames = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]

    /// MIDI note name with C4 = 60.
    public static func noteName(_ pitch: Int) -> String {
        "\(sharpNames[((pitch % 12) + 12) % 12])\(Int(floor(Double(pitch) / 12)) - 1)"
    }

    /// Parses a pitch given as a MIDI number, numeric string, note name ("C4", "F#2", "Bb-1"),
    /// or a drum name ("kick", "snare", "hat", ...).
    public static func parsePitch(_ v: Any) throws -> Int {
        if let n = v as? NSNumber, !(v is Bool) { return clampPitch(Int(n.doubleValue.rounded())) }
        guard let raw = v as? String else { throw ParamError("Pitch must be a MIDI number or note name like \"C4\".") }
        let s = raw.trimmingCharacters(in: .whitespaces)
        if let n = Int(s) { return clampPitch(n) }
        if let d = drumNotes[s.lowercased().replacingOccurrences(of: " ", with: "_")] { return d }
        guard let (pc, rest) = parsePitchClass(Substring(s)), let octave = Int(rest) else {
            throw ParamError("Cannot parse pitch '\(raw)'. Use MIDI numbers (60) or names like C4, F#3, Bb2.")
        }
        return clampPitch((octave + 1) * 12 + pc)
    }

    static func clampPitch(_ p: Int) -> Int { min(max(p, 0), 127) }

    /// Parses a leading pitch class (letter plus accidentals). Returns the class and the remainder.
    static func parsePitchClass(_ s: Substring) -> (Int, Substring)? {
        guard let first = s.first, let base = pitchClasses[Character(first.uppercased())] else { return nil }
        var pc = base
        var rest = s.dropFirst()
        while let c = rest.first, "#♯b♭".contains(c) {
            pc += (c == "#" || c == "♯") ? 1 : -1
            rest = rest.dropFirst()
        }
        return ((pc % 12 + 12) % 12, rest)
    }

    // MARK: Chords

    static let chordQualities: [(String, [Int])] = [
        ("maj13", [0, 4, 7, 11, 14, 21]), ("maj9", [0, 4, 7, 11, 14]), ("maj7", [0, 4, 7, 11]), ("M7", [0, 4, 7, 11]), ("Δ7", [0, 4, 7, 11]), ("Δ", [0, 4, 7, 11]),
        ("mmaj7", [0, 3, 7, 11]), ("m7b5", [0, 3, 6, 10]), ("ø7", [0, 3, 6, 10]), ("ø", [0, 3, 6, 10]),
        ("m13", [0, 3, 7, 10, 14, 21]), ("m11", [0, 3, 7, 10, 14, 17]), ("m9", [0, 3, 7, 10, 14]), ("m7", [0, 3, 7, 10]), ("min7", [0, 3, 7, 10]), ("-7", [0, 3, 7, 10]),
        ("m6", [0, 3, 7, 9]), ("madd9", [0, 3, 7, 14]), ("min", [0, 3, 7]), ("m", [0, 3, 7]), ("-", [0, 3, 7]),
        ("dim7", [0, 3, 6, 9]), ("°7", [0, 3, 6, 9]), ("dim", [0, 3, 6]), ("°", [0, 3, 6]),
        ("aug7", [0, 4, 8, 10]), ("+7", [0, 4, 8, 10]), ("aug", [0, 4, 8]), ("+", [0, 4, 8]),
        ("7sus4", [0, 5, 7, 10]), ("sus2", [0, 2, 7]), ("sus4", [0, 5, 7]), ("sus", [0, 5, 7]),
        ("7b9", [0, 4, 7, 10, 13]), ("7#9", [0, 4, 7, 10, 15]), ("7#11", [0, 4, 7, 10, 18]), ("13", [0, 4, 7, 10, 14, 21]), ("11", [0, 4, 7, 10, 14, 17]),
        ("9", [0, 4, 7, 10, 14]), ("7", [0, 4, 7, 10]), ("add9", [0, 4, 7, 14]), ("6/9", [0, 4, 7, 9, 14]), ("69", [0, 4, 7, 9, 14]), ("6", [0, 4, 7, 9]),
        ("maj", [0, 4, 7]), ("M", [0, 4, 7]), ("5", [0, 7]), ("", [0, 4, 7]),
    ]

    /// Parses a chord symbol like "Am7", "F#m7b5", "Cmaj9/E" into MIDI pitches.
    /// `octave` is the root's octave (4 = middle C octave); `inversion` rotates the lowest notes up.
    public static func chordPitches(_ symbol: String, octave: Int = 4, inversion: Int = 0) throws -> [Int] {
        let s = symbol.trimmingCharacters(in: .whitespaces)
        var main = Substring(s), bassPart: Substring?
        if let slash = s.lastIndex(of: "/"), !s.hasSuffix("6/9") {
            main = s[..<slash]; bassPart = s[s.index(after: slash)...]
        }
        guard let (root, qualityStr) = parsePitchClass(main) else { throw ParamError("Cannot parse chord '\(symbol)'.") }
        guard let intervals = chordQualities.first(where: { $0.0 == String(qualityStr) })?.1 else {
            throw ParamError("Unknown chord quality '\(qualityStr)' in '\(symbol)'. Supported: \(chordQualities.map { $0.0.isEmpty ? "(major)" : $0.0 }.joined(separator: " "))")
        }
        let base = (octave + 1) * 12 + root
        var notes = intervals.map { base + $0 }
        if inversion > 0 {
            for _ in 0..<min(inversion, notes.count - 1) {
                let low = notes.removeFirst()
                notes.append(low + 12)
            }
        }
        if let bp = bassPart {
            guard let (bpc, _) = parsePitchClass(bp) else { throw ParamError("Cannot parse bass note in '\(symbol)'.") }
            var bass = (octave + 1) * 12 + bpc - 12
            while bass >= notes.min()! { bass -= 12 }
            notes.insert(bass, at: 0)
        }
        return notes.map(clampPitch)
    }

    // MARK: Scales

    public static let scales: [String: [Int]] = [
        "major": [0, 2, 4, 5, 7, 9, 11], "ionian": [0, 2, 4, 5, 7, 9, 11],
        "minor": [0, 2, 3, 5, 7, 8, 10], "aeolian": [0, 2, 3, 5, 7, 8, 10], "natural_minor": [0, 2, 3, 5, 7, 8, 10],
        "harmonic_minor": [0, 2, 3, 5, 7, 8, 11], "melodic_minor": [0, 2, 3, 5, 7, 9, 11],
        "dorian": [0, 2, 3, 5, 7, 9, 10], "phrygian": [0, 1, 3, 5, 7, 8, 10], "lydian": [0, 2, 4, 6, 7, 9, 11],
        "mixolydian": [0, 2, 4, 5, 7, 9, 10], "locrian": [0, 1, 3, 5, 6, 8, 10],
        "major_pentatonic": [0, 2, 4, 7, 9], "minor_pentatonic": [0, 3, 5, 7, 10], "blues": [0, 3, 5, 6, 7, 10],
        "whole_tone": [0, 2, 4, 6, 8, 10], "chromatic": Array(0..<12),
    ]

    /// Parses "C minor", "F# dorian", "Bb major_pentatonic" into (root pitch class, intervals).
    public static func parseScale(_ s: String) throws -> (Int, [Int]) {
        let parts = s.split(separator: " ", maxSplits: 1).map(String.init)
        guard parts.count == 2, let (root, rest) = parsePitchClass(Substring(parts[0])), rest.isEmpty else {
            throw ParamError("Scale must look like \"C minor\" or \"F# dorian\".")
        }
        let key = parts[1].lowercased().replacingOccurrences(of: " ", with: "_")
        guard let intervals = scales[key] else {
            throw ParamError("Unknown scale '\(parts[1])'. Known: \(scales.keys.sorted().joined(separator: ", ")).")
        }
        return (root, intervals)
    }

    /// Snaps a pitch to the nearest scale tone (ties resolve downward).
    public static func snap(_ pitch: Int, root: Int, intervals: [Int]) -> Int {
        let allowed = Set(intervals.map { ($0 + root) % 12 })
        for d in 0...6 {
            if allowed.contains(((pitch - d) % 12 + 12) % 12) { return pitch - d }
            if allowed.contains(((pitch + d) % 12 + 12) % 12) { return pitch + d }
        }
        return pitch
    }

    // MARK: Drums (General MIDI)

    public static let drumNotes: [String: Int] = [
        "kick": 36, "bd": 36, "bass_drum": 36, "rim": 37, "rimshot": 37, "sidestick": 37, "snare": 38, "sd": 38, "clap": 39, "cp": 39,
        "snare2": 40, "tom_low": 41, "lt": 41, "hat": 42, "hh": 42, "closed_hat": 42, "chh": 42, "ch": 42, "hihat": 42,
        "tom_low2": 43, "pedal_hat": 44, "tom_mid": 45, "mt": 45, "open_hat": 46, "ohh": 46, "oh": 46, "tom_mid2": 47,
        "tom_hi": 48, "tom_high": 48, "ht": 48, "crash": 49, "cy": 49, "tom_hi2": 50, "ride": 51, "rd": 51, "cowbell": 56, "cb": 56,
        "conga_hi": 62, "hc": 62, "conga_mid": 63, "mc": 63, "conga_low": 64, "lc": 64, "maracas": 70, "ma": 70, "claves": 75, "cl": 75,
    ]

    public static let drumDisplayNames: [Int: String] = [
        35: "Kick 2", 36: "Kick", 37: "Rim", 38: "Snare", 39: "Clap", 40: "Snare 2", 41: "Tom Lo", 42: "Hat",
        43: "Tom Lo 2", 44: "Pedal Hat", 45: "Tom Mid", 46: "Open Hat", 47: "Tom Mid 2", 48: "Tom Hi", 49: "Crash",
        50: "Tom Hi 2", 51: "Ride", 52: "China", 53: "Ride Bell", 55: "Splash", 56: "Cowbell", 57: "Crash 2", 59: "Ride 2",
        62: "Conga Hi", 63: "Conga Mid", 64: "Conga Lo", 70: "Maracas", 75: "Claves",
    ]
}
