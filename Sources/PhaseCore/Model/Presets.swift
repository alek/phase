import Foundation

public struct Preset: Sendable {
    public let name: String
    public let category: String
    public let patch: SynthPatch
}

public enum Presets {
    public static let all: [Preset] = build()

    public static func named(_ name: String) -> Preset? {
        let key = name.lowercased().replacingOccurrences(of: "_", with: " ")
        return all.first { $0.name.lowercased() == key }
    }

    private static func make(_ name: String, _ category: String, _ engine: EngineKind, _ edit: (inout SynthPatch) -> Void) -> Preset {
        var p = SynthPatch()
        p.engine = engine
        edit(&p)
        return Preset(name: name, category: category, patch: p)
    }

    private static func env(_ a: Double, _ d: Double, _ s: Double, _ r: Double) -> EnvelopeParams {
        EnvelopeParams(attack: a, decay: d, sustain: s, release: r)
    }

    private static func build() -> [Preset] {
        [
            // Analog
            make("Init Saw", "Lead", .analog) { _ in },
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
            // Drums
            make("808 Kit", "Drums", .drums) { p in
                p.drums.kickTune = 45; p.drums.kickDecay = 0.9; p.drums.kickPunch = 0.45; p.drums.kickClick = 0.2
                p.filter.type = .off; p.voice.level = 0.85
            },
            make("909 Kit", "Drums", .drums) { p in
                p.drums.kickTune = 55; p.drums.kickDecay = 0.35; p.drums.kickPunch = 0.8; p.drums.kickClick = 0.7
                p.drums.snareSnappy = 0.75; p.drums.snareTune = 200; p.drums.hatTone = 0.7; p.drums.drive = 0.25
                p.filter.type = .off; p.voice.level = 0.85
            },
            make("Lo-Fi Kit", "Drums", .drums) { p in
                p.drums.kickTune = 50; p.drums.kickDecay = 0.4; p.drums.snareSnappy = 0.4; p.drums.hatTone = 0.2
                p.drums.drive = 0.5
                p.filter.type = .lowpass12; p.filter.cutoff = 5500; p.filter.keyTrack = 0; p.voice.level = 0.85
            },
        ]
    }
}
