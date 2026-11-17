import Foundation

/// Physically modelled piano voice.
///
/// Each note is one to three stiff strings (by register), detuned by a fraction of a cent from
/// each other, each a bank of damped modes at the inharmonic partials f·n·√(1 + B n²). A felt
/// hammer pulse sets them ringing: its contact time shortens and its peak sharpens with
/// velocity (felt is a stiffening spring), which brightens loud notes; the strike point thins
/// the partials with a node there. Partials decay faster with frequency, and each falls in two
/// stages (the prompt sound, then the slower aftersound). Releasing a key brings the damper
/// down unless the sustain pedal holds it; the top 1½ octaves have no dampers. A body filter
/// colours the result, and hammer knock and key noise come with each note.
final class PianoGen {
    typealias V = SIMD8<Float>
    static let maxModes = 160
    static let groups = maxModes / 8

    // Mode state, eight modes per vector.
    let re = UnsafeMutablePointer<V>.allocate(capacity: groups)
    let im = UnsafeMutablePointer<V>.allocate(capacity: groups)
    let cr = UnsafeMutablePointer<V>.allocate(capacity: groups)
    let ci = UnsafeMutablePointer<V>.allocate(capacity: groups)
    let cosw = UnsafeMutablePointer<V>.allocate(capacity: groups)
    let sinw = UnsafeMutablePointer<V>.allocate(capacity: groups)
    let gainL = UnsafeMutablePointer<V>.allocate(capacity: groups)
    let gainR = UnsafeMutablePointer<V>.allocate(capacity: groups)
    let input = UnsafeMutablePointer<V>.allocate(capacity: groups)
    /// Log decay per sample: prompt sound, aftersound, extra when damped.
    let lnFast = UnsafeMutablePointer<Float>.allocate(capacity: maxModes)
    let lnSlow = UnsafeMutablePointer<Float>.allocate(capacity: maxModes)
    let lnDamp = UnsafeMutablePointer<Float>.allocate(capacity: maxModes)
    let switchAt = UnsafeMutablePointer<Int>.allocate(capacity: maxModes)
    var live = [Bool](repeating: false, count: groups)
    let accL = UnsafeMutablePointer<V>.allocate(capacity: kBlock)
    let accR = UnsafeMutablePointer<V>.allocate(capacity: kBlock)
    let forces = UnsafeMutablePointer<Float>.allocate(capacity: kBlock)

    var modeCount = 0
    var groupCount = 0
    var t = 0
    var nextSwitch = Int.max
    var dampApplied: Float = -1
    var keyDown = true
    var hasDamper = true

    // Hammer
    var contact = 0
    var contactLen = 1
    var shape = 2.0
    var force = 0.0

    // Hammer knock and key noise
    var knock = 0.0, knockDecay = 0.0, thumpPhase = 0.0, thumpInc = 0.0, thump = 0.0, thumpDecay = 0.0
    var knockBP = Biquad()
    var releaseNoise = 0.0
    var rng = Rand(seed: freshSeed())
    var noisePanL: Float = 1, noisePanR: Float = 1

    // Body
    var bodyL = [Biquad](repeating: Biquad(), count: 4)
    var bodyR = [Biquad](repeating: Biquad(), count: 4)
    var level: Float = 0
    var quietBlocks = 0

    deinit {
        for p in [re, im, cr, ci, cosw, sinw, gainL, gainR, input, accL, accR] { p.deallocate() }
        forces.deallocate()
        lnFast.deallocate(); lnSlow.deallocate(); lnDamp.deallocate(); switchAt.deallocate()
    }

    /// Inharmonicity coefficient by note: lowest around the tenor, rising into the plain-wire
    /// treble and the short wound bass strings.
    static func inharmonicity(_ note: Double) -> Double {
        logInterp(note, bTable)
    }

    /// Ring time (to -60 dB) of the fundamental by note, for a grand.
    static func ringTime(_ note: Double) -> Double {
        logInterp(note, ringTable)
    }

    /// Hammer contact time by note, for a medium blow.
    static func contactTime(_ note: Double) -> Double {
        logInterp(note, contactTable)
    }

    private static let bTable: [(Double, Double)] = [(21, 4e-4), (40, 1.2e-4), (52, 1.5e-4), (64, 4e-4), (76, 1.2e-3), (88, 4e-3), (108, 2e-2)]
    private static let ringTable: [(Double, Double)] = [(21, 28), (36, 22), (48, 16), (60, 12), (72, 8), (84, 5), (96, 3.5), (108, 2.2)]
    private static let contactTable: [(Double, Double)] = [(21, 0.0030), (48, 0.0023), (72, 0.0015), (96, 0.0008), (108, 0.0006)]

    /// Interpolates values (in dB, say) linearly against the log of x.
    static func logInterp2(_ x: Double, _ pts: [(Double, Double)]) -> Double {
        if x <= pts[0].0 { return pts[0].1 }
        for (a, b) in zip(pts, pts.dropFirst()) where x <= b.0 {
            let f = (log(x) - log(a.0)) / (log(b.0) - log(a.0))
            return a.1 + (b.1 - a.1) * f
        }
        return pts[pts.count - 1].1
    }

    static let phantomPairs: [(Int, Int)] = [(1, 2), (2, 2), (1, 3), (2, 3), (3, 3), (1, 4), (2, 4), (3, 4)]

    static func logInterp(_ x: Double, _ pts: [(Double, Double)]) -> Double {
        if x <= pts[0].0 { return pts[0].1 }
        for (a, b) in zip(pts, pts.dropFirst()) where x <= b.0 {
            let f = (x - a.0) / (b.0 - a.0)
            return exp(log(a.1) + (log(b.1) - log(a.1)) * f)
        }
        return pts[pts.count - 1].1
    }

    /// Cents a stretch-tuned piano sits from equal temperament (Railsback curve, roughly).
    static func stretchCents(_ note: Double, _ amount: Double) -> Double {
        let x = (note - 64) / 44
        return amount * (x > 0 ? 28 * pow(x, 2.2) : -22 * pow(-x, 2.2))
    }

    /// A stable per-note random in [-1, 1], so each key is always tuned the same way.
    static func keyRandom(_ note: Int, _ k: Int) -> Double {
        var h: UInt32 = 2_166_136_261
        h = (h ^ UInt32(note & 0xff)) &* 16_777_619
        h = (h ^ UInt32(k & 0xff)) &* 16_777_619
        h = (h ^ 0x5a) &* 16_777_619
        return Double(h % 10_000) / 5000 - 1
    }

    func start(note: Int, freq: Double, velocity: Double, p: PianoParams, sr: Double) {
        let key = Double(note)
        let model = p.model
        let vel = clampD(velocity, 0.01, 1)
        t = 0
        keyDown = true
        dampApplied = -1
        quietBlocks = 0
        hasDamper = note < 89

        // Strings
        let strings = note < 32 ? 1 : (note < 48 ? 2 : 3)
        var detune = p.unisonDetune
        if model == .honkytonk { detune = max(detune, 9) }
        var B = PianoGen.inharmonicity(key) * p.stiffness
        if model == .upright { B *= key < 50 ? 2.2 : 1.4 }
        let f0 = freq * pow(2, PianoGen.stretchCents(key, p.stretch) / 1200)
        let nyq = sr * 0.45
        let maxF = min(nyq, 14_000)
        // Budget: the single bass strings get the most partials (their spectrum reaches far
        // above the fundamental), and room is left for the phantom partials.
        let phantoms = note < 72 ? 8 : 0
        let perString = max(1, min(128, (PianoGen.maxModes - phantoms) / strings))
        var partials = 0
        while partials < perString {
            let n = Double(partials + 1)
            if f0 * n * sqrt(1 + B * n * n) >= maxF { break }
            partials += 1
        }
        partials = max(1, min(partials, perString))

        // Decay
        var ring = PianoGen.ringTime(key) * p.decay
        switch model {
        case .grand: break
        case .upright: ring *= 0.7
        case .felt: ring *= 0.8
        case .honkytonk: ring *= 0.6
        }
        let sigma0 = 6.9078 / max(ring, 0.05)
        let fc = model == .felt ? 1400.0 : 2600.0
        let damperT = p.damper * (key < 40 ? 1.6 : 1)

        // Hammer: shorter contact and a sharper force peak at higher velocity and harder felt.
        let dyn = clampD(p.dynamics, 0, 1)
        var tc = PianoGen.contactTime(key) * (1.35 - 0.65 * vel * dyn) * (1.5 - 0.9 * clampD(p.hardness, 0, 1))
        if model == .felt { tc *= 2.2 }
        contactLen = max(2, Int(tc * sr))
        contact = 0
        shape = 1.2 + 3 * vel * dyn
        // Bass notes sum many more partials than treble ones: even out the keyboard (a real
        // piano's treble is only a little quieter).
        let balance = pow(10, (0.4 * (key - 21) + 0.35 * max(0, key - 84)) / 20) * 0.32
        force = pow(vel, 1.2 + 0.6 * dyn) / (Double(contactLen) * 0.55) * balance

        // Stereo: bass to the left, treble to the right, as at the keyboard.
        let width = clampD(p.width, 0, 1)
        let notePan = clampD((key - 64) / 44, -1, 1) * width
        func gains(_ pan: Double) -> (Float, Float) {
            let a = (clampD(pan, -1, 1) + 1) * Double.pi / 4
            return (Float(cos(a) * 1.414), Float(sin(a) * 1.414))
        }

        var idx = 0
        let x0 = clampD(p.strikePoint, 0.02, 0.5)
        let norm = 1 / Double(strings)
        for sIdx in 0..<strings {
            // Spread the strings around the note, each key a little differently.
            let spread = strings == 1 ? 0 : (Double(sIdx) / Double(strings - 1) * 2 - 1)
            let cents = detune * (spread + 0.35 * PianoGen.keyRandom(note, sIdx)) * (model == .honkytonk ? 1 : 0.5)
            let fs = f0 * pow(2, cents / 1200)
            let (gl, gr) = gains(notePan + spread * 0.06 * width)
            for k in 1...partials {
                guard idx < PianoGen.maxModes else { break }
                let n = Double(k)
                let fk = fs * n * sqrt(1 + B * n * n)
                guard fk < maxF else { break }
                let w = 2 * Double.pi * fk / sr
                let above = (fk - f0) / fc
                let sigma = sigma0 * (1 + above * above) * (1 + 0.04 * (n - 1))
                // Two-stage decay: after the prompt sound falls ~16 dB the aftersound rings 3× longer.
                let slowSigma = sigma / 3
                let dropT = 16 / (8.686 * sigma)
                let dampSigma = 6.9078 / max(damperT, 0.01) * (1 + 0.08 * n)
                let comb = sin(Double.pi * n * x0)
                let amp = comb * norm
                set(idx, cos: Float(cos(w)), sin: Float(sin(w)), gl: gl, gr: gr, input: Float(amp))
                lnFast[idx] = Float(-sigma / sr)
                lnSlow[idx] = Float(-slowSigma / sr)
                lnDamp[idx] = Float(-dampSigma / sr)
                switchAt[idx] = Int(dropT * sr)
                idx += 1
            }
        }
        // Phantom partials: the string's stretching under a hard blow couples its transverse
        // partials j and k into longitudinal motion at f_j + f_k. They sit between the
        // ordinary partials (inharmonicity spreads them apart) and give bass notes their
        // metallic edge; they grow with the square of the blow and die quickly.
        if phantoms > 0 {
            let pg = 0.05 * vel * vel * clampD((72 - key) / 36, 0, 1) * norm * Double(strings)
            for (j, k) in PianoGen.phantomPairs where idx < PianoGen.maxModes {
                let fj = f0 * Double(j) * sqrt(1 + B * Double(j * j)), fk = f0 * Double(k) * sqrt(1 + B * Double(k * k))
                let fp = fj + fk
                guard fp < maxF else { continue }
                let w = 2 * Double.pi * fp / sr
                let above = (fp - f0) / fc
                let sigma = 2.5 * sigma0 * (1 + above * above)
                let amp = pg * sin(Double.pi * Double(j) * x0) * sin(Double.pi * Double(k) * x0) / Double(j + k)
                let (gl, gr) = gains(notePan)
                set(idx, cos: Float(cos(w)), sin: Float(sin(w)), gl: gl, gr: gr, input: Float(amp))
                lnFast[idx] = Float(-sigma / sr)
                lnSlow[idx] = Float(-sigma / sr)
                lnDamp[idx] = Float(-6.9078 / max(damperT, 0.01) / sr * 2)
                switchAt[idx] = Int.max
                idx += 1
            }
        }
        modeCount = idx
        groupCount = (idx + 7) / 8
        // Unused lanes of the last group stay silent.
        for i in idx..<(groupCount * 8) {
            set(i, cos: 1, sin: 0, gl: 0, gr: 0, input: 0)
            lnFast[i] = -1; lnSlow[i] = -1; lnDamp[i] = 0; switchAt[i] = Int.max
        }
        for g in 0..<groupCount { re[g] = V(); im[g] = V(); live[g] = true }
        updateRadii(damp: 0)

        // Hammer knock: a short filtered click plus a low thump from the key bed.
        let mech = clampD(p.mechanics, 0, 1)
        knock = mech * vel * 0.25
        knockDecay = exp(-1 / (0.006 * sr))
        knockBP = Biquad()
        knockBP.set(.bandpass, freq: min(1200 + key * 25, sr * 0.4), q: 1.2, sr: sr)
        thump = mech * vel * 0.18
        thumpPhase = 0
        thumpInc = (60 + key * 0.6) / sr
        thumpDecay = exp(-1 / (0.025 * sr))
        releaseNoise = 0
        (noisePanL, noisePanR) = gains(notePan * 0.5)

        configureBody(p, sr: sr)
    }

    private func set(_ i: Int, cos c: Float, sin s: Float, gl: Float, gr: Float, input g: Float) {
        let gi = i / 8, lane = i % 8
        cosw[gi][lane] = c; sinw[gi][lane] = s
        gainL[gi][lane] = gl; gainR[gi][lane] = gr
        input[gi][lane] = g
    }

    private func configureBody(_ p: PianoParams, sr: Double) {
        let body = clampD(p.body, 0, 1), bright = clampD(p.brightness, 0, 1)
        // Two body peaks: (freq, q, dB) each.
        let peaks: ((Double, Double, Double), (Double, Double, Double))
        switch p.model {
        case .grand: peaks = ((95, 1.1, 4 * body), (240, 1.4, 2.5 * body))
        case .upright: peaks = ((140, 1.6, 3 * body), (380, 1.8, 4 * body))
        case .felt: peaks = ((110, 1.2, 4 * body), (300, 1.4, 2 * body))
        case .honkytonk: peaks = ((180, 1.6, 3 * body), (900, 1.5, 4 * body))
        }
        var shelf = (bright - 0.5) * 14
        if p.model == .felt { shelf -= 10 }
        if p.model == .honkytonk { shelf += 3 }
        bodyL[0].set(.peak, freq: peaks.0.0, q: peaks.0.1, gainDb: peaks.0.2, sr: sr)
        bodyL[1].set(.peak, freq: peaks.1.0, q: peaks.1.1, gainDb: peaks.1.2, sr: sr)
        bodyR[0] = bodyL[0]; bodyR[1] = bodyL[1]
        bodyL[2].set(.highShelf, freq: 3500, q: 0.7, gainDb: shelf, sr: sr)
        bodyR[2] = bodyL[2]
        // The soundboard hardly radiates the lowest fundamentals.
        bodyL[3].set(.highpass, freq: p.model == .upright ? 70 : 45, q: 0.6, sr: sr)
        bodyR[3] = bodyL[3]
        for i in 0..<4 { bodyL[i].reset(); bodyR[i].reset() }
    }

    /// Sets each mode's per-sample rotation for the current decay stage and damping.
    private func updateRadii(damp: Float) {
        var nearest = Int.max
        for g in 0..<groupCount {
            var r = V()
            for lane in 0..<8 {
                let i = g * 8 + lane
                let sw = switchAt[i]
                let ln = (t < sw ? lnFast[i] : lnSlow[i]) + lnDamp[i] * damp
                r[lane] = expf(ln)
                if sw > t && sw < nearest { nearest = sw }
            }
            cr[g] = r * cosw[g]
            ci[g] = r * sinw[g]
        }
        nextSwitch = nearest
        dampApplied = damp
    }

    func release() { keyDown = false }

    /// Renders `n` samples into L/R; returns false once the strings have died away.
    func render(_ n: Int, p: PianoParams, sr: Double, _ L: Buf, _ R: Buf) -> Bool {
        // Damping: a released key's damper falls unless the pedal holds it up.
        let pedal = Float(clampD(p.pedal, 0, 1))
        let damp: Float = (keyDown || !hasDamper) ? 0 : (1 - pedal) * (1 - pedal)
        if abs(damp - dampApplied) > 0.01 || t + n >= nextSwitch {
            if !keyDown && damp > dampApplied + 0.2 && releaseNoise == 0 {
                releaseNoise = clampD(p.mechanics, 0, 1) * 0.02
            }
            updateRadii(damp: damp)
        }

        for s in 0..<n { accL[s] = V(); accR[s] = V() }
        let hammering = contact < contactLen
        if hammering {
            for s in 0..<n {
                let x = Double(contact + s) / Double(contactLen)
                forces[s] = x < 1 ? Float(force * pow(sin(Double.pi * x), shape)) : 0
            }
            contact += n
        }
        for g in 0..<groupCount where live[g] {
            var a = re[g], b = im[g]
            let c = cr[g], d = ci[g], gl = gainL[g], gr = gainR[g]
            if hammering {
                let inp = input[g]
                for s in 0..<n {
                    let na = c * a - d * b + inp * forces[s]
                    b = d * a + c * b
                    a = na
                    accL[s] += b * gl; accR[s] += b * gr
                }
            } else {
                for s in 0..<n {
                    let na = c * a - d * b
                    b = d * a + c * b
                    a = na
                    accL[s] += b * gl; accR[s] += b * gr
                }
            }
            re[g] = a; im[g] = b
            if !hammering && (a * a + b * b).max() < 1e-14 { live[g] = false }
        }

        var peak: Float = 0
        for s in 0..<n {
            var l = Double(accL[s].sum()), r = Double(accR[s].sum())
            // Hammer knock, key thump and the damper's soft touch.
            if knock > 1e-6 || thump > 1e-6 || releaseNoise > 1e-6 {
                let k = knockBP.process(rng.next()) * knock
                let th = sin(2 * Double.pi * thumpPhase) * thump
                let rn = rng.next() * releaseNoise
                thumpPhase += thumpInc
                knock *= knockDecay; thump *= thumpDecay; releaseNoise *= 0.9985
                let x = k + th + rn
                l += x * Double(noisePanL); r += x * Double(noisePanR)
            }
            for i in 0..<4 { l = bodyL[i].process(l); r = bodyR[i].process(r) }
            L[s] = Float(l); R[s] = Float(r)
            peak = max(peak, abs(L[s]), abs(R[s]))
        }
        t += n

        level = peak
        if contact >= contactLen && peak < 1e-5 && knock < 1e-6 && thump < 1e-6 {
            quietBlocks += 1
        } else {
            quietBlocks = 0
        }
        return quietBlocks < 64 && live.prefix(groupCount).contains(true)
    }
}

/// The piano's shared resonances on a track: the other strings ringing along in sympathy
/// (one tuned comb per pitch class, ringing long with the pedal down) and the soundboard,
/// which is what actually radiates the strings' sound: a convolution with its response,
/// different at each microphone, so the stereo image is that of a real recorded piano
/// rather than a panned copy.
final class PianoResonance {
    static let size = 4096
    var combs: [[Float]] = Array(repeating: [Float](repeating: 0, count: size), count: 12)
    var combLP = [Float](repeating: 0, count: 12)
    var combDelay = [Double](repeating: 100, count: 12)
    var combGain = [Float](repeating: 0, count: 12)
    var pos = 0
    var sr = 0.0
    var sendHP = Biquad()
    var board: StereoConvolver?
    var boardModel: PianoModel?
    /// Dry path delayed to line up with the convolution's 32-sample latency.
    var dryL = [Float](repeating: 0, count: StereoConvolver.B), dryR = [Float](repeating: 0, count: StereoConvolver.B)
    var dryPos = 0

    /// Makes the soundboard for `model` (call off the render path where possible).
    func prepare(model: PianoModel, sr: Double) {
        guard board == nil || boardModel != model || self.sr != sr else { return }
        configure(sr: sr)
        let (l, r) = Soundboard.response(model, sr: sr)
        board = StereoConvolver(left: l, right: r)
        boardModel = model
    }

    func configure(sr: Double) {
        guard sr != self.sr else { return }
        self.sr = sr
        // C2…B2: each comb's harmonics are every string of that pitch class above it.
        for pc in 0..<12 {
            combDelay[pc] = sr / midiToHz(Double(36 + pc))
        }
        sendHP.set(.highpass, freq: 120, q: 0.7, sr: sr)
        board = nil
    }

    func process(_ L: Buf, _ R: Buf, _ n: Int, p: PianoParams, sr: Double) {
        configure(sr: sr)
        if board == nil || boardModel != p.model { prepare(model: p.model, sr: sr) }
        let pedal = clampD(p.pedal, 0, 1)
        let symp = Float(clampD(p.sympathetic, 0, 1))
        let body = clampD(p.body, 0, 1)
        // Pedal down: every string is free to ring along (seconds); up, only the undamped top
        // octaves and a short shimmer.
        let ringTime = 0.35 + 7 * pedal * pedal
        for pc in 0..<12 { combGain[pc] = Float(exp(-6.9078 * combDelay[pc] / sr / ringTime)) }
        let send = symp * Float(0.012 + 0.03 * pedal)
        let lpA: Float = 0.35
        let size = PianoResonance.size
        // The board carries most of the sound; Body 0 leaves the bare strings.
        let wet = Float(min(1, body * 1.6)), dry = 1 - 0.75 * wet
        for s in 0..<n {
            var l = L[s], r = R[s]
            if symp > 0.001 {
                let mono = Float(sendHP.process(Double(l + r) * 0.5))
                var sym: Float = 0
                for pc in 0..<12 {
                    let d = combDelay[pc]
                    var rp = Double(pos) - d
                    if rp < 0 { rp += Double(size) }
                    let i0 = Int(rp), f = Float(rp - Double(i0))
                    let a = combs[pc][i0 & (size - 1)], b = combs[pc][(i0 + 1) & (size - 1)]
                    let y = a + (b - a) * f
                    combLP[pc] += lpA * (y - combLP[pc])
                    combs[pc][pos] = mono * send + combLP[pc] * combGain[pc]
                    sym += combLP[pc]
                }
                pos = (pos + 1) & (size - 1)
                l += sym * 0.5; r += sym * 0.46
            }
            if let board, wet > 0.001 {
                let (wl, wr) = board.process((l + r) * 0.5)
                let dl = dryL[dryPos], dr = dryR[dryPos]
                dryL[dryPos] = l; dryR[dryPos] = r
                dryPos = (dryPos + 1) % StereoConvolver.B
                l = dl * dry + wl * wet
                r = dr * dry + wr * wet
            }
            L[s] = l; R[s] = r
        }
    }
}

/// Synthesised soundboard responses. A piano's board is a large, thin, ribbed wooden plate:
/// a few resolved low modes, then ever denser ones that blur into a noise-like response by
/// a few hundred hertz. Highs die within tens of milliseconds, lows ring for a quarter
/// second. Each microphone hears a different mix of the modes, so left and right are made
/// from different random phases. Built once per model and sample rate.
enum Soundboard {
    nonisolated(unsafe) private static var cache: [String: ([Float], [Float])] = [:]
    private static let lock = NSLock()

    static func response(_ model: PianoModel, sr: Double) -> ([Float], [Float]) {
        let key = "\(model.rawValue)-\(Int(sr))"
        lock.lock(); defer { lock.unlock() }
        if let c = cache[key] { return c }
        let out = (build(model, sr: sr, seed: 0x51ab), build(model, sr: sr, seed: 0x7e21))
        cache[key] = out
        return out
    }

    private static func build(_ model: PianoModel, sr: Double, seed: UInt32) -> [Float] {
        var length = 0.16, decayScale = 1.0
        // Radiation by frequency (dB): rises to the board's main range, falls in the top.
        var radiation: [(Double, Double)] = [(40, -16), (90, -6), (200, 0), (900, 0), (2500, -3), (6000, -10), (14000, -22)]
        var lowModes: [Double] = [62, 95, 138, 182, 240, 310]
        switch model {
        case .grand: break
        case .upright:
            length = 0.11; decayScale = 0.7
            radiation = [(40, -22), (90, -12), (220, -2), (500, 2), (1200, 0), (3000, -4), (7000, -12), (14000, -24)]
            lowModes = [105, 148, 196, 262, 340]
        case .felt:
            length = 0.15; decayScale = 0.95
            radiation = [(40, -16), (90, -6), (200, 0), (700, 0), (1800, -6), (4000, -16), (14000, -32)]
        case .honkytonk:
            length = 0.1; decayScale = 0.6
            radiation = [(40, -24), (100, -12), (300, -2), (900, 2), (2500, 0), (6000, -8), (14000, -20)]
            lowModes = [130, 190, 260, 360]
        }
        let n = Int(length * sr)
        var h = [Float](repeating: 0, count: n)
        var rng = Rand(seed: seed)
        // Bands a third of an octave wide, each its own decaying noise.
        var fc = 45.0
        while fc < min(15_000, sr * 0.45) {
            let t60 = PianoGen.logInterp(fc, [(50, 0.24), (300, 0.13), (1000, 0.08), (3000, 0.045), (8000, 0.022), (15000, 0.012)]) * decayScale
            let gain = pow(10, PianoGen.logInterp2(fc, radiation) / 20) * (1 + 0.35 * rng.next())
            var bp = Biquad(), bp2 = Biquad()
            bp.set(.bandpass, freq: fc, q: 4.3, sr: sr); bp2 = bp
            let k = -6.9078 / (t60 * sr)
            // Scale so each band carries its share of the energy whatever its bandwidth.
            let g = gain * sqrt(fc) * 0.02
            for i in 0..<n {
                let v = bp2.process(bp.process(rng.next())) * g * exp(k * Double(i))
                h[i] += Float(v)
            }
            fc *= pow(2, 1.0 / 3)
        }
        // The resolved low modes.
        for f in lowModes {
            let ph = rng.unit() * 2 * Double.pi
            let a = 0.35 * (1 + 0.3 * rng.next())
            let k = -6.9078 / (0.16 * decayScale * sr)
            for i in 0..<n { h[i] += Float(a * sin(2 * Double.pi * f * Double(i) / sr + ph) * exp(k * Double(i))) }
        }
        // A short fade at the end, then unit energy.
        let fade = Int(0.01 * sr)
        for i in 0..<fade { h[n - 1 - i] *= Float(i) / Float(fade) }
        var e: Float = 0
        for v in h { e += v * v }
        let norm = 1 / max(sqrt(e), 1e-9)
        return h.map { $0 * norm }
    }
}
