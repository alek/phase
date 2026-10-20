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
        num("modal.hardness", "Hardness", "Resonator", 0, 1, engine: .modal, "Mallet hardness (brightness of strike)")

        // Drums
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
        num("voice.polyphony", "Voices", "Voice", 1, 16, int: true)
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
        }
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
