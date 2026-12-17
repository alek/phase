import Foundation

public enum ParamKind: Equatable, Sendable {
    case number(min: Double, max: Double, unit: String, log: Bool, integer: Bool)
    case choice([String])
    case toggle
}

/// Describes one addressable synth parameter by its dotted JSON path (e.g. `filter.cutoff`,
/// `fm.ops.2.ratio`). Used for MCP validation, `describe_synth`, and the generated editor UI.
public struct ParamSpec: Identifiable, Sendable {
    public var id: String { path }
    public let path: String
    public let label: String
    public let section: String
    public let kind: ParamKind
    public let engine: EngineKind?
    public let help: String
}

public struct ParamError: LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public enum SynthCatalog {
    public static let params: [ParamSpec] = build()
    public static let byPath: [String: ParamSpec] = Dictionary(uniqueKeysWithValues: params.map { ($0.path, $0) })

    /// Ordered section names, engine sections first.
    public static func sections(for engine: EngineKind) -> [String] {
        var seen = Set<String>(), out: [String] = []
        for p in params where p.engine == engine || p.engine == nil {
            // The piano's own dampers and decay shape it; the amp envelope doesn't apply.
            if (engine == .piano || engine == .epiano) && p.section == "Amp Envelope" { continue }
            if seen.insert(p.section).inserted { out.append(p.section) }
        }
        return out
    }

    private static func build() -> [ParamSpec] {
        var out: [ParamSpec] = []
        func num(_ path: String, _ label: String, _ section: String, _ min: Double, _ max: Double, unit: String = "",
                 log: Bool = false, int: Bool = false, engine: EngineKind? = nil, _ help: String = "") {
            out.append(ParamSpec(path: path, label: label, section: section,
                                 kind: .number(min: min, max: max, unit: unit, log: log, integer: int), engine: engine, help: help))
        }
        func choice<E: CaseIterable & RawRepresentable>(_ path: String, _ label: String, _ section: String, _ type: E.Type,
                                                         engine: EngineKind? = nil, _ help: String = "") where E.RawValue == String {
            out.append(ParamSpec(path: path, label: label, section: section,
                                 kind: .choice(E.allCases.map(\.rawValue)), engine: engine, help: help))
        }
        func toggle(_ path: String, _ label: String, _ section: String, engine: EngineKind? = nil, _ help: String = "") {
            out.append(ParamSpec(path: path, label: label, section: section, kind: .toggle, engine: engine, help: help))
        }

        // Analog
        for i in 1...2 {
            let s = "Oscillator \(i)", p = "analog.osc\(i)"
            choice("\(p).wave", "Wave", s, OscWave.self, engine: .analog)
            num("\(p).octave", "Octave", s, -3, 3, int: true, engine: .analog)
            num("\(p).semitone", "Semi", s, -12, 12, unit: "st", int: true, engine: .analog)
            num("\(p).detune", "Detune", s, -100, 100, unit: "ct", engine: .analog)
            num("\(p).pulseWidth", "PW", s, 0.05, 0.95, engine: .analog, "Pulse width for the pulse wave")
            num("\(p).level", "Level", s, 0, 1, engine: .analog)
        }
        num("analog.subLevel", "Sub", "Mixer", 0, 1, engine: .analog, "Square sub-oscillator one octave below osc 1")
        num("analog.noiseLevel", "Noise", "Mixer", 0, 1, engine: .analog)
        num("analog.unison", "Unison", "Mixer", 1, 7, int: true, engine: .analog, "Stacked detuned voices per note")
        num("analog.unisonDetune", "Spread ct", "Mixer", 0, 100, unit: "ct", engine: .analog)
        num("analog.unisonSpread", "Stereo", "Mixer", 0, 1, engine: .analog)

        // Wavetable
        choice("wavetable.table", "Table", "Wavetable", WavetableKind.self, engine: .wavetable)
        num("wavetable.position", "Position", "Wavetable", 0, 1, engine: .wavetable, "Morph position through the table")
        num("wavetable.octave", "Octave", "Wavetable", -3, 3, int: true, engine: .wavetable)
        num("wavetable.semitone", "Semi", "Wavetable", -12, 12, unit: "st", int: true, engine: .wavetable)
        num("wavetable.subLevel", "Sub", "Wavetable", 0, 1, engine: .wavetable, "Sine sub one octave down")
        num("wavetable.noiseLevel", "Noise", "Wavetable", 0, 1, engine: .wavetable)
        num("wavetable.unison", "Unison", "Wavetable", 1, 7, int: true, engine: .wavetable)
        num("wavetable.unisonDetune", "Spread ct", "Wavetable", 0, 100, unit: "ct", engine: .wavetable)
        num("wavetable.unisonSpread", "Stereo", "Wavetable", 0, 1, engine: .wavetable)

        // FM
        num("fm.algorithm", "Algorithm", "FM", 1, 8, int: true, engine: .fm,
            "1: 4>3>2>1  2: (3+4)>2>1  3: 4>3>1 + 2>1  4: 4>3, 2>1 (two stacks)  5: 4>(1,2,3)  6: 4>3, carriers 1,2,3  7: 4>3>(1,2)  8: all four carriers (organ)")
        num("fm.feedback", "Feedback", "FM", 0, 1, engine: .fm, "Operator 4 self-feedback")
        for i in 0..<4 {
            let s = "Operator \(i + 1)", p = "fm.ops.\(i)"
            num("\(p).ratio", "Ratio", s, 0.125, 32, log: true, engine: .fm, "Frequency ratio to the note")
            num("\(p).detune", "Detune", s, -50, 50, unit: "ct", engine: .fm)
            num("\(p).level", "Level", s, 0, 1, engine: .fm, "Output level (carriers) or modulation index (modulators)")
            num("\(p).attack", "Attack", s, 0.0005, 10, unit: "s", log: true, engine: .fm)
            num("\(p).decay", "Decay", s, 0.001, 20, unit: "s", log: true, engine: .fm)
            num("\(p).sustain", "Sustain", s, 0, 1, engine: .fm)
            num("\(p).release", "Release", s, 0.001, 20, unit: "s", log: true, engine: .fm)
            num("\(p).velocity", "Vel Sens", s, 0, 1, engine: .fm)
        }

        // Additive
        for i in 0..<16 {
            num("additive.harmonics.\(i)", "H\(i + 1)", "Harmonics", 0, 1, engine: .additive, "Level of partial \(i + 1)")
        }
        num("additive.brightness", "Bright", "Additive", -1, 1, engine: .additive, "Spectral tilt: negative darker, positive brighter")
        num("additive.evenLevel", "Even", "Additive", 0, 1, engine: .additive, "Level of even partials (0 = hollow, clarinet-like)")
        num("additive.stretch", "Stretch", "Additive", 0, 0.02, engine: .additive, "Inharmonicity (piano/bell-like partial stretching)")

        // Pluck
        num("pluck.brightness", "Bright", "String", 0, 1, engine: .pluck, "Excitation brightness")
        num("pluck.damping", "Damping", "String", 0, 1, engine: .pluck, "High-frequency loss in the string loop")
        num("pluck.decay", "Decay", "String", 0.1, 20, unit: "s", log: true, engine: .pluck, "Ring time to -60 dB")
        num("pluck.pickPosition", "Pick Pos", "String", 0.02, 0.5, engine: .pluck, "Pluck position along the string")

        // Modal
        choice("modal.material", "Material", "Resonator", ModalMaterial.self, engine: .modal)
        num("modal.decay", "Decay", "Resonator", 0.05, 10, unit: "s", log: true, engine: .modal)
        num("modal.damping", "Damping", "Resonator", 0, 1, engine: .modal, "How much faster upper modes decay")
        num("modal.hardness", "Hardness", "Resonator", 0, 1, engine: .modal, "Mallet hardness (brightness of strike, or of the bow)")
        choice("modal.excitation", "Excite", "Resonator", ModalExcitation.self, engine: .modal,
               "strike: one hit; bow: sustained friction while held; scrape: gritty, irregular friction while held")
        num("modal.inharmonicity", "Stiffness", "Resonator", 0, 1, engine: .modal, "Stretches partials sharp like a stiff string or bar")
        num("modal.rattle", "Rattle", "Resonator", 0, 1, engine: .modal, "Buzz of something loose on the resonator (bolt on a piano string)")

        // Poly
        for i in 1...2 {
            let s = "Osc \(i)", p = "poly.osc\(i)"
            num("\(p).octave", "Octave", s, -3, 3, int: true, engine: .poly)
            num("\(p).semitone", "Semi", s, -12, 12, unit: "st", int: true, engine: .poly)
            num("\(p).fine", "Fine", s, -100, 100, unit: "ct", engine: .poly)
            num("\(p).saw", "Saw", s, 0, 1, engine: .poly, "Sawtooth level (all waveforms play at once)")
            num("\(p).triangle", "Tri", s, 0, 1, engine: .poly, "Triangle level")
            num("\(p).pulse", "Pulse", s, 0, 1, engine: .poly, "Pulse level")
            num("\(p).sine", "Sine", s, 0, 1, engine: .poly, "Sine level")
            num("\(p).pulseWidth", "PW", s, 0.05, 0.95, engine: .poly)
            num("\(p).pwmDepth", "PWM", s, 0, 0.45, engine: .poly, "Depth of the oscillator's own PWM LFO")
            num("\(p).pwmRate", "PWM Hz", s, 0.05, 20, unit: "Hz", log: true, engine: .poly)
            num("\(p).sub", "Sub", s, 0, 1, engine: .poly, "Square sub-oscillator level")
            num("\(p).subOctave", "Sub Oct", s, 1, 2, int: true, engine: .poly, "Sub one or two octaves down")
            num("\(p).level", "Level", s, 0, 1, engine: .poly)
            toggle("\(p).keyTrack", "Key Trk", s, engine: .poly, "Off: a fixed pitch (C3 plus the tuning) whatever key is played")
            if i == 1 {
                choice("\(p).sync", "Sync", s, PolySync.self, engine: .poly, "Osc 1 restarts with osc 2: hard resets, soft reverses direction")
            }
        }
        num("poly.fm", "Lin FM", "Mix", 0, 1, engine: .poly, "Linear FM of osc 1 by osc 2")
        num("poly.ring", "Ring", "Mix", 0, 1, engine: .poly, "Ring modulator (osc 1 × osc 2) level")
        num("poly.noise", "Noise", "Mix", 0, 1, engine: .poly)
        choice("poly.noiseColor", "Color", "Mix", NoiseColor.self, engine: .poly)
        num("poly.unison", "Unison", "Mix", 1, 8, int: true, engine: .poly, "Oscillator stacks per voice")
        num("poly.unisonDetune", "Spread ct", "Mix", 0, 100, unit: "ct", engine: .poly)
        num("poly.unisonSpread", "Stereo", "Mix", 0, 1, engine: .poly)
        num("poly.drift", "Drift", "Mix", 0, 1, engine: .poly, "Analog drift: slow random pitch and cutoff wander per voice")
        choice("poly.routing", "Routing", "Filters", PolyRouting.self, engine: .poly,
               "series: mix → 2-pole → 4-pole; parallel: mix into both; split: osc 1 → 2-pole, osc 2/ring/noise → 4-pole")
        choice("poly.svfMode", "2P Mode", "Filters", PolySVFMode.self, engine: .poly, "Response of the 2-pole state-variable filter")
        for (key, name) in [("filter1", "2-Pole"), ("filter2", "4-Pole")] {
            let p = "poly.\(key)"
            num("\(p).cutoff", "\(name) Hz", "Filters", 20, 20000, unit: "Hz", log: true, engine: .poly)
            num("\(p).resonance", "\(name) Res", "Filters", 0, 1, engine: .poly)
            num("\(p).envAmount", "\(name) Env", "Filters", -8, 8, unit: "oct", engine: .poly, "Envelope 2 to cutoff, in octaves")
            num("\(p).keyTrack", "\(name) Key", "Filters", 0, 1, engine: .poly)
            num("\(p).velocity", "\(name) Vel", "Filters", 0, 4, unit: "oct", engine: .poly)
            num("\(p).drive", "\(name) Drive", "Filters", 0, 1, engine: .poly)
            num("\(p).level", "\(name) Out", "Filters", 0, 1, engine: .poly, "Output level (in series, the 2-pole's goes to the 4-pole)")
        }
        for (key, name) in [("env1", "Env 1 · Pitch/Mod"), ("env2", "Env 2 · Filter")] {
            let p = "poly.\(key)"
            num("\(p).delay", "Delay", name, 0, 5, unit: "s", engine: .poly)
            num("\(p).attack", "Attack", name, 0.0005, 10, unit: "s", log: true, engine: .poly)
            num("\(p).decay1", "Decay 1", name, 0.001, 20, unit: "s", log: true, engine: .poly)
            num("\(p).breakpoint", "Break", name, 0, 1, engine: .poly, "Level the first decay falls to")
            num("\(p).decay2", "Decay 2", name, 0.001, 20, unit: "s", log: true, engine: .poly)
            num("\(p).sustain", "Sustain", name, 0, 1, engine: .poly)
            num("\(p).release", "Release", name, 0.001, 20, unit: "s", log: true, engine: .poly)
            num("\(p).velocity", "Vel", name, 0, 1, engine: .poly, "How much softer playing lowers the envelope")
        }
        num("poly.env1Osc1", "→ Osc 1", "Env 1 · Pitch/Mod", -24, 24, unit: "st", engine: .poly, "Envelope 1 to osc 1 pitch")
        num("poly.env1Osc2", "→ Osc 2", "Env 1 · Pitch/Mod", -24, 24, unit: "st", engine: .poly, "Envelope 1 to osc 2 pitch")
        num("poly.env1PW", "→ PW", "Env 1 · Pitch/Mod", -0.45, 0.45, engine: .poly, "Envelope 1 to both pulse widths")
        num("poly.env1FM", "→ FM", "Env 1 · Pitch/Mod", -1, 1, engine: .poly, "Envelope 1 to linear FM depth")

        // Piano
        choice("piano.model", "Model", "Piano", PianoModel.self, engine: .piano,
               "grand: concert grand; upright: shorter strings, boxier; felt: felt between hammer and strings; honkytonk: strings out of tune")
        num("piano.hardness", "Hammer", "Piano", 0, 1, engine: .piano, "Felt hardness: brighter, harder attack")
        num("piano.dynamics", "Dynamics", "Piano", 0, 1, engine: .piano, "How much harder playing brightens and louds the tone")
        num("piano.brightness", "Bright", "Piano", 0, 1, engine: .piano, "Lid and mic brightness")
        num("piano.decay", "Sustain", "Piano", 0.2, 3, log: true, engine: .piano, "Scales how long the strings ring (1 = natural)")
        num("piano.damper", "Damper", "Piano", 0.03, 2, unit: "s", log: true, engine: .piano, "How quickly a released key's dampers stop the strings")
        num("piano.pedal", "Pedal", "Pedals", 0, 1, engine: .piano, "Sustain pedal: 0 up, 1 down, between is half-pedal")
        num("piano.sympathetic", "Sympath", "Pedals", 0, 1, engine: .piano, "Other strings ringing along (more with the pedal down)")
        num("piano.stiffness", "Stiffness", "Strings", 0, 3, engine: .piano, "Inharmonicity of the strings (1 = natural)")
        num("piano.unisonDetune", "Unison ct", "Strings", 0, 12, unit: "ct", engine: .piano, "Detuning between a note's two or three strings")
        num("piano.stretch", "Stretch", "Strings", 0, 1.5, engine: .piano, "Stretched octave tuning")
        num("piano.strikePoint", "Strike Pt", "Strings", 0.05, 0.3, engine: .piano, "Where the hammer hits the string (1/8 usual)")
        num("piano.body", "Body", "Strings", 0, 1, engine: .piano, "Soundboard and case resonance")
        num("piano.mechanics", "Mechanics", "Strings", 0, 1, engine: .piano, "Hammer thump and key noise")
        num("piano.width", "Width", "Strings", 0, 1, engine: .piano, "Stereo spread across the keyboard")

        // Electric piano
        choice("epiano.model", "Model", "E-Piano", EPianoModel.self, engine: .epiano,
               "suitcase: Rhodes Mk I Suitcase (round, stereo tremolo); stage: Mk I Stage (darker, barks); mk2: brighter; dyno: Dyno-modded, bell-heavy; wurlitzer: 200A reeds")
        num("epiano.hardness", "Hammer", "E-Piano", 0, 1, engine: .epiano, "Hammer tip hardness: brighter, more percussive")
        num("epiano.bell", "Bell", "E-Piano", 0, 1, engine: .epiano, "The tine's bell: its high partial that rings for a moment after the strike")
        num("epiano.bark", "Bark", "E-Piano", 0, 1, engine: .epiano, "How hard the tines drive the pickups: growl when played hard")
        num("epiano.voicing", "Voicing", "E-Piano", 0, 1, engine: .epiano, "Tine against pickup: 0 centred (hollow, nasal), 0.5 the sweet spot, 1 far off (pure, round)")
        num("epiano.decay", "Sustain", "E-Piano", 0.2, 3, log: true, engine: .epiano, "Scales how long the tines ring (1 = natural)")
        num("epiano.damper", "Damper", "E-Piano", 0.02, 1.5, unit: "s", log: true, engine: .epiano, "How quickly a released key is damped")
        num("epiano.detune", "Tuning", "E-Piano", 0, 15, unit: "ct", engine: .epiano, "How far each tine strays from true pitch")
        num("epiano.pedal", "Pedal", "Pedal & Amp", 0, 1, engine: .epiano, "Sustain pedal: 0 up, 1 down, between is half-pedal")
        num("epiano.tremolo", "Tremolo", "Pedal & Amp", 0, 1, engine: .epiano, "Suitcase stereo tremolo (auto-pan); amplitude tremolo on the Wurlitzer")
        num("epiano.tremoloRate", "Trem Hz", "Pedal & Amp", 0.1, 15, unit: "Hz", log: true, engine: .epiano)
        num("epiano.tone", "Tone", "Pedal & Amp", 0, 1, engine: .epiano, "Preamp tone: darker below 0.5, brighter above")
        num("epiano.drive", "Drive", "Pedal & Amp", 0, 1, engine: .epiano, "Preamp tube saturation")
        num("epiano.mechanics", "Mechanics", "Pedal & Amp", 0, 1, engine: .epiano, "Hammer knock and damper noise")
        num("epiano.width", "Width", "Pedal & Amp", 0, 1, engine: .epiano, "Stereo spread across the keys")

        // Bass (Taurus-style)
        choice("bass.osc1Wave", "Osc 1", "Oscillators", BassWave.self, engine: .bass)
        choice("bass.osc2Wave", "Osc 2", "Oscillators", BassWave.self, engine: .bass)
        num("bass.osc2Level", "Osc 2 Lvl", "Oscillators", 0, 1, engine: .bass)
        num("bass.osc2Octave", "Osc 2 Oct", "Oscillators", -2, 1, int: true, engine: .bass)
        num("bass.osc2Detune", "Beat", "Oscillators", -50, 50, unit: "ct", engine: .bass, "Osc 2 against osc 1: the slow beating of a two-VCO bass")
        num("bass.pulseWidth", "PW", "Oscillators", 0.05, 0.95, engine: .bass)
        num("bass.sub", "Sub", "Oscillators", 0, 1, engine: .bass, "Sine one octave below")
        num("bass.unison", "Unison", "Oscillators", 1, 4, int: true, engine: .bass, "Detuned stacks per oscillator (Reese)")
        num("bass.unisonDetune", "Spread ct", "Oscillators", 0, 100, unit: "ct", engine: .bass)
        num("bass.drift", "Drift", "Oscillators", 0, 1, engine: .bass, "Slow pitch wander of the VCOs")
        num("bass.cutoff", "Cutoff", "Ladder", 20, 8000, unit: "Hz", log: true, engine: .bass)
        num("bass.resonance", "Emphasis", "Ladder", 0, 1, engine: .bass, "Resonance; near 1 the ladder self-oscillates")
        num("bass.envAmount", "Contour", "Ladder", -4, 8, unit: "oct", engine: .bass, "Contour to cutoff, in octaves")
        num("bass.keyTrack", "Key Trk", "Ladder", 0, 1, engine: .bass)
        num("bass.velocity", "Vel Amt", "Ladder", 0, 4, unit: "oct", engine: .bass, "Velocity to cutoff, in octaves")
        num("bass.drive", "Drive", "Ladder", 0, 1, engine: .bass, "Overdrive into the ladder")
        num("bass.boost", "Boost", "Ladder", 0, 1, engine: .bass, "Low-end boost below about 100 Hz")
        num("bass.attack", "Attack", "Contour", 0.0005, 10, unit: "s", log: true, engine: .bass)
        num("bass.decay", "Decay", "Contour", 0.001, 20, unit: "s", log: true, engine: .bass)
        num("bass.sustain", "Sustain", "Contour", 0, 1, engine: .bass)
        num("bass.release", "Release", "Contour", 0.001, 20, unit: "s", log: true, engine: .bass)

        // Sampler (the file and its slices are set with the sampler tool, not here)
        choice("sampler.mode", "Mode", "Sampler", SamplerMode.self, engine: .sampler,
               "slices: each key plays one slice, upward from the base note; keys: one slice across the keyboard, at its own pitch on the root note")
        choice("sampler.play", "Play", "Sampler", SamplerPlay.self, engine: .sampler,
               "oneshot: the whole slice, however short the note; gate: while the key is held; loop: repeats while held")
        num("sampler.baseNote", "Base Key", "Sampler", 0, 127, int: true, engine: .sampler, "Slices mode: the key of the first slice (36 = C2)")
        num("sampler.rootNote", "Root Key", "Sampler", 0, 127, int: true, engine: .sampler, "Keys mode: the key that plays the slice at its own pitch (60 = C4)")
        num("sampler.slice", "Slice", "Sampler", 0, 127, int: true, engine: .sampler, "Keys mode: which slice plays (from 0)")
        num("sampler.pitch", "Pitch", "Sampler", -24, 24, unit: "st", int: true, engine: .sampler, "Every slice up or down, in semitones")
        num("sampler.fine", "Fine", "Sampler", -100, 100, unit: "ct", engine: .sampler)
        num("sampler.fade", "Fade", "Sampler", 0, 50, unit: "ms", engine: .sampler, "Fade at each slice's ends, so cuts don't click")

        // Drums
        choice("drums.kit", "Kit", "Kit", DrumKit.self, engine: .drums,
               "electronic: drum machine; tr808: modelled Roland TR-808 (congas 62-64, maracas 70, claves 75); acoustic: modelled kit for breakbeats (heads, snare wires, real cymbals, ride bell 53, tambourine 54, shaker 70)")
        num("drums.pitch", "Pitch", "Kit", -12, 12, unit: "st", engine: .drums, "Acoustic kit: whole-kit pitch, like a sped-up or slowed-down break")
        num("drums.room", "Room", "Kit", 0, 1, engine: .drums, "Acoustic kit: the room around the kit")
        num("drums.crunch", "Crunch", "Kit", 0, 1, engine: .drums, "Acoustic kit: old-sampler grit (12-bit, reduced rate)")
        num("drums.kickTune", "Kick Tune", "Kick", 30, 120, unit: "Hz", engine: .drums)
        num("drums.kickDecay", "Kick Decay", "Kick", 0.05, 2, unit: "s", log: true, engine: .drums)
        num("drums.kickPunch", "Punch", "Kick", 0, 1, engine: .drums, "Pitch sweep amount")
        num("drums.kickClick", "Click", "Kick", 0, 1, engine: .drums)
        num("drums.snareTune", "Snare Tune", "Snare & Clap", 100, 400, unit: "Hz", engine: .drums)
        num("drums.snareSnappy", "Snappy", "Snare & Clap", 0, 1, engine: .drums)
        num("drums.snareDecay", "Snare Decay", "Snare & Clap", 0.05, 1, unit: "s", log: true, engine: .drums)
        num("drums.clapDecay", "Clap Decay", "Snare & Clap", 0.05, 1, unit: "s", log: true, engine: .drums)
        num("drums.hatTone", "Hat Tone", "Hats & Cymbals", 0, 1, engine: .drums)
        num("drums.hatDecay", "Hat Decay", "Hats & Cymbals", 0, 1, engine: .drums)
        num("drums.cymbalDecay", "Cym Decay", "Hats & Cymbals", 0.2, 5, unit: "s", log: true, engine: .drums)
        num("drums.tomTune", "Tom Tune", "Toms & Kit", 0.5, 2, log: true, engine: .drums)
        num("drums.tomDecay", "Tom Decay", "Toms & Kit", 0.05, 1.5, unit: "s", log: true, engine: .drums)
        num("drums.drive", "Drive", "Toms & Kit", 0, 1, engine: .drums)

        // Shared voice section
        choice("filter.type", "Type", "Filter", FilterType.self)
        num("filter.cutoff", "Cutoff", "Filter", 20, 20000, unit: "Hz", log: true)
        num("filter.resonance", "Reso", "Filter", 0, 1)
        num("filter.drive", "Drive", "Filter", 0, 1)
        num("filter.keyTrack", "Key Trk", "Filter", 0, 1, "1 = cutoff follows pitch fully")
        num("filter.envAmount", "Env Amt", "Filter", -8, 8, unit: "oct", "Mod envelope to cutoff, in octaves")
        num("filter.velocity", "Vel Amt", "Filter", 0, 4, unit: "oct", "Velocity to cutoff, in octaves")
        for (key, name) in [("ampEnv", "Amp Envelope"), ("modEnv", "Mod Envelope")] {
            num("\(key).attack", "Attack", name, 0.0005, 10, unit: "s", log: true)
            num("\(key).decay", "Decay", name, 0.001, 20, unit: "s", log: true)
            num("\(key).sustain", "Sustain", name, 0, 1)
            num("\(key).release", "Release", name, 0.001, 20, unit: "s", log: true)
        }
        for i in 1...2 {
            let s = "LFO \(i)", p = "lfo\(i)"
            choice("\(p).shape", "Shape", s, LFOShape.self)
            num("\(p).rate", "Rate", s, 0.01, 40, unit: "Hz", log: true)
            toggle("\(p).sync", "Sync", s, "Tempo-sync: use `beats` instead of `rate`")
            num("\(p).beats", "Beats", s, 0.0625, 16, log: true, "Cycle length in beats when synced")
            toggle("\(p).retrigger", "Retrig", s, "Restart phase on each note")
        }
        for i in 0..<SynthPatch.modSlotCount {
            let s = "Modulation"
            choice("mod.\(i).source", "Src \(i + 1)", s, ModSource.self)
            choice("mod.\(i).destination", "Dst \(i + 1)", s, ModDestination.self)
            num("mod.\(i).amount", "Amt \(i + 1)", s, -1, 1,
                "Scaling at 1.0: pitch/osc2Pitch 12 st, cutoff 8 oct, resonance/volume/pan/wavetablePosition/fmAmount 1.0, pulseWidth 0.45, lfoRate 4 oct")
        }
        choice("voice.mode", "Mode", "Voice", VoiceMode.self)
        num("voice.polyphony", "Voices", "Voice", 1, 32, int: true)
        num("voice.glide", "Glide", "Voice", 0, 2, unit: "s")
        num("voice.level", "Level", "Voice", 0, 1)
        num("voice.velocitySens", "Vel Sens", "Voice", 0, 1)
        return out
    }
}

// MARK: - Applying parameter changes by path

public extension SynthPatch {
    func jsonObject() -> [String: Any] {
        let data = (try? JSONEncoder().encode(self)) ?? Data()
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    /// Returns a copy with `changes` applied. Keys are dotted paths (`filter.cutoff`) or nested
    /// objects (`{"filter": {"cutoff": 500}}`); arrays may set indexed params (`additive.harmonics`).
    /// Numbers are clamped to range; unknown paths and invalid choices throw.
    func applying(_ changes: [String: Any]) throws -> SynthPatch {
        var obj: Any = jsonObject()
        for (path, raw) in Self.flatten(changes) {
            guard let spec = SynthCatalog.byPath[path] else {
                throw ParamError("Unknown synth parameter '\(path)'. Call describe_synth for the full list.")
            }
            let value = try Self.coerce(raw, spec)
            obj = JSONPath.set(value, path: path.split(separator: ".").map(String.init)[...], in: obj)
        }
        let data = try JSONSerialization.data(withJSONObject: obj)
        return try JSONDecoder().decode(SynthPatch.self, from: data)
    }

    func value(at path: String) -> Any? {
        JSONPath.get(path: path.split(separator: ".").map(String.init)[...], in: jsonObject())
    }

    static func flatten(_ changes: [String: Any], prefix: String = "") -> [(String, Any)] {
        var out: [(String, Any)] = []
        for (k, v) in changes.sorted(by: { $0.key < $1.key }) {
            let p = prefix.isEmpty ? k : "\(prefix).\(k)"
            if let d = v as? [String: Any] {
                out += flatten(d, prefix: p)
            } else if let a = v as? [Any], SynthCatalog.byPath[p] == nil {
                for (i, x) in a.enumerated() {
                    if let d = x as? [String: Any] { out += flatten(d, prefix: "\(p).\(i)") } else { out.append(("\(p).\(i)", x)) }
                }
            } else {
                out.append((p, v))
            }
        }
        return out
    }

    static func coerce(_ v: Any, _ spec: ParamSpec) throws -> Any {
        switch spec.kind {
        case let .number(min, max, _, _, integer):
            let d: Double
            if let n = v as? NSNumber { d = n.doubleValue }
            else if let s = v as? String, let n = Double(s) { d = n }
            else { throw ParamError("'\(spec.path)' expects a number between \(min) and \(max).") }
            guard d.isFinite else { throw ParamError("'\(spec.path)' must be finite.") }
            let c = Swift.min(Swift.max(d, min), max)
            return integer ? c.rounded() : c
        case let .choice(options):
            guard let s = v as? String, let m = options.first(where: { $0.lowercased() == s.lowercased() }) else {
                throw ParamError("'\(spec.path)' must be one of: \(options.joined(separator: ", ")).")
            }
            return m
        case .toggle:
            if let b = v as? Bool { return b }
            if let s = v as? String { return ["true", "on", "yes", "1"].contains(s.lowercased()) }
            throw ParamError("'\(spec.path)' expects true or false.")
        }
    }
}

enum JSONPath {
    static func set(_ value: Any, path: ArraySlice<String>, in obj: Any) -> Any {
        guard let key = path.first else { return value }
        let rest = path.dropFirst()
        if var arr = obj as? [Any], let i = Int(key), arr.indices.contains(i) {
            arr[i] = set(value, path: rest, in: arr[i])
            return arr
        }
        if var dict = obj as? [String: Any] {
            dict[key] = set(value, path: rest, in: dict[key] ?? [String: Any]())
            return dict
        }
        return obj
    }

    static func get(path: ArraySlice<String>, in obj: Any) -> Any? {
        guard let key = path.first else { return obj }
        if let arr = obj as? [Any], let i = Int(key), arr.indices.contains(i) { return get(path: path.dropFirst(), in: arr[i]) }
        if let dict = obj as? [String: Any], let v = dict[key] { return get(path: path.dropFirst(), in: v) }
        return nil
    }
}

// MARK: - Effects

public struct EffectParamSpec: Sendable {
    public let name: String
    public let label: String
    public let min: Double
    public let max: Double
    public let defaultValue: Double
    public let unit: String
    public let log: Bool
    public let help: String
}

public enum EffectCatalog {
    /// Display name.
    public static func title(_ kind: EffectKind) -> String {
        switch kind {
        case .eq: return "EQ"
        case .parametric: return "Parametric EQ"
        case .multiband: return "Multiband"
        case .glue: return "Glue compressor"
        case .deesser: return "De-esser"
        case .transient: return "Transient shaper"
        case .autofilter: return "Auto filter"
        default: return kind.rawValue.capitalized
        }
    }

    /// Menu groups, in order. Every built-in kind is in exactly one.
    public static let families: [(name: String, kinds: [EffectKind])] = [
        ("EQ and tone", [.parametric, .eq, .exciter, .autofilter]),
        ("Dynamics", [.compressor, .glue, .multiband, .deesser, .transient, .gate]),
        ("Saturation", [.tape, .drive, .bitcrush]),
        ("Space and modulation", [.hall, .reverb, .delay, .chorus, .ensemble, .phaser, .width]),
        ("Glitch", [.glitch]),
        ("Master output", [.clipper, .limiter, .utility]),
    ]

    public static func summary(_ kind: EffectKind) -> String {
        switch kind {
        case .drive: return "Tube-style tanh saturation with tone control"
        case .bitcrush: return "Bit-depth and sample-rate reduction"
        case .chorus: return "Stereo modulated-delay chorus"
        case .phaser: return "6-stage stereo phaser"
        case .delay: return "Tempo-synced stereo/ping-pong delay"
        case .reverb: return "Freeverb-style algorithmic reverb"
        case .eq: return "3-band EQ: low shelf, sweepable mid, high shelf"
        case .compressor: return "Stereo-linked feed-forward compressor"
        case .autofilter: return "Resonant filter with LFO sweep"
        case .limiter: return "Lookahead brickwall limiter: gain into a ceiling (mastering loudness)"
        case .width: return "Mid/side stereo width with mono bass"
        case .parametric: return "6-band parametric EQ: 24 dB/oct low and high cuts, shelves, two bells; stereo, mid or side"
        case .multiband: return "3-band compressor on Linkwitz-Riley crossovers, threshold and gain per band"
        case .glue: return "Bus compressor: soft knee, sidechain high-pass, parallel mix (glues groups and the mix)"
        case .deesser: return "Turns down sibilance above a frequency when it gets loud"
        case .tape: return "Oversampled tape saturation with head bump and top roll-off"
        case .exciter: return "Adds harmonics to the top end for presence and air"
        case .transient: return "Boosts or softens attack and sustain, independent of level"
        case .gate: return "Noise gate / expander with hold and hysteresis"
        case .clipper: return "Oversampled soft clipper: shaves peaks before the limiter"
        case .utility: return "Gain, balance, polarity flip, mono and DC filter"
        case .hall: return "Lush hall reverb: modulated 8-line FDN with predelay, size, decay time, damping and diffusion (big pads, Rhodes, atmospheres)"
        case .ensemble: return "String-machine ensemble: three swept delays with shimmer, wide and lush (Solina/Juno-style pads)"
        case .glitch: return "Beat-synced glitcher: stutter, reverse, tape stop, pitch, scatter, freeze, chop, crush, filter, dropout"
        case .plugin: return "An Audio Unit effect installed on this Mac (add_plugin, plugin_params)"
        case .native: return "A native Phase plugin (.phaseplugin) from list_plugins; pass plugin with its id or name"
        }
    }

    public static func specs(_ kind: EffectKind) -> [EffectParamSpec] {
        func p(_ n: String, _ l: String, _ lo: Double, _ hi: Double, _ d: Double, _ u: String = "", log: Bool = false, _ h: String = "") -> EffectParamSpec {
            EffectParamSpec(name: n, label: l, min: lo, max: hi, defaultValue: d, unit: u, log: log, help: h)
        }
        switch kind {
        case .drive:
            return [p("drive", "Drive", 0, 1, 0.3), p("tone", "Tone", 0, 1, 0.7), p("level", "Level", -24, 12, 0, "dB"), p("mix", "Mix", 0, 1, 1)]
        case .bitcrush:
            return [p("bits", "Bits", 1, 16, 8), p("downsample", "Downsmp", 1, 32, 4, log: true), p("mix", "Mix", 0, 1, 1)]
        case .chorus:
            return [p("rate", "Rate", 0.05, 5, 0.6, "Hz", log: true), p("depth", "Depth", 0, 1, 0.5), p("mix", "Mix", 0, 1, 0.5)]
        case .phaser:
            return [p("rate", "Rate", 0.02, 5, 0.3, "Hz", log: true), p("depth", "Depth", 0, 1, 0.7), p("feedback", "Feedback", 0, 0.95, 0.5), p("mix", "Mix", 0, 1, 0.5)]
        case .delay:
            return [p("time", "Time", 0.0625, 4, 0.75, "beats", log: true, "Delay time in beats (0.75 = dotted eighth)"),
                    p("feedback", "Feedback", 0, 0.95, 0.4), p("tone", "Tone", 0, 1, 0.6), p("pingpong", "PingPong", 0, 1, 1, "", "0 = stereo, 1 = ping-pong"),
                    p("mix", "Mix", 0, 1, 0.3)]
        case .hall:
            return [p("predelay", "Predelay", 0, 200, 25, "ms"), p("size", "Size", 0, 1, 0.65), p("decay", "Decay", 0.3, 20, 3.5, "s", log: true, "Time for the tail to fall 60 dB"),
                    p("damping", "Damping", 0, 1, 0.4, "", "How much faster the highs die away"), p("diffusion", "Diffusion", 0, 1, 0.75),
                    p("modulation", "Mod", 0, 1, 0.4, "", "Slow chorusing of the tail"), p("lowcut", "Low cut", 20, 1000, 120, "Hz", log: true),
                    p("width", "Width", 0, 1, 1), p("mix", "Mix", 0, 1, 0.3)]
        case .ensemble:
            return [p("rate", "Rate", 0.1, 3, 0.6, "Hz", log: true), p("depth", "Depth", 0, 1, 0.6), p("shimmer", "Shimmer", 0, 1, 0.4, "", "Faster vibrato on top"),
                    p("mix", "Mix", 0, 1, 0.6)]
        case .reverb:
            return [p("size", "Size", 0, 1, 0.7), p("damping", "Damping", 0, 1, 0.5), p("width", "Width", 0, 1, 1), p("mix", "Mix", 0, 1, 0.3)]
        case .eq:
            return [p("low", "Low", -18, 18, 0, "dB"), p("mid", "Mid", -18, 18, 0, "dB"), p("midFreq", "Mid Hz", 150, 8000, 1000, "Hz", log: true),
                    p("high", "High", -18, 18, 0, "dB")]
        case .compressor:
            return [p("threshold", "Thresh", -60, 0, -18, "dB"), p("ratio", "Ratio", 1, 20, 4, log: true), p("attack", "Attack", 0.1, 100, 10, "ms", log: true),
                    p("release", "Release", 10, 1000, 120, "ms", log: true), p("makeup", "Makeup", 0, 24, 3, "dB")]
        case .autofilter:
            return [p("mode", "Mode", 0, 2, 0, "", "0 lowpass, 1 highpass, 2 bandpass"), p("cutoff", "Cutoff", 20, 20000, 1200, "Hz", log: true),
                    p("resonance", "Reso", 0, 1, 0.4), p("rate", "Rate", 0.01, 20, 0.5, "Hz", log: true), p("depth", "Depth", 0, 1, 0.5, "", "Sweep depth (1 = ±4 octaves)"),
                    p("mix", "Mix", 0, 1, 1)]
        case .limiter:
            return [p("gain", "Gain", 0, 24, 0, "dB", "Drives the mix into the ceiling: more gain, louder master"),
                    p("ceiling", "Ceiling", -6, 0, -1, "dB", "No sample goes above this (-1 dB leaves room for true peaks)"),
                    p("release", "Release", 10, 1000, 120, "ms", log: true)]
        case .width:
            return [p("width", "Width", 0, 2, 1, "", "0 mono, 1 unchanged, 2 twice as wide"),
                    p("monoBass", "Mono below", 0, 300, 0, "Hz", "Keeps the low end centred below this frequency (0 = off)")]
        case .parametric:
            return [p("lowCut", "Low cut", 0, 400, 0, "Hz", "24 dB/oct high-pass (below 10 Hz = off)"),
                    p("lowFreq", "Low Hz", 30, 500, 100, "Hz", log: true), p("lowGain", "Low", -18, 18, 0, "dB"),
                    p("bell1Freq", "Bell 1 Hz", 40, 16000, 300, "Hz", log: true), p("bell1Gain", "Bell 1", -18, 18, 0, "dB"),
                    p("bell1Q", "Q 1", 0.2, 10, 1, log: true, "Width: low is broad, high is narrow"),
                    p("bell2Freq", "Bell 2 Hz", 40, 16000, 3000, "Hz", log: true), p("bell2Gain", "Bell 2", -18, 18, 0, "dB"),
                    p("bell2Q", "Q 2", 0.2, 10, 1, log: true, "Width: low is broad, high is narrow"),
                    p("highFreq", "High Hz", 1500, 16000, 8000, "Hz", log: true), p("highGain", "High", -18, 18, 0, "dB"),
                    p("highCut", "High cut", 1000, 22000, 22000, "Hz", log: true, "24 dB/oct low-pass (20 kHz and up = off)"),
                    p("mode", "Mode", 0, 2, 0, "", "0 stereo, 1 mid only, 2 side only")]
        case .multiband:
            return [p("lowFreq", "Low X", 40, 500, 150, "Hz", log: true, "Crossover between low and mid bands"),
                    p("highFreq", "High X", 1000, 10000, 3000, "Hz", log: true, "Crossover between mid and high bands"),
                    p("lowThresh", "Low thr", -60, 0, -20, "dB"), p("midThresh", "Mid thr", -60, 0, -20, "dB"),
                    p("highThresh", "High thr", -60, 0, -20, "dB"), p("ratio", "Ratio", 1, 20, 2.5, log: true),
                    p("attack", "Attack", 0.1, 100, 15, "ms", log: true), p("release", "Release", 10, 1000, 150, "ms", log: true),
                    p("lowGain", "Low out", -12, 12, 0, "dB"), p("midGain", "Mid out", -12, 12, 0, "dB"), p("highGain", "High out", -12, 12, 0, "dB")]
        case .glue:
            return [p("threshold", "Thresh", -40, 0, -18, "dB"), p("ratio", "Ratio", 1, 10, 2, log: true, "2 gentle glue, 4 punchy, 10 squash"),
                    p("attack", "Attack", 0.1, 30, 10, "ms", log: true, "Slower lets drum transients through"),
                    p("release", "Release", 50, 1200, 300, "ms", log: true), p("knee", "Knee", 0, 12, 6, "dB"),
                    p("sidechainHP", "SC HP", 20, 300, 80, "Hz", log: true, "Low end below this doesn't drive the compressor"),
                    p("makeup", "Makeup", 0, 18, 0, "dB"), p("mix", "Mix", 0, 1, 1, "", "Below 1 blends in the dry signal (parallel compression)")]
        case .deesser:
            return [p("freq", "Freq", 3000, 12000, 6000, "Hz", log: true, "Sibilance above this is reduced"),
                    p("threshold", "Thresh", -50, 0, -24, "dB"), p("range", "Range", 0, 24, 8, "dB", "Most it will turn down"),
                    p("listen", "Listen", 0, 1, 0, "", "1 plays only the band it is listening to, to find the S's")]
        case .tape:
            return [p("drive", "Drive", 0, 18, 6, "dB", "How hard the tape is hit"), p("bias", "Bias", 0, 1, 0.3, "", "Asymmetry: more even harmonics"),
                    p("warmth", "Warmth", 0, 1, 0.5, "", "Low head bump and softer top"),
                    p("output", "Output", -18, 6, 0, "dB"), p("mix", "Mix", 0, 1, 1)]
        case .exciter:
            return [p("freq", "Freq", 1000, 12000, 3000, "Hz", log: true, "Harmonics are made from the band above this"),
                    p("drive", "Drive", 0, 1, 0.5), p("amount", "Amount", 0, 1, 0.3)]
        case .transient:
            return [p("attack", "Attack", -100, 100, 0, "%", "Positive: punchier hits; negative: softer"),
                    p("sustain", "Sustain", -100, 100, 0, "%", "Positive: longer tails and more room; negative: tighter"),
                    p("output", "Output", -18, 6, 0, "dB")]
        case .gate:
            return [p("threshold", "Thresh", -80, 0, -50, "dB"), p("range", "Range", 0, 80, 40, "dB", "How far it turns down when closed"),
                    p("attack", "Attack", 0.05, 50, 0.5, "ms", log: true), p("hold", "Hold", 0, 500, 50, "ms"),
                    p("release", "Release", 5, 1000, 120, "ms", log: true)]
        case .clipper:
            return [p("gain", "Gain", 0, 18, 0, "dB", "Drives the signal into the clipper"),
                    p("ceiling", "Ceiling", -6, 0, -0.5, "dB"), p("softness", "Soft", 0, 1, 0.3, "", "0 hard clip, 1 round")]
        case .utility:
            return [p("gain", "Gain", -36, 24, 0, "dB"), p("balance", "Balance", -1, 1, 0),
                    p("invert", "Polarity", 0, 3, 0, "", "Flip polarity: 0 none, 1 left, 2 right, 3 both"),
                    p("mono", "Mono", 0, 1, 0, "", "1 folds to mono"), p("dcFilter", "DC filter", 0, 1, 0, "", "1 removes DC offset (5 Hz high-pass)")]
        case .glitch:
            return [p("grid", "Grid", 0, 6, 3, "", "Step the dice are rolled on: 0 whole note, 1 half, 2 quarter, 3 eighth, 4 16th, 5 32nd, 6 64th"),
                    p("chance", "Chance", 0, 1, 0.35, "", "Probability a step starts a glitch"),
                    p("steps", "Steps", 1, 16, 2, "", "Longest glitch, in grid steps (each lasts 1 to this many)"),
                    p("stutter", "Stutter", 0, 1, 1, "", "Weight: repeat a slice (retrigger)"),
                    p("slice", "Slice", 2, 7, 5, "", "Stutter slice: 2 quarter, 3 eighth, 4 16th, 5 32nd, 6 64th, 7 128th"),
                    p("accel", "Accel", -1, 1, 0, "", "Each repeat shorter (positive, a roll speeding up) or longer (negative)"),
                    p("repPitch", "Rep pitch", -12, 12, 0, "st", "Pitch change per repeat, in semitones"),
                    p("repDecay", "Rep decay", 0, 1, 0, "", "Each repeat quieter"),
                    p("reverse", "Reverse", 0, 1, 0.5, "", "Weight: play the last moment backwards"),
                    p("tapestop", "Tape stop", 0, 1, 0.3, "", "Weight: slow to a halt like a stopped tape"),
                    p("stopTime", "Stop time", 0.05, 1, 0.6, "", "How much of the glitch the slow-down takes"),
                    p("pitch", "Pitch", 0, 1, 0.3, "", "Weight: varispeed up or down"),
                    p("pitchRange", "Pitch rng", 0, 24, 12, "st", "Largest pitch jump, up or down"),
                    p("scatter", "Scatter", 0, 1, 0.5, "", "Weight: replay an earlier step"),
                    p("scatterRange", "Scatter rng", 1, 16, 4, "", "How many steps back it may reach"),
                    p("freeze", "Freeze", 0, 1, 0.2, "", "Weight: hold a looping grain"),
                    p("grain", "Grain", 5, 250, 60, "ms", log: true, "Freeze grain length"),
                    p("chop", "Chop", 0, 1, 0.3, "", "Weight: rhythmic gate"),
                    p("chopRate", "Chop rate", 1, 16, 4, "", "Gate pulses per step"),
                    p("chopDuty", "Chop duty", 0.05, 1, 0.5, "", "How long each pulse is open"),
                    p("crush", "Crush", 0, 1, 0.2, "", "Weight: bit and sample-rate crush"),
                    p("bits", "Bits", 1, 16, 6),
                    p("downsample", "Downsmp", 1, 64, 8, "", log: true),
                    p("filter", "Filter", 0, 1, 0.3, "", "Weight: resonant low-pass sweep"),
                    p("filterFreq", "Filter Hz", 80, 16000, 2000, "Hz", log: true, "Where the sweep starts"),
                    p("filterSweep", "Sweep", -1, 1, -0.6, "", "Direction and depth (±4 octaves over the glitch)"),
                    p("resonance", "Reso", 0, 1, 0.6),
                    p("dropout", "Dropout", 0, 1, 0.1, "", "Weight: silence"),
                    p("spread", "Spread", 0, 1, 0.5, "", "Random pan per glitch"),
                    p("chaos", "Chaos", 0, 1, 0.3, "", "Varies slice, pitch, grain, crush and filter per glitch"),
                    p("seed", "Seed", 0, 999, 1, "", "Change for a different pattern; the same seed repeats exactly"),
                    p("xfade", "Xfade", 0.5, 30, 3, "ms", log: true, "Crossfade in and out of each glitch"),
                    p("mix", "Mix", 0, 1, 1), p("output", "Output", -18, 6, 0, "dB")]
        case .plugin, .native:
            return [] // its own parameters, through the plugin
        }
    }

    /// A slot's parameters: the kind's, or a native plugin's own.
    public static func specs(for slot: EffectSlot) -> [EffectParamSpec] {
        guard slot.kind == .native else { return specs(slot.kind) }
        return slot.native.flatMap { NativePlugins.shared.plugin(id: $0) }?.params.map(\.effectSpec) ?? []
    }

    public static func spec(_ kind: EffectKind, _ name: String) -> EffectParamSpec? {
        specs(kind).first { $0.name == name }
    }

    public static func defaults(_ kind: EffectKind) -> [String: Double] {
        Dictionary(uniqueKeysWithValues: specs(kind).map { ($0.name, $0.defaultValue) })
    }

    /// Validates and clamps effect params, merging over `base`.
    public static func merge(_ kind: EffectKind, base: [String: Double], changes: [String: Any]) throws -> [String: Double] {
        var out = base
        for (k, v) in changes {
            guard let s = spec(kind, k) else {
                throw ParamError("Effect '\(kind.rawValue)' has no parameter '\(k)'. Valid: \(specs(kind).map(\.name).joined(separator: ", ")).")
            }
            guard let n = (v as? NSNumber)?.doubleValue ?? (v as? String).flatMap(Double.init), n.isFinite else {
                throw ParamError("Effect parameter '\(k)' expects a number.")
            }
            out[k] = Swift.min(Swift.max(n, s.min), s.max)
        }
        return out
    }
}
