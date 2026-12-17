import Foundation

public struct Preset: Sendable {
    public let name: String
    public let category: String
    public let patch: SynthPatch
    /// Comfortable written range (MIDI notes) for instrument-like presets, so parts stay idiomatic.
    public var range: ClosedRange<Int>? = nil
}

public enum Presets {
    public static let all: [Preset] = build()

    public static func named(_ name: String) -> Preset? {
        let key = name.lowercased().replacingOccurrences(of: "_", with: " ")
        return all.first { $0.name.lowercased() == key }
    }

    private static func make(_ name: String, _ category: String, _ engine: EngineKind, range: ClosedRange<Int>? = nil,
                             _ edit: (inout SynthPatch) -> Void) -> Preset {
        var p = SynthPatch()
        p.engine = engine
        edit(&p)
        return Preset(name: name, category: category, patch: p, range: range)
    }

    private static func piano(_ name: String, _ edit: (inout PianoParams) -> Void) -> Preset {
        make(name, "Piano", .piano, range: 21...108) { p in
            edit(&p.piano)
            p.filter.type = .off
            p.voice.polyphony = 32; p.voice.velocitySens = 0; p.voice.level = 0.8
        }
    }

    private static func epiano(_ name: String, _ edit: (inout EPianoParams) -> Void) -> Preset {
        make(name, "Keys", .epiano, range: 28...103) { p in
            edit(&p.epiano)
            p.filter.type = .off
            p.voice.polyphony = 32; p.voice.velocitySens = 0; p.voice.level = 0.8
        }
    }

    private static func bass(_ name: String, _ edit: (inout SynthPatch) -> Void) -> Preset {
        make(name, "Bass", .bass, range: 24...55) { p in
            p.filter.type = .off
            p.voice.mode = .mono; p.voice.velocitySens = 0.35; p.voice.level = 0.75
            p.ampEnv = env(0.002, 0.3, 1, 0.12)
            edit(&p)
        }
    }

    private static func kit(_ name: String, _ edit: (inout DrumParams) -> Void) -> Preset {
        make(name, "Drums", .drums) { p in
            p.drums.kit = .acoustic
            p.drums.kickTune = 58; p.drums.kickDecay = 0.32; p.drums.kickPunch = 0.3; p.drums.kickClick = 0.4
            p.drums.snareTune = 200; p.drums.snareSnappy = 0.7; p.drums.snareDecay = 0.2
            p.drums.hatTone = 0.55; p.drums.hatDecay = 0.35; p.drums.cymbalDecay = 2.4
            p.drums.tomTune = 1; p.drums.tomDecay = 0.45; p.drums.drive = 0.12
            edit(&p.drums)
            p.filter.type = .off; p.voice.level = 0.85; p.voice.velocitySens = 0
        }
    }

    /// The modelled TR-808, with its knobs where most records leave them.
    private static func tr808(_ name: String, _ edit: (inout DrumParams) -> Void) -> Preset {
        make(name, "Drums", .drums) { p in
            p.drums.kit = .tr808
            p.drums.kickTune = 50; p.drums.kickDecay = 0.8; p.drums.kickPunch = 0.4; p.drums.kickClick = 0.3
            p.drums.snareTune = 185; p.drums.snareSnappy = 0.6; p.drums.snareDecay = 0.2; p.drums.clapDecay = 0.22
            p.drums.hatTone = 0.4; p.drums.hatDecay = 0.4; p.drums.cymbalDecay = 1.6
            p.drums.tomTune = 1; p.drums.tomDecay = 0.4; p.drums.drive = 0.1
            edit(&p.drums)
            p.filter.type = .off; p.voice.level = 0.85; p.voice.velocitySens = 0
        }
    }

    private static func env(_ a: Double, _ d: Double, _ s: Double, _ r: Double) -> EnvelopeParams {
        EnvelopeParams(attack: a, decay: d, sustain: s, release: r)
    }

    private static func build() -> [Preset] {
        [
            // Analog
            make("Init Saw", "Lead", .analog) { _ in },
            Preset(name: "Sampler", category: "Sampler", patch: Studio.samplerPatch()),
            make("Fat Bass", "Bass", .analog) { p in
                p.analog.osc1 = AnalogOsc(wave: .saw); p.analog.osc2 = AnalogOsc(wave: .square, octave: -1, level: 0.6)
                p.analog.subLevel = 0.4
                p.filter.cutoff = 380; p.filter.resonance = 0.25; p.filter.envAmount = 3.5; p.filter.keyTrack = 0.5
                p.modEnv = env(0.002, 0.25, 0.15, 0.2); p.ampEnv = env(0.002, 0.3, 0.9, 0.12)
                p.voice.mode = .mono; p.voice.glide = 0.04
            },
            make("Acid Bass", "Bass", .analog) { p in
                p.analog.osc1 = AnalogOsc(wave: .saw)
                p.filter.type = .ladder; p.filter.cutoff = 260; p.filter.resonance = 0.82; p.filter.envAmount = 4.5; p.filter.drive = 0.35
                p.filter.velocity = 1.5
                p.modEnv = env(0.001, 0.18, 0, 0.1); p.ampEnv = env(0.001, 0.2, 0.85, 0.06)
                p.voice.mode = .legato; p.voice.glide = 0.06
            },
            make("Sub Bass", "Bass", .analog) { p in
                p.analog.osc1 = AnalogOsc(wave: .sine); p.analog.osc2 = AnalogOsc(wave: .triangle, level: 0.25)
                p.filter.type = .off; p.ampEnv = env(0.004, 0.2, 1, 0.12); p.voice.mode = .mono
            },
            make("Supersaw Lead", "Lead", .analog) { p in
                p.analog.unison = 7; p.analog.unisonDetune = 28; p.analog.unisonSpread = 0.9
                p.analog.osc2 = AnalogOsc(wave: .saw, octave: 1, level: 0.35)
                p.filter.cutoff = 5200; p.filter.resonance = 0.15; p.ampEnv = env(0.004, 0.4, 0.85, 0.35)
                p.mod[0] = ModSlot(source: .lfo1, destination: .pitch, amount: 0.012); p.lfo1.rate = 5.5
            },
            make("Square Lead", "Lead", .analog) { p in
                p.analog.osc1 = AnalogOsc(wave: .pulse, pulseWidth: 0.35); p.analog.osc2 = AnalogOsc(wave: .square, detune: -9, level: 0.5)
                p.filter.cutoff = 3200; p.filter.envAmount = 1.5; p.modEnv = env(0.002, 0.3, 0.2, 0.3)
                p.mod[0] = ModSlot(source: .lfo1, destination: .pulseWidth, amount: 0.4); p.lfo1.rate = 0.7
                p.voice.mode = .legato; p.voice.glide = 0.05
            },
            make("Warm Pad", "Pad", .analog) { p in
                p.analog.osc1 = AnalogOsc(wave: .saw); p.analog.osc2 = AnalogOsc(wave: .saw, detune: 11, level: 0.8)
                p.analog.unison = 3; p.analog.unisonDetune = 14
                p.filter.type = .lowpass12; p.filter.cutoff = 1400; p.filter.envAmount = 1.2
                p.ampEnv = env(0.9, 1.5, 0.8, 2.2); p.modEnv = env(1.2, 2, 0.4, 2)
                p.mod[0] = ModSlot(source: .lfo2, destination: .cutoff, amount: 0.08)
            },
            make("Brass", "Keys", .analog) { p in
                p.analog.osc2 = AnalogOsc(wave: .saw, detune: 6, level: 0.9)
                p.filter.cutoff = 700; p.filter.envAmount = 3; p.filter.resonance = 0.1
                p.modEnv = env(0.06, 0.5, 0.5, 0.3); p.ampEnv = env(0.03, 0.3, 0.85, 0.25)
            },
            make("Noise Sweep", "FX", .analog) { p in
                p.analog.osc1.level = 0; p.analog.noiseLevel = 1
                p.filter.type = .bandpass; p.filter.cutoff = 600; p.filter.resonance = 0.6; p.filter.keyTrack = 0
                p.mod[0] = ModSlot(source: .lfo1, destination: .cutoff, amount: 0.45); p.lfo1.sync = true; p.lfo1.beats = 8; p.lfo1.shape = .triangle
                p.ampEnv = env(1.5, 1, 1, 2.5)
            },
            // Wavetable
            make("Vowel Pad", "Pad", .wavetable) { p in
                p.wavetable.table = .vocal; p.wavetable.position = 0.2; p.wavetable.unison = 4; p.wavetable.unisonDetune = 12
                p.filter.cutoff = 4000; p.ampEnv = env(0.7, 1, 0.85, 1.8)
                p.mod[0] = ModSlot(source: .lfo1, destination: .wavetablePosition, amount: 0.35); p.lfo1.rate = 0.15; p.lfo1.shape = .triangle
            },
            make("Digital Pluck", "Pluck", .wavetable) { p in
                p.wavetable.table = .digital; p.wavetable.position = 0.6
                p.filter.cutoff = 900; p.filter.envAmount = 4; p.modEnv = env(0.001, 0.22, 0, 0.2)
                p.ampEnv = env(0.001, 0.5, 0, 0.3)
                p.mod[0] = ModSlot(source: .modEnv, destination: .wavetablePosition, amount: -0.5)
            },
            make("Sweep Lead", "Lead", .wavetable) { p in
                p.wavetable.table = .sweep; p.wavetable.unison = 3; p.wavetable.unisonDetune = 10
                p.mod[0] = ModSlot(source: .modEnv, destination: .wavetablePosition, amount: 0.8)
                p.modEnv = env(0.01, 1.2, 0.3, 0.5); p.voice.mode = .legato; p.voice.glide = 0.08
            },
            make("PWM Strings", "Pad", .wavetable) { p in
                p.wavetable.table = .pwm; p.wavetable.unison = 5; p.wavetable.unisonDetune = 18
                p.filter.type = .lowpass12; p.filter.cutoff = 2600
                p.mod[0] = ModSlot(source: .lfo1, destination: .wavetablePosition, amount: 0.4); p.lfo1.rate = 0.4
                p.ampEnv = env(0.35, 1, 0.9, 1.2)
            },
            // FM
            make("FM E-Piano", "Keys", .fm) { p in
                p.fm.algorithm = 4
                p.fm.ops = [
                    FMOperator(ratio: 1, level: 0.9, decay: 2.5, sustain: 0.2, release: 0.6, velocity: 0.4),
                    FMOperator(ratio: 1, level: 0.35, decay: 1.2, sustain: 0.1, release: 0.5, velocity: 0.9),
                    FMOperator(ratio: 1, level: 0.6, decay: 1.8, sustain: 0.15, release: 0.6, velocity: 0.4),
                    FMOperator(ratio: 14, level: 0.22, decay: 0.25, sustain: 0, release: 0.2, velocity: 1),
                ]
                p.filter.type = .off; p.ampEnv = env(0.001, 1, 1, 0.5)
            },
            make("FM Bell", "Keys", .fm) { p in
                p.fm.algorithm = 3
                p.fm.ops = [
                    FMOperator(ratio: 1, level: 0.85, decay: 4, sustain: 0, release: 2.5),
                    FMOperator(ratio: 3.5, level: 0.45, decay: 2.5, sustain: 0, release: 2),
                    FMOperator(ratio: 1, level: 0.5, decay: 3, sustain: 0, release: 2),
                    FMOperator(ratio: 1.41, level: 0.4, decay: 2, sustain: 0, release: 2),
                ]
                p.filter.type = .off; p.ampEnv = env(0.001, 1, 1, 2.5)
            },
            make("FM Bass", "Bass", .fm) { p in
                p.fm.algorithm = 1; p.fm.feedback = 0.3
                p.fm.ops = [
                    FMOperator(ratio: 1, level: 1, decay: 0.8, sustain: 0.7, release: 0.1),
                    FMOperator(ratio: 1, level: 0.55, decay: 0.3, sustain: 0.2, release: 0.1),
                    FMOperator(ratio: 1, level: 0.25, decay: 0.2, sustain: 0, release: 0.1),
                    FMOperator(ratio: 1, level: 0, decay: 0.2, sustain: 0, release: 0.1),
                ]
                p.filter.type = .lowpass24; p.filter.cutoff = 3000; p.voice.mode = .mono; p.ampEnv = env(0.001, 0.3, 1, 0.08)
            },
            make("FM Organ", "Keys", .fm) { p in
                p.fm.algorithm = 8
                p.fm.ops = [
                    FMOperator(ratio: 1, level: 0.8, release: 0.08), FMOperator(ratio: 2, level: 0.5, release: 0.08),
                    FMOperator(ratio: 3, level: 0.35, release: 0.08), FMOperator(ratio: 4, level: 0.25, release: 0.08),
                ]
                p.filter.type = .off; p.ampEnv = env(0.004, 0.1, 1, 0.08)
                p.mod[0] = ModSlot(source: .lfo1, destination: .pitch, amount: 0.006); p.lfo1.rate = 6.5
            },
            make("FM Brass Stab", "Keys", .fm) { p in
                p.fm.algorithm = 2; p.fm.feedback = 0.45
                p.fm.ops = [
                    FMOperator(ratio: 1, level: 0.9, attack: 0.02, decay: 0.6, sustain: 0.6, release: 0.2),
                    FMOperator(ratio: 1, level: 0.6, attack: 0.04, decay: 0.4, sustain: 0.4, release: 0.2),
                    FMOperator(ratio: 2, level: 0.2, decay: 0.3, sustain: 0.1, release: 0.2),
                    FMOperator(ratio: 1, level: 0.3, attack: 0.05, decay: 0.5, sustain: 0.3, release: 0.2),
                ]
                p.filter.type = .off
            },
            // Additive
            make("Drawbar Organ", "Keys", .additive) { p in
                var h = Array(repeating: 0.0, count: 16)
                h[0] = 1; h[1] = 0.8; h[2] = 0.6; h[3] = 0.5; h[5] = 0.3; h[7] = 0.25; h[11] = 0.1; h[15] = 0.08
                p.additive.harmonics = h
                p.filter.type = .off; p.ampEnv = env(0.003, 0.1, 1, 0.06)
                p.mod[0] = ModSlot(source: .lfo1, destination: .pitch, amount: 0.005); p.lfo1.rate = 6.8
            },
            make("Glass Pad", "Pad", .additive) { p in
                p.additive.harmonics = (1...16).map { (k: Int) -> Double in
                    let d = Double(k)
                    return k % 2 == 1 ? 1 / d : 0.5 / d
                }
                p.additive.stretch = 0.004; p.additive.brightness = 0.3
                p.filter.type = .lowpass12; p.filter.cutoff = 3500
                p.ampEnv = env(1.2, 2, 0.8, 2.5)
                p.mod[0] = ModSlot(source: .lfo1, destination: .wavetablePosition, amount: 0.4); p.lfo1.rate = 0.2
            },
            make("Hollow Reed", "Lead", .additive) { p in
                p.additive.evenLevel = 0.05; p.additive.brightness = 0.2
                p.ampEnv = env(0.04, 0.2, 0.9, 0.2); p.filter.cutoff = 5000
                p.mod[0] = ModSlot(source: .lfo1, destination: .pitch, amount: 0.008); p.lfo1.rate = 5
            },
            // Pluck
            make("Nylon Guitar", "Pluck", .pluck) { p in
                p.pluck.brightness = 0.55; p.pluck.damping = 0.45; p.pluck.decay = 3.5; p.pluck.pickPosition = 0.2
                p.filter.type = .off; p.ampEnv = env(0.001, 1, 1, 0.4)
            },
            make("Harp", "Pluck", .pluck) { p in
                p.pluck.brightness = 0.75; p.pluck.damping = 0.2; p.pluck.decay = 5; p.pluck.pickPosition = 0.12
                p.filter.type = .off; p.ampEnv = env(0.001, 1, 1, 2)
            },
            make("Muted Pluck", "Pluck", .pluck) { p in
                p.pluck.brightness = 0.4; p.pluck.damping = 0.8; p.pluck.decay = 0.6; p.pluck.pickPosition = 0.3
                p.filter.type = .off; p.ampEnv = env(0.001, 1, 1, 0.15)
            },
            // Modal
            make("Marimba", "Mallet", .modal) { p in
                p.modal.material = .bar; p.modal.decay = 1.2; p.modal.hardness = 0.45
                p.filter.type = .off; p.ampEnv = env(0.001, 1, 1, 1.5)
            },
            make("Tubular Bells", "Mallet", .modal) { p in
                p.modal.material = .bell; p.modal.decay = 5; p.modal.damping = 0.3; p.modal.hardness = 0.7
                p.filter.type = .off; p.ampEnv = env(0.001, 1, 1, 4)
            },
            make("Glass Harmonics", "Mallet", .modal) { p in
                p.modal.material = .glass; p.modal.decay = 3; p.modal.damping = 0.4; p.modal.hardness = 0.8
                p.filter.type = .off; p.ampEnv = env(0.001, 1, 1, 3)
            },
            make("Kalimba", "Mallet", .modal) { p in
                p.modal.material = .tube; p.modal.decay = 1.5; p.modal.damping = 0.7; p.modal.hardness = 0.6
                p.filter.type = .off; p.ampEnv = env(0.001, 1, 1, 1)
            },
            // Piano (physical model)
            piano("Concert Grand") { _ in },
            piano("Bright Grand") { p in p.hardness = 0.75; p.brightness = 0.75; p.body = 0.4 },
            piano("Ballad Grand") { p in p.hardness = 0.35; p.brightness = 0.4; p.pedal = 0.6; p.sympathetic = 0.5 },
            piano("Upright Piano") { p in p.model = .upright; p.hardness = 0.55; p.body = 0.6; p.width = 0.4 },
            piano("Soft Felt Piano") { p in p.model = .felt; p.hardness = 0.2; p.mechanics = 0.5; p.width = 0.5 },
            piano("Honky-Tonk Piano") { p in p.model = .honkytonk; p.unisonDetune = 10; p.hardness = 0.7; p.width = 0.4 },
            // Electric piano (physical model)
            epiano("Suitcase Rhodes") { p in p.tremolo = 0.35; p.tremoloRate = 4.2 },
            epiano("Lush Rhodes") { p in
                p.voicing = 0.68; p.bell = 0.4; p.bark = 0.3; p.hardness = 0.4; p.pedal = 0.5
                p.tremolo = 0.45; p.tremoloRate = 3.4; p.tone = 0.42; p.width = 0.5; p.drive = 0.1
            },
            epiano("Stage Rhodes") { p in p.model = .stage; p.bark = 0.65; p.drive = 0.35; p.voicing = 0.45 },
            epiano("Mk II Rhodes") { p in p.model = .mk2; p.bell = 0.55; p.tone = 0.55 },
            epiano("Dyno Rhodes") { p in p.model = .dyno; p.bell = 0.7; p.tone = 0.62; p.tremolo = 0.2; p.tremoloRate = 5; p.bark = 0.3 },
            epiano("Wurlitzer") { p in p.model = .wurlitzer; p.bark = 0.5; p.drive = 0.25; p.decay = 1 },
            epiano("Wurli Tremolo") { p in p.model = .wurlitzer; p.bark = 0.4; p.tremolo = 0.5; p.tremoloRate = 5.6 },
            // Bass (Taurus-style)
            bass("Taurus Bass") { _ in },
            bass("Taurus Pedal") { p in
                p.bass.cutoff = 180; p.bass.resonance = 0.35; p.bass.envAmount = 3.5; p.bass.decay = 0.9; p.bass.sustain = 0.4
                p.bass.boost = 0.7; p.ampEnv = env(0.002, 0.5, 1, 0.4)
            },
            bass("Rolling Sub") { p in
                p.bass.osc2Wave = .triangle; p.bass.osc2Level = 0.35; p.bass.sub = 0.8; p.bass.cutoff = 150; p.bass.resonance = 0.1
                p.bass.envAmount = 1.5; p.bass.decay = 0.3; p.bass.sustain = 0.4; p.bass.boost = 0.5; p.bass.drive = 0.2
                p.voice.mode = .legato; p.voice.glide = 0.03
            },
            bass("Reese Bass") { p in
                p.bass.unison = 3; p.bass.unisonDetune = 22; p.bass.osc2Detune = -9; p.bass.cutoff = 520; p.bass.resonance = 0.15
                p.bass.envAmount = 1; p.bass.sustain = 0.8; p.bass.drive = 0.45; p.bass.sub = 0.5
                p.voice.mode = .legato; p.voice.glide = 0.02
            },
            bass("Deep Sub") { p in
                p.bass.osc1Wave = .triangle; p.bass.osc2Level = 0; p.bass.sub = 1; p.bass.cutoff = 300; p.bass.envAmount = 0.5
                p.bass.drive = 0.1; p.bass.boost = 0.3; p.voice.mode = .legato; p.voice.glide = 0.05
            },
            bass("Moog Pluck Bass") { p in
                p.bass.osc1Wave = .square; p.bass.cutoff = 200; p.bass.envAmount = 4.5; p.bass.decay = 0.18; p.bass.sustain = 0
                p.bass.resonance = 0.45; p.ampEnv = env(0.002, 0.35, 0.6, 0.1)
            },
            // Pads for atmospheric drum & bass
            make("String Machine", "Pad", .poly) { p in
                p.filter.type = .off
                p.poly.osc1 = PolyOsc(saw: 0.8, pulse: 0.3); p.poly.osc1.pwmDepth = 0.15; p.poly.osc1.pwmRate = 0.5
                p.poly.osc2 = PolyOsc(saw: 0.7, octave: 1, fine: -6, level: 0.45)
                p.poly.unison = 2; p.poly.unisonDetune = 10; p.poly.unisonSpread = 0.8; p.poly.drift = 0.35
                p.poly.svfMode = .highpass; p.poly.filter1 = PolyFilter(cutoff: 220, resonance: 0.05, keyTrack: 0)
                p.poly.filter2 = PolyFilter(cutoff: 3200, resonance: 0.05, envAmount: 0.5, keyTrack: 0.3)
                p.poly.env2 = PolyEnvelope(attack: 0.6, decay1: 1, breakpoint: 0.9, decay2: 2, sustain: 0.8, release: 2)
                p.ampEnv = env(0.45, 1, 0.9, 2.2); p.voice.polyphony = 16
            },
            make("Choir Pad", "Pad", .wavetable) { p in
                p.wavetable.table = .vocal; p.wavetable.position = 0.35; p.wavetable.unison = 4; p.wavetable.unisonDetune = 9
                p.filter.type = .lowpass12; p.filter.cutoff = 2800; p.filter.keyTrack = 0.3
                p.ampEnv = env(1.1, 1.5, 0.9, 2.8)
                p.mod[0] = ModSlot(source: .lfo1, destination: .wavetablePosition, amount: 0.15); p.lfo1.rate = 0.12; p.lfo1.shape = .triangle
                p.mod[1] = ModSlot(source: .lfo2, destination: .pitch, amount: 0.003); p.lfo2.rate = 4.8
            },
            make("Deep Space Pad", "Pad", .poly) { p in
                p.filter.type = .off
                p.poly.osc1 = PolyOsc(saw: 0.3, triangle: 0.8); p.poly.osc2 = PolyOsc(saw: 0.5, sine: 0.4, fine: 9, level: 0.7)
                p.poly.unison = 3; p.poly.unisonDetune = 16; p.poly.unisonSpread = 1; p.poly.drift = 0.5
                p.poly.filter2 = PolyFilter(cutoff: 1500, resonance: 0.2, envAmount: 1.2, keyTrack: 0.3)
                p.poly.env2 = PolyEnvelope(attack: 2.5, decay1: 3, breakpoint: 0.6, decay2: 4, sustain: 0.5, release: 4)
                p.ampEnv = env(1.8, 2, 0.9, 4.5); p.voice.polyphony = 16
                p.mod[0] = ModSlot(source: .lfo2, destination: .cutoff, amount: 0.06); p.lfo2.rate = 0.07
            },
            // Poly (Andromeda-style analog)
            make("Poly Brass", "Brass", .poly) { p in
                p.filter.type = .off
                p.poly.osc1 = PolyOsc(saw: 1); p.poly.osc2 = PolyOsc(saw: 1, fine: 7, level: 0.8)
                p.poly.unison = 2; p.poly.unisonDetune = 9
                p.poly.filter2 = PolyFilter(cutoff: 700, resonance: 0.12, envAmount: 3.2, keyTrack: 0.6)
                p.poly.env2 = PolyEnvelope(attack: 0.06, decay1: 0.25, breakpoint: 0.7, decay2: 1.5, sustain: 0.55, release: 0.3, velocity: 0.6)
                p.poly.env1 = PolyEnvelope(attack: 0.001, decay1: 0.08, breakpoint: 0, decay2: 0.05, sustain: 0, release: 0.1)
                p.poly.env1Osc2 = -0.6
                p.ampEnv = env(0.03, 0.4, 0.85, 0.3); p.voice.polyphony = 16
            },
            make("Poly Strings", "Pad", .poly) { p in
                p.filter.type = .off
                p.poly.osc1 = PolyOsc(saw: 0.8, pulse: 0.4); p.poly.osc1.pwmDepth = 0.2; p.poly.osc1.pwmRate = 0.6
                p.poly.osc2 = PolyOsc(saw: 0.8, octave: 1, fine: -8, level: 0.5); p.poly.osc2.pwmDepth = 0.25
                p.poly.unison = 3; p.poly.unisonDetune = 14; p.poly.unisonSpread = 0.9; p.poly.drift = 0.4
                p.poly.svfMode = .highpass; p.poly.filter1 = PolyFilter(cutoff: 180, resonance: 0.05, keyTrack: 0)
                p.poly.filter2 = PolyFilter(cutoff: 3200, resonance: 0.1, envAmount: 0.6, keyTrack: 0.4)
                p.ampEnv = env(0.45, 1, 0.9, 1.4); p.voice.polyphony = 16
            },
            make("Nebula Pad", "Pad", .poly) { p in
                p.filter.type = .off
                p.poly.osc1 = PolyOsc(saw: 0.6, triangle: 0.5); p.poly.osc2 = PolyOsc(saw: 0.7, semitone: 7, fine: 4, level: 0.55)
                p.poly.osc1.sub = 0.3; p.poly.unison = 4; p.poly.unisonDetune = 18; p.poly.unisonSpread = 1; p.poly.drift = 0.5
                p.poly.routing = .parallel; p.poly.svfMode = .bandpass
                p.poly.filter1 = PolyFilter(cutoff: 1400, resonance: 0.45, envAmount: 1.5, keyTrack: 0.3, level: 0.6)
                p.poly.filter2 = PolyFilter(cutoff: 900, resonance: 0.3, envAmount: 2, keyTrack: 0.4)
                p.poly.env2 = PolyEnvelope(delay: 0.1, attack: 1.8, decay1: 2, breakpoint: 0.8, decay2: 4, sustain: 0.45, release: 2.5)
                p.ampEnv = env(0.9, 2, 0.85, 2.5); p.voice.polyphony = 16
                p.mod[0] = ModSlot(source: .lfo2, destination: .cutoff, amount: 0.08); p.lfo2.rate = 0.15
            },
            make("Sync Lead", "Lead", .poly) { p in
                p.filter.type = .off
                p.poly.osc1 = PolyOsc(saw: 1, semitone: 7); p.poly.osc1.sync = .hard
                p.poly.osc2 = PolyOsc(saw: 0, pulse: 0.6, level: 0.4)
                p.poly.env1 = PolyEnvelope(attack: 0.001, decay1: 0.6, breakpoint: 0.2, decay2: 1.5, sustain: 0.1, release: 0.3)
                p.poly.env1Osc1 = 14
                p.poly.filter2 = PolyFilter(cutoff: 2600, resonance: 0.2, envAmount: 1.5, keyTrack: 0.5)
                p.ampEnv = env(0.003, 0.3, 0.9, 0.2); p.voice.mode = .legato; p.voice.glide = 0.05
            },
            make("Poly Bass", "Bass", .poly) { p in
                p.filter.type = .off
                p.poly.osc1 = PolyOsc(saw: 1, pulse: 0.5); p.poly.osc1.sub = 0.7
                p.poly.osc2 = PolyOsc(saw: 1, octave: -1, fine: 5, level: 0.6)
                p.poly.filter2 = PolyFilter(cutoff: 220, resonance: 0.35, envAmount: 4, keyTrack: 0.5); p.poly.filter2.drive = 0.4
                p.poly.env2 = PolyEnvelope(attack: 0.001, decay1: 0.12, breakpoint: 0.3, decay2: 0.5, sustain: 0.15, release: 0.12, velocity: 0.5)
                p.ampEnv = env(0.001, 0.3, 0.9, 0.08); p.voice.mode = .mono; p.voice.glide = 0.03
            },
            make("Ring Bells", "Keys", .poly) { p in
                p.filter.type = .off
                p.poly.osc1 = PolyOsc(saw: 0, sine: 1); p.poly.osc2 = PolyOsc(saw: 0, triangle: 1, octave: 1, semitone: 4, level: 0)
                p.poly.ring = 0.8; p.poly.fm = 0.15
                p.poly.filter2 = PolyFilter(cutoff: 6000, resonance: 0.05, keyTrack: 0.5)
                p.ampEnv = env(0.001, 2.2, 0, 1.8); p.voice.polyphony = 16
            },
            make("FM Growl", "Bass", .poly) { p in
                p.filter.type = .off
                p.poly.osc1 = PolyOsc(saw: 0.4, sine: 0.8); p.poly.osc2 = PolyOsc(saw: 0, sine: 1, octave: -1, level: 0.2)
                p.poly.fm = 0.3; p.poly.env1FM = 0.6
                p.poly.env1 = PolyEnvelope(attack: 0.001, decay1: 0.3, breakpoint: 0.2, decay2: 0.6, sustain: 0.2, release: 0.2)
                p.poly.filter2 = PolyFilter(cutoff: 500, resonance: 0.5, envAmount: 3, keyTrack: 0.4); p.poly.filter2.drive = 0.6
                p.ampEnv = env(0.002, 0.3, 0.9, 0.1); p.voice.mode = .mono
                p.mod[0] = ModSlot(source: .lfo1, destination: .fmAmount, amount: 0.3); p.lfo1.sync = true; p.lfo1.beats = 0.5
            },
            // Piano (modal strings)
            make("Grand Piano", "Piano", .modal, range: 21...108) { p in
                p.modal.material = .piano; p.modal.decay = 7; p.modal.damping = 0.35; p.modal.hardness = 0.6; p.modal.inharmonicity = 0.25
                p.filter.type = .off; p.ampEnv = env(0.001, 1, 1, 0.35); p.voice.polyphony = 16; p.voice.velocitySens = 0.8
            },
            make("Felt Piano", "Piano", .modal, range: 21...108) { p in
                p.modal.material = .piano; p.modal.decay = 5; p.modal.damping = 0.55; p.modal.hardness = 0.2; p.modal.inharmonicity = 0.2
                p.filter.type = .lowpass12; p.filter.cutoff = 2400; p.filter.keyTrack = 0.6
                p.ampEnv = env(0.002, 1, 1, 0.6); p.voice.polyphony = 16; p.voice.velocitySens = 0.7
            },
            make("Prepared Piano", "Piano", .modal, range: 21...96) { p in
                p.modal.material = .prepared; p.modal.decay = 3.5; p.modal.damping = 0.5; p.modal.hardness = 0.65
                p.modal.inharmonicity = 0.4; p.modal.rattle = 0.25
                p.filter.type = .off; p.ampEnv = env(0.001, 1, 1, 0.5); p.voice.polyphony = 12; p.voice.velocitySens = 0.8
            },
            make("Prepared Piano (Bolts)", "Piano", .modal, range: 21...96) { p in
                p.modal.material = .prepared; p.modal.decay = 2; p.modal.damping = 0.7; p.modal.hardness = 0.85
                p.modal.inharmonicity = 0.6; p.modal.rattle = 0.6
                p.filter.type = .off; p.ampEnv = env(0.001, 1, 1, 0.4); p.voice.polyphony = 12; p.voice.velocitySens = 0.8
            },
            make("Muted Piano Strings", "Piano", .modal, range: 21...96) { p in
                p.modal.material = .piano; p.modal.decay = 0.45; p.modal.damping = 0.85; p.modal.hardness = 0.45; p.modal.inharmonicity = 0.3
                p.filter.type = .off; p.ampEnv = env(0.001, 1, 1, 0.12); p.voice.polyphony = 12
            },
            // Metal
            make("Steel Beam", "Metal", .modal, range: 24...72) { p in
                p.modal.material = .pipe; p.modal.decay = 4; p.modal.damping = 0.3; p.modal.hardness = 0.8
                p.filter.type = .off; p.ampEnv = env(0.001, 1, 1, 2)
            },
            make("Anvil", "Metal", .modal, range: 48...84) { p in
                p.modal.material = .anvil; p.modal.decay = 3; p.modal.damping = 0.25; p.modal.hardness = 0.9
                p.filter.type = .off; p.ampEnv = env(0.001, 1, 1, 1.5)
            },
            make("Metal Tapping", "Metal", .modal, range: 60...96) { p in
                p.modal.material = .anvil; p.modal.decay = 0.4; p.modal.damping = 0.6; p.modal.hardness = 1
                p.filter.type = .off; p.ampEnv = env(0.001, 1, 1, 0.2)
            },
            make("Sheet Metal", "Metal", .modal, range: 24...60) { p in
                p.modal.material = .plate; p.modal.decay = 2.5; p.modal.damping = 0.2; p.modal.hardness = 0.85; p.modal.rattle = 0.15
                p.filter.type = .off; p.ampEnv = env(0.001, 1, 1, 2)
            },
            make("Bowed Steel", "Metal", .modal, range: 36...84) { p in
                p.modal.material = .plate; p.modal.excitation = .bow; p.modal.decay = 6; p.modal.damping = 0.3; p.modal.hardness = 0.5
                p.filter.type = .off; p.ampEnv = env(0.3, 1, 1, 1.5)
            },
            make("Bowed Cymbal", "Metal", .modal, range: 60...96) { p in
                p.modal.material = .plate; p.modal.excitation = .bow; p.modal.decay = 8; p.modal.damping = 0.15; p.modal.hardness = 0.85
                p.filter.type = .off; p.ampEnv = env(0.6, 1, 1, 3)
            },
            make("Scraped Steel", "Metal", .modal, range: 24...72) { p in
                p.modal.material = .pipe; p.modal.excitation = .scrape; p.modal.decay = 1.5; p.modal.damping = 0.35; p.modal.hardness = 0.7
                p.modal.rattle = 0.2
                p.filter.type = .off; p.ampEnv = env(0.02, 1, 1, 0.6)
            },
            // Strings
            make("Cello Section", "Strings", .analog, range: 36...76) { p in
                p.analog.osc1 = AnalogOsc(wave: .saw); p.analog.osc2 = AnalogOsc(wave: .saw, detune: 5, level: 0.8)
                p.analog.unison = 3; p.analog.unisonDetune = 9; p.analog.noiseLevel = 0.02
                p.filter.type = .lowpass12; p.filter.cutoff = 1700; p.filter.keyTrack = 0.4; p.filter.envAmount = 0.6; p.filter.velocity = 0.8
                p.modEnv = env(0.2, 0.8, 0.6, 0.5); p.ampEnv = env(0.18, 0.5, 0.9, 0.45)
                p.mod[0] = ModSlot(source: .lfo1, destination: .pitch, amount: 0.004); p.lfo1.rate = 5.2
            },
            make("Violins", "Strings", .analog, range: 55...100) { p in
                p.analog.osc1 = AnalogOsc(wave: .saw); p.analog.osc2 = AnalogOsc(wave: .saw, detune: 6, level: 0.8)
                p.analog.unison = 4; p.analog.unisonDetune = 10; p.analog.noiseLevel = 0.015
                p.filter.type = .lowpass12; p.filter.cutoff = 3200; p.filter.keyTrack = 0.4; p.filter.envAmount = 0.5; p.filter.velocity = 0.8
                p.modEnv = env(0.2, 0.8, 0.6, 0.5); p.ampEnv = env(0.15, 0.5, 0.9, 0.5)
                p.mod[0] = ModSlot(source: .lfo1, destination: .pitch, amount: 0.004); p.lfo1.rate = 5.6
            },
            make("Violas", "Strings", .analog, range: 48...88) { p in
                p.analog.osc1 = AnalogOsc(wave: .saw); p.analog.osc2 = AnalogOsc(wave: .saw, detune: 5, level: 0.8)
                p.analog.unison = 3; p.analog.unisonDetune = 9; p.analog.noiseLevel = 0.015
                p.filter.type = .lowpass12; p.filter.cutoff = 2300; p.filter.keyTrack = 0.4; p.filter.envAmount = 0.5; p.filter.velocity = 0.8
                p.modEnv = env(0.2, 0.8, 0.6, 0.5); p.ampEnv = env(0.16, 0.5, 0.9, 0.5)
                p.mod[0] = ModSlot(source: .lfo1, destination: .pitch, amount: 0.004); p.lfo1.rate = 5.4
            },
            make("Bowed Bass", "Strings", .modal, range: 28...60) { p in
                p.modal.material = .string; p.modal.excitation = .bow; p.modal.decay = 2; p.modal.damping = 0.5; p.modal.hardness = 0.35
                p.filter.type = .off; p.ampEnv = env(0.15, 1, 1, 0.4); p.voice.level = 0.45
            },
            make("Scraped Strings", "Strings", .modal, range: 36...84) { p in
                p.modal.material = .string; p.modal.excitation = .scrape; p.modal.decay = 1.2; p.modal.damping = 0.4; p.modal.hardness = 0.6
                p.modal.inharmonicity = 0.1; p.modal.rattle = 0.1
                p.filter.type = .off; p.ampEnv = env(0.03, 1, 1, 0.4)
            },
            make("Col Legno", "Strings", .modal, range: 36...88) { p in
                p.modal.material = .string; p.modal.decay = 0.25; p.modal.damping = 0.7; p.modal.hardness = 0.9
                p.filter.type = .off; p.ampEnv = env(0.001, 1, 1, 0.1)
            },
            // Brass
            make("Low Brass", "Brass", .analog, range: 28...67) { p in
                p.analog.osc1 = AnalogOsc(wave: .saw); p.analog.osc2 = AnalogOsc(wave: .saw, octave: -1, detune: 4, level: 0.55)
                p.analog.noiseLevel = 0.03
                p.filter.type = .ladder; p.filter.cutoff = 220; p.filter.resonance = 0.1; p.filter.envAmount = 3.2; p.filter.velocity = 1.8
                p.filter.drive = 0.3; p.filter.keyTrack = 0.6
                p.modEnv = env(0.07, 0.6, 0.55, 0.3); p.ampEnv = env(0.05, 0.3, 0.9, 0.3)
                p.voice.polyphony = 6; p.voice.velocitySens = 0.8
            },
            make("French Horns", "Brass", .analog, range: 34...77) { p in
                p.analog.osc1 = AnalogOsc(wave: .saw); p.analog.osc2 = AnalogOsc(wave: .triangle, detune: 6, level: 0.8)
                p.analog.unison = 2; p.analog.unisonDetune = 6
                p.filter.type = .lowpass12; p.filter.cutoff = 450; p.filter.envAmount = 2; p.filter.velocity = 1.2; p.filter.keyTrack = 0.5
                p.modEnv = env(0.12, 0.8, 0.5, 0.4); p.ampEnv = env(0.09, 0.4, 0.9, 0.5)
                p.voice.velocitySens = 0.8
            },
            make("Trumpet", "Brass", .analog, range: 54...82) { p in
                p.analog.osc1 = AnalogOsc(wave: .saw); p.analog.osc2 = AnalogOsc(wave: .pulse, pulseWidth: 0.3, level: 0.4)
                p.filter.type = .lowpass24; p.filter.cutoff = 900; p.filter.envAmount = 3; p.filter.velocity = 1.5; p.filter.keyTrack = 0.5
                p.modEnv = env(0.03, 0.4, 0.6, 0.2); p.ampEnv = env(0.03, 0.3, 0.9, 0.2)
                p.mod[0] = ModSlot(source: .lfo1, destination: .pitch, amount: 0.003); p.lfo1.rate = 5.5
                p.voice.mode = .legato; p.voice.velocitySens = 0.8
            },
            make("Muted Trumpet", "Brass", .analog, range: 54...82) { p in
                p.analog.osc1 = AnalogOsc(wave: .saw); p.analog.noiseLevel = 0.02
                p.filter.type = .bandpass; p.filter.cutoff = 1400; p.filter.resonance = 0.45; p.filter.keyTrack = 0.5; p.filter.velocity = 0.6
                p.ampEnv = env(0.02, 0.3, 0.85, 0.15); p.voice.mode = .legato
            },
            make("Brass Swell", "Brass", .analog, range: 28...77) { p in
                p.analog.osc1 = AnalogOsc(wave: .saw); p.analog.osc2 = AnalogOsc(wave: .saw, octave: -1, detune: 5, level: 0.5)
                p.analog.unison = 2; p.analog.unisonDetune = 7
                p.filter.type = .ladder; p.filter.cutoff = 180; p.filter.envAmount = 3.5; p.filter.keyTrack = 0.6; p.filter.drive = 0.25
                p.modEnv = env(1.8, 1, 0.85, 0.6); p.ampEnv = env(1.4, 1, 1, 0.6)
            },
            make("Brass Pulse", "Brass", .analog, range: 28...77) { p in
                p.analog.osc1 = AnalogOsc(wave: .saw); p.analog.osc2 = AnalogOsc(wave: .saw, octave: -1, detune: 3, level: 0.6)
                p.filter.type = .ladder; p.filter.cutoff = 260; p.filter.envAmount = 3.8; p.filter.velocity = 2; p.filter.drive = 0.35
                p.modEnv = env(0.01, 0.18, 0.15, 0.1); p.ampEnv = env(0.008, 0.22, 0.35, 0.12)
                p.voice.velocitySens = 0.9
            },
            // Winds
            make("Baritone Sax", "Winds", .analog, range: 36...69) { p in
                p.analog.osc1 = AnalogOsc(wave: .saw); p.analog.osc2 = AnalogOsc(wave: .pulse, pulseWidth: 0.4, level: 0.5)
                p.analog.noiseLevel = 0.08
                p.filter.type = .ladder; p.filter.cutoff = 600; p.filter.resonance = 0.3; p.filter.envAmount = 2; p.filter.velocity = 1.5
                p.filter.drive = 0.5; p.filter.keyTrack = 0.5
                p.modEnv = env(0.04, 0.4, 0.6, 0.2); p.ampEnv = env(0.03, 0.3, 0.9, 0.15)
                p.mod[0] = ModSlot(source: .lfo1, destination: .pitch, amount: 0.004); p.lfo1.rate = 5
                p.voice.mode = .legato; p.voice.glide = 0.03
            },
            // Orchestral percussion
            make("Timpani", "Orchestral Perc", .modal, range: 40...57) { p in
                p.modal.material = .membrane; p.modal.decay = 2.5; p.modal.damping = 0.4; p.modal.hardness = 0.45
                p.filter.type = .off; p.ampEnv = env(0.001, 1, 1, 1.5)
            },
            make("Concert Bass Drum", "Orchestral Perc", .modal, range: 24...36) { p in
                p.modal.material = .membrane; p.modal.decay = 3; p.modal.damping = 0.6; p.modal.hardness = 0.2
                p.filter.type = .off; p.ampEnv = env(0.001, 1, 1, 2)
            },
            // Drone
            make("Dark Drone", "Pad", .analog, range: 24...60) { p in
                p.analog.osc1 = AnalogOsc(wave: .saw); p.analog.osc2 = AnalogOsc(wave: .saw, detune: 7, level: 0.9)
                p.analog.unison = 5; p.analog.unisonDetune = 12
                p.filter.type = .lowpass24; p.filter.cutoff = 300; p.filter.resonance = 0.2
                p.mod[0] = ModSlot(source: .lfo1, destination: .cutoff, amount: 0.12); p.lfo1.rate = 0.07; p.lfo1.shape = .triangle
                p.ampEnv = env(3, 1, 1, 4)
            },
            // Drums
            tr808("808 Kit") { _ in },
            tr808("808 Boom") { p in
                p.kickTune = 44; p.kickDecay = 1.8; p.kickPunch = 0.3; p.kickClick = 0.15; p.drive = 0.3
            },
            tr808("808 Electro") { p in
                p.kickTune = 56; p.kickDecay = 0.4; p.kickPunch = 0.6; p.kickClick = 0.6
                p.snareTune = 205; p.snareSnappy = 0.8; p.snareDecay = 0.15; p.hatDecay = 0.25
            },
            make("909 Kit", "Drums", .drums) { p in
                p.drums.kickTune = 55; p.drums.kickDecay = 0.35; p.drums.kickPunch = 0.8; p.drums.kickClick = 0.7
                p.drums.snareSnappy = 0.75; p.drums.snareTune = 200; p.drums.hatTone = 0.7; p.drums.drive = 0.25
                p.filter.type = .off; p.voice.level = 0.85
            },
            kit("Break Kit") { p in p.room = 0.35; p.crunch = 0.2 },
            kit("Amen Kit") { p in p.snareTune = 215; p.snareDecay = 0.17; p.pitch = 2; p.crunch = 0.45; p.room = 0.3; p.drive = 0.25 },
            kit("Think Kit") { p in p.snareTune = 235; p.snareSnappy = 0.85; p.hatTone = 0.7; p.crunch = 0.35; p.kickTune = 62 },
            kit("Jazz Kit") { p in
                p.kickTune = 64; p.kickDecay = 0.4; p.kickClick = 0.25; p.snareSnappy = 0.5; p.snareDecay = 0.25
                p.cymbalDecay = 3.2; p.room = 0.5; p.crunch = 0; p.drive = 0.05
            },
            make("Lo-Fi Kit", "Drums", .drums) { p in
                p.drums.kickTune = 50; p.drums.kickDecay = 0.4; p.drums.snareSnappy = 0.4; p.drums.hatTone = 0.2
                p.drums.drive = 0.5
                p.filter.type = .lowpass12; p.filter.cutoff = 5500; p.filter.keyTrack = 0; p.voice.level = 0.85
            },
        ]
    }
}
