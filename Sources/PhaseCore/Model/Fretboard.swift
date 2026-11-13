import Foundation

/// A fretted instrument's open strings.
public struct Tuning: Hashable, Identifiable, Sendable {
    public let name: String
    /// Open-string MIDI pitches from the lowest-sounding (thickest) string to the highest.
    public let strings: [Int]

    public var id: String { name }

    public static let all: [Tuning] = [
        Tuning(name: "Guitar · standard", strings: [40, 45, 50, 55, 59, 64]),
        Tuning(name: "Guitar · drop D", strings: [38, 45, 50, 55, 59, 64]),
        Tuning(name: "Guitar · DADGAD", strings: [38, 45, 50, 55, 57, 62]),
        Tuning(name: "Guitar · open G", strings: [38, 43, 50, 55, 59, 62]),
        Tuning(name: "Guitar · 7-string", strings: [35, 40, 45, 50, 55, 59, 64]),
        Tuning(name: "Bass · 4-string", strings: [28, 33, 38, 43]),
        Tuning(name: "Bass · 5-string", strings: [23, 28, 33, 38, 43]),
        Tuning(name: "Ukulele", strings: [67, 60, 64, 69]),
    ]

    public static let guitar = all[0]
    public static let bass = all[5]

    /// Finds a tuning by name, loosely: "guitar", "bass", "drop d", "5-string bass", "ukulele".
    public static func named(_ query: String) -> Tuning? {
        func words(_ s: String) -> [String] {
            s.lowercased().components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-")).inverted).filter { !$0.isEmpty }
        }
        let q = words(query)
        guard !q.isEmpty else { return nil }
        if let exact = all.first(where: { words($0.name) == q }) { return exact }
        return all.first { t in let w = words(t.name); return q.allSatisfy(w.contains) }
    }

    /// Bass tuning for tracks that sound like a bass part, guitar otherwise.
    public static func suggested(for track: Track) -> Tuning {
        track.name.lowercased().contains("bass") ? bass : guitar
    }
}

/// What set_fretboard asks the app's fretboard to show. Nil fields are left as they are.
public struct FretboardRequest: Sendable {
    public var chord: String?
    /// A scale name, or "" to go back to the automatic one (chart, track key or song).
    public var scale: String?
    public var tuning: String?
    public var labels: String?
    public var scaleTones: Bool?
    public var follow: Bool?
    /// Read the harmony at this song beat when no chord is given.
    public var beat: Double?
    /// Bring the Harmony tab's fretboard to the front.
    public var show = true

    public init() {}
}
