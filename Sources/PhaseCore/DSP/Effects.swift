import Foundation

protocol EffectProcessor: AnyObject {
    func update(_ slot: EffectSlot, ctx: RenderContext)
    func process(_ l: Buf, _ r: Buf, _ n: Int)
}

func makeEffect(_ kind: EffectKind, sr: Double) -> EffectProcessor {
    switch kind {
    case .drive: return DriveFX()
    case .bitcrush: return BitcrushFX()
    case .chorus: return ChorusFX(sr: sr)
    case .phaser: return PhaserFX(sr: sr)
    case .delay: return DelayFX(sr: sr)
    case .reverb: return ReverbFX(sr: sr)
    case .eq: return EQFX()
    case .compressor: return CompressorFX(sr: sr)
    case .limiter: return LimiterFX(sr: sr)
    case .width: return WidthFX(sr: sr)
    case .plugin: return PluginFX()
    case .autofilter: return AutoFilterFX(sr: sr)
    case .parametric: return ParametricEQFX(sr: sr)
    case .multiband: return MultibandFX(sr: sr)
    case .glue: return GlueFX(sr: sr)
    case .deesser: return DeesserFX(sr: sr)
    case .tape: return TapeFX(sr: sr)
    case .exciter: return ExciterFX(sr: sr)
    case .transient: return TransientFX(sr: sr)
    case .gate: return GateFX(sr: sr)
    case .clipper: return ClipperFX(sr: sr)
    case .utility: return UtilityFX(sr: sr)
    case .glitch: return GlitchFX(sr: sr)
    case .hall: return HallFX(sr: sr)
    case .ensemble: return EnsembleFX(sr: sr)
    case .native: return NativeFX()
    }
}

/// Fixed-size circular delay buffer with fractional reads.
final class DelayLine {
    let size: Int
    let buf: UnsafeMutablePointer<Float>
    var w = 0

    init(maxSamples: Int) {
        size = max(maxSamples, 4)
        buf = .allocate(capacity: size)
        buf.initialize(repeating: 0, count: size)
    }
    deinit { buf.deallocate() }

    @inline(__always) func write(_ x: Float) {
        buf[w] = x
        w += 1
        if w >= size { w = 0 }
    }

    /// Read `delay` samples behind the most recent write.
    @inline(__always) func read(_ delay: Double) -> Float {
        var p = Double(w - 1) - delay
        while p < 0 { p += Double(size) }
        let i = Int(p), f = Float(p - Double(i))
        let a = buf[i % size], b = buf[(i + 1) % size]
        return a + (b - a) * f
    }
}

// MARK: Drive

final class DriveFX: EffectProcessor {
    var pre = 1.0, norm = 1.0, out = 1.0, mix = 1.0
    var tone = OnePole(), toneR = OnePole()

    func update(_ s: EffectSlot, ctx: RenderContext) {
        pre = 1 + s.value("drive") * 30
        norm = 1 / tanh(pre)
        out = dbToGain(s.value("level"))
        mix = s.value("mix")
        let fc = 800 * pow(22, s.value("tone"))
        tone.setCutoff(fc, sr: ctx.sampleRate); toneR.a = tone.a
    }

    func process(_ l: Buf, _ r: Buf, _ n: Int) {
        for i in 0..<n {
            let dl = Double(l[i]), dr = Double(r[i])
            let yl = tone.process(tanh(dl * pre) * norm) * out
            let yr = toneR.process(tanh(dr * pre) * norm) * out
            l[i] = Float(dl + (yl - dl) * mix); r[i] = Float(dr + (yr - dr) * mix)
        }
    }
}

// MARK: Bitcrush

final class BitcrushFX: EffectProcessor {
    var levels = 128.0, hold = 4, mix = 1.0
    var counter = 0
    var heldL: Float = 0, heldR: Float = 0

    func update(_ s: EffectSlot, ctx: RenderContext) {
        levels = pow(2, s.value("bits") - 1)
        hold = max(1, Int(s.value("downsample").rounded()))
        mix = s.value("mix")
    }

    func process(_ l: Buf, _ r: Buf, _ n: Int) {
        let m = Float(mix), q = Float(levels)
        for i in 0..<n {
            if counter == 0 {
                heldL = (l[i] * q).rounded() / q
                heldR = (r[i] * q).rounded() / q
            }
            counter += 1
            if counter >= hold { counter = 0 }
            l[i] += (heldL - l[i]) * m
            r[i] += (heldR - r[i]) * m
        }
    }
}

// MARK: Chorus

final class ChorusFX: EffectProcessor {
    let sr: Double
    let dl: DelayLine, dr: DelayLine
    var phase = 0.0, rate = 0.6, depth = 0.5, mix = 0.5

    init(sr: Double) {
        self.sr = sr
        dl = DelayLine(maxSamples: Int(sr * 0.05)); dr = DelayLine(maxSamples: Int(sr * 0.05))
    }

    func update(_ s: EffectSlot, ctx: RenderContext) {
        rate = s.value("rate"); depth = s.value("depth"); mix = s.value("mix")
    }

    func process(_ l: Buf, _ r: Buf, _ n: Int) {
        let base = 0.012 * sr, dep = depth * 0.006 * sr
        let m = Float(mix)
        for i in 0..<n {
            let ml = base + dep * (0.5 + 0.5 * sin(2 * .pi * phase))
            let mr = base + dep * (0.5 + 0.5 * cos(2 * .pi * phase))
            phase += rate / sr
            if phase >= 1 { phase -= 1 }
            dl.write(l[i]); dr.write(r[i])
            let wl = dl.read(ml), wr = dr.read(mr)
            l[i] = l[i] * (1 - m * 0.5) + wl * m
            r[i] = r[i] * (1 - m * 0.5) + wr * m
        }
    }
}

// MARK: Phaser

final class PhaserFX: EffectProcessor {
    let sr: Double
    var zl = [Double](repeating: 0, count: 6), zr = [Double](repeating: 0, count: 6)
    var phase = 0.0, rate = 0.3, depth = 0.7, feedback = 0.5, mix = 0.5
    var fbl = 0.0, fbr = 0.0

    init(sr: Double) { self.sr = sr }

    func update(_ s: EffectSlot, ctx: RenderContext) {
        rate = s.value("rate"); depth = s.value("depth"); feedback = s.value("feedback"); mix = s.value("mix")
    }

    @inline(__always) private func coef(_ lfo: Double) -> Double {
        let fc = 200 * pow(20, (0.5 + 0.5 * lfo) * depth)
        let t = tan(Double.pi * min(fc, sr * 0.45) / sr)
        return (t - 1) / (t + 1)
    }

    func process(_ l: Buf, _ r: Buf, _ n: Int) {
        let al = coef(sin(2 * .pi * phase)), ar = coef(sin(2 * .pi * (phase + 0.25)))
        phase += rate * Double(n) / sr
        if phase >= 1 { phase -= 1 }
        for i in 0..<n {
            var xl = Double(l[i]) + fbl * feedback
            var xr = Double(r[i]) + fbr * feedback
            for k in 0..<6 {
                let yl = al * xl + zl[k]; zl[k] = xl - al * yl; xl = yl
                let yr = ar * xr + zr[k]; zr[k] = xr - ar * yr; xr = yr
            }
            fbl = xl; fbr = xr
            l[i] = Float(Double(l[i]) * (1 - mix * 0.5) + xl * mix)
            r[i] = Float(Double(r[i]) * (1 - mix * 0.5) + xr * mix)
        }
    }
}

// MARK: Delay

final class DelayFX: EffectProcessor {
    let sr: Double
    let dl: DelayLine, dr: DelayLine
    var target = 0.0, current = -1.0
    var feedback = 0.4, mix = 0.3, pingpong = true
    var lpL = OnePole(), lpR = OnePole()

    init(sr: Double) {
        self.sr = sr
        dl = DelayLine(maxSamples: Int(sr * 4.1)); dr = DelayLine(maxSamples: Int(sr * 4.1))
    }

    func update(_ s: EffectSlot, ctx: RenderContext) {
        target = min(s.value("time") * 60 / max(ctx.tempo, 1), 4.0) * sr
        if current < 0 { current = target }
        feedback = s.value("feedback"); mix = s.value("mix"); pingpong = s.value("pingpong") >= 0.5
        lpL.setCutoff(1000 * pow(16, s.value("tone")), sr: sr); lpR.a = lpL.a
    }

    func process(_ l: Buf, _ r: Buf, _ n: Int) {
        let m = Float(mix)
        for i in 0..<n {
            current += (target - current) * 0.0005
            let wl = dl.read(current), wr = dr.read(current)
            let fl = Float(lpL.process(Double(wl))) * Float(feedback)
            let fr = Float(lpR.process(Double(wr))) * Float(feedback)
            if pingpong {
                dl.write((l[i] + r[i]) * 0.5 + fr)
                dr.write(fl)
            } else {
                dl.write(l[i] + fl)
                dr.write(r[i] + fr)
            }
            l[i] += wl * m
            r[i] += wr * m
        }
    }
}

// MARK: Reverb (Freeverb)

final class ReverbFX: EffectProcessor {
    final class Comb {
        let d: DelayLine
        var store: Float = 0
        init(_ n: Int) { d = DelayLine(maxSamples: n) }
        @inline(__always) func process(_ x: Float, fb: Float, damp: Float) -> Float {
            let out = d.buf[d.w]
            store = out * (1 - damp) + store * damp
            d.buf[d.w] = x + store * fb
            d.w += 1
            if d.w >= d.size { d.w = 0 }
            return out
        }
    }
    final class Allpass {
        let d: DelayLine
        init(_ n: Int) { d = DelayLine(maxSamples: n) }
        @inline(__always) func process(_ x: Float) -> Float {
            let bo = d.buf[d.w]
            d.buf[d.w] = x + bo * 0.5
            d.w += 1
            if d.w >= d.size { d.w = 0 }
            return bo - x
        }
    }

    var combsL: [Comb] = [], combsR: [Comb] = []
    var apL: [Allpass] = [], apR: [Allpass] = []
    var fb: Float = 0.84, damp: Float = 0.2, wet1: Float = 1, wet2: Float = 0, mix: Float = 0.3

    init(sr: Double) {
        let scale = sr / 44100
        let combT = [1116, 1188, 1277, 1356, 1422, 1491, 1557, 1617]
        let apT = [556, 441, 341, 225]
        combsL = combT.map { Comb(Int(Double($0) * scale)) }
        combsR = combT.map { Comb(Int(Double($0 + 23) * scale)) }
        apL = apT.map { Allpass(Int(Double($0) * scale)) }
        apR = apT.map { Allpass(Int(Double($0 + 23) * scale)) }
    }

    func update(_ s: EffectSlot, ctx: RenderContext) {
        fb = Float(0.7 + s.value("size") * 0.28)
        damp = Float(s.value("damping") * 0.4)
        let width = Float(s.value("width"))
        wet1 = width / 2 + 0.5; wet2 = (1 - width) / 2
        mix = Float(s.value("mix"))
    }

    func process(_ l: Buf, _ r: Buf, _ n: Int) {
        for i in 0..<n {
            let input = (l[i] + r[i]) * 0.015
            var ol: Float = 0, or: Float = 0
            for c in combsL { ol += c.process(input, fb: fb, damp: damp) }
            for c in combsR { or += c.process(input, fb: fb, damp: damp) }
            for a in apL { ol = a.process(ol) }
            for a in apR { or = a.process(or) }
            let wl = ol * wet1 + or * wet2, wr = or * wet1 + ol * wet2
            l[i] = l[i] * (1 - mix) + wl * mix * 3
            r[i] = r[i] * (1 - mix) + wr * mix * 3
        }
    }
}

// MARK: EQ

final class EQFX: EffectProcessor {
    var bands = [Biquad](repeating: Biquad(), count: 6)
    var active = [false, false, false]

    func update(_ s: EffectSlot, ctx: RenderContext) {
        let sr = ctx.sampleRate
        let low = s.value("low"), mid = s.value("mid"), high = s.value("high")
        for ch in 0..<2 {
            bands[ch * 3].set(.lowShelf, freq: 120, q: 0.7, gainDb: low, sr: sr)
            bands[ch * 3 + 1].set(.peak, freq: s.value("midFreq"), q: 0.9, gainDb: mid, sr: sr)
            bands[ch * 3 + 2].set(.highShelf, freq: 6000, q: 0.7, gainDb: high, sr: sr)
        }
        active = [abs(low) > 0.01, abs(mid) > 0.01, abs(high) > 0.01]
    }

    func process(_ l: Buf, _ r: Buf, _ n: Int) {
        for b in 0..<3 where active[b] {
            for i in 0..<n {
                l[i] = Float(bands[b].process(Double(l[i])))
                r[i] = Float(bands[3 + b].process(Double(r[i])))
            }
        }
    }
}

// MARK: Compressor

final class CompressorFX: EffectProcessor {
    let sr: Double
    var env = 0.0
    var threshold = -18.0, ratio = 4.0, attack = 0.0, release = 0.0, makeup = 1.0

    init(sr: Double) { self.sr = sr }

    func update(_ s: EffectSlot, ctx: RenderContext) {
        threshold = s.value("threshold"); ratio = s.value("ratio")
        attack = exp(-1 / (s.value("attack") * 0.001 * sr))
        release = exp(-1 / (s.value("release") * 0.001 * sr))
        makeup = dbToGain(s.value("makeup"))
    }

    func process(_ l: Buf, _ r: Buf, _ n: Int) {
        for i in 0..<n {
            let peak = Double(max(abs(l[i]), abs(r[i])))
            let c = peak > env ? attack : release
            env = peak + (env - peak) * c
            let db = gainToDb(env)
            let over = db - threshold
            let gr = over > 0 ? over * (1 - 1 / ratio) : 0
            let g = Float(dbToGain(-gr) * makeup)
            l[i] *= g; r[i] *= g
        }
    }
}

// MARK: Auto filter

final class AutoFilterFX: EffectProcessor {
    let sr: Double
    var fl = FilterState(), fr = FilterState()
    var phase = 0.0, rate = 0.5, depth = 0.5, cutoff = 1200.0, resonance = 0.4, mix = 1.0
    var type = FilterType.lowpass12

    init(sr: Double) { self.sr = sr }

    func update(_ s: EffectSlot, ctx: RenderContext) {
        let mode = Int(s.value("mode").rounded())
        type = mode == 1 ? .highpass12 : (mode == 2 ? .bandpass : .lowpass12)
        rate = s.value("rate"); depth = s.value("depth"); cutoff = s.value("cutoff")
        resonance = s.value("resonance"); mix = s.value("mix")
    }

    func process(_ l: Buf, _ r: Buf, _ n: Int) {
        let lfo = sin(2 * .pi * phase)
        phase += rate * Double(n) / sr
        if phase >= 1 { phase -= floor(phase) }
        let c = FilterCoeffs(type: type, cutoff: cutoff * pow(2, lfo * depth * 4), resonance: resonance, drive: 0, sr: sr)
        for i in 0..<n {
            let dl = Double(l[i]), dr = Double(r[i])
            l[i] = Float(dl + (fl.process(dl, c) - dl) * mix)
            r[i] = Float(dr + (fr.process(dr, c) - dr) * mix)
        }
    }
}
