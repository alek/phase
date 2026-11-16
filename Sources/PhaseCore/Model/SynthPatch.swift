import Foundation

/// The sound-generation engine a track's synth uses. Every engine feeds the same
/// shared voice section (filter, envelopes, LFOs, modulation matrix).
public enum EngineKind: String, Codable, CaseIterable, Sendable {
    case analog, wavetable, fm, additive, pluck, modal, drums
    /// A native instrument plugin (`SynthPatch.external`); the shared voice section doesn't apply.
    case external

    public var label: String {
        switch self {
        case .analog: return "Analog"
        case .wavetable: return "Wavetable"
        case .fm: return "FM"
        case .additive: return "Additive"
        case .pluck: return "Pluck"
        case .modal: return "Modal"
        case .drums: return "Drums"
        case .external: return "Plugin"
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
        case .external: return "A native instrument plugin (.phaseplugin, see list_plugins). Pick it with plugin; its params are set as plugin.<id>."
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

public struct DrumParams: Codable, Equatable, Sendable {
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
    public init() {}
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
}

/// A native instrument plugin on a track: which one, and its parameter values by param id.
public struct ExternalInstrument: Codable, Equatable, Sendable {
    public var plugin: String
    public var params: [String: Double]

    public init(plugin: String, params: [String: Double] = [:]) {
        self.plugin = plugin; self.params = params
    }
}
