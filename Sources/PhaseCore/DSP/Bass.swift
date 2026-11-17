import Foundation

/// Fast tanh (Padé), exact enough for saturation and clamped beyond ±3.
@inline(__always) func fastTanh(_ x: Double) -> Double {
    if x > 3 { return 1 }
    if x < -3 { return -1 }
    let x2 = x * x
    return x * (27 + x2) / (27 + 9 * x2)
}

/// Monophonic analog bass in the Moog Taurus style: two drifting VCOs a few cents apart (the
/// slow beating that makes a two-oscillator bass sound fat), a sine sub, optional Reese-style
/// detuned stacks, then overdrive into a nonlinear 4-pole transistor ladder (tanh at every
/// stage, run at twice the sample rate) swept by its own contour, and a low-end boost.
final class BassGen {
    static let maxStack = 4
    var ph1 = [Double](repeating: 0, count: maxStack)
    var ph2 = [Double](repeating: 0, count: maxStack)
    var dt1s = [Double](repeating: 0, count: maxStack)
    var dt2s = [Double](repeating: 0, count: maxStack)
    var subPh = 0.0
    var drift1 = 0.0, drift2 = 0.0
    var rng = Rand(seed: freshSeed())
    var contour = ADSR()
    var velocity = 1.0
    // Ladder
    var y1 = 0.0, y2 = 0.0, y3 = 0.0, y4 = 0.0
    var boostL = Biquad()
    var boostKey = -1.0
    var hp = Biquad()

    init() {
        for i in 0..<BassGen.maxStack { ph1[i] = rng.unit(); ph2[i] = rng.unit() }
    }

    func start(velocity: Double, p: BassParams, sr: Double, retrigger: Bool) {
        self.velocity = velocity
        contour.configure(attack: p.attack, decay: p.decay, sustain: p.sustain, release: p.release, sr: sr)
        contour.gateOn()
        if retrigger {
            y1 = 0; y2 = 0; y3 = 0; y4 = 0
            // Oscillators keep running between notes, as on the hardware; only the sub restarts
            // so the low end always starts on the same side.
            subPh = 0
            hp.reset(); boostL.reset()
        }
    }

    func release() { contour.gateOff() }

    @inline(__always) private func wave(_ w: BassWave, _ t: Double, _ dt: Double, _ pw: Double) -> Double {
        switch w {
        case .saw: return 2 * t - 1 - polyBlep(t, dt)
        case .square, .pulse:
            let width = w == .square ? 0.5 : pw
            var v = t < width ? 1.0 : -1.0
            v += polyBlep(t, dt)
            var t2 = t - width
            if t2 < 0 { t2 += 1 }
            return v - polyBlep(t2, dt)
        case .triangle: return 1 - 4 * abs(t - 0.5)
        }
    }

    func render(_ n: Int, freq: Double, key: Double, m: ModValues, p: BassParams, sr: Double, _ L: Buf, _ R: Buf) {
        contour.configure(attack: p.attack, decay: p.decay, sustain: p.sustain, release: p.release, sr: sr)
        if boostKey != p.boost + sr {
            boostKey = p.boost + sr
            boostL.set(.lowShelf, freq: 95, q: 0.8, gainDb: clampD(p.boost, 0, 1) * 9, sr: sr)
            hp.set(.highpass, freq: 22, q: 0.6, sr: sr)
        }
        // Drift: slow random walks in cents.
        let dAmt = clampD(p.drift, 0, 1)
        drift1 = drift1 * 0.995 + rng.next() * 0.35 * dAmt
        drift2 = drift2 * 0.995 + rng.next() * 0.35 * dAmt
        let d1 = clampD(drift1, -8, 8), d2 = clampD(drift2, -8, 8)

        let stack = Int(clampD(p.unison.rounded(), 1, Double(BassGen.maxStack)))
        let f1 = freq * pow(2, d1 / 1200)
        let f2 = freq * pow(2, (p.osc2Octave.rounded() * 1200 + p.osc2Detune + m.osc2Pitch * 100 + d2) / 1200)
        let pw = clampD(p.pulseWidth + m.pulseWidth * 0.45, 0.05, 0.95)
        let l2 = clampD(p.osc2Level, 0, 1), sub = clampD(p.sub, 0, 1)
        let noise = clampD(m.noise, 0, 1)
        let mixNorm = 1 / (1 + l2 * 0.8)
        let spread = clampD(p.unisonDetune, 0, 100)
        for k in 0..<stack {
            let off = stack == 1 ? 0 : (Double(k) / Double(stack - 1) * 2 - 1) * spread
            dt1s[k] = f1 * pow(2, off / 1200) / sr
            dt2s[k] = f2 * pow(2, -off / 1200) / sr
        }
        let stackNorm = 1 / sqrt(Double(stack))

        let drive = 1 + clampD(p.drive, 0, 1) * 5
        let res = clampD(p.resonance + m.resonance, 0, 1)
        let fb = 4.2 * res
        let sr2 = sr * 2
        let velOct = clampD(p.velocity, 0, 4) * (velocity - 0.7)
        let baseOct = p.keyTrack * (key - 36) / 12 + velOct + m.cutoff
        // Passband loss with resonance, made up partly as the Taurus's bass does.
        let outGain = (1 + res * 1.1) / pow(drive, 0.6)
        let sine = SineTable.ptr

        for s in 0..<n {
            let env = contour.next()
            var x = 0.0
            for k in 0..<stack {
                let dt1 = dt1s[k], dt2 = dt2s[k]
                x += wave(p.osc1Wave, ph1[k], dt1, pw)
                x += wave(p.osc2Wave, ph2[k], dt2, pw) * l2
                ph1[k] += dt1; if ph1[k] >= 1 { ph1[k] -= 1 }
                ph2[k] += dt2; if ph2[k] >= 1 { ph2[k] -= 1 }
            }
            x *= stackNorm * mixNorm
            x += sineLookup(sine, subPh) * sub * 1.2
            subPh += freq * 0.5 / sr
            if subPh >= 1 { subPh -= 1 }
            if noise > 0 { x += rng.next() * noise * 0.5 }

            // Cutoff from the contour, in octaves.
            let fc = clampD(p.cutoff * pow(2, baseOct + p.envAmount * env), 15, sr * 0.45)
            let g = 1 - exp(-2 * Double.pi * fc / sr2)
            let xin = x * drive * 0.5
            for _ in 0..<2 {
                let u = fastTanh(xin - fb * y4)
                let t1 = fastTanh(y1), t2 = fastTanh(y2), t3 = fastTanh(y3)
                y1 += g * (u - t1)
                y2 += g * (t1 - t2)
                y3 += g * (t2 - t3)
                y4 += g * (t3 - fastTanh(y4))
            }
            var y = boostL.process(hp.process(y4 * 2 * outGain))
            y = fastTanh(y * 0.8) * 1.25
            let o = Float(y)
            L[s] = o; R[s] = o
        }
    }
}
