import Foundation

extension Studio {
    /// A short four-bar loop so the app opens with something playable.
    nonisolated public static func demoProject() -> Project {
        var p = Project(name: "Demo", tempo: 112)

        func track(_ name: String, _ preset: String, color: Int, volume: Double) -> Track {
            var t = Track(id: p.makeId("t"), name: name, colorIndex: color, patch: Presets.named(preset)!.patch)
            t.volumeDb = volume
            return t
        }
        func fx(_ kind: EffectKind, _ params: [String: Double] = [:]) -> EffectSlot {
            EffectSlot(id: p.makeId("fx"), kind: kind, params: EffectCatalog.defaults(kind).merging(params) { $1 })
        }

        // Drums
        var drums = track("Drums", "808 Kit", color: 0, volume: -8)
        var dn: [Note] = []
        for bar in 0..<4 {
            let b = Double(bar * 4)
            for k in [0, 1.75, 2.5] { dn.append(Note(pitch: 36, start: b + k, duration: 0.25, velocity: 0.95)) }
            for s in [1.0, 3.0] { dn.append(Note(pitch: 39, start: b + s, duration: 0.25, velocity: 0.8)) }
            for h in 0..<8 where h != 7 {
                dn.append(Note(pitch: 42, start: b + Double(h) * 0.5, duration: 0.25, velocity: h % 2 == 0 ? 0.6 : 0.4))
            }
            dn.append(Note(pitch: 46, start: b + 3.5, duration: 0.5, velocity: 0.5))
        }
        drums.clips = [Clip(id: p.makeId("c"), name: "Groove", start: 0, length: 16, notes: dn)]

        // Bass
        var bass = track("Bass", "Acid Bass", color: 1, volume: -14)
        var bn: [Note] = []
        let roots = [33, 29, 36, 31]
        for (bar, r) in roots.enumerated() {
            let b = Double(bar * 4)
            let steps: [(Double, Int, Double)] = [(0, 0, 0.9), (0.75, 0, 0.6), (1.5, 12, 0.8), (2, 0, 0.7), (2.75, 7, 0.6), (3.5, 12, 0.85)]
            for (s, iv, v) in steps { bn.append(Note(pitch: r + iv, start: b + s, duration: 0.4, velocity: v)) }
        }
        bass.clips = [Clip(id: p.makeId("c"), name: "Line", start: 0, length: 16, notes: bn)]
        bass.effects = [fx(.drive, ["drive": 0.2, "mix": 0.5])]

        // Pad
        var pad = track("Pad", "Vowel Pad", color: 4, volume: -11)
        var pn: [Note] = []
        for (i, chord) in ["Am7", "Fmaj7", "C", "G"].enumerated() {
            for pitch in (try? MusicTheory.chordPitches(chord, octave: 3, inversion: i % 2)) ?? [] {
                pn.append(Note(pitch: pitch, start: Double(i * 4), duration: 4, velocity: 0.6))
            }
        }
        pad.clips = [Clip(id: p.makeId("c"), name: "Chords", start: 0, length: 16, notes: pn)]
        pad.effects = [fx(.chorus), fx(.reverb, ["size": 0.85, "mix": 0.35])]

        // Bells
        var bells = track("Bells", "Marimba", color: 6, volume: -9)
        var mn: [Note] = []
        let arps = [[69, 72, 76, 79], [65, 69, 72, 76], [67, 72, 76, 79], [67, 71, 74, 79]]
        for (bar, arp) in arps.enumerated() {
            for s in 0..<8 {
                let pitch = arp[[0, 1, 2, 3, 2, 1, 3, 2][s]]
                mn.append(Note(pitch: pitch, start: Double(bar * 4) + Double(s) * 0.5, duration: 0.4, velocity: s % 2 == 0 ? 0.75 : 0.55))
            }
        }
        bells.clips = [Clip(id: p.makeId("c"), name: "Arp", start: 0, length: 16, notes: mn)]
        bells.effects = [fx(.delay, ["time": 0.75, "mix": 0.25]), fx(.reverb, ["mix": 0.25])]
        bells.pan = 0.25

        p.tracks = [drums, bass, pad, bells]
        p.masterEffects = [fx(.compressor, ["threshold": -14, "ratio": 2.5, "makeup": 2])]
        p.fitLoopToSong()
        return p
    }
}
