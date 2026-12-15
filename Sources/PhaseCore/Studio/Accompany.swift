import Foundation

/// Parts written around a recording (a guitar take): the chords it plays, voiced for other
/// instruments, on its rhythm.
public enum AccompanyPart: String, CaseIterable, Sendable {
    case keys, pad, bass, drums, arp

    var defaultPreset: String {
        switch self {
        case .keys: return "Suitcase Rhodes"
        case .pad: return "Warm Pad"
        case .bass: return "Moog Pluck Bass"
        case .drums: return "Break Kit"
        case .arp: return "Digital Pluck"
        }
    }

    var title: String {
        switch self {
        case .keys: return "Keys"
        case .pad: return "Pad"
        case .bass: return "Bass"
        case .drums: return "Drums"
        case .arp: return "Arp"
        }
    }
}

/// How the keys and bass follow the recording.
public enum AccompanyRhythm: String, Sendable {
    /// On the recording's strong attacks (and every chord change).
    case follow
    /// One long chord per change.
    case sustain
    /// Every beat.
    case pulse
}

public struct Accompaniment: Sendable {
    public var listening: ClipListening
    /// The chords the parts play (the recording's, or the ones given).
    public var chords: [(start: Double, end: Double, symbol: String)]
    /// Part → new track id.
    public var tracks: [(part: AccompanyPart, id: String)]
}

extension Studio {
    /// Listens to a recorded clip and writes new tracks that play along with it: `parts` (keys,
    /// pad, bass, drums, arp) over the same stretch of the song, on its chords and rhythm.
    /// `progression` (chord symbols, one per bar, "Em C G D") replaces the chords heard, for
    /// when the reading is off or a different harmony is wanted. `presets` picks sounds per part.
    @discardableResult
    public func accompany(clip id: String, parts: [AccompanyPart] = [.keys, .bass, .drums], rhythm: AccompanyRhythm = .follow,
                          progression: [String]? = nil, presets: [AccompanyPart: String] = [:]) async throws -> Accompaniment {
        guard let clip = clip(id), clip.audio != nil else { throw StudioError("accompany needs a recorded (audio) clip.") }
        let l = try await listenToAudioClip(id, mode: "chords")
        let meter = project.meterMap
        let key = l.keys.first?.scale

        // The chords: given (one per bar from the clip's first bar), or heard.
        var chords: [(start: Double, end: Double, symbol: String)] = []
        if let progression, !progression.isEmpty {
            var b = meter.barStart(at: clip.start), i = 0
            while b < clip.end - 1e-6 {
                let len = Double(meter.beatsPerBar(at: b))
                let sym = progression[i % progression.count]
                _ = try MusicTheory.chordPitches(sym) // checks the symbol
                chords.append((max(b, clip.start), min(b + len, clip.end), sym))
                b += len; i += 1
            }
        } else {
            chords = l.chords.map { ($0.start, $0.end, $0.chord.symbol(in: key)) }
        }
        guard !chords.isEmpty || parts == [.drums] else {
            throw StudioError("No chords were heard in the clip (it may be single notes or too quiet). Pass progression, e.g. \"Em C G D\".")
        }

        // The recording's attacks, on the sixteenth grid: song beat → strength.
        var attacks: [Double: Double] = [:]
        for o in l.onsets where o.strength >= 0.15 {
            let q = (o.beat * 4).rounded() / 4
            guard q >= clip.start - 1e-6, q < clip.end - 1e-6 else { continue }
            attacks[q] = max(attacks[q] ?? 0, o.strength)
        }
        let strongBeats = attacks.filter { $0.value >= 0.45 }.keys.sorted()

        // When a part plays within a chord: the chord's start, then per rhythm.
        func hits(_ c: (start: Double, end: Double, symbol: String), _ rhythm: AccompanyRhythm) -> [Double] {
            var out = [c.start]
            switch rhythm {
            case .sustain: break
            case .pulse:
                var b = ceil(c.start + 1e-6)
                while b < c.end - 1e-6 { out.append(b); b += 1 }
            case .follow:
                out += strongBeats.filter { $0 > c.start + 0.2 && $0 < c.end - 0.2 }
            }
            return out.sorted()
        }
        func velocity(at b: Double) -> Double { 0.55 + 0.35 * min(1, attacks[b] ?? 0.6) }

        var made: [(AccompanyPart, String)] = []
        for part in parts {
            var notes: [Note] = []
            var previous: [Int]?
            switch part {
            case .keys, .pad:
                for c in chords {
                    var v = try MusicTheory.chordPitches(c.symbol, octave: part == .pad ? 3 : 4)
                    // The bass part (or the recording) has the bass: keys play the upper notes.
                    if v.count > 4 { v.removeFirst() }
                    v = Self.voiceNear(v, previous: previous, centre: part == .pad ? 57 : 64)
                    previous = v
                    let times = hits(c, part == .pad ? .sustain : rhythm)
                    for (i, t) in times.enumerated() {
                        let end = i + 1 < times.count ? times[i + 1] : c.end
                        for p in v {
                            notes.append(Note(pitch: p, start: t - clip.start, duration: max(0.25, end - t - 0.05),
                                              velocity: part == .pad ? 0.6 : velocity(at: t)))
                        }
                    }
                }
            case .bass:
                for c in chords {
                    let pcs = try MusicTheory.chordPitches(c.symbol, octave: 2)
                    let bass = pcs.min() ?? 40
                    let root = 28 + ((bass - 28) % 12 + 12) % 12 // E1…D#2, under a guitar's low E
                    let times = hits(c, rhythm)
                    for (i, t) in times.enumerated() {
                        let end = i + 1 < times.count ? times[i + 1] : c.end
                        notes.append(Note(pitch: root, start: t - clip.start, duration: max(0.2, end - t - 0.08), velocity: velocity(at: t)))
                    }
                }
            case .arp:
                for c in chords {
                    let v = Self.voiceNear(try MusicTheory.chordPitches(c.symbol, octave: 5), previous: previous, centre: 74)
                    previous = v
                    var t = c.start, i = 0
                    let order = v + v.dropFirst().dropLast().reversed()
                    while t < c.end - 1e-6 {
                        notes.append(Note(pitch: order[i % order.count], start: t - clip.start, duration: 0.45, velocity: i % 4 == 0 ? 0.75 : 0.55))
                        t += 0.5; i += 1
                    }
                }
            case .drums:
                notes = drumPart(clip: clip, meter: meter, attacks: attacks, perBeat: l.attacksPerBeat)
            }
            guard !notes.isEmpty else { continue }
            let trackID = try addTrack(name: "\(part.title) (with \(clip.name))", preset: presets[part] ?? part.defaultPreset)
            guard let index = project.trackIndex(id: trackID) else { continue }
            _ = addClip(track: index, start: clip.start, length: clip.length, name: part.title, notes: notes)
            made.append((part, trackID))
        }
        return Accompaniment(listening: l, chords: chords, tracks: made)
    }

    /// Drums locked to the recording: kick on the downbeat and the recording's strong attacks
    /// off the backbeat, snare on the backbeat, hats in eighths (sixteenths under busy playing),
    /// a crash on the first bar.
    private func drumPart(clip: Clip, meter: MeterMap, attacks: [Double: Double], perBeat: Double) -> [Note] {
        var notes: [Note] = []
        var bar = meter.barStart(at: clip.start)
        var first = true
        let hatStep = perBeat >= 2.5 ? 0.25 : 0.5
        while bar < clip.end - 1e-6 {
            let bpb = meter.beatsPerBar(at: bar)
            // Backbeats: 2 and 4 in 4/4, 3 in 3/4, 4 in 6/8-ish sixes, 2… in other even meters.
            let backbeats: Set<Int> = bpb == 3 ? [2] : bpb == 6 ? [3] : Set(stride(from: 1, to: bpb, by: 2))
            func add(_ pitch: Int, _ b: Double, _ v: Double) {
                guard b >= clip.start - 1e-6, b < clip.end - 1e-6 else { return }
                notes.append(Note(pitch: pitch, start: b - clip.start, duration: 0.2, velocity: v))
            }
            add(36, bar, 0.95)
            if first { add(49, bar, 0.8); first = false }
            for k in backbeats { add(38, bar + Double(k), 0.85) }
            for (b, s) in attacks where b > bar + 0.1 && b < bar + Double(bpb) - 0.1 && s >= 0.45 {
                let onBackbeat = backbeats.contains { abs(bar + Double($0) - b) < 0.1 }
                if !onBackbeat { add(36, b, 0.6 + 0.3 * s) }
            }
            var h = 0.0
            while h < Double(bpb) - 1e-6 {
                add(42, bar + h, h.truncatingRemainder(dividingBy: 1) == 0 ? 0.6 : 0.4)
                h += hatStep
            }
            bar += Double(bpb)
        }
        return notes
    }

    /// `chord` moved by octaves (each note) to sit close to the previous voicing, or `centre`.
    static func voiceNear(_ chord: [Int], previous: [Int]?, centre: Int) -> [Int] {
        let target = previous.map { Double($0.reduce(0, +)) / Double(max($0.count, 1)) } ?? Double(centre)
        var best = chord
        var bestCost = Double.infinity
        for shift in [-24, -12, 0, 12, 24] {
            let v = chord.map { $0 + shift }
            let mean = Double(v.reduce(0, +)) / Double(max(v.count, 1))
            let cost = abs(mean - target) + abs(mean - Double(centre)) * 0.3
            if cost < bestCost { bestCost = cost; best = v }
        }
        return best.sorted()
    }
}
