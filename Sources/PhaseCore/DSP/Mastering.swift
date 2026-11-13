import Foundation

// MARK: Limiter

/// Lookahead brickwall limiter: input gain, then no sample past the ceiling. The gain it needs is
/// held over the lookahead window and smoothed with a box filter of the same length, so it is down
/// in full by the time the loud sample comes out of the delay (no overshoot, no clicks).
final class LimiterFX: EffectProcessor {
    let sr: Double
    let look: Int
    private var bufL: [Float], bufR: [Float]
    /// Gain each sample needs, for the min-hold.
    private var need: [Double]
    /// Released envelope, for the box filter.
    private var env: [Double]
    private var w = 0
    private var envSum: Double
    private var released = 1.0
    private var drive = 1.0, ceiling = 0.89, release = 0.0
    /// Deepest gain reduction since it was last read (dB, positive).
    var reduction = 0.0

    init(sr: Double) {
        self.sr = sr
        look = max(8, Int(0.0015 * sr))
        bufL = Array(repeating: 0, count: look)
        bufR = Array(repeating: 0, count: look)
        need = Array(repeating: 1, count: look)
        env = Array(repeating: 1, count: look)
        envSum = Double(look)
    }

    func update(_ s: EffectSlot, ctx: RenderContext) {
        drive = dbToGain(s.value("gain"))
        ceiling = dbToGain(s.value("ceiling"))
        release = exp(-1 / (max(s.value("release"), 1) * 0.001 * sr))
    }

    func process(_ l: Buf, _ r: Buf, _ n: Int) {
        let g = Float(drive)
        for i in 0..<n {
            let xl = l[i] * g, xr = r[i] * g
            let a = Double(max(abs(xl), abs(xr)))
            need[w] = a > ceiling ? ceiling / a : 1
            var held = 1.0
            for k in 0..<look { held = min(held, need[k]) }
            released = held < released ? held : held + (released - held) * release
            envSum += released - env[w]
            env[w] = released
            if w == 0 { envSum = env.reduce(0, +) } // keep the running sum from drifting
            let gain = envSum / Double(look)
            // The oldest sample in the delay line (lookahead - 1 behind) gets the smoothed gain.
            let out = (w + 1) % look
            l[i] = bufL[out] * Float(gain)
            r[i] = bufR[out] * Float(gain)
            bufL[w] = xl; bufR[w] = xr
            w = out
            reduction = max(reduction, -gainToDb(gain))
        }
    }
}

// MARK: Stereo width

/// Mid/side width: 0 is mono, 1 unchanged, 2 twice as wide. `monoBass` folds the side signal
/// below that frequency into the middle, so the low end stays centred.
final class WidthFX: EffectProcessor {
    let sr: Double
    private var width = 1.0
    private var bassCut = Biquad()
    private var monoBass = false

    init(sr: Double) { self.sr = sr }

    func update(_ s: EffectSlot, ctx: RenderContext) {
        width = s.value("width")
        let f = s.value("monoBass")
        monoBass = f >= 20
        if monoBass { bassCut.set(.highpass, freq: f, q: 0.707, sr: sr) }
    }

    func process(_ l: Buf, _ r: Buf, _ n: Int) {
        for i in 0..<n {
            let m = Double(l[i] + r[i]) * 0.5
            var s = Double(l[i] - r[i]) * 0.5
            if monoBass { s = bassCut.process(s) }
            s *= width
            l[i] = Float(m + s); r[i] = Float(m - s)
        }
    }
}

// MARK: Loudness

/// ITU-R BS.1770-4 / EBU R128 loudness: momentary (400 ms), short-term (3 s) and gated integrated
/// LUFS, plus true peak from 4× oversampling.
public final class LoudnessMeter {
    let sr: Double
    private var shelf = [Biquad(), Biquad()]
    private var hp = [Biquad(), Biquad()]
    /// Mean square per 100 ms step, the last 30 (3 s).
    private var steps = [Double](repeating: 0, count: 30)
    private var stepCount = 0
    private var acc = 0.0, accN = 0
    private let stepLen: Int
    /// Mean square of every 400 ms block (75% overlap) since the reset, for the integrated value.
    private var blocks: [Double] = []
    /// Last 12 samples per channel, written twice (at i and i + 12) so a window is always contiguous.
    private let hist = UnsafeMutablePointer<Float>.allocate(capacity: 48)
    private let phaseTaps = UnsafeMutablePointer<Float>.allocate(capacity: 48)
    private var hw = 0
    /// Samples left to interpolate after a loud one entered the window.
    private var hot = 0
    private var tp = 0.0
    private static let taps: [[Float]] = {
        // 4-phase windowed-sinc interpolator, 12 taps per phase.
        (0..<4).map { phase in
            (0..<12).map { k in
                let t = Double(k - 6) + 1 - Double(phase) / 4
                let x = Double.pi * t
                let sinc = abs(t) < 1e-9 ? 1 : sin(x) / x
                let win = 0.5 + 0.5 * cos(Double.pi * t / 6.5)
                return Float(sinc * win)
            }
        }
    }()

    public init(sampleRate: Double) {
        sr = sampleRate
        stepLen = max(1, Int(sampleRate * 0.1))
        // The K-weighting filters of BS.1770, designed for any sample rate (they match the
        // standard's published 48 kHz coefficients).
        var k = tan(Double.pi * 1681.974450955533 / sampleRate), q = 0.7071752369554196
        let vh = pow(10, 3.999843853973347 / 20), vb = pow(vh, 0.4996667741545416)
        var a0 = 1 + k / q + k * k
        var s = Biquad()
        s.b0 = (vh + vb * k / q + k * k) / a0; s.b1 = 2 * (k * k - vh) / a0; s.b2 = (vh - vb * k / q + k * k) / a0
        s.a1 = 2 * (k * k - 1) / a0; s.a2 = (1 - k / q + k * k) / a0
        k = tan(Double.pi * 38.13547087602444 / sampleRate); q = 0.5003270373238773
        a0 = 1 + k / q + k * k
        var h = Biquad()
        h.b0 = 1; h.b1 = -2; h.b2 = 1
        h.a1 = 2 * (k * k - 1) / a0; h.a2 = (1 - k / q + k * k) / a0
        shelf = [s, s]
        hp = [h, h]
        blocks.reserveCapacity(36000)
        hist.initialize(repeating: 0, count: 48)
        for (p, taps) in Self.taps.enumerated() { for k in 0..<12 { phaseTaps[p * 12 + k] = taps[k] } }
    }

    deinit { hist.deallocate(); phaseTaps.deallocate() }

    public func reset() {
        steps = [Double](repeating: 0, count: 30)
        stepCount = 0; acc = 0; accN = 0
        blocks.removeAll(keepingCapacity: true)
        tp = 0
    }

    public func process(_ l: UnsafePointer<Float>, _ r: UnsafePointer<Float>, _ n: Int) {
        for i in 0..<n {
            let yl = hp[0].process(shelf[0].process(Double(l[i])))
            let yr = hp[1].process(shelf[1].process(Double(r[i])))
            acc += yl * yl + yr * yr
            accN += 1
            if accN == stepLen {
                steps[stepCount % 30] = acc / Double(accN)
                stepCount += 1
                acc = 0; accN = 0
                if stepCount >= 4, blocks.count < blocks.capacity { blocks.append(mean(last: 4)) }
            }
            hist[hw] = l[i]; hist[hw + 12] = l[i]
            hist[24 + hw] = r[i]; hist[36 + hw] = r[i]
            hw = hw == 11 ? 0 : hw + 1
            // Interpolated peaks only matter near the top: check while a loud sample is in the window.
            if max(abs(l[i]), abs(r[i])) > Float(tp) * 0.5 { hot = 12 }
            if hot > 0 {
                hot -= 1
                var peak: Float = 0
                for c in 0..<2 {
                    let h = hist + c * 24 + hw
                    for p in 0..<4 {
                        let t = phaseTaps + p * 12
                        var s: Float = 0
                        for k in 0..<12 { s += t[k] * h[k] }
                        peak = max(peak, abs(s))
                    }
                }
                tp = max(tp, Double(peak))
            }
        }
    }

    private func mean(last k: Int) -> Double {
        let k = min(k, stepCount)
        guard k > 0 else { return 0 }
        var s = 0.0
        for j in 0..<k { s += steps[(stepCount - 1 - j) % 30] }
        return s / Double(k)
    }

    private static func lufs(_ ms: Double) -> Double { ms > 0 ? -0.691 + 10 * log10(ms) : -120 }

    public var momentary: Double { Self.lufs(mean(last: 4)) }
    public var shortTerm: Double { Self.lufs(mean(last: 30)) }
    public var truePeakDb: Double { gainToDb(tp) }

    /// Gated integrated loudness (−70 LUFS absolute gate, then −10 LU relative). Doesn't allocate,
    /// so the render thread can call it.
    public var integrated: Double {
        // -70 LUFS as mean square: 10^((-70 + 0.691) / 10).
        let absGate = pow(10, (-70 + 0.691) / 10)
        var sum = 0.0, count = 0
        for b in blocks where b > absGate { sum += b; count += 1 }
        guard count > 0 else { return -120 }
        let relGate = sum / Double(count) * 0.1 // -10 LU
        sum = 0; count = 0
        for b in blocks where b > absGate && b > relGate { sum += b; count += 1 }
        return count > 0 ? Self.lufs(sum / Double(count)) : -120
    }
}
