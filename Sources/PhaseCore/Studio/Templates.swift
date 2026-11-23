import Foundation

/// Starting points for new projects, each a playable sketch in a style.
public struct ProjectTemplate: Sendable {
    public let name: String
    public let summary: String
    public let build: @Sendable () -> Project
}

extension Studio {
    nonisolated public static let templates: [ProjectTemplate] = [
        ProjectTemplate(name: "Atmospheric Drum & Bass",
                        summary: "170 BPM, F minor, LTJ Bukem-style: lush Rhodes, string machine and choir in a big hall, a rolling Taurus-style sub, a crunchy acoustic break, ride and shaker. 16-bar intro, then the drop.",
                        build: atmosphericDnB),
        ProjectTemplate(name: "Nephos",
                        summary: "Stochastic music for the five instruments that come with Phase, after Xenakis: a gas of glissandi, sieve rhythms on mistuned metal, trees of glissandi, dynamic stochastic synthesis and a sunflower of glass. All its pitches are one sieve. Six sections, about five and a half minutes.",
                        build: nephos),
    ]

    nonisolated public static func template(named name: String) -> ProjectTemplate? {
        let key = name.lowercased().filter { $0.isLetter || $0.isNumber }
        return templates.first { t in
            let n = t.name.lowercased().filter { $0.isLetter || $0.isNumber }
            return n == key || n.replacingOccurrences(of: "and", with: "") == key || n.hasPrefix(key)
        }
    }

    /// Atmospheric drum & bass in the LTJ Bukem / Good Looking mould: slow-moving jazz chords
    /// (minor and major ninths, four to the bar of harmony), Rhodes through tremolo and a
    /// long hall, a string machine and choir behind, a deep rolling sub, and a crisp sampled-
    /// sounding break with ghost notes, a ride and a shaker on top.
    nonisolated static func atmosphericDnB() -> Project {
        var p = Project(name: "Atmospheric Drum & Bass", tempo: 170)
        var rng = Rand(seed: 0xB0CE)
        func human(_ amount: Double) -> Double { rng.next() * amount }

        func track(_ name: String, _ preset: String, color: Int, volume: Double, pan: Double = 0) -> Track {
            var t = Track(id: p.makeId("t"), name: name, colorIndex: color, patch: Presets.named(preset)!.patch)
            t.volumeDb = volume
            t.pan = pan
            t.key = "F minor"
            return t
        }
        func fx(_ kind: EffectKind, _ params: [String: Double] = [:]) -> EffectSlot {
            EffectSlot(id: p.makeId("fx"), kind: kind, params: EffectCatalog.defaults(kind).merging(params) { $1 })
        }

        // Harmony: one chord every two bars, sixteen bars round.
        // (name, root for the bass, Rhodes voicing, string voicing, choir note)
        let chords: [(String, Int, [Int], [Int], Int)] = [
            ("Fm9", 29, [56, 60, 63, 67], [72, 75, 79], 72),
            ("Dbmaj9", 37, [53, 56, 60, 63], [68, 72, 75], 72),
            ("Bbm9", 34, [56, 60, 61, 65], [72, 73, 77], 73),
            ("Gbmaj9", 30, [58, 61, 65, 68], [73, 77, 80], 73),
            ("Fm9", 29, [56, 60, 63, 67], [72, 75, 79], 75),
            ("Dbmaj9", 37, [53, 56, 60, 63], [68, 72, 75], 72),
            ("Bbm9", 34, [56, 60, 61, 65], [72, 73, 77], 73),
            ("Cm7", 36, [58, 63, 65, 67], [70, 75, 79], 70),
        ]
        let cycle = 64.0          // beats in one pass of the progression
        let intro = 64.0          // 16 bars before the drop
        let end = intro + 2 * cycle
        let chart = HarmonyChart(marks: chords.enumerated().map { HarmonyChart.Mark(beat: Double($0.offset) * 8, chord: $0.element.0) }, loop: cycle)

        // Rhodes: comping with anticipations, a little loose.
        var rhodes = track("Rhodes", "Lush Rhodes", color: 3, volume: -12)
        var rn: [Note] = []
        for pass in 0..<3 {
            for (i, c) in chords.enumerated() {
                let b = Double(pass) * cycle + Double(i) * 8
                for (start, dur, vel) in [(0.0, 3.4, 0.62), (3.5, 1.9, 0.5), (5.5, 2.4, 0.56)] {
                    for (k, pitch) in c.2.enumerated() {
                        // A slight roll from the bottom up, as a player's hand lands.
                        let s = b + start + Double(k) * 0.012 + human(0.01)
                        rn.append(Note(pitch: pitch, start: max(0, s), duration: dur, velocity: clampD(vel + human(0.06), 0.2, 1)))
                    }
                }
            }
        }
        rhodes.clips = [Clip(id: p.makeId("c"), name: "Rhodes", start: 0, length: end, notes: rn)]
        rhodes.effects = [fx(.phaser, ["rate": 0.12, "depth": 0.45, "feedback": 0.3, "mix": 0.25]),
                          fx(.delay, ["time": 0.75, "feedback": 0.35, "tone": 0.45, "mix": 0.16]),
                          fx(.hall, ["predelay": 30, "size": 0.75, "decay": 4.5, "mix": 0.32])]
        rhodes.chart = chart
        rhodes.about = "Rootless jazz voicings (3-5-7-9) under a Suitcase Rhodes with tremolo, a slow phaser and dotted-eighth echoes."

        // Strings: long, swelling chords.
        var strings = track("Strings", "String Machine", color: 4, volume: -6)
        var sn: [Note] = []
        for pass in 0..<3 {
            for (i, c) in chords.enumerated() {
                let b = Double(pass) * cycle + Double(i) * 8
                for pitch in c.3 { sn.append(Note(pitch: pitch, start: b, duration: 7.9, velocity: 0.6)) }
            }
        }
        strings.clips = [Clip(id: p.makeId("c"), name: "Strings", start: 0, length: end, notes: sn)]
        strings.effects = [fx(.ensemble, ["mix": 0.7]),
                           fx(.hall, ["predelay": 45, "size": 0.9, "decay": 7, "damping": 0.5, "mix": 0.45])]
        strings.chart = chart

        // Choir: a single high line, mostly common tones.
        var choir = track("Choir", "Choir Pad", color: 5, volume: -16, pan: -0.15)
        var cn: [Note] = []
        for pass in 0..<3 {
            for (i, c) in chords.enumerated() {
                cn.append(Note(pitch: c.4, start: Double(pass) * cycle + Double(i) * 8, duration: 7.9, velocity: 0.55))
            }
        }
        choir.clips = [Clip(id: p.makeId("c"), name: "Choir", start: 0, length: end, notes: cn)]
        choir.effects = [fx(.hall, ["predelay": 60, "size": 1, "decay": 9, "damping": 0.45, "mix": 0.6])]
        choir.chart = chart

        // Bass: a deep, rolling sub from the drop.
        var bass = track("Bass", "Rolling Sub", color: 1, volume: -10)
        var bn: [Note] = []
        for pass in 0..<2 {
            for (i, c) in chords.enumerated() {
                let b = intro + Double(pass) * cycle + Double(i) * 8
                let r = c.1
                let next = chords[(i + 1) % chords.count].1
                for (s, d, pitch, v) in [(0.0, 1.5, r, 0.9), (1.75, 0.6, r, 0.7), (2.5, 1.3, r, 0.8), (4.0, 2.4, r, 0.85),
                                         (6.5, 0.45, r + 7, 0.65), (7.0, 0.9, next + (next > r ? -1 : 1), 0.7)] {
                    bn.append(Note(pitch: pitch, start: b + s, duration: d, velocity: v))
                }
            }
        }
        bass.clips = [Clip(id: p.makeId("c"), name: "Sub", start: intro, length: 2 * cycle, notes: bn.map { var n = $0; n.start -= intro; return n })]
        bass.effects = [fx(.tape, [:])]
        bass.chart = chart

        // Break: two-step at 170 with ghost notes, a variation every fourth bar.
        var drums = track("Break", "Amen Kit", color: 0, volume: -3)
        var dn: [Note] = []
        for bar in 0..<(Int(2 * cycle) / 4) {
            let b = Double(bar * 4)
            let fill = bar % 4 == 3
            var hits: [(Int, Double, Double)] = [(36, 0, 0.95), (38, 1, 0.9), (36, 2.5, 0.85), (38, 3, 0.92)]
            hits += [(38, 1.75, 0.28), (38, 2.25, 0.22), (38, 3.75, 0.3)]
            if bar % 2 == 1 { hits += [(36, 1.75, 0.7), (38, 3.5, 0.32)] }
            if fill { hits += [(38, 3.25, 0.6), (38, 3.5, 0.7), (38, 3.75, 0.8)] }
            for h in 0..<8 {
                let pos = Double(h) * 0.5
                if fill && pos >= 3 { continue }
                hits.append((h == 7 && bar % 2 == 1 ? 46 : 42, pos, h % 2 == 0 ? 0.55 : 0.38))
            }
            for (pitch, s, v) in hits {
                dn.append(Note(pitch: pitch, start: b + s + human(0.006), duration: 0.25, velocity: clampD(v + human(0.05), 0.1, 1)))
            }
        }
        drums.clips = [Clip(id: p.makeId("c"), name: "Break", start: intro, length: 2 * cycle, notes: dn)]
        drums.effects = [fx(.glue, [:]), fx(.hall, ["predelay": 10, "size": 0.35, "decay": 1.2, "mix": 0.08])]

        // Ride and shaker: through the whole tune.
        var tops = track("Ride & Shaker", "Jazz Kit", color: 6, volume: -11, pan: 0.1)
        var tn: [Note] = []
        for bar in 0..<(Int(end) / 4) {
            let b = Double(bar * 4)
            for s in 0..<16 {
                let pos = Double(s) * 0.25
                tn.append(Note(pitch: 70, start: b + pos + human(0.004), duration: 0.2, velocity: s % 2 == 0 ? 0.55 : 0.32))
            }
            guard Double(bar * 4) >= intro / 2 else { continue }
            for (pos, v) in [(0.0, 0.7), (1.0, 0.55), (1.5, 0.45), (2.0, 0.65), (3.0, 0.55), (3.5, 0.45)] {
                tn.append(Note(pitch: 51, start: b + pos + human(0.005), duration: 0.25, velocity: v + human(0.05)))
            }
        }
        tops.clips = [Clip(id: p.makeId("c"), name: "Tops", start: 0, length: end, notes: tn)]
        tops.effects = [fx(.hall, ["predelay": 20, "size": 0.6, "decay": 2.5, "mix": 0.18])]

        p.tracks = [drums, tops, bass, rhodes, strings, choir]
        p.sections = [
            SongSection(id: p.makeId("s"), name: "Intro", start: 0, key: "F minor", colorIndex: 4),
            SongSection(id: p.makeId("s"), name: "Drop", start: intro, key: "F minor", colorIndex: 0),
        ]
        p.sections?[1].length = 2 * cycle
        p.masterEffects = [fx(.glue, ["threshold": -14]), fx(.limiter, ["gain": 3])]
        p.fitLoopToSong()
        return p
    }
}
