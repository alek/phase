import Foundation

/// Eight-line feedback delay network reverb: input diffusers, slowly modulated delay lines
/// (no metallic ringing, a smooth chorused tail like the big studio halls), a Hadamard mixing
/// matrix, per-line damping so the highs die first, and decorrelated stereo outputs.
final class FDNReverb {
    static let baseMs: [Double] = [29.7, 37.1, 41.1, 43.7, 53.3, 59.9, 67.1, 73.3]
    static let diffMs: [Double] = [4.77, 3.59, 12.73, 9.31]
    static let lfoRates: [Double] = [0.31, 0.43, 0.57, 0.67, 0.79, 0.89, 1.03, 1.13]

    let sr: Double
    let lines: [DelayLine]
    let diffL: [DelayLine], diffR: [DelayLine]
    var lens = [Double](repeating: 1000, count: 8)
    var gains = [Double](repeating: 0, count: 8)
    var lp = [Double](repeating: 0, count: 8)
    var lfo = [Double](repeating: 0, count: 8)
    var damp = 0.3, diffusion = 0.6, modDepth = 0.0
    var hpL = Biquad(), hpR = Biquad()
    var key = (0.0, 0.0, 0.0, 0.0, 0.0, 0.0)
    var x = [Double](repeating: 0, count: 8)
    var dLens = [Int](repeating: 1, count: 4), dLensR = [Int](repeating: 1, count: 4)

    init(sr: Double, maxScale: Double = 2) {
        self.sr = sr
        let maxLen = Int(73.3 * maxScale * 0.001 * sr) + Int(0.004 * sr) + 8
        lines = (0..<8).map { _ in DelayLine(maxSamples: maxLen) }
        diffL = FDNReverb.diffMs.map { DelayLine(maxSamples: Int($0 * 0.001 * sr) + 2) }
        diffR = FDNReverb.diffMs.map { DelayLine(maxSamples: Int($0 * 1.13 * 0.001 * sr) + 2) }
        for i in 0..<8 { lfo[i] = Double(i) / 8 }
        for j in 0..<4 {
            dLens[j] = Int(FDNReverb.diffMs[j] * 0.001 * sr)
            dLensR[j] = Int(FDNReverb.diffMs[j] * 1.13 * 0.001 * sr)
        }
    }

    /// scale: room size (1 ≈ a large hall); decay: seconds to −60 dB.
    func configure(scale: Double, decay: Double, damping: Double, diffusion: Double, modulation: Double, lowCut: Double, sr: Double) {
        let k = (scale, decay, damping, diffusion, modulation, lowCut)
        if k == key { return }
        key = k
        let maxLen = Double(lines[0].size) - 0.004 * sr - 4
        for i in 0..<8 {
            lens[i] = min(FDNReverb.baseMs[i] * max(scale, 0.05) * 0.001 * sr, maxLen)
            gains[i] = pow(10, -3 * lens[i] / (max(decay, 0.05) * sr))
        }
        damp = clampD(damping, 0, 1) * 0.7
        self.diffusion = clampD(diffusion, 0, 1) * 0.72
        modDepth = clampD(modulation, 0, 1) * 0.0012 * sr
        hpL.set(.highpass, freq: max(lowCut, 10), q: 0.7, sr: sr); hpR = hpL
    }

    @inline(__always) private func allpass(_ d: DelayLine, _ input: Double, _ len: Int) -> Double {
        var r = d.w - len
        if r < 0 { r += d.size }
        let delayed = Double(d.buf[r])
        let v = input + delayed * diffusion
        d.write(Float(v))
        return delayed - v * diffusion
    }

    /// Replaces L/R with the wet signal.
    func process(_ L: Buf, _ R: Buf, _ n: Int) {
        let norm = 1 / sqrt(8.0)
        let a = 1 - damp
        for s in 0..<n {
            var il = Double(L[s]), ir = Double(R[s])
            for j in 0..<4 {
                il = allpass(diffL[j], il, dLens[j])
                ir = allpass(diffR[j], ir, dLensR[j])
            }
            // Read the lines (modulated), damp them.
            for i in 0..<8 {
                var len = lens[i]
                if modDepth > 0 {
                    lfo[i] += FDNReverb.lfoRates[i] / sr
                    if lfo[i] >= 1 { lfo[i] -= 1 }
                    len += modDepth * (1 + sin(2 * Double.pi * lfo[i]))
                }
                let y = Double(lines[i].read(len))
                lp[i] += a * (y - lp[i])
                x[i] = lp[i] * gains[i]
            }
            // Fast Walsh-Hadamard transform.
            var h = 1
            while h < 8 {
                var i = 0
                while i < 8 {
                    for j in i..<(i + h) {
                        let u = x[j], v = x[j + h]
                        x[j] = u + v; x[j + h] = u - v
                    }
                    i += h * 2
                }
                h *= 2
            }
            var outL = 0.0, outR = 0.0
            for i in 0..<8 {
                let fbv = x[i] * norm + (i % 2 == 0 ? il : ir)
                lines[i].write(Float(fbv))
            }
            outL = lp[0] - lp[2] + lp[4] - lp[6] + 0.5 * (lp[1] - lp[5])
            outR = lp[1] - lp[3] + lp[5] - lp[7] + 0.5 * (lp[2] - lp[6])
            L[s] = Float(hpL.process(outL * 0.6))
            R[s] = Float(hpR.process(outR * 0.6))
        }
    }
}

// MARK: Hall

/// Lush hall/plate reverb on the FDN: predelay, long modulated tails.
final class HallFX: EffectProcessor {
    let sr: Double
    let fdn: FDNReverb
    let pre: DelayLine, preR: DelayLine
    var predelay = 0.0, mix = 0.3, width = 1.0
    let wetL = UnsafeMutablePointer<Float>.allocate(capacity: kBlock)
    let wetR = UnsafeMutablePointer<Float>.allocate(capacity: kBlock)

    init(sr: Double) {
        self.sr = sr
        fdn = FDNReverb(sr: sr, maxScale: 2)
        pre = DelayLine(maxSamples: Int(0.21 * sr)); preR = DelayLine(maxSamples: Int(0.21 * sr))
    }
    deinit { wetL.deallocate(); wetR.deallocate() }

    func update(_ s: EffectSlot, ctx: RenderContext) {
        fdn.configure(scale: 0.3 + 1.7 * s.value("size"), decay: s.value("decay"), damping: s.value("damping"),
                      diffusion: s.value("diffusion"), modulation: s.value("modulation"), lowCut: s.value("lowcut"), sr: sr)
        predelay = s.value("predelay") * 0.001 * sr
        mix = s.value("mix"); width = s.value("width")
    }

    func process(_ l: Buf, _ r: Buf, _ n: Int) {
        for i in 0..<n {
            pre.write(l[i]); preR.write(r[i])
            wetL[i] = predelay > 1 ? pre.read(predelay) : l[i]
            wetR[i] = predelay > 1 ? preR.read(predelay) : r[i]
        }
        fdn.process(wetL, wetR, n)
        let m = Float(mix), w = Float(width)
        for i in 0..<n {
            let mid = (wetL[i] + wetR[i]) * 0.5, side = (wetL[i] - wetR[i]) * 0.5 * w
            l[i] = l[i] * (1 - m) + (mid + side) * m
            r[i] = r[i] * (1 - m) + (mid - side) * m
        }
    }
}

// MARK: Ensemble

/// String-machine ensemble: three bucket-brigade delays swept by a slow LFO 120° apart plus a
/// faster shimmer, mixed differently to each side (the Solina/Juno chorus that makes pads lush).
final class EnsembleFX: EffectProcessor {
    let sr: Double
    let d: DelayLine
    var slow = 0.0, fast = 0.0
    var rate = 0.6, depth = 0.6, shimmer = 0.4, mix = 0.6
    var lpL = OnePole(), lpR = OnePole()

    init(sr: Double) {
        self.sr = sr
        d = DelayLine(maxSamples: Int(sr * 0.03))
        lpL.setCutoff(9000, sr: sr); lpR.a = lpL.a
    }

    func update(_ s: EffectSlot, ctx: RenderContext) {
        rate = s.value("rate"); depth = s.value("depth"); shimmer = s.value("shimmer"); mix = s.value("mix")
    }

    func process(_ l: Buf, _ r: Buf, _ n: Int) {
        let base = 0.0065 * sr
        let sd = depth * 0.0035 * sr, fd = shimmer * 0.0004 * sr
        let m = Float(mix)
        let third = 2 * Double.pi / 3
        for i in 0..<n {
            d.write((l[i] + r[i]) * 0.5)
            let ps = 2 * Double.pi * slow, pf = 2 * Double.pi * fast
            var taps = (0.0, 0.0, 0.0)
            taps.0 = Double(d.read(base + sd * (1 + sin(ps)) * 0.5 + fd * sin(pf)))
            taps.1 = Double(d.read(base + sd * (1 + sin(ps + third)) * 0.5 + fd * sin(pf + third)))
            taps.2 = Double(d.read(base + sd * (1 + sin(ps + 2 * third)) * 0.5 + fd * sin(pf + 2 * third)))
            slow += rate / sr; if slow >= 1 { slow -= 1 }
            fast += rate * 10.5 / sr; if fast >= 1 { fast -= 1 }
            let wl = lpL.process(taps.0 + 0.6 * taps.1 - 0.2 * taps.2)
            let wr = lpR.process(taps.2 + 0.6 * taps.1 - 0.2 * taps.0)
            l[i] = l[i] * (1 - m * 0.6) + Float(wl * 0.75) * m
            r[i] = r[i] * (1 - m * 0.6) + Float(wr * 0.75) * m
        }
    }
}
