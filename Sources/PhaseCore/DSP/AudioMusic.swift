import Accelerate
import Foundation

/// Listening to recorded audio as music: which pitches sound (polyphonic pitch salience by
/// harmonic summation), where notes start (spectral-flux onsets), and from those the chords,
/// single-note lines, rhythm and tempo of a take. Pure functions over mono samples.
public enum AudioMusic {
    /// Lowest and highest MIDI pitch listened for: bass E1 to C7.
    public static let lowPitch = 28, highPitch = 96
    static var pitchCount: Int { highPitch - lowPitch + 1 }

    /// Per-frame pitch salience and level.
    public struct Frames: Sendable {
        /// Seconds between frames (frame f is centred on f × hop).
        public let hop: Double
        /// Salience of each pitch (index 0 = `lowPitch`) in each frame.
        public let salience: [[Float]]
        /// RMS level of each frame.
        public let rms: [Float]
    }

    public struct Onset: Sendable {
        /// Seconds from the start of the samples.
        public let time: Double
        /// 0...1, relative to the strongest onset.
        public let strength: Double
    }

    // MARK: Pitch salience

    /// How strongly each pitch sounds in each frame: for every candidate pitch, the summed
    /// (log-compressed) spectrum at its first six harmonics, damped when the fundamental itself
    /// is missing so sub-octave ghosts don't win.
    public static func frames(_ x: [Float], sr: Double) -> Frames {
        // ~170 ms windows resolve a semitone at low E; hop ~21 ms.
        let log2n = sr > 60000 ? 14 : 13, n = 1 << log2n, half = n / 2, hop = n / 8
        guard x.count > hop, let setup = vDSP_create_fftsetup(vDSP_Length(log2n), FFTRadix(kFFTRadix2)) else {
            return Frames(hop: Double(hop) / sr, salience: [], rms: [])
        }
        defer { vDSP_destroy_fftsetup(setup) }
        var window = [Float](repeating: 0, count: n)
        vDSP_hann_window(&window, vDSP_Length(n), Int32(vDSP_HANN_NORM))
        let count = x.count / hop + 1

        // Bin ranges (± a third of a semitone) and weights for every pitch × harmonic.
        struct Partial { let lo: Int; let hi: Int; let w: Float }
        var partials: [[Partial]] = []
        for m in lowPitch...highPitch {
            let f0 = 440 * pow(2, Double(m - 69) / 12)
            var list: [Partial] = []
            for h in 1...6 {
                let f = f0 * Double(h)
                guard f < sr * 0.45 else { break }
                let lo = max(1, Int((f * pow(2, -0.33 / 12) * Double(n) / sr).rounded(.down)))
                let hi = min(half - 1, Int((f * pow(2, 0.33 / 12) * Double(n) / sr).rounded(.up)))
                list.append(Partial(lo: lo, hi: max(lo, hi), w: Float(pow(0.84, Double(h - 1)))))
            }
            partials.append(list)
        }

        var salience = [[Float]](repeating: [], count: count)
        var rms = [Float](repeating: 0, count: count)
        var frame = [Float](repeating: 0, count: n)
        var re = [Float](repeating: 0, count: half), im = [Float](repeating: 0, count: half)
        var mag = [Float](repeating: 0, count: half), raw = [Float](repeating: 0, count: half)
        let scale = 4 / Float(n)
        for f in 0..<count {
            // Centred on f × hop.
            let start = f * hop - n / 2
            var sq: Float = 0, sqN = 0
            for i in 0..<n {
                let j = start + i
                let v: Float = j >= 0 && j < x.count ? x[j] : 0
                frame[i] = v * window[i]
                if i >= n / 2 - hop / 2 && i < n / 2 + hop / 2 { sq += v * v; sqN += 1 }
            }
            rms[f] = (sq / Float(max(sqN, 1))).squareRoot()
            re.withUnsafeMutableBufferPointer { rp in
                im.withUnsafeMutableBufferPointer { ip in
                    var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                    frame.withUnsafeBufferPointer { fp in
                        fp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half)) }
                    }
                    vDSP_fft_zrip(setup, &split, 1, vDSP_Length(log2n), FFTDirection(FFT_FORWARD))
                }
            }
            // Square-root compressed magnitudes, kept only at spectral peaks (the partials), so the
            // skirts of loud partials don't read as notes of their own.
            for k in 1..<half { raw[k] = ((re[k] * re[k] + im[k] * im[k]).squareRoot() * scale).squareRoot() }
            var top: Float = 0
            for k in 1..<(half - 1) {
                let m = raw[k]
                mag[k] = m >= raw[k - 1] && m >= raw[k + 1] ? m : 0
                top = max(top, mag[k])
            }
            var s = [Float](repeating: 0, count: pitchCount)
            if top > 0 {
                for p in 0..<pitchCount {
                    var sum: Float = 0, fundamental: Float = 0
                    for (h, part) in partials[p].enumerated() {
                        var v: Float = 0
                        for k in part.lo...part.hi { v = max(v, mag[k]) }
                        if h == 0 { fundamental = v }
                        sum += v * part.w
                    }
                    // A pitch whose fundamental is barely there is most likely an overtone pattern.
                    s[p] = fundamental < 0.3 * top ? sum * 0.3 : sum
                }
            }
            salience[f] = s
        }
        return Frames(hop: Double(hop) / sr, salience: salience, rms: rms)
    }

    // MARK: Onsets

    /// Note starts: peaks of the positive spectral flux (on log magnitudes) above a moving median.
    public static func onsets(_ x: [Float], sr: Double) -> (onsets: [Onset], envelope: [Float], hop: Double) {
        let log2n = 10, n = 1 << log2n, half = n / 2, hop = n / 4
        guard x.count > n, let setup = vDSP_create_fftsetup(vDSP_Length(log2n), FFTRadix(kFFTRadix2)) else { return ([], [], Double(hop) / sr) }
        defer { vDSP_destroy_fftsetup(setup) }
        var window = [Float](repeating: 0, count: n)
        vDSP_hann_window(&window, vDSP_Length(n), Int32(vDSP_HANN_NORM))
        let count = (x.count - n) / hop + 1
        var env = [Float](repeating: 0, count: count)
        var prev = [Float](repeating: 0, count: half)
        var frame = [Float](repeating: 0, count: n)
        var re = [Float](repeating: 0, count: half), im = [Float](repeating: 0, count: half)
        for f in 0..<count {
            for i in 0..<n { frame[i] = x[f * hop + i] * window[i] }
            re.withUnsafeMutableBufferPointer { rp in
                im.withUnsafeMutableBufferPointer { ip in
                    var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                    frame.withUnsafeBufferPointer { fp in
                        fp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half)) }
                    }
                    vDSP_fft_zrip(setup, &split, 1, vDSP_Length(log2n), FFTDirection(FFT_FORWARD))
                }
            }
            var flux: Float = 0
            for k in 1..<half {
                let m = log1p(1000 * (re[k] * re[k] + im[k] * im[k]).squareRoot() * 4 / Float(n))
                if f > 0 { flux += max(0, m - prev[k]) }
                prev[k] = m
            }
            env[f] = flux
        }
        let top = env.max() ?? 0
        guard top > 0 else { return ([], env, Double(hop) / sr) }
        let secs = Double(hop) / sr
        let gap = max(1, Int(0.06 / secs))
        let radius = max(2, Int(0.15 / secs))
        var out: [Onset] = []
        var last = -gap
        for f in 1..<(count - 1) {
            let v = env[f]
            guard v > env[f - 1], v >= env[f + 1], f - last >= gap else { continue }
            let a = max(0, f - radius), b = min(count, f + radius + 1)
            var local = Array(env[a..<b]); local.sort()
            let median = local[local.count / 2]
            guard v > median * 1.6 + top * 0.06 else { continue }
            // Frame f is centred on f × hop + n/2; its flux is the change since the frame before.
            out.append(Onset(time: max(0, (Double(f * hop) + Double(n) / 2) / sr - secs / 2), strength: Double(v / top)))
            last = f
        }
        return (out, env, secs)
    }

    /// Tempo (BPM, 60–200) that best explains the onset envelope's periodicity, leaning towards
    /// `near` (the song's tempo) and moderate tempos when a half or double tempo fits as well.
    public static func tempo(envelope env: [Float], hop: Double, near: Double? = nil) -> Double? {
        guard env.count > 64 else { return nil }
        let mean = env.reduce(0, +) / Float(env.count)
        let e = env.map { $0 - mean }
        func corr(_ l: Double) -> Float {
            let li = Int(l), frac = Float(l - Double(li))
            guard li + 1 < e.count else { return 0 }
            var s: Float = 0
            for i in 0..<(e.count - li - 1) { s += e[i] * (e[i + li] * (1 - frac) + e[i + li + 1] * frac) }
            return s / Float(e.count - li)
        }
        var best: (bpm: Double, score: Double)?
        let centre = near ?? 110
        for bpm10 in stride(from: 600, through: 2000, by: 5) {
            let bpm = Double(bpm10) / 10
            let lag = 60 / bpm / hop
            // The beat and its subdivision together; a log-normal preference around the centre.
            let s = Double(corr(lag)) + 0.5 * Double(corr(lag / 2))
            let octaves = log2(bpm / centre)
            let score = max(0, s) * exp(-0.5 * pow(octaves / 0.6, 2))
            if best == nil || score > best!.score { best = (bpm, score) }
        }
        return best?.bpm
    }

    // MARK: Reading the frames

    /// Average salience over frames [a, b).
    static func average(_ fr: Frames, _ a: Int, _ b: Int) -> [Float] {
        var avg = [Float](repeating: 0, count: pitchCount)
        let lo = max(0, a), hi = min(fr.salience.count, b)
        guard hi > lo else { return avg }
        for f in lo..<hi where !fr.salience[f].isEmpty { for p in 0..<pitchCount { avg[p] += fr.salience[f][p] } }
        let k = Float(hi - lo)
        return avg.map { $0 / k }
    }

    /// Pitch-class weights (0...1) of a salience vector, and the bass pitch. With `before` (the
    /// salience just earlier), a low note that got louder (just played) beats one still ringing.
    static func chroma(_ s: [Float], before: [Float]? = nil) -> (weights: [Double], bass: Int?) {
        var w = [Double](repeating: 0, count: 12)
        for p in 0..<s.count { let m = p + lowPitch; w[m % 12] = max(w[m % 12], Double(s[p])) }
        let top = w.max() ?? 0
        guard top > 0 else { return (w, nil) }
        w = w.map { $0 / top }
        // The bass: the lowest pitch below middle C that's nearly as strong as the strongest there.
        let lowRange = 0...min(s.count - 1, 60 - lowPitch)
        let lowTop = lowRange.map { s[$0] }.max() ?? 0
        guard lowTop > 0 else { return (w, nil) }
        let strong = lowRange.filter { s[$0] >= lowTop * 0.5 }
        if let before, let fresh = strong.first(where: { s[$0] > before[$0] * 1.15 && s[$0] >= lowTop * 0.7 && w[($0 + lowPitch) % 12] >= 0.55 }),
           strong.contains(where: { s[$0] < before[$0] * 0.9 }) {
            // A new bass under one that's dying away.
            return (w, fresh + lowPitch)
        }
        return (w, lowRange.first { s[$0] >= lowTop * 0.7 }.map { $0 + lowPitch })
    }

    /// The chord a stretch of frames sounds, from its pitch classes (those at least 35% of the
    /// strongest) with the bass underneath. Nil when it's silent or names no chord.
    static func chord(_ fr: Frames, _ a: Int, _ b: Int, gate: Float, bass knownBass: Int? = nil) -> (name: ChordName, pitches: [Int])? {
        let lo = max(0, a), hi = min(fr.rms.count, b)
        guard hi > lo else { return nil }
        let level = fr.rms[lo..<hi].reduce(0, +) / Float(hi - lo)
        guard level > gate else { return nil }
        let (w, heard) = chroma(average(fr, lo, hi), before: knownBass == nil && lo > 0 ? average(fr, max(0, lo - (hi - lo)), lo) : nil)
        let bass = knownBass ?? heard
        // The strongest pitch classes (overtones leave weaker traces of their own): at most four.
        var pcs = Array((0..<12).filter { w[$0] >= 0.55 }.sorted { w[$0] > w[$1] }.prefix(4).sorted())
        guard pcs.count >= 2 else { return nil }
        func name(_ pcs: [Int]) -> ChordName? {
            var pitches = pcs.map { 60 + $0 }, weights = pcs.map { w[$0] }
            if let bass { pitches.append(min(bass, 59)); weights.append(w[bass % 12]) }
            return Chords.name(pitches, weights: weights)
        }
        guard var named = name(pcs) else { return nil }
        // Notes beyond the triad need to be clearly there: strings' overtones (a fifth and a
        // major third up) otherwise read as sevenths and added notes.
        let triad = Set([0, 3, 4, 6, 7, 8].map { (named.root + $0) % 12 })
        let kept = pcs.filter { triad.contains($0) || w[$0] >= 0.8 }
        if kept.count < pcs.count, kept.count >= 2, let plain = name(kept) { named = plain; pcs = kept }
        let name = named
        // Voiced from what was heard: the bass, then the pitch classes from G3 up.
        var voicing = pcs.map { pc in 55 + ((pc - 55) % 12 + 12) % 12 }.sorted()
        if let bass { voicing.insert(min(bass, voicing.first.map { $0 - 1 } ?? bass), at: 0) }
        return (name, voicing)
    }

    /// How many pitch classes sound together most of the time (1 for single notes, 3+ for chords).
    public static func polyphony(_ fr: Frames, gate: Float) -> Double {
        var counts: [Int] = []
        for f in 0..<fr.salience.count where fr.rms[f] > gate && !fr.salience[f].isEmpty {
            let (w, _) = chroma(fr.salience[f])
            counts.append(w.filter { $0 >= 0.6 }.count)
        }
        guard !counts.isEmpty else { return 0 }
        counts.sort()
        return Double(counts[counts.count / 2])
    }

    /// A single-note line: the strongest pitch in each frame, held while it stays the same and
    /// the level stays up; a new note at each pitch change or onset. Times in seconds.
    public static func line(_ fr: Frames, onsets: [Onset], gate: Float) -> [(start: Double, end: Double, pitch: Int, level: Float)] {
        var out: [(start: Double, end: Double, pitch: Int, level: Float)] = []
        let onsetFrames = Set(onsets.filter { $0.strength > 0.1 }.map { Int(($0.time / fr.hop).rounded()) })
        var cur: (start: Int, pitch: Int, level: Float)?
        var pending: (pitch: Int, count: Int)?
        func close(_ end: Int) {
            if let c = cur, Double(end - c.start) * fr.hop >= 0.06 {
                out.append((Double(c.start) * fr.hop, Double(end) * fr.hop, c.pitch, c.level))
            }
            cur = nil
        }
        let globalTop = fr.salience.map { $0.max() ?? 0 }.max() ?? 0
        for f in 0..<fr.salience.count {
            let s = fr.salience[f]
            guard fr.rms[f] > gate, let top = s.max(), top > globalTop * 0.25, let p = s.firstIndex(of: top) else { close(f); pending = nil; continue }
            let pitch = p + lowPitch
            if let c = cur {
                if pitch == c.pitch {
                    pending = nil
                    if onsetFrames.contains(f) && f - c.start > 2 { close(f); cur = (f, pitch, fr.rms[f]) }
                    else { cur!.level = max(c.level, fr.rms[f]) }
                    continue
                }
                // A different pitch has to hold for two frames (or start with an onset) to count.
                if onsetFrames.contains(f) || (pending?.pitch == pitch && pending!.count >= 1) {
                    close(f); cur = (f, pitch, fr.rms[f]); pending = nil
                } else {
                    pending = (pitch, (pending?.pitch == pitch ? pending!.count : 0) + 1)
                }
            } else {
                cur = (f, pitch, fr.rms[f])
            }
        }
        close(fr.salience.count)
        return out
    }
}
