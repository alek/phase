import Foundation

struct RenderContext {
    var sampleRate: Double
    var tempo: Double
    /// Tempo over the song when it changes (sections); nil when constant.
    var tempoMap: TempoMap? = nil
}

/// One polyphonic voice: engine generator → filter → amp envelope, with per-voice LFOs,
/// mod envelope and modulation matrix evaluated at control rate (once per block).
final class Voice {
    var active = false
    var released = false
    var pitch = 60
    var velocity = 1.0
    var tag = 0
    var startOrder: UInt64 = 0
    var curPitch = 60.0
    var targetPitch = 60.0
    var randomValue = 0.0

    var ampEnv = ADSR()
    var modEnv = ADSR()
    var lfo1 = LFO()
    var lfo2 = LFO()
    var prevMods = ModValues()

    var analog = AnalogGen()
    var wavetable = WavetableGen()
    var fm = FMGen()
    var additive = AdditiveGen()
    var pluck = PluckGen()
    var modal = ModalGen()
    var drum = DrumGen()
    let poly = PolyGen()
    let piano = PianoGen()
    let epiano = EPianoGen()
    let bass = BassGen()
    let kit = KitGen()
    let tr808 = TR808Gen()
    let sampler = SamplerGen()
    /// A one-shot sample plays to its end whatever the key does (only stopping the song stops it).
    private var ignoresRelease = false

    var filterL = FilterState()
    var filterR = FilterState()
    private var rng = Rand(seed: freshSeed())

    let bufL = UnsafeMutablePointer<Float>.allocate(capacity: kBlock)
    let bufR = UnsafeMutablePointer<Float>.allocate(capacity: kBlock)
    let ampBuf = UnsafeMutablePointer<Double>.allocate(capacity: kBlock)

    deinit {
        bufL.deallocate(); bufR.deallocate(); ampBuf.deallocate()
    }

    var level: Double { max(ampEnv.value, Double(max(piano.level, epiano.level, kit.level))) }

    /// Engines that shape their own sound and end by themselves (no amp envelope).
    static func selfEnding(_ e: EngineKind) -> Bool { e == .drums || e == .piano || e == .epiano }

    func trigger(pitch: Int, velocity: Double, tag: Int, order: UInt64, patch: SynthPatch, sr: Double, legato: Bool, sample: SampleData? = nil) {
        let wasActive = active && !released
        self.pitch = pitch
        self.velocity = velocity
        self.tag = tag
        self.startOrder = order
        targetPitch = Double(pitch)
        if !active || patch.voice.glide <= 0 { curPitch = targetPitch }
        released = false
        active = true
        if legato && wasActive { return }

        ignoresRelease = patch.engine == .sampler && patch.sampler.play == .oneshot
        randomValue = rng.next()
        if patch.lfo1.retrigger { lfo1.phase = 0 }
        if patch.lfo2.retrigger { lfo2.phase = 0 }
        ampEnv.configure(patch.ampEnv, sr: sr)
        modEnv.configure(patch.modEnv, sr: sr)
        if ampEnv.isIdle { filterL.reset(); filterR.reset() }
        ampEnv.gateOn()
        modEnv.gateOn()
        let freq = midiToHz(targetPitch)
        switch patch.engine {
        case .analog: if ampEnv.value < 0.001 { analog.start() }
        case .wavetable: if ampEnv.value < 0.001 { wavetable.start() }
        case .fm: fm.start(velocity: velocity, p: patch.fm, sr: sr, retrigger: ampEnv.value < 0.001)
        case .additive: if ampEnv.value < 0.001 { additive.start() }
        case .pluck: pluck.start(freq: freq, velocity: velocity, sr: sr)
        case .modal: modal.start(freq: freq, velocity: velocity, p: patch.modal, sr: sr)
        case .drums:
            switch patch.drums.kit {
            case .acoustic: kit.start(note: pitch, velocity: velocity, p: patch.drums, sr: sr)
            case .tr808: tr808.start(note: pitch, velocity: velocity, p: patch.drums, sr: sr)
            case .electronic: drum.start(note: pitch, velocity: velocity, p: patch.drums, sr: sr)
            }
        case .poly: poly.start(velocity: velocity, p: patch.poly, sr: sr, retrigger: ampEnv.value < 0.001)
        case .piano: piano.start(note: pitch, freq: freq, velocity: velocity, p: patch.piano, sr: sr)
        case .epiano: epiano.start(note: pitch, freq: freq, velocity: velocity, p: patch.epiano, sr: sr)
        case .bass: bass.start(velocity: velocity, p: patch.bass, sr: sr, retrigger: ampEnv.value < 0.001)
        case .external: break // played by the plugin, not voices
        case .sampler: sampler.start(note: pitch, velocity: velocity, p: patch.sampler, data: sample)
        }
    }

    /// Mono-mode pitch change without retriggering envelopes.
    func glide(to pitch: Int, tag: Int) {
        self.pitch = pitch
        self.tag = tag
        targetPitch = Double(pitch)
    }

    /// `force` ends one-shots too (the song stopping).
    func release(engine: EngineKind, force: Bool = false) {
        guard active, !released else { return }
        released = true
        if ignoresRelease && !force { return }
        if engine == .drums { return }
        if engine == .piano { piano.release(); return }
        if engine == .epiano { epiano.release(); return }
        ampEnv.gateOff()
        modEnv.gateOff()
        fm.release()
        poly.release()
        bass.release()
    }

    func kill() {
        active = false
        released = true
        ampEnv.reset(); modEnv.reset()
        drum.done = true
        kit.done = true
        tr808.done = true
        sampler.stop()
        piano.level = 0
        epiano.level = 0
        kit.level = 0
    }

    /// Renders `n` (<= kBlock) samples and adds them to `outL`/`outR`.
    func render(_ n: Int, patch: SynthPatch, ctx: RenderContext, outL: Buf, outR: Buf) {
        guard active else { return }
        let sr = ctx.sampleRate

        // Glide
        if patch.voice.glide > 0.0005 {
            let c = exp(-Double(n) / (patch.voice.glide * 0.35 * sr))
            curPitch = targetPitch + (curPitch - targetPitch) * c
        } else {
            curPitch = targetPitch
        }

        // Control-rate modulators
        func lfoRate(_ p: LFOParams, _ rateMod: Double) -> Double {
            let base = p.sync ? ctx.tempo / 60 / max(p.beats, 0.0625) : p.rate
            return base * pow(2, rateMod * 4)
        }
        let l1 = lfo1.advance(n, rate: lfoRate(patch.lfo1, prevMods.lfo1Rate), sr: sr, shape: patch.lfo1.shape)
        let l2 = lfo2.advance(n, rate: lfoRate(patch.lfo2, prevMods.lfo2Rate), sr: sr, shape: patch.lfo2.shape)
        modEnv.configure(patch.modEnv, sr: sr)
        var me = 0.0
        for _ in 0..<n { me = modEnv.next() }

        // Drums and the pianos shape their own sound and end by themselves.
        let isDrums = Voice.selfEnding(patch.engine)
        if isDrums {
            for s in 0..<n { ampBuf[s] = 1 }
        } else {
            ampEnv.configure(patch.ampEnv, sr: sr)
            for s in 0..<n { ampBuf[s] = ampEnv.next() }
        }

        var m = ModValues()
        let key = (Double(pitch) - 60) / 48
        for slot in patch.mod where slot.source != .none && slot.destination != .none && slot.amount != 0 {
            let src: Double
            switch slot.source {
            case .none: src = 0
            case .lfo1: src = l1
            case .lfo2: src = l2
            case .modEnv: src = me
            case .ampEnv: src = ampEnv.value
            case .velocity: src = velocity
            case .keytrack: src = key
            case .random: src = randomValue
            }
            let v = src * slot.amount
            switch slot.destination {
            case .none: break
            case .pitch: m.pitch += v * 12
            case .cutoff: m.cutoff += v * 8
            case .resonance: m.resonance += v
            case .volume: m.volume += v
            case .pan: m.pan += v
            case .pulseWidth: m.pulseWidth += v
            case .wavetablePosition: m.wtPosition += v
            case .fmAmount: m.fmAmount += v
            case .osc2Pitch: m.osc2Pitch += v
            case .noise: m.noise += v
            case .lfo1Rate: m.lfo1Rate += v
            case .lfo2Rate: m.lfo2Rate += v
            }
        }
        prevMods = m

        // Generator
        let freq = midiToHz(curPitch + m.pitch)
        var alive = true
        switch patch.engine {
        case .analog: analog.render(n, freq: freq, m: m, p: patch.analog, sr: sr, bufL, bufR)
        case .wavetable: wavetable.render(n, freq: freq, m: m, p: patch.wavetable, sr: sr, bufL, bufR)
        case .fm: fm.render(n, freq: freq, m: m, p: patch.fm, sr: sr, bufL, bufR)
        case .additive: additive.render(n, freq: freq, m: m, p: patch.additive, sr: sr, bufL, bufR)
        case .pluck: pluck.render(n, freq: freq, p: patch.pluck, sr: sr, bufL, bufR)
        case .modal: modal.render(n, freq: freq, sr: sr, held: !released, bufL, bufR)
        case .drums:
            switch patch.drums.kit {
            case .acoustic: alive = kit.render(n, p: patch.drums, sr: sr, bufL, bufR)
            case .tr808: alive = tr808.render(n, p: patch.drums, sr: sr, bufL, bufR)
            case .electronic: alive = drum.render(n, p: patch.drums, sr: sr, bufL, bufR)
            }
        case .poly: poly.render(n, freq: freq, key: curPitch, m: m, p: patch.poly, sr: sr, bufL, bufR)
        case .piano: alive = piano.render(n, p: patch.piano, sr: sr, bufL, bufR)
        case .epiano: alive = epiano.render(n, p: patch.epiano, sr: sr, bufL, bufR)
        case .bass: bass.render(n, freq: freq, key: curPitch, m: m, p: patch.bass, sr: sr, bufL, bufR)
        case .external: alive = false
        case .sampler:
            // Keys mode follows the note from the root key; slices mode only glides and bends.
            let p = patch.sampler
            let key = p.mode == .keys ? curPitch - p.rootNote : curPitch - Double(pitch)
            let semis = sampler.slicePitch + p.pitch + p.fine / 100 + key + m.pitch
            alive = sampler.render(n, semitones: semis, loop: p.play == .loop && !released, sr: sr, bufL, bufR)
        }

        // Filter
        let f = patch.filter
        if f.type != .off {
            let oct = f.envAmount * me + f.keyTrack * (curPitch - 60) / 12 + f.velocity * velocity + m.cutoff
            let c = FilterCoeffs(type: f.type, cutoff: f.cutoff * pow(2, oct), resonance: f.resonance + m.resonance,
                                 drive: f.drive, sr: sr)
            for s in 0..<n {
                bufL[s] = Float(filterL.process(Double(bufL[s]), c))
                bufR[s] = Float(filterR.process(Double(bufR[s]), c))
            }
        }

        // Amp + pan
        let velGain = 1 - patch.voice.velocitySens + patch.voice.velocitySens * velocity
        let gain = patch.voice.level * velGain * max(0, 1 + m.volume)
        let pan = clampD(m.pan, -1, 1)
        let gL = gain * min(1, 1 - pan), gR = gain * min(1, 1 + pan)
        for s in 0..<n {
            let a = ampBuf[s]
            outL[s] += bufL[s] * Float(a * gL)
            outR[s] += bufR[s] * Float(a * gR)
        }

        if isDrums ? !alive : ampEnv.isIdle {
            active = false
        }
        // A sample ends when its slice does, whatever the envelope.
        if patch.engine == .sampler && !alive { active = false }
    }
}
