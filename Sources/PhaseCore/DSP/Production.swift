import Foundation

// Mixing and mastering processors: surgical EQ, multiband and bus compression, de-essing,
// saturation, transient shaping, gating, clipping and a utility strip, plus export dither. Each one works on a
// track chain or the master bus.

@inline(__always) private func coef(_ ms: Double, _ sr: Double) -> Double { exp(-1 / (max(ms, 0.01) * 0.001 * sr)) }

/// Gain reduction (dB, positive) of a soft-knee compressor curve for a level of `db`.
@inline(__always) func compressorReduction(_ db: Double, threshold: Double, ratio: Double, knee: Double) -> Double {
    let over = db - threshold
    let slope = 1 - 1 / max(ratio, 1)
    if knee > 0, abs(over) <= knee / 2 {
        let t = over + knee / 2
        return slope * t * t / (2 * knee)
    }
    return over > 0 ? over * slope : 0
}

/// 4× oversampling for nonlinear stages, so the harmonics they make above the base Nyquist are
/// filtered out instead of folding back as aliasing. 8th-order Butterworth up and down.
struct Oversampler {
    private var up = [Biquad](repeating: Biquad(), count: 4)
    private var down = [Biquad](repeating: Biquad(), count: 4)

    init(sr: Double) {
        for (i, q) in [0.50980, 0.60134, 0.89998, 2.56292].enumerated() {
            up[i].set(.lowpass, freq: 0.42 * sr, q: q, sr: sr * 4)
            down[i] = up[i]
        }
    }

    @inline(__always) mutating func run(_ x: Double, _ f: (Double) -> Double) -> Double {
        var y = 0.0
        for k in 0..<4 {
            var u = k == 0 ? x * 4 : 0
            for b in 0..<4 { u = up[b].process(u) }
            var v = f(u)
            for b in 0..<4 { v = down[b].process(v) }
            y = v
        }
        return y
    }
}

/// Linkwitz-Riley 24 dB/oct filter: two cascaded Butterworth sections. A low-pass and high-pass
/// pair at the same frequency sum back to flat.
struct LR4 {
    var a = Biquad(), b = Biquad()
    mutating func set(_ kind: Biquad.Kind, _ freq: Double, sr: Double) {
        a.set(kind, freq: freq, q: 0.70710678, sr: sr)
        b.set(kind, freq: freq, q: 0.70710678, sr: sr)
    }
    @inline(__always) mutating func process(_ x: Double) -> Double { b.process(a.process(x)) }
}

// MARK: Parametric EQ

/// Six-band parametric EQ: 24 dB/oct low cut, low shelf, two bell bands, high shelf and 24 dB/oct
/// high cut. Runs on both channels, or on only the mid or the side signal.
final class ParametricEQFX: EffectProcessor {
    let sr: Double
    /// Per channel: low cut ×2, low shelf, bell 1, bell 2, high shelf, high cut ×2.
    private var f = [Biquad](repeating: Biquad(), count: 16)
    private var on = [Bool](repeating: false, count: 8)
    private var mode = 0

    init(sr: Double) { self.sr = sr }

    func update(_ s: EffectSlot, ctx: RenderContext) {
        let lowCut = s.value("lowCut"), highCut = s.value("highCut")
        for c in 0..<2 {
            let o = c * 8
            f[o].set(.highpass, freq: max(lowCut, 10), q: 0.5412, sr: sr)
            f[o + 1].set(.highpass, freq: max(lowCut, 10), q: 1.3066, sr: sr)
            f[o + 2].set(.lowShelf, freq: s.value("lowFreq"), q: 0.7, gainDb: s.value("lowGain"), sr: sr)
            f[o + 3].set(.peak, freq: s.value("bell1Freq"), q: s.value("bell1Q"), gainDb: s.value("bell1Gain"), sr: sr)
            f[o + 4].set(.peak, freq: s.value("bell2Freq"), q: s.value("bell2Q"), gainDb: s.value("bell2Gain"), sr: sr)
            f[o + 5].set(.highShelf, freq: s.value("highFreq"), q: 0.7, gainDb: s.value("highGain"), sr: sr)
            f[o + 6].set(.lowpass, freq: highCut, q: 0.5412, sr: sr)
            f[o + 7].set(.lowpass, freq: highCut, q: 1.3066, sr: sr)
        }
        let cutOn = lowCut >= 10, hiOn = highCut < min(20000, sr * 0.45)
        on = [cutOn, cutOn, abs(s.value("lowGain")) > 0.01, abs(s.value("bell1Gain")) > 0.01, abs(s.value("bell2Gain")) > 0.01,
              abs(s.value("highGain")) > 0.01, hiOn, hiOn]
        mode = Int(s.value("mode").rounded())
    }

    @inline(__always) private func run(_ x: Double, _ c: Int) -> Double {
        var y = x
        for k in 0..<8 where on[k] { y = f[c * 8 + k].process(y) }
        return y
    }

    func process(_ l: Buf, _ r: Buf, _ n: Int) {
        guard on.contains(true) else { return }
        for i in 0..<n {
            let dl = Double(l[i]), dr = Double(r[i])
            switch mode {
            case 1, 2:
                var m = (dl + dr) * 0.5, s = (dl - dr) * 0.5
                if mode == 1 { m = run(m, 0) } else { s = run(s, 0) }
                l[i] = Float(m + s); r[i] = Float(m - s)
            default:
                l[i] = Float(run(dl, 0)); r[i] = Float(run(dr, 1))
            }
        }
    }
}

// MARK: Multiband compressor

/// Three-band compressor on Linkwitz-Riley crossovers (the bands sum back flat when nothing is
/// compressing). Each band has its own threshold and output gain; ratio and timing are shared.
final class MultibandFX: EffectProcessor {
    struct Splitter {
        var lp1 = LR4(), hp1 = LR4(), lp2 = LR4(), hp2 = LR4()
        /// Low band through the second crossover's all-pass, so it stays in phase with the others.
        var apL = LR4(), apH = LR4()

        mutating func set(_ f1: Double, _ f2: Double, sr: Double) {
            lp1.set(.lowpass, f1, sr: sr); hp1.set(.highpass, f1, sr: sr)
            lp2.set(.lowpass, f2, sr: sr); hp2.set(.highpass, f2, sr: sr)
            apL.set(.lowpass, f2, sr: sr); apH.set(.highpass, f2, sr: sr)
        }

        @inline(__always) mutating func split(_ x: Double) -> (Double, Double, Double) {
            let lo = lp1.process(x), rest = hp1.process(x)
            return (apL.process(lo) + apH.process(lo), lp2.process(rest), hp2.process(rest))
        }
    }

    let sr: Double
    private var sl = Splitter(), sr2 = Splitter()
    private var env = [0.0, 0.0, 0.0]
    private var threshold = [-20.0, -20.0, -20.0], gain = [1.0, 1.0, 1.0]
    private var ratio = 3.0, attack = 0.0, release = 0.0
    /// Deepest reduction per band since last read (dB), for meters.
    var reduction = [0.0, 0.0, 0.0]

    init(sr: Double) { self.sr = sr }

    func update(_ s: EffectSlot, ctx: RenderContext) {
        let f1 = s.value("lowFreq"), f2 = max(s.value("highFreq"), f1 * 1.5)
        sl.set(f1, f2, sr: sr); sr2.set(f1, f2, sr: sr)
        threshold = [s.value("lowThresh"), s.value("midThresh"), s.value("highThresh")]
        gain = [dbToGain(s.value("lowGain")), dbToGain(s.value("midGain")), dbToGain(s.value("highGain"))]
        ratio = s.value("ratio")
        attack = coef(s.value("attack"), sr); release = coef(s.value("release"), sr)
    }

    /// Gain for band `k` from its stereo-linked level.
    @inline(__always) private func bandGain(_ k: Int, _ a: Double, _ b: Double) -> Double {
        let peak = max(abs(a), abs(b))
        env[k] = peak + (env[k] - peak) * (peak > env[k] ? attack : release)
        let gr = compressorReduction(gainToDb(env[k]), threshold: threshold[k], ratio: ratio, knee: 6)
        reduction[k] = max(reduction[k], gr)
        return dbToGain(-gr) * gain[k]
    }

    func process(_ l: Buf, _ r: Buf, _ n: Int) {
        for i in 0..<n {
            let a = sl.split(Double(l[i])), b = sr2.split(Double(r[i]))
            let g0 = bandGain(0, a.0, b.0), g1 = bandGain(1, a.1, b.1), g2 = bandGain(2, a.2, b.2)
            l[i] = Float(a.0 * g0 + a.1 * g1 + a.2 * g2)
            r[i] = Float(b.0 * g0 + b.1 * g1 + b.2 * g2)
        }
    }
}

// MARK: Glue (bus) compressor

/// Bus compressor for gluing a mix or a group: soft knee, smooth log-domain release, a high-passed
/// sidechain so the low end doesn't pump it, and a dry/wet mix for parallel compression.
final class GlueFX: EffectProcessor {
    let sr: Double
    private var scL = Biquad(), scR = Biquad()
    private var state = 0.0
    private var threshold = -18.0, ratio = 2.0, knee = 6.0, attack = 0.0, release = 0.0, makeup = 1.0, mix = 1.0
    var reduction = 0.0

    init(sr: Double) { self.sr = sr }

    func update(_ s: EffectSlot, ctx: RenderContext) {
        threshold = s.value("threshold"); ratio = s.value("ratio"); knee = s.value("knee")
        attack = coef(s.value("attack"), sr); release = coef(s.value("release"), sr)
        makeup = dbToGain(s.value("makeup")); mix = s.value("mix")
        let hp = s.value("sidechainHP")
        scL.set(.highpass, freq: hp, q: 0.707, sr: sr); scR.set(.highpass, freq: hp, q: 0.707, sr: sr)
    }

    func process(_ l: Buf, _ r: Buf, _ n: Int) {
        for i in 0..<n {
            let dl = Double(l[i]), dr = Double(r[i])
            let d = max(abs(scL.process(dl)), abs(scR.process(dr)))
            let gr = compressorReduction(gainToDb(d), threshold: threshold, ratio: ratio, knee: knee)
            state = gr + (state - gr) * (gr > state ? attack : release)
            reduction = max(reduction, state)
            let g = dbToGain(-state) * makeup
            let wet = g * mix + (1 - mix)
            l[i] = Float(dl * wet); r[i] = Float(dr * wet)
        }
    }
}

// MARK: De-esser

/// Turns down sibilance: the band above `freq` is watched, and when it goes over the threshold a
/// high shelf at that frequency dips by the overshoot (up to `range`). Flat when it isn't working.
final class DeesserFX: EffectProcessor {
    let sr: Double
    private var hl = Biquad(), hr = Biquad()
    private var shelfL = Biquad(), shelfR = Biquad()
    private var env = 0.0, attack = 0.0, release = 0.0
    private var freq = 6000.0, threshold = -24.0, range = 8.0, listen = false, applied = 0.0
    var reduction = 0.0

    init(sr: Double) {
        self.sr = sr
        attack = coef(1, sr); release = coef(60, sr)
    }

    func update(_ s: EffectSlot, ctx: RenderContext) {
        freq = s.value("freq")
        hl.set(.highpass, freq: freq, q: 0.707, sr: sr); hr.set(.highpass, freq: freq, q: 0.707, sr: sr)
        threshold = s.value("threshold"); range = s.value("range"); listen = s.value("listen") >= 0.5
        applied = -1 // re-set the shelf on the next block
    }

    func process(_ l: Buf, _ r: Buf, _ n: Int) {
        // Detect over the block, then set the shelf for it (blocks are 32 frames, under 1 ms).
        for i in 0..<n {
            let al = hl.process(Double(l[i])), ar = hr.process(Double(r[i]))
            let peak = max(abs(al), abs(ar))
            env = peak + (env - peak) * (peak > env ? attack : release)
            if listen { l[i] = Float(al); r[i] = Float(ar) }
        }
        if listen { return }
        let over = gainToDb(env) - threshold
        let gr = over > 0 ? min(range, over * 0.8) : 0
        reduction = max(reduction, gr)
        if abs(gr - applied) > 0.05 {
            shelfL.set(.highShelf, freq: freq * 0.85, q: 0.7, gainDb: -gr, sr: sr)
            shelfR.set(.highShelf, freq: freq * 0.85, q: 0.7, gainDb: -gr, sr: sr)
            applied = gr
        }
        guard applied > 0.01 else { return }
        for i in 0..<n {
            l[i] = Float(shelfL.process(Double(l[i]))); r[i] = Float(shelfR.process(Double(r[i])))
        }
    }
}

// MARK: Tape

/// Tape-style saturation: soft asymmetric clipping (oversampled), a low "head bump" and a gentle
/// top-end roll-off. Quiet signals keep their level; peaks are rounded off.
final class TapeFX: EffectProcessor {
    let sr: Double
    private var os = [Oversampler]()
    private var bump = [Biquad(), Biquad()], roll = [Biquad(), Biquad()]
    private var drive = 2.0, bias = 0.2, biasOut = 0.0, norm = 1.0, out = 1.0, mix = 1.0, warm = false

    init(sr: Double) {
        self.sr = sr
        os = [Oversampler(sr: sr), Oversampler(sr: sr)]
    }

    func update(_ s: EffectSlot, ctx: RenderContext) {
        drive = dbToGain(s.value("drive"))
        bias = s.value("bias") * 0.5
        biasOut = tanh(bias)
        // Small-signal gain of the curve is drive × (1 − tanh²(bias)); divide it out.
        norm = 1 / (drive * (1 - biasOut * biasOut))
        out = dbToGain(s.value("output")); mix = s.value("mix")
        let w = s.value("warmth")
        warm = w > 0.01
        for c in 0..<2 {
            bump[c].set(.peak, freq: 90, q: 1, gainDb: w * 2.5, sr: sr)
            roll[c].set(.highShelf, freq: 9000, q: 0.7, gainDb: -w * 4, sr: sr)
        }
    }

    func process(_ l: Buf, _ r: Buf, _ n: Int) {
        let d = drive, b = bias, bo = biasOut, k = norm
        for i in 0..<n {
            for c in 0..<2 {
                let buf = c == 0 ? l : r
                let x = Double(buf[i])
                var y = os[c].run(x) { u in (tanh(u * d + b) - bo) * k }
                if warm { y = roll[c].process(bump[c].process(y)) }
                buf[i] = Float((x + (y - x) * mix) * out)
            }
        }
    }
}

// MARK: Exciter

/// Harmonic exciter: adds harmonics generated from the top of the spectrum (above `freq`) for
/// presence and air without simply boosting it.
final class ExciterFX: EffectProcessor {
    let sr: Double
    private var os = [Oversampler]()
    private var pre = [Biquad(), Biquad()], post = [Biquad(), Biquad()]
    private var k = 4.0, amount = 0.3

    init(sr: Double) {
        self.sr = sr
        os = [Oversampler(sr: sr), Oversampler(sr: sr)]
    }

    func update(_ s: EffectSlot, ctx: RenderContext) {
        let f = s.value("freq")
        for c in 0..<2 {
            pre[c].set(.highpass, freq: f, q: 0.707, sr: sr)
            post[c].set(.highpass, freq: f, q: 0.707, sr: sr)
        }
        k = 1 + s.value("drive") * 15
        amount = s.value("amount") * 4
    }

    func process(_ l: Buf, _ r: Buf, _ n: Int) {
        guard amount > 0 else { return }
        let k = k, off = tanh(0.3) / k
        for i in 0..<n {
            for c in 0..<2 {
                let buf = c == 0 ? l : r
                let x = Double(buf[i])
                let band = pre[c].process(x)
                // Only what the curve adds: the band minus its saturated copy (odd and, from the
                // offset, even harmonics).
                let h = os[c].run(band) { u in u - tanh(u * k + 0.3) / k + off }
                buf[i] = Float(x + post[c].process(h) * amount)
            }
        }
    }
}

// MARK: Transient shaper

/// Shapes the attack and sustain of sounds independent of level: positive attack makes hits
/// punchier, negative softens them; positive sustain brings up tails and room, negative tightens.
final class TransientFX: EffectProcessor {
    let sr: Double
    private var fast = 0.0, slow = 0.0, tight = 0.0
    private let fa: Double, fr: Double, sa: Double, tr: Double
    private var attackAmt = 0.0, sustainAmt = 0.0, out = 1.0

    init(sr: Double) {
        self.sr = sr
        fa = coef(0.5, sr); fr = coef(250, sr); sa = coef(30, sr); tr = coef(25, sr)
    }

    func update(_ s: EffectSlot, ctx: RenderContext) {
        attackAmt = s.value("attack") / 100; sustainAmt = s.value("sustain") / 100
        out = dbToGain(s.value("output"))
    }

    func process(_ l: Buf, _ r: Buf, _ n: Int) {
        for i in 0..<n {
            let x = Double(max(abs(l[i]), abs(r[i]))) + 1e-9
            // Fast attack / slow release follows the hit; slow attack lags it (so the gap is the
            // transient); fast release drops before the tail does (so that gap is the sustain).
            fast = x + (fast - x) * (x > fast ? fa : fr)
            slow = x + (slow - x) * (x > slow ? sa : fr)
            tight = x + (tight - x) * (x > tight ? fa : tr)
            let transient = max(0, gainToDb(fast) - gainToDb(slow))
            let sustain = max(0, gainToDb(fast) - gainToDb(tight))
            let db = clampD(attackAmt * transient + sustainAmt * sustain, -24, 24)
            let g = Float(dbToGain(db) * out)
            l[i] *= g; r[i] *= g
        }
    }
}

// MARK: Gate

/// Noise gate / expander: below the threshold the signal is turned down by `range` dB. Hold keeps
/// it open between hits, and 3 dB of hysteresis stops it chattering.
final class GateFX: EffectProcessor {
    let sr: Double
    private var env = 0.0, gain = 1.0, holdLeft = 0, open = false
    private var threshold = -50.0, floorGain = 0.01, attack = 0.0, release = 0.0, hold = 0
    private let detRelease: Double

    init(sr: Double) {
        self.sr = sr
        detRelease = coef(10, sr)
    }

    func update(_ s: EffectSlot, ctx: RenderContext) {
        threshold = s.value("threshold"); floorGain = dbToGain(-s.value("range"))
        attack = coef(s.value("attack"), sr); release = coef(s.value("release"), sr)
        hold = Int(s.value("hold") * 0.001 * sr)
    }

    func process(_ l: Buf, _ r: Buf, _ n: Int) {
        for i in 0..<n {
            let x = Double(max(abs(l[i]), abs(r[i])))
            env = x > env ? x : x + (env - x) * detRelease
            let db = gainToDb(env)
            if db > threshold { open = true; holdLeft = hold } else if db < threshold - 3 {
                if holdLeft > 0 { holdLeft -= 1 } else { open = false }
            }
            let target = open ? 1 : floorGain
            gain = target + (gain - target) * (target > gain ? attack : release)
            l[i] *= Float(gain); r[i] *= Float(gain)
        }
    }
}

// MARK: Clipper

/// Oversampled soft clipper: shaves the sharpest peaks (drum hits) before the limiter so it has
/// less to do. Softness rounds the corner; 0 is a hard clip.
final class ClipperFX: EffectProcessor {
    let sr: Double
    private var os = [Oversampler]()
    private var drive = 1.0, ceiling = 0.97, knee = 0.8
    var reduction = 0.0

    init(sr: Double) {
        self.sr = sr
        os = [Oversampler(sr: sr), Oversampler(sr: sr)]
    }

    func update(_ s: EffectSlot, ctx: RenderContext) {
        drive = dbToGain(s.value("gain"))
        ceiling = dbToGain(s.value("ceiling"))
        knee = ceiling * (1 - s.value("softness"))
    }

    func process(_ l: Buf, _ r: Buf, _ n: Int) {
        let c = ceiling, k = knee, span = max(c - k, 1e-6)
        for i in 0..<n {
            for ch in 0..<2 {
                let buf = ch == 0 ? l : r
                let x = Double(buf[i]) * drive
                let y = os[ch].run(x) { u in
                    let a = abs(u)
                    guard a > k else { return u }
                    let v = c - k < 1e-6 ? c : k + span * tanh((a - k) / span)
                    return u < 0 ? -v : v
                }
                let a = abs(x)
                if a > c { reduction = max(reduction, gainToDb(a / c)) }
                buf[i] = Float(y)
            }
        }
    }
}

// MARK: Dither

/// Dither for writing a lower bit depth: TPDF noise, noise-shaped toward frequencies the ear hears
/// least, then quantized to the target grid. Applied by the exporter after everything else.
struct Dither {
    private let step: Double
    private var rng = Rand(seed: 0xD17E_4A1B)
    /// Error history per channel for the shaping filter.
    private var err = [Double](repeating: 0, count: 10)
    /// Lipshitz et al. 5-tap minimally-audible noise-shaping filter.
    private static let h = [2.033, -2.165, 1.959, -1.590, 0.6149]

    init(bits: Int) { step = pow(2, -Double(bits - 1)) }

    mutating func process(_ buf: UnsafeMutablePointer<Float>, _ n: Int, channel c: Int) {
        let o = c * 5
        for i in 0..<n {
            var v = Double(buf[i])
            for k in 0..<5 { v -= Self.h[k] * err[o + k] }
            let d = (rng.unit() - rng.unit()) * step
            let y = clampD(((v + d) / step).rounded() * step, -1, 1 - step)
            for k in stride(from: 4, to: 0, by: -1) { err[o + k] = err[o + k - 1] }
            // Bounded, so a clipped stretch can't wind the filter up.
            err[o] = clampD(y - v, -4 * step, 4 * step)
            buf[i] = Float(y)
        }
    }
}

// MARK: Utility

/// Gain staging and fixes: trim, balance, polarity flip per side, mono fold and a DC filter.
final class UtilityFX: EffectProcessor {
    let sr: Double
    private var gl = 1.0, gr = 1.0, mono = false, dc = false
    private var dcL = (x: 0.0, y: 0.0), dcR = (x: 0.0, y: 0.0)
    private let dcPole: Double

    init(sr: Double) {
        self.sr = sr
        dcPole = exp(-2 * Double.pi * 5 / sr)
    }

    func update(_ s: EffectSlot, ctx: RenderContext) {
        let g = dbToGain(s.value("gain")), pan = s.value("balance")
        let invert = Int(s.value("invert").rounded())
        gl = g * min(1, 1 - pan) * (invert == 1 || invert == 3 ? -1 : 1)
        gr = g * min(1, 1 + pan) * (invert == 2 || invert == 3 ? -1 : 1)
        mono = s.value("mono") >= 0.5; dc = s.value("dcFilter") >= 0.5
    }

    func process(_ l: Buf, _ r: Buf, _ n: Int) {
        for i in 0..<n {
            var a = Double(l[i]), b = Double(r[i])
            if dc {
                let ya = a - dcL.x + dcPole * dcL.y; dcL = (a, ya); a = ya
                let yb = b - dcR.x + dcPole * dcR.y; dcR = (b, yb); b = yb
            }
            a *= gl; b *= gr
            if mono { let m = (a + b) * 0.5; a = m; b = m }
            l[i] = Float(a); r[i] = Float(b)
        }
    }
}
