import Foundation

/// The sound-generation engine a track's synth uses. Every engine feeds the same
/// shared voice section (filter, envelopes, LFOs, modulation matrix).
public enum EngineKind: String, Codable, CaseIterable, Sendable {
    case analog, wavetable, fm, additive, pluck, modal, drums
    /// Andromeda-style analog poly: many mixable oscillators, 2-pole + 4-pole filters, 7-stage envelopes.
    case poly
    /// Physically modelled acoustic piano.
    case piano
    /// Physically modelled electric piano: Rhodes tines (or Wurlitzer reeds) and pickups.
    case epiano
    /// Moog Taurus-style monophonic bass: two VCOs, sub and a driven 4-pole ladder.
    case bass
    /// A native instrument plugin (`SynthPatch.external`); the shared voice section doesn't apply.
    case external
    /// Plays slices of an audio file: one per key, or one across the keyboard, pitched.
    case sampler

    public var label: String {
        switch self {
        case .analog: return "Analog"
        case .wavetable: return "Wavetable"
        case .fm: return "FM"
        case .additive: return "Additive"
        case .pluck: return "Pluck"
        case .modal: return "Modal"
        case .drums: return "Drums"
        case .poly: return "Poly"
        case .piano: return "Piano"
        case .epiano: return "E-Piano"
        case .bass: return "Bass"
        case .external: return "Plugin"
        case .sampler: return "Sampler"
        }
    }

    public var summary: String {
        switch self {
        case .analog: return "Virtual-analog subtractive: 2 band-limited oscillators (sine/triangle/saw/square/pulse/noise), sub osc, noise, up to 7-voice unison."
        case .wavetable: return "Morphing band-limited wavetables (basic, pwm, vocal, sweep, digital, organ) with position modulation and unison."
        case .fm: return "4-operator phase-modulation FM with 8 algorithms, per-operator envelopes and operator-4 feedback."
        case .additive: return "16-partial additive synthesis with drawbar harmonics, brightness tilt, even/odd balance and inharmonic stretch."
        case .pluck: return "Karplus-Strong physical model of a plucked string (brightness, damping, decay, pick position)."
        case .modal: return "Modal resonator bank for struck, bowed or scraped objects: bar (marimba), bell, glass, membrane, string, tube, piano, prepared piano, plate (sheet metal), pipe (steel), anvil."
        case .drums: return "Synthesized drum kit mapped to General MIDI notes (36 kick, 38 snare, 39 clap, 42 closed hat, 46 open hat, toms, crash, ride, cowbell)."
        case .poly: return "Analog poly in the Andromeda A6 style: per voice two oscillators with saw, triangle, pulse and sine mixed at once, a sub on each, sync, linear FM, ring mod, white/pink noise, up to 8-stack unison and analog drift; a 2-pole multimode and a 4-pole lowpass filter in series, parallel or split; two 7-stage envelopes (pitch/mod and filter); the shared amp envelope is the VCA."
        case .piano: return "Physically modelled acoustic piano: felt hammer striking one to three detuned stiff strings per note (inharmonic partials, two-stage decay), dampers, sustain pedal, soundboard and sympathetic resonance, key and hammer noise."
        case .epiano: return "Physically modelled electric piano: a neoprene hammer strikes a tine and its tone bar (or a Wurlitzer reed); the electromagnetic pickup's nonlinearity gives the bell, bark and growl that rise with velocity; dampers, sustain pedal, suitcase preamp and stereo tremolo."
        case .bass: return "Monophonic analog bass in the Moog Taurus style: two drifting VCOs (saw, square, pulse, triangle) with beat detune, a sine sub, Reese-style unison, a driven nonlinear 4-pole ladder with its own contour, and bass boost."
        case .external: return "A native instrument plugin (.phaseplugin, see list_plugins). Pick it with plugin; its params are set as plugin.<id>."
        case .sampler: return "Sampler: an audio file cut into slices (at its transients, into equal parts or by beats). In slices mode each key plays one slice, upward from the base note; in keys mode one slice plays across the keyboard, at its own pitch on the root note. Each slice has its own pitch, gain and direction; one-shot, gate or loop playback; the shared filter, envelopes and modulation apply."
        }
    }
}

public enum OscWave: String, Codable, CaseIterable, Sendable { case sine, triangle, saw, square, pulse, noise }

public struct AnalogOsc: Codable, Equatable, Sendable {
    public var wave: OscWave
    public var octave: Double
    public var semitone: Double
    public var detune: Double
    public var pulseWidth: Double
    public var level: Double

    public init(wave: OscWave = .saw, octave: Double = 0, semitone: Double = 0, detune: Double = 0, pulseWidth: Double = 0.5, level: Double = 1) {
        self.wave = wave; self.octave = octave; self.semitone = semitone
        self.detune = detune; self.pulseWidth = pulseWidth; self.level = level
    }
}

public struct AnalogParams: Codable, Equatable, Sendable {
    public var osc1 = AnalogOsc()
    public var osc2 = AnalogOsc(wave: .saw, detune: 7, level: 0)
    public var subLevel: Double = 0
    public var noiseLevel: Double = 0
    public var unison: Double = 1
    public var unisonDetune: Double = 20
    public var unisonSpread: Double = 0.7
    public init() {}
}

public enum WavetableKind: String, Codable, CaseIterable, Sendable { case basic, pwm, vocal, sweep, digital, organ }

public struct WavetableParams: Codable, Equatable, Sendable {
    public var table: WavetableKind = .basic
    public var position: Double = 0
    public var octave: Double = 0
    public var semitone: Double = 0
    public var unison: Double = 1
    public var unisonDetune: Double = 15
    public var unisonSpread: Double = 0.6
    public var subLevel: Double = 0
    public var noiseLevel: Double = 0
    public init() {}
}

public struct FMOperator: Codable, Equatable, Sendable {
    public var ratio: Double
    public var detune: Double
    public var level: Double
    public var attack: Double
    public var decay: Double
    public var sustain: Double
    public var release: Double
    public var velocity: Double

    public init(ratio: Double = 1, detune: Double = 0, level: Double = 1, attack: Double = 0.002, decay: Double = 0.6,
                sustain: Double = 1, release: Double = 0.4, velocity: Double = 0.5) {
        self.ratio = ratio; self.detune = detune; self.level = level; self.attack = attack
        self.decay = decay; self.sustain = sustain; self.release = release; self.velocity = velocity
    }
}

public struct FMParams: Codable, Equatable, Sendable {
    public var algorithm: Double = 1
    public var feedback: Double = 0
    public var ops: [FMOperator] = [
        FMOperator(ratio: 1, level: 1),
        FMOperator(ratio: 2, level: 0.45, decay: 0.8, sustain: 0.4),
        FMOperator(ratio: 1, level: 0),
        FMOperator(ratio: 1, level: 0),
    ]
    public init() {}
}

public struct AdditiveParams: Codable, Equatable, Sendable {
    public var harmonics: [Double] = (1...16).map { 1 / Double($0) }
    public var brightness: Double = 0
    public var evenLevel: Double = 1
    public var stretch: Double = 0
    public init() {}
}

public struct PluckParams: Codable, Equatable, Sendable {
    public var brightness: Double = 0.7
    public var damping: Double = 0.35
    public var decay: Double = 3
    public var pickPosition: Double = 0.15
    public init() {}
}

public enum ModalMaterial: String, Codable, CaseIterable, Sendable {
    case bar, bell, glass, membrane, string, tube
    /// Struck piano string (two slightly detuned strings per note, stretched partials).
    case piano
    /// Piano string with a bolt or screw between the strings: shifted, clangy partials.
    case prepared
    /// Sheet metal / thunder sheet: dense inharmonic modes.
    case plate
    /// Steel pipe or girder (free-free beam).
    case pipe
    /// Anvil or heavy steel block: few, bright, long-ringing modes.
    case anvil
}

/// How a modal resonator is set ringing.
public enum ModalExcitation: String, Codable, CaseIterable, Sendable {
    /// One mallet or hammer hit.
    case strike
    /// Sustained friction for as long as the note is held (bowed metal, bowed strings).
    case bow
    /// Gritty, irregular friction (a scraped string or steel), held like bow.
    case scrape
}

public struct ModalParams: Codable, Equatable, Sendable {
    public var material: ModalMaterial = .bar
    public var decay: Double = 1.5
    public var damping: Double = 0.5
    public var hardness: Double = 0.5
    public var excitation: ModalExcitation = .strike
    /// Stretches partials sharp with height, like a stiff string (0 = the material's own).
    public var inharmonicity: Double = 0
    /// Buzz of something loose against the resonator (a bolt on a string, a rattling sheet).
    public var rattle: Double = 0
    public init() {}

    enum CodingKeys: String, CodingKey { case material, decay, damping, hardness, excitation, inharmonicity, rattle }

    // Older projects don't have the newer fields.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        material = try c.decodeIfPresent(ModalMaterial.self, forKey: .material) ?? .bar
        decay = try c.decodeIfPresent(Double.self, forKey: .decay) ?? 1.5
        damping = try c.decodeIfPresent(Double.self, forKey: .damping) ?? 0.5
        hardness = try c.decodeIfPresent(Double.self, forKey: .hardness) ?? 0.5
        excitation = try c.decodeIfPresent(ModalExcitation.self, forKey: .excitation) ?? .strike
        inharmonicity = try c.decodeIfPresent(Double.self, forKey: .inharmonicity) ?? 0
        rattle = try c.decodeIfPresent(Double.self, forKey: .rattle) ?? 0
    }
}

public enum DrumKit: String, Codable, CaseIterable, Sendable {
    /// Drum-machine sounds (808/909 style).
    case electronic
    /// Modelled acoustic kit: the sound of breakbeats (heads, shells, snare wires, real cymbals).
    case acoustic
    /// Modelled Roland TR-808, voice by voice after the circuit.
    case tr808
}

public struct DrumParams: Codable, Equatable, Sendable {
    public var kit: DrumKit = .electronic
    public var kickTune: Double = 48
    public var kickDecay: Double = 0.45
    public var kickPunch: Double = 0.6
    public var kickClick: Double = 0.4
    public var snareTune: Double = 180
    public var snareSnappy: Double = 0.6
    public var snareDecay: Double = 0.22
    public var clapDecay: Double = 0.25
    public var hatTone: Double = 0.5
    public var hatDecay: Double = 0.5
    public var tomTune: Double = 1
    public var tomDecay: Double = 0.35
    public var cymbalDecay: Double = 1.5
    public var drive: Double = 0.1
    /// Acoustic kit: whole-kit pitch in semitones, as a sampled break is sped up or slowed down.
    public var pitch: Double = 0
    /// Acoustic kit: the room the kit is in.
    public var room: Double = 0.35
    /// Acoustic kit: sampler grit (12-bit, reduced rate), like breaks from an old sampler.
    public var crunch: Double = 0
    public init() {}

    enum CodingKeys: String, CodingKey {
        case kit, kickTune, kickDecay, kickPunch, kickClick, snareTune, snareSnappy, snareDecay, clapDecay
        case hatTone, hatDecay, tomTune, tomDecay, cymbalDecay, drive, pitch, room, crunch
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = DrumParams()
        func get<T: Decodable>(_ k: CodingKeys, _ v: T) throws -> T { try c.decodeIfPresent(T.self, forKey: k) ?? v }
        kit = try get(.kit, d.kit); kickTune = try get(.kickTune, d.kickTune); kickDecay = try get(.kickDecay, d.kickDecay)
        kickPunch = try get(.kickPunch, d.kickPunch); kickClick = try get(.kickClick, d.kickClick); snareTune = try get(.snareTune, d.snareTune)
        snareSnappy = try get(.snareSnappy, d.snareSnappy); snareDecay = try get(.snareDecay, d.snareDecay); clapDecay = try get(.clapDecay, d.clapDecay)
        hatTone = try get(.hatTone, d.hatTone); hatDecay = try get(.hatDecay, d.hatDecay); tomTune = try get(.tomTune, d.tomTune)
        tomDecay = try get(.tomDecay, d.tomDecay); cymbalDecay = try get(.cymbalDecay, d.cymbalDecay); drive = try get(.drive, d.drive)
        pitch = try get(.pitch, d.pitch); room = try get(.room, d.room); crunch = try get(.crunch, d.crunch)
    }
}

// MARK: - Poly (Andromeda-style)

public enum PolySync: String, Codable, CaseIterable, Sendable { case off, hard, soft }
public enum NoiseColor: String, Codable, CaseIterable, Sendable { case white, pink }
public enum PolySVFMode: String, Codable, CaseIterable, Sendable { case lowpass, bandpass, highpass, notch }
public enum PolyRouting: String, Codable, CaseIterable, Sendable {
    /// Mix → 2-pole → 4-pole.
    case series
    /// The mix into both filters side by side.
    case parallel
    /// Osc 1 (and its sub) into the 2-pole, osc 2, ring and noise into the 4-pole.
    case split
}

/// One poly oscillator: every waveform at once, each with its own level.
public struct PolyOsc: Codable, Equatable, Sendable {
    public var octave: Double = 0
    public var semitone: Double = 0
    public var fine: Double = 0
    public var saw: Double = 1
    public var triangle: Double = 0
    public var pulse: Double = 0
    public var sine: Double = 0
    public var pulseWidth: Double = 0.5
    /// Built-in PWM LFO.
    public var pwmDepth: Double = 0
    public var pwmRate: Double = 0.8
    /// Square sub one or two octaves down.
    public var sub: Double = 0
    public var subOctave: Double = 1
    public var level: Double = 1
    /// Follows the keyboard; off plays a fixed pitch (drones, effects).
    public var keyTrack: Bool = true
    /// Osc 1 only: resets to osc 2.
    public var sync: PolySync = .off
    public init() {}
    public init(saw: Double = 1, triangle: Double = 0, pulse: Double = 0, sine: Double = 0, octave: Double = 0, semitone: Double = 0,
                fine: Double = 0, level: Double = 1) {
        self.saw = saw; self.triangle = triangle; self.pulse = pulse; self.sine = sine
        self.octave = octave; self.semitone = semitone; self.fine = fine; self.level = level
    }
}

public struct PolyFilter: Codable, Equatable, Sendable {
    public var cutoff: Double = 6000
    public var resonance: Double = 0.1
    public var envAmount: Double = 0
    public var keyTrack: Double = 0.5
    public var velocity: Double = 0
    public var drive: Double = 0
    public var level: Double = 1
    public init() {}
    public init(cutoff: Double, resonance: Double = 0.1, envAmount: Double = 0, keyTrack: Double = 0.5, level: Double = 1) {
        self.cutoff = cutoff; self.resonance = resonance; self.envAmount = envAmount; self.keyTrack = keyTrack; self.level = level
    }
}

/// Seven-stage envelope: delay, attack, decay to a breakpoint, a second decay to sustain, release.
public struct PolyEnvelope: Codable, Equatable, Sendable {
    public var delay: Double = 0
    public var attack: Double = 0.003
    public var decay1: Double = 0.3
    public var breakpoint: Double = 0.6
    public var decay2: Double = 0.6
    public var sustain: Double = 0.4
    public var release: Double = 0.4
    public var velocity: Double = 0
    public init() {}
    public init(delay: Double = 0, attack: Double, decay1: Double, breakpoint: Double, decay2: Double, sustain: Double, release: Double, velocity: Double = 0) {
        self.delay = delay; self.attack = attack; self.decay1 = decay1; self.breakpoint = breakpoint
        self.decay2 = decay2; self.sustain = sustain; self.release = release; self.velocity = velocity
    }
}

public struct PolyParams: Codable, Equatable, Sendable {
    public var osc1 = PolyOsc()
    public var osc2: PolyOsc = { var o = PolyOsc(saw: 1, fine: 6); o.level = 0.7; return o }()
    /// Linear FM, osc 2 into osc 1.
    public var fm: Double = 0
    public var ring: Double = 0
    public var noise: Double = 0
    public var noiseColor: NoiseColor = .white
    public var unison: Double = 1
    public var unisonDetune: Double = 12
    public var unisonSpread: Double = 0.6
    /// Slow random pitch and cutoff wander per voice, like warm analog circuits.
    public var drift: Double = 0.25
    public var routing: PolyRouting = .series
    public var svfMode: PolySVFMode = .lowpass
    public var filter1 = PolyFilter(cutoff: 12000, resonance: 0.05, keyTrack: 0.3)
    public var filter2 = PolyFilter(cutoff: 3000, resonance: 0.15, envAmount: 2.5)
    /// Envelope 1: pitch and modulation.
    public var env1 = PolyEnvelope(attack: 0.001, decay1: 0.15, breakpoint: 0, decay2: 0.1, sustain: 0, release: 0.2)
    public var env1Osc1: Double = 0
    public var env1Osc2: Double = 0
    public var env1PW: Double = 0
    public var env1FM: Double = 0
    /// Envelope 2: both filters (each by its env amount).
    public var env2 = PolyEnvelope(attack: 0.003, decay1: 0.25, breakpoint: 0.55, decay2: 1.2, sustain: 0.35, release: 0.4)
    public init() {}
}

// MARK: - Piano

public enum PianoModel: String, Codable, CaseIterable, Sendable {
    /// Concert grand: long sustain, wide stereo, rich bass.
    case grand
    /// Upright: shorter strings, more inharmonic bass, boxier body.
    case upright
    /// Felt between hammer and strings: soft, dark and intimate.
    case felt
    /// Old honky-tonk upright with strings out of tune with each other.
    case honkytonk
}

public struct PianoParams: Codable, Equatable, Sendable {
    public var model: PianoModel = .grand
    /// Hammer felt hardness: brighter attack.
    public var hardness: Double = 0.5
    /// How much harder playing brightens the tone.
    public var dynamics: Double = 0.7
    /// Sustain scale (1 = natural).
    public var decay: Double = 1
    /// Release time of the dampers.
    public var damper: Double = 0.25
    /// Sustain pedal down (0 up, between: half pedal).
    public var pedal: Double = 0
    /// String stiffness (1 = natural inharmonicity).
    public var stiffness: Double = 1
    /// Detuning between the strings of one note, in cents.
    public var unisonDetune: Double = 0.6
    /// Stretched octaves, as a tuner sets a real piano.
    public var stretch: Double = 0.6
    /// Strike point along the string (1/8 is usual).
    public var strikePoint: Double = 0.125
    /// Soundboard and case resonance.
    public var body: Double = 0.5
    /// Undamped strings ringing along (mostly with the pedal down).
    public var sympathetic: Double = 0.35
    /// Hammer thump and key noise.
    public var mechanics: Double = 0.3
    /// Stereo width (bass left, treble right, as the player hears it).
    public var width: Double = 0.7
    /// Lid and mic brightness.
    public var brightness: Double = 0.5
    public init() {}
}

// MARK: - Electric piano

public enum EPianoModel: String, Codable, CaseIterable, Sendable {
    /// Rhodes Mark I Suitcase: round, warm, with the preamp's stereo tremolo.
    case suitcase
    /// Rhodes Mark I Stage: drier and darker, more bark when pushed.
    case stage
    /// Rhodes Mark II: brighter, tighter tines.
    case mk2
    /// Dyno-modded Rhodes: hard hammers and boosted bell, the 80s ballad sound.
    case dyno
    /// Wurlitzer 200A: steel reeds and an electrostatic pickup, reedy and biting.
    case wurlitzer
}

public struct EPianoParams: Codable, Equatable, Sendable {
    public var model: EPianoModel = .suitcase
    /// Hammer tip hardness: a brighter, more percussive strike.
    public var hardness: Double = 0.5
    /// Level of the tine's bell (its high, quickly fading partial).
    public var bell: Double = 0.5
    /// How hard the pickup is driven: growl and bark that rise with velocity.
    public var bark: Double = 0.45
    /// Tine position against the pickup: 0 centred (hollow, nasal), 1 well off-centre (round, pure).
    public var voicing: Double = 0.55
    /// Sustain scale (1 = natural).
    public var decay: Double = 1
    /// Release time of the dampers.
    public var damper: Double = 0.1
    /// Sustain pedal down (0 up, between: half pedal).
    public var pedal: Double = 0
    /// Suitcase stereo tremolo (auto-pan) depth.
    public var tremolo: Double = 0
    public var tremoloRate: Double = 4.5
    /// Preamp tone: below 0.5 darker, above brighter.
    public var tone: Double = 0.5
    /// Preamp saturation.
    public var drive: Double = 0.15
    /// Hammer thump and damper noise.
    public var mechanics: Double = 0.25
    /// Stereo spread across the keys.
    public var width: Double = 0.3
    /// Random tuning spread between tines, in cents.
    public var detune: Double = 2
    public init() {}

    enum CodingKeys: String, CodingKey {
        case model, hardness, bell, bark, voicing, decay, damper, pedal, tremolo, tremoloRate, tone, drive, mechanics, width, detune
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = EPianoParams()
        func get<T: Decodable>(_ k: CodingKeys, _ v: T) throws -> T { try c.decodeIfPresent(T.self, forKey: k) ?? v }
        model = try get(.model, d.model); hardness = try get(.hardness, d.hardness); bell = try get(.bell, d.bell)
        bark = try get(.bark, d.bark); voicing = try get(.voicing, d.voicing); decay = try get(.decay, d.decay)
        damper = try get(.damper, d.damper); pedal = try get(.pedal, d.pedal); tremolo = try get(.tremolo, d.tremolo)
        tremoloRate = try get(.tremoloRate, d.tremoloRate); tone = try get(.tone, d.tone); drive = try get(.drive, d.drive)
        mechanics = try get(.mechanics, d.mechanics); width = try get(.width, d.width); detune = try get(.detune, d.detune)
    }
}

// MARK: - Bass (Taurus-style)

public enum BassWave: String, Codable, CaseIterable, Sendable { case saw, square, pulse, triangle }

public struct BassParams: Codable, Equatable, Sendable {
    public var osc1Wave: BassWave = .saw
    public var osc2Wave: BassWave = .saw
    public var osc2Level: Double = 0.8
    public var osc2Octave: Double = 0
    /// Osc 2 against osc 1, in cents: the slow beating of a two-VCO bass.
    public var osc2Detune: Double = 7
    public var pulseWidth: Double = 0.3
    /// Sine one octave below.
    public var sub: Double = 0.35
    /// Detuned saws per oscillator (Reese).
    public var unison: Double = 1
    public var unisonDetune: Double = 18
    /// Slow pitch wander of the VCOs.
    public var drift: Double = 0.3
    public var cutoff: Double = 260
    public var resonance: Double = 0.2
    /// Contour to cutoff, in octaves.
    public var envAmount: Double = 3
    public var keyTrack: Double = 0.4
    /// Velocity to cutoff, in octaves.
    public var velocity: Double = 0.8
    /// Filter contour.
    public var attack: Double = 0.002
    public var decay: Double = 0.45
    public var sustain: Double = 0.25
    public var release: Double = 0.25
    /// Overdrive into the ladder.
    public var drive: Double = 0.3
    /// Low-end boost below about 100 Hz.
    public var boost: Double = 0.4
    public init() {}

    enum CodingKeys: String, CodingKey {
        case osc1Wave, osc2Wave, osc2Level, osc2Octave, osc2Detune, pulseWidth, sub, unison, unisonDetune, drift
        case cutoff, resonance, envAmount, keyTrack, velocity, attack, decay, sustain, release, drive, boost
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = BassParams()
        func get<T: Decodable>(_ k: CodingKeys, _ v: T) throws -> T { try c.decodeIfPresent(T.self, forKey: k) ?? v }
        osc1Wave = try get(.osc1Wave, d.osc1Wave); osc2Wave = try get(.osc2Wave, d.osc2Wave); osc2Level = try get(.osc2Level, d.osc2Level)
        osc2Octave = try get(.osc2Octave, d.osc2Octave); osc2Detune = try get(.osc2Detune, d.osc2Detune); pulseWidth = try get(.pulseWidth, d.pulseWidth)
        sub = try get(.sub, d.sub); unison = try get(.unison, d.unison); unisonDetune = try get(.unisonDetune, d.unisonDetune)
        drift = try get(.drift, d.drift); cutoff = try get(.cutoff, d.cutoff); resonance = try get(.resonance, d.resonance)
        envAmount = try get(.envAmount, d.envAmount); keyTrack = try get(.keyTrack, d.keyTrack); velocity = try get(.velocity, d.velocity)
        attack = try get(.attack, d.attack); decay = try get(.decay, d.decay); sustain = try get(.sustain, d.sustain)
        release = try get(.release, d.release); drive = try get(.drive, d.drive); boost = try get(.boost, d.boost)
    }
}

// MARK: - Sampler

public enum SamplerMode: String, Codable, CaseIterable, Sendable {
    /// One slice per key, upward from the base note (a chopped break on the pads).
    case slices
    /// One slice across the keyboard, pitched by the note: its own pitch on the root note.
    case keys
}

public enum SamplerPlay: String, Codable, CaseIterable, Sendable {
    /// The whole slice plays, however short the note.
    case oneshot
    /// The slice plays while the key is held (then the amp release).
    case gate
    /// The slice repeats while the key is held.
    case loop
}

/// A stretch of the sample, in seconds from the file's start.
public struct SampleSlice: Codable, Equatable, Sendable {
    public var start: Double
    public var end: Double
    /// Semitones up (or down) from how it was recorded.
    public var pitch: Double = 0
    public var gainDb: Double = 0
    public var reverse: Bool = false
    /// What the slice says (a spoken word), saved with it and matched when composing with words.
    public var label: String?

    public init(start: Double, end: Double, pitch: Double = 0, gainDb: Double = 0, reverse: Bool = false, label: String? = nil) {
        self.start = start; self.end = end; self.pitch = pitch; self.gainDb = gainDb; self.reverse = reverse; self.label = label
    }

    public var length: Double { end - start }

    enum CodingKeys: String, CodingKey { case start, end, pitch, gainDb, reverse, label }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        start = try c.decode(Double.self, forKey: .start)
        end = try c.decode(Double.self, forKey: .end)
        pitch = try c.decodeIfPresent(Double.self, forKey: .pitch) ?? 0
        gainDb = try c.decodeIfPresent(Double.self, forKey: .gainDb) ?? 0
        reverse = try c.decodeIfPresent(Bool.self, forKey: .reverse) ?? false
        label = try c.decodeIfPresent(String.self, forKey: .label)
    }
}

public struct SamplerParams: Codable, Equatable, Sendable {
    /// The audio file (a path), nil until one is loaded.
    public var file: String?
    /// The slices in order; empty plays the whole file as one.
    public var slices: [SampleSlice] = []
    public var mode: SamplerMode = .slices
    public var play: SamplerPlay = .oneshot
    /// Slices mode: the key of the first slice (C2).
    public var baseNote: Double = 36
    /// Keys mode: the key that plays the slice at its own pitch (C4).
    public var rootNote: Double = 60
    /// Keys mode: which slice plays.
    public var slice: Double = 0
    /// Every slice up or down, in semitones and cents.
    public var pitch: Double = 0
    public var fine: Double = 0
    /// Fade in and out of each slice, in milliseconds, so cuts don't click.
    public var fade: Double = 3
    public init() {}

    /// The slices to play: the whole file when none are set.
    public func effectiveSlices(seconds: Double) -> [SampleSlice] {
        slices.isEmpty ? [SampleSlice(start: 0, end: seconds)] : slices
    }

    /// The slice a key plays, if any.
    public func sliceIndex(for note: Int, count: Int) -> Int? {
        guard count > 0 else { return nil }
        if mode == .keys { return max(0, min(count - 1, Int(slice.rounded()))) }
        let i = note - Int(baseNote.rounded())
        return i >= 0 && i < count ? i : nil
    }

    /// The word on the slice a key plays in slices mode (for labelling keys and notes).
    public func label(forKey note: Int) -> String? {
        guard mode == .slices else { return nil }
        let i = note - Int(baseNote.rounded())
        return slices.indices.contains(i) ? slices[i].label : nil
    }

    enum CodingKeys: String, CodingKey { case file, slices, mode, play, baseNote, rootNote, slice, pitch, fine, fade }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SamplerParams()
        func get<T: Decodable>(_ k: CodingKeys, _ v: T) throws -> T { try c.decodeIfPresent(T.self, forKey: k) ?? v }
        file = try c.decodeIfPresent(String.self, forKey: .file)
        slices = try get(.slices, d.slices); mode = try get(.mode, d.mode); play = try get(.play, d.play)
        baseNote = try get(.baseNote, d.baseNote); rootNote = try get(.rootNote, d.rootNote); slice = try get(.slice, d.slice)
        pitch = try get(.pitch, d.pitch); fine = try get(.fine, d.fine); fade = try get(.fade, d.fade)
    }
}

public enum FilterType: String, Codable, CaseIterable, Sendable { case off, lowpass12, lowpass24, ladder, highpass12, bandpass, notch }

public struct FilterParams: Codable, Equatable, Sendable {
    public var type: FilterType = .lowpass24
    public var cutoff: Double = 8000
    public var resonance: Double = 0.1
    public var drive: Double = 0
    public var keyTrack: Double = 0.3
    public var envAmount: Double = 0
    public var velocity: Double = 0
    public init() {}
}

public struct EnvelopeParams: Codable, Equatable, Sendable {
    public var attack: Double
    public var decay: Double
    public var sustain: Double
    public var release: Double
    public init(attack: Double, decay: Double, sustain: Double, release: Double) {
        self.attack = attack; self.decay = decay; self.sustain = sustain; self.release = release
    }
}

public enum LFOShape: String, Codable, CaseIterable, Sendable { case sine, triangle, saw, square, random }

public struct LFOParams: Codable, Equatable, Sendable {
    public var shape: LFOShape = .sine
    public var rate: Double = 4
    public var sync: Bool = false
    public var beats: Double = 1
    public var retrigger: Bool = true
    public init(shape: LFOShape = .sine, rate: Double = 4) { self.shape = shape; self.rate = rate }
}

public enum ModSource: String, Codable, CaseIterable, Sendable { case none, lfo1, lfo2, modEnv, ampEnv, velocity, keytrack, random }

public enum ModDestination: String, Codable, CaseIterable, Sendable {
    case none, pitch, cutoff, resonance, volume, pan, pulseWidth, wavetablePosition, fmAmount, osc2Pitch, noise, lfo1Rate, lfo2Rate
}

public struct ModSlot: Codable, Equatable, Sendable {
    public var source: ModSource = .none
    public var destination: ModDestination = .none
    public var amount: Double = 0
    public init(source: ModSource = .none, destination: ModDestination = .none, amount: Double = 0) {
        self.source = source; self.destination = destination; self.amount = amount
    }
}

public enum VoiceMode: String, Codable, CaseIterable, Sendable { case poly, mono, legato }

public struct VoiceParams: Codable, Equatable, Sendable {
    public var mode: VoiceMode = .poly
    public var polyphony: Double = 8
    public var glide: Double = 0
    public var level: Double = 0.7
    public var velocitySens: Double = 0.6
    public init() {}
}

public struct SynthPatch: Codable, Equatable, Sendable {
    public static let modSlotCount = 6

    public var engine: EngineKind = .analog
    public var analog = AnalogParams()
    public var wavetable = WavetableParams()
    public var fm = FMParams()
    public var additive = AdditiveParams()
    public var pluck = PluckParams()
    public var modal = ModalParams()
    public var drums = DrumParams()
    public var poly = PolyParams()
    public var piano = PianoParams()
    public var epiano = EPianoParams()
    public var bass = BassParams()
    public var sampler = SamplerParams()
    public var filter = FilterParams()
    public var ampEnv = EnvelopeParams(attack: 0.005, decay: 0.3, sustain: 0.8, release: 0.3)
    public var modEnv = EnvelopeParams(attack: 0.005, decay: 0.4, sustain: 0, release: 0.4)
    public var lfo1 = LFOParams()
    public var lfo2 = LFOParams(shape: .triangle, rate: 0.3)
    public var mod: [ModSlot] = Array(repeating: ModSlot(), count: SynthPatch.modSlotCount)
    public var voice = VoiceParams()
    /// The instrument plugin when `engine` is `.external`.
    public var external: ExternalInstrument?

    public init() {}

    enum CodingKeys: String, CodingKey {
        case engine, analog, wavetable, fm, additive, pluck, modal, drums, poly, piano, epiano, bass, sampler, filter, ampEnv, modEnv, lfo1, lfo2, mod, voice, external
    }

    // Projects saved before an engine existed don't have its section.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ k: CodingKeys, _ d: T) throws -> T { try c.decodeIfPresent(T.self, forKey: k) ?? d }
        let d = SynthPatch()
        engine = try get(.engine, d.engine)
        analog = try get(.analog, d.analog)
        wavetable = try get(.wavetable, d.wavetable)
        fm = try get(.fm, d.fm)
        additive = try get(.additive, d.additive)
        pluck = try get(.pluck, d.pluck)
        modal = try get(.modal, d.modal)
        drums = try get(.drums, d.drums)
        poly = try get(.poly, d.poly)
        piano = try get(.piano, d.piano)
        epiano = try get(.epiano, d.epiano)
        bass = try get(.bass, d.bass)
        sampler = try get(.sampler, d.sampler)
        filter = try get(.filter, d.filter)
        ampEnv = try get(.ampEnv, d.ampEnv)
        modEnv = try get(.modEnv, d.modEnv)
        lfo1 = try get(.lfo1, d.lfo1)
        lfo2 = try get(.lfo2, d.lfo2)
        mod = try get(.mod, d.mod)
        voice = try get(.voice, d.voice)
        external = try c.decodeIfPresent(ExternalInstrument.self, forKey: .external)
    }
}

/// A native instrument plugin on a track: which one, and its parameter values by param id.
public struct ExternalInstrument: Codable, Equatable, Sendable {
    public var plugin: String
    public var params: [String: Double]

    public init(plugin: String, params: [String: Double] = [:]) {
        self.plugin = plugin; self.params = params
    }
}
