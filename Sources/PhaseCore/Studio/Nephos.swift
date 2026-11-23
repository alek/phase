import Foundation

extension Studio {
    /// Nephos ("cloud"), for the five stochastic instruments that come with Phase. All the pitch
    /// material is one sieve, (3, 0) ∪ (4, 1) on semitones up from A: the hexachord A B♭ C D E♭ F♯,
    /// repeating every octave. Clips only hold chords from it; the instruments make the music from
    /// them, and each clip's velocity sets how loud the instrument plays.
    ///
    ///   Nephos        a gas of pizzicati condenses out of silence over an unstable drone
    ///   Sieves        mistuned metal bars count out a sieve rhythm; skins join; the first trees grow
    ///   Arborescences trees of string glissandi branch and turn over, over a bowed gas
    ///   Storm         the gas heats up, the drone tears into noise, the skins drive
    ///   Crystal       slower: everything condenses: a sunflower of glass, converging voices
    ///   Coda          the drone alone, thinning out
    nonisolated static func nephos() -> Project {
        var p = Project(name: "Nephos", tempo: 76)

        func instrument(_ name: String, _ plugin: String, color: Int, volume: Double, pan: Double = 0,
                        _ params: [String: Double], about: String) -> Track {
            var t = Track(id: p.makeId("t"), name: name, colorIndex: color)
            t.patch.engine = .external
            t.patch.external = ExternalInstrument(plugin: plugin, params: params)
            t.volumeDb = volume
            t.pan = pan
            t.about = about
            return t
        }
        func fx(_ kind: EffectKind, _ params: [String: Double] = [:]) -> EffectSlot {
            EffectSlot(id: p.makeId("fx"), kind: kind, params: EffectCatalog.defaults(kind).merging(params) { $1 })
        }
        /// Holds `pitches` from `bar` for `bars` bars, one clip per `step` bars with the velocity
        /// moving from `from` to `to`: a crescendo or a fade.
        func hold(_ t: inout Track, _ name: String, bar: Double, bars: Double, _ pitches: [Int],
                  from: Double, to: Double? = nil, step: Double? = nil) {
            let step = step ?? bars
            let count = max(1, Int((bars / step).rounded()))
            for i in 0..<count {
                let v = count == 1 ? from : from + ((to ?? from) - from) * Double(i) / Double(count - 1)
                let len = step * 4
                t.clips.append(Clip(id: p.makeId("c"), name: name, start: (bar + Double(i) * step) * 4, length: len,
                                    notes: pitches.map { Note(pitch: $0, start: 0, duration: len, velocity: v) }))
            }
        }

        // The sieve's chords (A = 33).
        let mist = [33, 45, 46, 51]          // A  A  B♭ E♭
        let open = [38, 45, 51, 54, 58]      // D  A  E♭ F♯ B♭
        let turn = [36, 42, 46, 51, 57]      // C  F♯ B♭ E♭ A
        let wide = [39, 45, 48, 50, 54, 58]  // E♭ A  C  D  F♯ B♭
        let all = [33, 34, 36, 38, 39, 42, 45, 46, 48, 50, 51, 54]
        let glass = [57, 60, 63, 66, 70]     // A  C  E♭ F♯ B♭

        // Kinetic Gas, plucked: the opening cloud, later condensed onto the chords.
        var pizz = instrument("Gas · pizzicato", "live.bleep.phase.gas", color: 4, volume: -4, pan: -0.1,
                              ["mode": 2, "timbre": 1, "density": 3, "spread": 13, "gravity": 0.45, "gliss": 0.35,
                               "temperature": 3, "duration": 0.6, "decay": 0.9, "breath": 0.6, "breath_cycle": 1, "seed": 7],
                              about: "Pizzicati arriving at random (Poisson), pitched on a bell curve around the held chord, some sliding.")
        hold(&pizz, "Mist", bar: 0, bars: 8, mist, from: 0.25, to: 0.7, step: 2)
        hold(&pizz, "Mist", bar: 8, bars: 8, mist, from: 0.7, to: 0.55, step: 4)
        hold(&pizz, "Open", bar: 16, bars: 12, open, from: 0.45, to: 0.3, step: 4)
        hold(&pizz, "Glass", bar: 68, bars: 16, glass, from: 0.3, to: 0.6, step: 4)
        pizz.effects = [fx(.hall, ["predelay": 25, "size": 0.8, "decay": 4, "mix": 0.35])]

        // Gendy as a drone: a near-sine that shimmers and wanders.
        var drone = instrument("Gendy · drone", "live.bleep.phase.gendy", color: 1, volume: -8,
                               ["points": 14, "dist": 1, "amp_step": 0.12, "dur_step": 0.1, "freedom": 0.03, "inertia": 0.6,
                                "curve": 1, "breath": 0.7, "breath_cycle": 3, "unison": 3, "spread": 0.8, "tone": 2400,
                                "attack": 6, "release": 8],
                               about: "Dynamic stochastic synthesis on the low A and E♭: breakpoints walking slowly, breathing over 8 bars.")
        hold(&drone, "A · E♭", bar: 6, bars: 30, [33, 39], from: 0.55)
        hold(&drone, "A · E♭", bar: 36, bars: 16, [33, 39], from: 0.7)
        hold(&drone, "A", bar: 68, bars: 28, [33, 45], from: 0.6, to: 0.2, step: 4)
        drone.effects = [fx(.hall, ["predelay": 40, "size": 0.9, "decay": 6, "mix": 0.3])]

        // Gendy torn open: the storm.
        var storm = instrument("Gendy · storm", "live.bleep.phase.gendy", color: 0, volume: -3,
                               ["points": 9, "dist": 0, "amp_step": 0.55, "dur_step": 0.45, "freedom": 0.45, "inertia": 0.4,
                                "breath": 0.4, "breath_cycle": 1, "unison": 3, "spread": 1, "tone": 9000, "attack": 4, "release": 3],
                               about: "The same synthesis with long steps and free durations: the pitch slides and cracks into noise.")
        hold(&storm, "Storm", bar: 50, bars: 18, [45, 51, 57], from: 0.4, to: 1, step: 3)
        storm.effects = [fx(.hall, ["predelay": 20, "size": 0.7, "decay": 3, "mix": 0.22])]

        // Sieve, on mistuned metal bars: quarter tones up from the held A.
        var sixxen = instrument("Sieve · sixxen", "live.bleep.phase.sieve", color: 2, volume: -3, pan: 0.15,
                                ["step": 1, "a_mod": 3, "a_shift": 0, "op1": 0, "b_mod": 8, "b_shift": 5, "op2": 3, "c_mod": 7, "c_shift": 3,
                                 "evolve": 1, "mode": 3, "unit": 1, "p_mod1": 3, "p_shift1": 0, "p_op": 0, "p_mod2": 4, "p_shift2": 1,
                                 "range": 24, "order": 2, "timbre": 0, "decay": 1.8, "detune": 0.45, "accent": 0.7, "level": 0],
                                about: "Time sieve (3, 0) ∪ (8, 5) − (7, 3) on sixteenths, a period of 168 steps; pitch sieve (3, 0) ∪ (4, 1) on quarter tones.")
        hold(&sixxen, "A", bar: 16, bars: 8, [57], from: 0.3, to: 0.6, step: 2)
        hold(&sixxen, "A", bar: 24, bars: 12, [57], from: 0.6)
        hold(&sixxen, "F♯", bar: 36, bars: 8, [54], from: 0.4)
        hold(&sixxen, "E♭", bar: 44, bars: 8, [51], from: 0.45, to: 0.7, step: 4)
        hold(&sixxen, "A", bar: 52, bars: 16, [45], from: 0.75, to: 1, step: 4)
        sixxen.effects = [fx(.delay, ["time": 0.75, "feedback": 0.3, "mix": 0.12]),
                          fx(.hall, ["predelay": 15, "size": 0.75, "decay": 3.5, "mix": 0.3])]

        // Sieve on skins: a denser rhythm that drives the second half.
        var skins = instrument("Sieve · skins", "live.bleep.phase.sieve", color: 6, volume: -2, pan: -0.15,
                               ["step": 1, "a_mod": 4, "a_shift": 0, "op1": 0, "b_mod": 6, "b_shift": 1, "op2": 2, "c_mod": 11, "c_shift": 7,
                                "evolve": 2, "mode": 3, "unit": 0, "p_mod1": 5, "p_shift1": 0, "p_op": 0, "p_mod2": 7, "p_shift2": 2,
                                "range": 19, "order": 3, "timbre": 2, "decay": 0.6, "tone": 0.4, "accent": 0.8, "width": 0.9, "level": 1],
                               about: "Time sieve (4, 0) ∪ (6, 1) △ (11, 7), drifting a step every 8 bars; low skins by class.")
        hold(&skins, "Skins", bar: 28, bars: 8, [38], from: 0.3, to: 0.55, step: 2)
        hold(&skins, "Skins", bar: 52, bars: 16, [36], from: 0.6, to: 1, step: 2)
        skins.effects = [fx(.glue, [:]), fx(.hall, ["predelay": 5, "size": 0.5, "decay": 1.6, "mix": 0.15])]

        // Arborescence for strings: trees from the held chord, turning over every cycle.
        var trees = instrument("Arborescence · strings", "live.bleep.phase.arbor", color: 3, volume: -1, pan: 0.05,
                               ["cycle": 2, "depth": 4, "branching": 0.75, "spread": 6, "shape": 0, "transform": 5, "seed": 3,
                                "mode": 1, "nodes": 1, "timbre": 1, "attack": 0.4, "release": 1.5, "tone": 0.4, "width": 0.9],
                               about: "Trees of glissandi grown from the held chord every 4 bars: original, inverted, retrograde, retrograde inverted.")
        hold(&trees, "Open", bar: 24, bars: 4, open, from: 0.35)
        hold(&trees, "Turn", bar: 28, bars: 8, turn, from: 0.5)
        for (i, chord) in [open, turn, wide, mist].enumerated() {
            hold(&trees, "Trees", bar: 36 + Double(i) * 4, bars: 4, chord, from: 0.65 + 0.08 * Double(i))
        }
        trees.effects = [fx(.ensemble, ["mix": 0.3]), fx(.hall, ["predelay": 35, "size": 0.85, "decay": 5, "mix": 0.35])]

        // Brass trees in the storm: wider, fanned out, inverted every other cycle.
        var brass = instrument("Arborescence · brass", "live.bleep.phase.arbor", color: 5, volume: -2,
                               ["cycle": 1, "depth": 3, "branching": 0.85, "spread": 9, "shape": 2, "transform": 4, "seed": 11,
                                "mode": 1, "nodes": 0, "timbre": 0, "attack": 0.25, "release": 0.6, "tone": 0.55, "level": -6],
                               about: "Faster, fanned trees: lines climb as their branches fall, free of the chord.")
        hold(&brass, "Brass", bar: 56, bars: 12, [all.first!, 45], from: 0.5, to: 0.9, step: 4)
        brass.effects = [fx(.hall, ["predelay": 25, "size": 0.7, "decay": 3, "mix": 0.25])]

        // Kinetic Gas, bowed: slow glissandi in the Arborescences, boiling in the storm.
        var arco = instrument("Gas · arco", "live.bleep.phase.gas", color: 7, volume: -4,
                              ["mode": 2, "timbre": 0, "density": 5, "spread": 11, "gravity": 0.25, "gliss": 0.85,
                               "temperature": 4, "duration": 2.2, "breath": 0.4, "breath_cycle": 2, "tone": 0.4, "seed": 21],
                              about: "Bowed glissandi, a Maxwell–Boltzmann gas around the chord.")
        for (i, chord) in [open, turn, wide, mist].enumerated() {
            hold(&arco, "Gas", bar: 36 + Double(i) * 4, bars: 4, chord, from: 0.35 + 0.05 * Double(i))
        }
        arco.effects = [fx(.hall, ["predelay": 30, "size": 0.85, "decay": 4.5, "mix": 0.35])]

        var hot = instrument("Gas · boiling", "live.bleep.phase.gas", color: 0, volume: -4,
                             ["mode": 2, "timbre": 0, "density": 20, "spread": 16, "gravity": 0, "gliss": 0.95,
                              "temperature": 22, "duration": 1.2, "breath": 0.3, "breath_cycle": 0, "tone": 0.6, "seed": 42,
                              "direction": 0.2],
                             about: "The gas at its hottest: twenty events a beat, sliding fast in every direction.")
        hold(&hot, "Boil", bar: 52, bars: 16, all, from: 0.35, to: 1, step: 2)
        hot.effects = [fx(.hall, ["predelay": 20, "size": 0.8, "decay": 3.5, "mix": 0.3])]

        // Phyllotaxis Moiré: the crystal.
        var moire = instrument("Phyllotaxis · glass", "live.bleep.phase.phyllotaxis", color: 2, volume: -15,
                               ["mode": 1, "seeds": 144, "bands": 3, "twist": 2, "drift": 0.4, "density": 0.35,
                                "cycle": 3, "arms": 2, "quantize": 0, "octaves": 3, "timbre": 0, "decay": 2.5, "echo": 0.35, "tone": 0.4],
                               about: "Two golden spirals turning against each other, playing the held chord where they line up.")
        hold(&moire, "Glass", bar: 68, bars: 20, glass, from: 0.4, to: 0.8, step: 4)
        hold(&moire, "Glass", bar: 88, bars: 8, [57, 63, 70], from: 0.5, to: 0.25, step: 4)
        moire.effects = [fx(.hall, ["predelay": 40, "size": 0.9, "decay": 6, "mix": 0.4])]

        // Arborescence, voices, retrograde: the branches converge onto one line.
        var voices = instrument("Arborescence · voices", "live.bleep.phase.arbor", color: 5, volume: -5,
                                ["cycle": 3, "depth": 4, "branching": 0.8, "spread": 5, "shape": 1, "transform": 2, "seed": 5,
                                 "mode": 1, "nodes": 1, "timbre": 2, "attack": 0.8, "release": 2.5, "tone": 0.35, "width": 0.8],
                                about: "Mirrored trees of voices played backwards: many lines converge into one, every 8 bars.")
        hold(&voices, "Converge", bar: 72, bars: 16, glass, from: 0.5, to: 0.7, step: 8)
        voices.effects = [fx(.hall, ["predelay": 50, "size": 1, "decay": 8, "mix": 0.45])]

        p.tracks = [pizz, arco, hot, drone, storm, sixxen, skins, trees, brass, voices, moire]
        p.sections = [
            SongSection(id: p.makeId("s"), name: "Nephos", start: 0, colorIndex: 4),
            SongSection(id: p.makeId("s"), name: "Sieves", start: 64, colorIndex: 2),
            SongSection(id: p.makeId("s"), name: "Arborescences", start: 144, colorIndex: 3),
            SongSection(id: p.makeId("s"), name: "Storm", start: 208, colorIndex: 0),
            SongSection(id: p.makeId("s"), name: "Crystal", start: 272, tempo: 60, colorIndex: 7),
            SongSection(id: p.makeId("s"), name: "Coda", start: 352, tempo: 60, colorIndex: 1),
        ]
        p.sections?[5].length = 32
        p.masterEffects = [fx(.glue, ["threshold": -16]), fx(.limiter, ["gain": 2])]
        p.fitLoopToSong()
        return p
    }
}
