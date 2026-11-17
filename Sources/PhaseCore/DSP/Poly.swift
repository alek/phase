import Foundation

// MARK: - Seven-stage envelope

/// Delay, attack, decay 1 to the breakpoint, decay 2 to sustain, sustain, release.
struct MultiStageEnv {
    enum Stage { case idle, delay, attack, decay1, decay2, sustain, release }
    var stage = Stage.idle
    var value = 0.0
    private var wait = 0
    private var aInc = 0.0, d1 = 0.0, d2 = 0.0, rel = 0.0, bp = 0.0, sus = 0.0, delaySamples = 0

    mutating func configure(_ p: PolyEnvelope, sr: Double) {
        delaySamples = Int(max(0, p.delay) * sr)
        aInc = 1 / (max(p.attack, 0.0005) * sr)
        d1 = ADSR.coef(p.decay1, sr)
        d2 = ADSR.coef(p.decay2, sr)
        rel = ADSR.coef(p.release, sr)
        bp = clampD(p.breakpoint, 0, 1)
        sus = clampD(p.sustain, 0, 1)
    }

    mutating func gateOn() {
        wait = delaySamples
        stage = wait > 0 ? .delay : .attack
    }
    mutating func gateOff() { if stage != .idle { stage = .release } }
    mutating func reset() { stage = .idle; value = 0 }

    @inline(__always) mutating func next() -> Double {
        switch stage {
        case .idle: return 0
        case .delay:
            wait -= 1
            if wait <= 0 { stage = .attack }
        case .attack:
            value += aInc
            if value >= 1 { value = 1; stage = .decay1 }
        case .decay1:
            value = bp + (value - bp) * d1
            if abs(value - bp) < 1e-4 { value = bp; stage = .decay2 }
        case .decay2:
            value = sus + (value - sus) * d2
            if abs(value - sus) < 1e-4 { value = sus; stage = .sustain }
        case .sustain:
            value = sus
        case .release:
            value *= rel
            if value < 1e-5 { value = 0; stage = .idle }
        }
        return value
    }

    /// Advances `n` samples and returns the level at the end.
    mutating func advance(_ n: Int) -> Double {
        var v = value
        for _ in 0..<n { v = next() }
        return v
    }
}

// MARK: - Poly (Andromeda-style) voice generator

/// Two oscillators with every waveform mixable at once, a sub on each, osc 1 synced to or
/// FM'd by osc 2, ring mod, noise, unison stacks and drift; then a 2-pole multimode and a
/// 4-pole lowpass filter in series, parallel or split, each with its own envelope amount.
final class PolyGen {
    static let maxStack = 8

    var ph1 = [Double](repeating: 0, count: maxStack)
    var ph2 = [Double](repeating: 0, count: maxStack)
    var sub1 = [Double](repeating: 0, count: maxStack)
    var sub2 = [Double](repeating: 0, count: maxStack)
    var dir1 = [Double](repeating: 1, count: maxStack)
    var pwm1 = 0.0, pwm2 = 0.0
    var env1 = MultiStageEnv(), env2 = MultiStageEnv()
    var velocity = 1.0
    var rng = Rand(seed: freshSeed())
    var pink = [Double](repeating: 0, count: 7)

    // Drift: slow random walks for each oscillator's pitch and the cutoff.
    var drift = [Double](repeating: 0, count: 3)
    var driftTarget = [Double](repeating: 0, count: 3)
    var driftClock = 0

    var f1L = FilterState(), f1R = FilterState(), f2L = FilterState(), f2R = FilterState()

    let aL = UnsafeMutablePointer<Float>.allocate(capacity: kBlock)
    let aR = UnsafeMutablePointer<Float>.allocate(capacity: kBlock)
    let bL = UnsafeMutablePointer<Float>.allocate(capacity: kBlock)
    let bR = UnsafeMutablePointer<Float>.allocate(capacity: kBlock)

    deinit { aL.deallocate(); aR.deallocate(); bL.deallocate(); bR.deallocate() }

    func start(velocity: Double, p: PolyParams, sr: Double, retrigger: Bool) {
        self.velocity = velocity
        if retrigger {
            // Free-running oscillators: each note starts at a random phase.
            for i in 0..<PolyGen.maxStack {
                ph1[i] = rng.unit(); ph2[i] = rng.unit(); sub1[i] = ph1[i] * 0.5; sub2[i] = ph2[i] * 0.5; dir1[i] = 1
            }
            for i in 0..<3 { drift[i] = rng.next() * 0.5; driftTarget[i] = rng.next() }
            f1L.reset(); f1R.reset(); f2L.reset(); f2R.reset()
        }
        env1.configure(p.env1, sr: sr); env2.configure(p.env2, sr: sr)
        env1.gateOn(); env2.gateOn()
    }

    func release() { env1.gateOff(); env2.gateOff() }

    /// All waveforms of `o` at phase `t` (increment `dt`), each at its level.
    @inline(__always) private static func wave(_ o: PolyOsc, _ t: Double, _ dt: Double, _ pw: Double, _ sine: UnsafeMutablePointer<Float>) -> Double {
        var v = 0.0
        let adt = min(abs(dt), 0.49)
        if o.saw > 0 { v += o.saw * (2 * t - 1 - polyBlep(t, adt)) }
        if o.pulse > 0 {
            var x = t < pw ? 1.0 : -1.0
            x += polyBlep(t, adt)
            var t2 = t - pw
            if t2 < 0 { t2 += 1 }
            x -= polyBlep(t2, adt)
            v += o.pulse * x
        }
        if o.triangle > 0 { v += o.triangle * (1 - 4 * abs(t - 0.5)) }
        if o.sine > 0 { v += o.sine * sineLookup(sine, t) }
        return v
    }

    @inline(__always) private static func square(_ t: Double, _ dt: Double) -> Double {
        var x = t < 0.5 ? 1.0 : -1.0
        x += polyBlep(t, dt)
        var t2 = t - 0.5
        if t2 < 0 { t2 += 1 }
        return x - polyBlep(t2, dt)
    }

    @inline(__always) private func noiseSample(_ color: NoiseColor) -> Double {
        let w = rng.next()
        guard color == .pink else { return w }
        // Paul Kellet's pink filter.
        pink[0] = 0.99886 * pink[0] + w * 0.0555179
        pink[1] = 0.99332 * pink[1] + w * 0.0750759
        pink[2] = 0.96900 * pink[2] + w * 0.1538520
        pink[3] = 0.86650 * pink[3] + w * 0.3104856
        pink[4] = 0.55000 * pink[4] + w * 0.5329522
        pink[5] = -0.7616 * pink[5] - w * 0.0168980
        let out = pink[0] + pink[1] + pink[2] + pink[3] + pink[4] + pink[5] + pink[6] + w * 0.5362
        pink[6] = w * 0.115926
        return out * 0.2
    }

    /// `freq` is the played pitch with glide and pitch modulation; `key` its MIDI note.
    func render(_ n: Int, freq: Double, key: Double, m: ModValues, p: PolyParams, sr: Double, _ L: Buf, _ R: Buf) {
        let sine = SineTable.ptr
        env1.configure(p.env1, sr: sr); env2.configure(p.env2, sr: sr)
        func velScale(_ amount: Double) -> Double { 1 - clampD(amount, 0, 1) * (1 - velocity) }
        let e1 = env1.advance(n) * velScale(p.env1.velocity)
        let e2 = env2.advance(n) * velScale(p.env2.velocity)

        // Drift wanders towards a new random target every ~0.4 s.
        driftClock += n
        if driftClock > Int(sr * 0.4) {
            driftClock = 0
            for i in 0..<3 { driftTarget[i] = rng.next() }
        }
        let dc = 1 - exp(-Double(n) / (sr * 0.6))
        for i in 0..<3 { drift[i] += (driftTarget[i] - drift[i]) * dc }
        let dAmt = clampD(p.drift, 0, 1)

        let fixed = midiToHz(48) * freq / midiToHz(key)
        func base(_ o: PolyOsc, extraSemis: Double, driftCents: Double) -> Double {
            (o.keyTrack ? freq : fixed) * pow(2, o.octave + (o.semitone + extraSemis) / 12 + (o.fine + driftCents) / 1200)
        }
        let base2 = base(p.osc2, extraSemis: p.env1Osc2 * e1 + m.osc2Pitch * 12, driftCents: drift[1] * dAmt * 9)
        let base1 = base(p.osc1, extraSemis: p.env1Osc1 * e1, driftCents: drift[0] * dAmt * 9)

        // Per-oscillator PWM LFOs.
        let pwmVal1 = sin(2 * Double.pi * pwm1), pwmVal2 = sin(2 * Double.pi * pwm2)
        pwm1 += p.osc1.pwmRate * Double(n) / sr; pwm1 -= floor(pwm1)
        pwm2 += p.osc2.pwmRate * Double(n) / sr; pwm2 -= floor(pwm2)
        let pwShared = p.env1PW * e1 + m.pulseWidth * 0.45
        let pw1 = clampD(p.osc1.pulseWidth + p.osc1.pwmDepth * pwmVal1 + pwShared, 0.03, 0.97)
        let pw2 = clampD(p.osc2.pulseWidth + p.osc2.pwmDepth * pwmVal2 + pwShared, 0.03, 0.97)
        let fmDepth = max(0, p.fm + p.env1FM * e1 + m.fmAmount) * 3

        for s in 0..<n { aL[s] = 0; aR[s] = 0; bL[s] = 0; bR[s] = 0 }
        let split = p.routing == .split
        let u = Int(clampD(p.unison, 1, Double(PolyGen.maxStack)))
        let norm = 1 / sqrt(Double(u))
        let l1 = p.osc1.level, l2 = p.osc2.level, ring = p.ring
        let s1 = p.osc1.sub, s2 = p.osc2.sub
        let subDiv1 = p.osc1.subOctave >= 1.5 ? 0.25 : 0.5, subDiv2 = p.osc2.subOctave >= 1.5 ? 0.25 : 0.5
        let sync = p.osc1.sync
        let need1 = l1 > 0.0001 || s1 > 0.0001 || ring > 0.0001
        let need2 = l2 > 0.0001 || s2 > 0.0001 || ring > 0.0001 || fmDepth > 0 || sync != .off

        for v in 0..<u {
            let lay = unisonLayout(v, u, detune: p.unisonDetune, spread: p.unisonSpread)
            let dt2 = min(base2 * lay.ratio / sr, 0.49)
            let dt1 = min(base1 * lay.ratio / sr, 0.49)
            let gL = lay.gl * norm, gR = lay.gr * norm
            var t1 = ph1[v], t2 = ph2[v], u1 = sub1[v], u2 = sub2[v], dir = dir1[v]
            for s in 0..<n {
                // Osc 2 runs free and drives osc 1.
                var x2 = 0.0
                var wrapped = false
                if need2 {
                    x2 = PolyGen.wave(p.osc2, t2, dt2, pw2, sine)
                    t2 += dt2
                    if t2 >= 1 { t2 -= 1; wrapped = true }
                }
                let inc1 = dt1 + fmDepth * dt2 * x2
                if wrapped && sync == .hard { t1 = t2 / dt2 * abs(inc1); u1 = t1 * subDiv1 }
                if wrapped && sync == .soft { dir = -dir }
                var x1 = 0.0
                if need1 {
                    x1 = PolyGen.wave(p.osc1, t1, inc1, pw1, sine)
                }
                t1 += inc1 * dir
                if t1 >= 1 { t1 -= floor(t1) } else if t1 < 0 { t1 -= floor(t1) }

                var a = x1 * l1, b = x2 * l2
                if s1 > 0.0001 {
                    a += PolyGen.square(u1, dt1 * subDiv1) * s1
                    u1 += dt1 * subDiv1
                    if u1 >= 1 { u1 -= 1 }
                }
                if s2 > 0.0001 {
                    b += PolyGen.square(u2, dt2 * subDiv2) * s2
                    u2 += dt2 * subDiv2
                    if u2 >= 1 { u2 -= 1 }
                }
                b += x1 * x2 * ring
                if split {
                    aL[s] += Float(a * gL); aR[s] += Float(a * gR)
                    bL[s] += Float(b * gL); bR[s] += Float(b * gR)
                } else {
                    let x = a + b
                    aL[s] += Float(x * gL); aR[s] += Float(x * gR)
                }
            }
            ph1[v] = t1; ph2[v] = t2; sub1[v] = u1; sub2[v] = u2; dir1[v] = dir
        }

        let nl = clampD(p.noise + m.noise, 0, 1)
        if nl > 0.0001 {
            for s in 0..<n {
                let x = Float(noiseSample(p.noiseColor) * nl)
                if split { bL[s] += x; bR[s] += x } else { aL[s] += x; aR[s] += x }
            }
        }

        // Filters
        let keyOct = (key - 60) / 12
        let driftCut = drift[2] * dAmt * 0.12
        func cutoff(_ f: PolyFilter) -> Double {
            f.cutoff * pow(2, f.envAmount * e2 + f.keyTrack * keyOct + f.velocity * velocity + m.cutoff + driftCut)
        }
        let svf: FilterType = {
            switch p.svfMode {
            case .lowpass: return .lowpass12
            case .bandpass: return .bandpass
            case .highpass: return .highpass12
            case .notch: return .notch
            }
        }()
        let c1 = FilterCoeffs(type: svf, cutoff: cutoff(p.filter1), resonance: p.filter1.resonance + m.resonance, drive: p.filter1.drive, sr: sr)
        let c2 = FilterCoeffs(type: .ladder, cutoff: cutoff(p.filter2), resonance: p.filter2.resonance + m.resonance, drive: p.filter2.drive, sr: sr)
        let o1 = p.filter1.level, o2 = p.filter2.level
        let out: Double = 0.45
        switch p.routing {
        case .series:
            for s in 0..<n {
                let yL = f1L.process(Double(aL[s]), c1) * o1, yR = f1R.process(Double(aR[s]), c1) * o1
                L[s] = Float(f2L.process(yL, c2) * o2 * out)
                R[s] = Float(f2R.process(yR, c2) * o2 * out)
            }
        case .parallel:
            for s in 0..<n {
                let xL = Double(aL[s]), xR = Double(aR[s])
                L[s] = Float((f1L.process(xL, c1) * o1 + f2L.process(xL, c2) * o2) * out)
                R[s] = Float((f1R.process(xR, c1) * o1 + f2R.process(xR, c2) * o2) * out)
            }
        case .split:
            for s in 0..<n {
                L[s] = Float((f1L.process(Double(aL[s]), c1) * o1 + f2L.process(Double(bL[s]), c2) * o2) * out)
                R[s] = Float((f1R.process(Double(aR[s]), c1) * o1 + f2R.process(Double(bR[s]), c2) * o2) * out)
            }
        }
    }
}
