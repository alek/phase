import Accelerate
import Foundation

/// Offline processing of mono audio (recorded clips): each function takes samples and returns new ones.
enum AudioDSP {
    // MARK: Level

    static func peak(_ x: [Float]) -> Float { x.reduce(0) { max($0, abs($1)) } }

    static func gain(_ x: [Float], db: Double) -> [Float] {
        let g = Float(dbToGain(db))
        return x.map { $0 * g }
    }

    /// Scales so the loudest sample sits at `peakDb`.
    static func normalize(_ x: [Float], peakDb: Double) -> (out: [Float], gainDb: Double) {
        let p = peak(x)
        guard p > 1e-6 else { return (x, 0) }
        let g = dbToGain(peakDb) / Double(p)
        return (x.map { $0 * Float(g) }, gainToDb(g))
    }

    static func removeDC(_ x: [Float], sr: Double) -> [Float] {
        // 5 Hz one-pole high-pass, then the mean of what's left.
        let a = Float(exp(-2 * Double.pi * 5 / sr))
        var out = [Float](repeating: 0, count: x.count)
        var px: Float = 0, py: Float = 0
        for i in x.indices { let y = x[i] - px + a * py; px = x[i]; py = y; out[i] = y }
        return out
    }

    // MARK: Filters

    /// 24 dB/oct high- or low-pass (two Butterworth biquads).
    static func filter(_ x: [Float], highpass: Bool, freq: Double, sr: Double) -> [Float] {
        var a = Biquad(), b = Biquad()
        a.set(highpass ? .highpass : .lowpass, freq: freq, q: 0.5412, sr: sr)
        b.set(highpass ? .highpass : .lowpass, freq: freq, q: 1.3066, sr: sr)
        return x.map { Float(b.process(a.process(Double($0)))) }
    }

    /// Notches mains hum at `freq` and its harmonics.
    static func dehum(_ x: [Float], freq: Double, harmonics: Int, q: Double, sr: Double) -> [Float] {
        var y = x.map(Double.init)
        for h in 1...max(1, harmonics) {
            let f = freq * Double(h)
            guard f < sr * 0.45 else { break }
            let w = 2 * Double.pi * f / sr, alpha = sin(w) / (2 * q), cw = cos(w)
            let a0 = 1 + alpha
            let b0 = 1 / a0, b1 = -2 * cw / a0, b2 = 1 / a0, a1 = -2 * cw / a0, a2 = (1 - alpha) / a0
            // Forwards then backwards: a zero-phase notch twice as deep.
            for pass in 0..<2 {
                var z1 = 0.0, z2 = 0.0
                for j in y.indices {
                    let i = pass == 0 ? j : y.count - 1 - j
                    let v = y[i]
                    let o = b0 * v + z1
                    z1 = b1 * v - a1 * o + z2
                    z2 = b2 * v - a2 * o
                    y[i] = o
                }
            }
        }
        return y.map(Float.init)
    }

    // MARK: Repair

    /// Finds clicks (samples far off the local linear prediction) and bridges them. Returns the count fixed.
    static func declick(_ x: [Float], sensitivity: Double, sr: Double) -> (out: [Float], clicks: Int) {
        guard x.count > 8 else { return (x, 0) }
        var res = [Float](repeating: 0, count: x.count)
        for i in 2..<x.count { res[i] = abs(x[i] - (2 * x[i - 1] - x[i - 2])) }
        // Local level of the residual over ~10 ms.
        let win = max(16, Int(0.01 * sr))
        var level = [Float](repeating: 0, count: x.count)
        var sum: Float = 0
        for i in x.indices {
            sum += res[i]
            if i >= win { sum -= res[i - win] }
            level[i] = sum / Float(min(i + 1, win))
        }
        let k = Float(4 + (1 - sensitivity) * 16)
        var out = x
        var clicks = 0
        var i = 2
        let pad = max(4, Int(0.0004 * sr))
        while i < x.count {
            let center = level[min(x.count - 1, i + win / 2)]
            if res[i] > k * max(center, 1e-5) && res[i] > 0.01 {
                var j = i
                while j + 1 < x.count && res[j + 1] > k * 0.5 * max(level[j], 1e-5) && j - i < Int(0.003 * sr) { j += 1 }
                let a = max(0, i - pad), b = min(x.count - 1, j + pad)
                let ya = out[a], yb = out[b]
                for n in a...b { out[n] = ya + (yb - ya) * Float(n - a) / Float(max(1, b - a)) }
                clicks += 1
                i = b + 1
            } else {
                i += 1
            }
        }
        return (out, clicks)
    }

    /// Spectral noise reduction: learns the noise spectrum (from `noiseRange`, or the quietest
    /// tenth of the clip), then turns down each frequency bin by how close it sits to that noise.
    static func denoise(_ x: [Float], sr: Double, reductionDb: Double, sensitivity: Double, noiseRange: Range<Int>?) -> [Float] {
        let log2n = 11, n = 1 << log2n, half = n / 2, hop = n / 4
        guard x.count > n, let setup = vDSP_create_fftsetup(vDSP_Length(log2n), FFTRadix(kFFTRadix2)) else { return x }
        defer { vDSP_destroy_fftsetup(setup) }
        var window = [Float](repeating: 0, count: n)
        vDSP_hann_window(&window, vDSP_Length(n), Int32(vDSP_HANN_DENORM)) // peak 1
        let padded = [Float](repeating: 0, count: n) + x + [Float](repeating: 0, count: n)
        let frames = (padded.count - n) / hop + 1

        var re = [Float](repeating: 0, count: half), im = [Float](repeating: 0, count: half)
        var mags = [[Float]](repeating: [], count: frames)
        var specs = [([Float], [Float])](repeating: ([], []), count: frames)
        var frame = [Float](repeating: 0, count: n)
        for f in 0..<frames {
            for i in 0..<n { frame[i] = padded[f * hop + i] * window[i] }
            re.withUnsafeMutableBufferPointer { rp in
                im.withUnsafeMutableBufferPointer { ip in
                    var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                    frame.withUnsafeBufferPointer { fp in
                        fp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half)) }
                    }
                    vDSP_fft_zrip(setup, &split, 1, vDSP_Length(log2n), FFTDirection(FFT_FORWARD))
                }
            }
            var m = [Float](repeating: 0, count: half + 1)
            m[0] = abs(re[0]); m[half] = abs(im[0])
            for k in 1..<half { m[k] = (re[k] * re[k] + im[k] * im[k]).squareRoot() }
            mags[f] = m
            specs[f] = (re, im)
        }

        // Noise profile.
        var noiseFrames: [Int]
        if let r = noiseRange {
            noiseFrames = (0..<frames).filter { let c = $0 * hop - n + n / 2; return c >= r.lowerBound && c < r.upperBound }
        } else {
            noiseFrames = []
        }
        if noiseFrames.count < 3 {
            let energy = mags.map { $0.reduce(0) { $0 + $1 * $1 } }
            let order = (0..<frames).sorted { energy[$0] < energy[$1] }
            // Skip the zero padding at the ends: only frames fully inside the clip.
            let inside = order.filter { $0 * hop >= n && $0 * hop + n <= padded.count - n }
            noiseFrames = Array((inside.isEmpty ? order : inside).prefix(max(3, inside.count / 10)))
        }
        var noise = [Float](repeating: 0, count: half + 1)
        for f in noiseFrames { for k in 0...half { noise[k] += mags[f][k] } }
        for k in 0...half { noise[k] /= Float(noiseFrames.count) }

        let floor = Float(dbToGain(-abs(reductionDb)))
        let over = Float(1 + 2.5 * sensitivity)
        var prev = [Float](repeating: 1, count: half + 1)
        var out = [Float](repeating: 0, count: padded.count)
        for f in 0..<frames {
            var g = [Float](repeating: 1, count: half + 1)
            for k in 0...half {
                let m = max(mags[f][k], 1e-9)
                g[k] = max(floor, 1 - over * noise[k] / m)
            }
            // Smooth across neighbouring bins and over time (fast to open, slower to close) against warbling.
            var sm = g
            for k in 1..<half { sm[k] = (g[k - 1] + 2 * g[k] + g[k + 1]) / 4 }
            for k in 0...half {
                let c: Float = sm[k] > prev[k] ? 0.7 : 0.35
                sm[k] = prev[k] + (sm[k] - prev[k]) * c
                prev[k] = sm[k]
            }
            var (r, i) = specs[f]
            r[0] *= sm[0]; i[0] *= sm[half]
            for k in 1..<half { r[k] *= sm[k]; i[k] *= sm[k] }
            r.withUnsafeMutableBufferPointer { rp in
                i.withUnsafeMutableBufferPointer { ip in
                    var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                    vDSP_fft_zrip(setup, &split, 1, vDSP_Length(log2n), FFTDirection(FFT_INVERSE))
                    frame.withUnsafeMutableBufferPointer { fp in
                        fp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { vDSP_ztoc(&split, 1, $0, 2, vDSP_Length(half)) }
                    }
                }
            }
            // zrip round trip scales by 2n; Hann² at 75% overlap sums to 1.5.
            let scale = 1 / (Float(2 * n) * 1.5)
            for k in 0..<n { out[f * hop + k] += frame[k] * window[k] * scale }
        }
        return Array(out[n..<(n + x.count)])
    }

    /// Silences the stretches quieter than `thresholdDb` for longer than `holdMs`, with short fades.
    static func stripSilence(_ x: [Float], thresholdDb: Double, holdMs: Double, sr: Double) -> (out: [Float], silencedSeconds: Double) {
        let win = max(1, Int(0.01 * sr))
        let thr = Float(dbToGain(thresholdDb))
        var open = [Bool](repeating: false, count: x.count)
        var i = 0
        while i < x.count {
            let end = min(x.count, i + win)
            var m: Float = 0
            for k in i..<end { m = max(m, abs(x[k])) }
            for k in i..<end { open[k] = m >= thr }
            i = end
        }
        // Hold: stay open for holdMs after sound, and open a little before it.
        let hold = Int(holdMs / 1000 * sr)
        var held = open
        var last = -Int.max / 2
        for k in open.indices { if open[k] { last = k }; if k - last <= hold { held[k] = true } }
        var next = Int.max / 2
        for k in open.indices.reversed() { if open[k] { next = k }; if next - k <= win { held[k] = true } }
        let fade = Float(1 - exp(-1 / (0.005 * sr)))
        var g: Float = held.first == true ? 1 : 0
        var out = x
        var closed = 0
        for k in x.indices {
            g += ((held[k] ? 1 : 0) - g) * fade
            out[k] = x[k] * g
            if !held[k] { closed += 1 }
        }
        return (out, Double(closed) / sr)
    }

    /// First and last sample louder than `thresholdDb`, or nil if it never gets there.
    static func soundBounds(_ x: [Float], thresholdDb: Double) -> (first: Int, last: Int)? {
        let thr = Float(dbToGain(thresholdDb))
        guard let a = x.firstIndex(where: { abs($0) >= thr }), let b = x.lastIndex(where: { abs($0) >= thr }) else { return nil }
        return (a, b)
    }

    // MARK: Time and pitch

    /// Reads `x` at `rate` (2 = twice as fast and an octave up), with linear interpolation.
    static func resample(_ x: [Float], rate: Double, sr: Double) -> [Float] {
        guard rate > 0, x.count > 1 else { return x }
        var src = x
        if rate > 1.01 {
            // Band-limit before speeding up so the top doesn't fold back.
            src = filter(x, highpass: false, freq: 0.45 * sr / rate, sr: sr)
        }
        let count = Int(Double(x.count) / rate)
        var out = [Float](repeating: 0, count: max(0, count))
        for i in out.indices {
            let p = Double(i) * rate
            let k = Int(p)
            guard k + 1 < src.count else { out[i] = src[min(k, src.count - 1)]; continue }
            let f = Float(p - Double(k))
            out[i] = src[k] + (src[k + 1] - src[k]) * f
        }
        return out
    }

    /// Changes the length by `ratio` (2 = twice as long) keeping the pitch: WSOLA, overlap-adding
    /// windowed frames at the offset that best continues the previous one.
    static func stretch(_ x: [Float], ratio: Double, sr: Double) -> [Float] {
        guard ratio > 0, abs(ratio - 1) > 1e-4, x.count > 4096 else { return ratio == 1 ? x : resample(x, rate: 1 / ratio, sr: sr) }
        var n = Int(0.04 * sr); n -= n % 2
        let hs = n / 2
        let ha = Double(hs) / ratio
        let tol = n / 4
        var window = [Float](repeating: 0, count: n)
        vDSP_hann_window(&window, vDSP_Length(n), Int32(vDSP_HANN_NORM))
        let outCount = Int(Double(x.count) * ratio)
        var out = [Float](repeating: 0, count: outCount + n)
        var norm = [Float](repeating: 0, count: outCount + n)
        let padded = x + [Float](repeating: 0, count: n + tol * 2)
        var prev = 0
        var k = 0
        padded.withUnsafeBufferPointer { pp in
        let base = pp.baseAddress!
        while k * hs < outCount {
            let nominal = Int(Double(k) * ha)
            var chosen = nominal
            if k > 0 {
                // Best match for the natural continuation of the previous frame over the overlap.
                let cont = prev + hs
                var best = -Float.infinity
                var d = max(-tol, -nominal)
                while d <= tol {
                    let s = nominal + d
                    guard s + hs < padded.count, cont + hs < padded.count else { break }
                    var c: Float = 0
                    vDSP_dotpr(base + s, 1, base + cont, 1, &c, vDSP_Length(hs))
                    if c > best { best = c; chosen = s }
                    d += 4
                }
            }
            chosen = min(max(0, chosen), padded.count - n)
            let o = k * hs
            for i in 0..<n { out[o + i] += padded[chosen + i] * window[i]; norm[o + i] += window[i] }
            prev = chosen
            k += 1
        }
        }
        for i in 0..<outCount where norm[i] > 1e-3 { out[i] /= norm[i] }
        return Array(out[0..<outCount])
    }

    /// Shifts the pitch by `semitones` keeping the length.
    static func pitchShift(_ x: [Float], semitones: Double, sr: Double) -> [Float] {
        let f = pow(2, semitones / 12)
        let y = stretch(x, ratio: f, sr: sr)
        var z = resample(y, rate: f, sr: sr)
        if z.count > x.count { z.removeLast(z.count - x.count) } else if z.count < x.count { z += [Float](repeating: 0, count: x.count - z.count) }
        return z
    }

    // MARK: Effects

    /// Runs the clip through one effect (any kind in the catalogue) and returns mono, with `tail`
    /// seconds of silence fed in after it for reverb and delay tails. `beat` places a beat-synced
    /// effect (the glitch) on the song's grid.
    static func render(_ x: [Float], slot: EffectSlot, sr: Double, tempo: Double, tail: Double, beat: Double) -> [Float] {
        let proc = makeEffect(slot.kind, sr: sr)
        proc.update(slot, ctx: RenderContext(sampleRate: sr, tempo: tempo))
        let input = x + [Float](repeating: 0, count: Int(max(0, tail) * sr))
        var out = [Float](repeating: 0, count: input.count)
        let l = UnsafeMutablePointer<Float>.allocate(capacity: kBlock), r = UnsafeMutablePointer<Float>.allocate(capacity: kBlock)
        defer { l.deallocate(); r.deallocate() }
        let bps = tempo / 60 / sr
        var i = 0
        while i < input.count {
            let n = min(kBlock, input.count - i)
            for k in 0..<n { l[k] = input[i + k]; r[k] = input[i + k] }
            (proc as? TransportAware)?.transport(beat: beat + Double(i) * bps)
            proc.process(l, r, n)
            for k in 0..<n { out[i + k] = (l[k] + r[k]) * 0.5 }
            i += n
        }
        return out
    }

    // MARK: Analysis

    static func analyze(_ x: [Float], sr: Double) -> AudioAnalysis {
        var a = AudioAnalysis()
        guard !x.isEmpty else { return a }
        a.seconds = Double(x.count) / sr
        var sumSq = 0.0, sum = 0.0
        for v in x { sumSq += Double(v * v); sum += Double(v); if abs(v) >= 0.999 { a.clippedSamples += 1 } }
        a.peakDb = gainToDb(Double(peak(x)))
        a.rmsDb = gainToDb((sumSq / Double(x.count)).squareRoot())
        a.dcOffset = sum / Double(x.count)
        // Noise floor: the 10th percentile of 50 ms RMS windows.
        let win = max(1, Int(0.05 * sr))
        var rms: [Double] = []
        var i = 0
        while i + win <= x.count {
            var s = 0.0
            for k in i..<(i + win) { s += Double(x[k] * x[k]) }
            rms.append((s / Double(win)).squareRoot())
            i += win
        }
        if !rms.isEmpty { a.noiseFloorDb = gainToDb(rms.sorted()[rms.count / 10]) }
        func goertzel(_ f: Double) -> Double {
            let w = 2 * Double.pi * f / sr, c = 2 * cos(w)
            var s1 = 0.0, s2 = 0.0
            for v in x { let s = Double(v) + c * s1 - s2; s2 = s1; s1 = s }
            let p = s1 * s1 + s2 * s2 - c * s1 * s2
            return p / Double(x.count) / Double(x.count) * 2
        }
        let total = max(sumSq / Double(x.count), 1e-12)
        a.hum50Db = 10 * log10(max((goertzel(50) + goertzel(100)) / total, 1e-12))
        a.hum60Db = 10 * log10(max((goertzel(60) + goertzel(120)) / total, 1e-12))
        if let b = soundBounds(x, thresholdDb: max(a.noiseFloorDb + 12, -60)) {
            a.silenceStart = Double(b.first) / sr
            a.silenceEnd = Double(x.count - 1 - b.last) / sr
        }
        return a
    }
}

/// Measurements of a clip's audio, to decide what it needs.
public struct AudioAnalysis: Sendable {
    public var seconds = 0.0, peakDb = -120.0, rmsDb = -120.0, noiseFloorDb = -120.0
    public var dcOffset = 0.0, clippedSamples = 0
    /// Energy at 50 and 60 Hz mains (and the 2nd harmonic), in dB relative to the total.
    public var hum50Db = -120.0, hum60Db = -120.0
    /// Near-silence at the start and end, in seconds.
    public var silenceStart = 0.0, silenceEnd = 0.0
}
