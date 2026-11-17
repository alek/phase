import Foundation

/// Pieces of the modelled acoustic kit, mapped from General MIDI drum notes.
enum KitPiece {
    case kick, snare, sidestick, clap, closedHat, pedalHat, openHat, tomLow, tomMid, tomHigh
    case crash, ride, rideBell, cowbell, tambourine, shaker

    static func forNote(_ note: Int) -> KitPiece {
        switch note {
        case 35, 36: return .kick
        case 37: return .sidestick
        case 38, 40: return .snare
        case 39: return .clap
        case 41, 43: return .tomLow
        case 42: return .closedHat
        case 44: return .pedalHat
        case 45, 47: return .tomMid
        case 46: return .openHat
        case 48, 50: return .tomHigh
        case 49, 52, 55, 57: return .crash
        case 51, 59: return .ride
        case 53: return .rideBell
        case 54: return .tambourine
        case 56: return .cowbell
        case 69, 70, 82: return .shaker
        default:
            let map: [KitPiece] = [.kick, .sidestick, .snare, .clap, .snare, .tomLow, .closedHat, .tomLow, .pedalHat, .tomMid, .openHat, .tomHigh]
            return map[((note % 12) + 12) % 12]
        }
    }

    var isHat: Bool { self == .closedHat || self == .pedalHat }
}

/// One hit of the modelled acoustic kit.
///
/// Drum heads are banks of circular-membrane modes (Bessel ratios 1, 1.59, 2.14, 2.30 …) whose
/// pitch sags just after the hit as the head's extra tension relaxes; the stick's contact time
/// shortens with velocity, so harder hits are brighter. Snare wires are noise whose level
/// follows the bottom head's motion, so they rattle in time with it and stay audible on ghost
/// notes. Cymbals and hats are dense banks of inharmonic plate modes plus shaped noise: the
/// ride has its ping, its wash that builds after the stick and its bell; hats are two plates
/// pressed together. Every hit varies a little, like a drummer's.
final class KitGen {
    typealias V = SIMD8<Float>
    static let groups = 5
    static let maxModes = groups * 8

    let re = UnsafeMutablePointer<V>.allocate(capacity: groups)
    let im = UnsafeMutablePointer<V>.allocate(capacity: groups)
    let cr = UnsafeMutablePointer<V>.allocate(capacity: groups)
    let ci = UnsafeMutablePointer<V>.allocate(capacity: groups)
    let radius = UnsafeMutablePointer<V>.allocate(capacity: groups)
    let omega = UnsafeMutablePointer<V>.allocate(capacity: groups)
    var groupCount = 0

    var piece = KitPiece.kick
    var t = 0
    var length = 0
    var done = true
    var choke: Float = 1
    var choking = false
    var vel = 1.0
    var glide = 0.0, glideTau = 0.01
    var glideApplied = -1.0
    var rng = Rand(seed: freshSeed())
    var panL: Float = 1, panR: Float = 1
    var level: Float = 0

    // Two noise layers (snare wires, cymbal wash, shaker …) and a stick click.
    struct Noise {
        var bp = Biquad(), hp = Biquad()
        var level = 0.0, env = 0.0, attackCoef = 0.0, decayCoef = 0.0, rise = 0.0
        /// Follows the modes' motion (snare wires).
        var wire = false
        /// Re-hits in samples (claps, tambourine jingles).
        var bursts: (Int, Int, Int) = (-1, -1, -1)
    }
    var noise = [Noise(), Noise()]
    var click = 0.0, clickDecay = 0.0
    var clickBP = Biquad()

    deinit { for p in [re, im, cr, ci, radius, omega] { p.deallocate() } }

    // Plate partials (Hz) for hats and cymbals, from measured cymbal spectra: few low body
    // modes and a dense cluster between 3 and 12 kHz.
    static let hatModes: [Double] = [412, 588, 1043, 1630, 2187, 2951, 3389, 4122, 4870, 5480, 6233, 6990, 7721, 8414, 9163, 10050, 10904, 11852, 12801, 13910]
    static let pingModes: [Double] = [2384, 2953, 3421, 4052, 4713, 5301, 6012]
    static let washModes: [Double] = [5620, 6110, 6740, 7180, 7790, 8350, 8960, 9520, 10230, 10870, 11540, 12260]
    static let bellModes: [(Double, Double, Double)] = [(618, 1, 2.6), (1312, 0.7, 2.1), (1984, 0.6, 1.7), (2893, 0.45, 1.3), (3741, 0.35, 1), (5106, 0.25, 0.8)]
    static let membrane: [Double] = [1, 1.594, 2.136, 2.296, 2.653, 2.918, 3.156, 3.501, 3.600, 4.060]
    static let kickAmps: [Double] = [1, 0.45, 0.3, 0.25, 0.16, 0.12, 0.08, 0.06]
    static let kickDecays: [Double] = [1, 0.5, 0.35, 0.3, 0.25, 0.2, 0.18, 0.15]
    static let snareAmps: [Double] = [1, 0.75, 0.55, 0.5, 0.4, 0.35, 0.28, 0.22, 0.2, 0.15]
    static let snareDecays: [Double] = [1.2, 0.8, 0.7, 0.6, 0.5, 0.45, 0.4, 0.35, 0.3, 0.3]
    static let tomAmps: [Double] = [1, 0.55, 0.4, 0.35, 0.25, 0.2]
    static let tomDecays: [Double] = [1, 0.6, 0.5, 0.4, 0.35, 0.3]
    static let stickModes: [(Double, Double, Double)] = [(505, 1, 0.045), (1160, 0.6, 0.03), (1730, 0.5, 0.025), (2910, 0.35, 0.02)]
    static let rideBody: [(Double, Double)] = [(355, 0.22), (521, 0.18), (790, 0.18)]
    static let cowbellModes: [(Double, Double, Double)] = [(562, 1, 0.35), (845, 0.8, 0.3), (1320, 0.3, 0.2), (1720, 0.25, 0.15)]
    static let jingleModes: [Double] = [5230, 6410, 7320, 8810, 10140]

    private var modes = 0
    private func addMode(_ f: Double, _ amp: Double, _ decay: Double, sr: Double, tc: Double) {
        guard modes < KitGen.maxModes, f < sr * 0.45, amp > 0 else { return }
        // The stick's contact time rounds off the high modes; each hit varies a little.
        let w = 1 / (1 + pow(f * tc, 2))
        let jitter = 1 + 0.15 * rng.next()
        let g = modes / 8, lane = modes % 8
        re[g][lane] = Float(amp * w * jitter)
        im[g][lane] = 0
        radius[g][lane] = Float(exp(-6.9078 / (max(decay, 0.003) * sr)))
        omega[g][lane] = Float(2 * Double.pi * f / sr)
        modes += 1
    }

    private func setNoise(_ i: Int, bp: Double, q: Double, hp: Double, attack: Double, decay: Double, level: Double,
                          wire: Bool = false, bursts: (Double, Double, Double)? = nil, sr: Double) {
        var n = Noise()
        n.bp.set(.bandpass, freq: min(bp, sr * 0.45), q: q, sr: sr)
        n.hp.set(.highpass, freq: min(hp, sr * 0.45), q: 0.7, sr: sr)
        n.level = level
        n.env = 1
        n.rise = attack <= 0 ? 1 : 0
        n.attackCoef = exp(-1 / (max(attack, 0.0002) * sr))
        n.decayCoef = exp(-6.9078 / (max(decay, 0.003) * sr))
        n.wire = wire
        if let b = bursts { n.bursts = (Int(b.0 * sr), Int(b.1 * sr), Int(b.2 * sr)) }
        noise[i] = n
    }

    func start(note: Int, velocity: Double, p: DrumParams, sr: Double) {
        piece = KitPiece.forNote(note)
        vel = clampD(velocity, 0.01, 1)
        t = 0; done = false; choke = 1; choking = false
        modes = 0
        glide = 0; glideApplied = -1
        noise[0].level = 0; noise[1].level = 0
        click = 0
        // Kit pitch, as a sampled break played faster or slower: everything higher and shorter.
        let r = pow(2, clampD(p.pitch, -24, 24) / 12)
        let tc = (0.0009 - 0.0006 * vel) / r
        let hv = pow(vel, 1.4)
        var pan = 0.0
        var tail = 0.3
        let tone = 0.85 + 0.3 * clampD(p.hatTone, 0, 1)

        func membrane(_ f0: Double, amps: [Double], decays: [Double], decay: Double, _ scale: Double) {
            for k in 0..<min(amps.count, KitGen.membrane.count) {
                addMode(f0 * KitGen.membrane[k], amps[k] * scale, decays[k] * decay / r, sr: sr, tc: tc)
            }
        }

        switch piece {
        case .kick:
            let f0 = p.kickTune * r
            membrane(f0, amps: KitGen.kickAmps, decays: KitGen.kickDecays, decay: p.kickDecay, hv * 1.1)
            glide = 0.25 * p.kickPunch; glideTau = 0.012 / r
            // Beater: the felt's slap and a little click of the batter head.
            setNoise(0, bp: 450 * r, q: 0.7, hp: 40, attack: 0, decay: 0.035 / r, level: 0.5 * hv, sr: sr)
            click = 0.5 * p.kickClick * hv; clickDecay = exp(-1 / (0.0012 / r * sr))
            clickBP.set(.bandpass, freq: 3500 * r, q: 0.8, sr: sr)
            tail = p.kickDecay * 1.2 / r
        case .snare:
            let f0 = p.snareTune * r
            membrane(f0, amps: KitGen.snareAmps, decays: KitGen.snareDecays, decay: p.snareDecay, hv * 0.55)
            glide = 0.06; glideTau = 0.01 / r
            // Wires: they rattle with the bottom head, quieter hits keep relatively more of them.
            setNoise(0, bp: 5200 * r, q: 0.5, hp: 1800 * r, attack: 0.0006, decay: p.snareDecay * 1.15 / r,
                     level: clampD(p.snareSnappy, 0, 1) * 1.3 * pow(vel, 0.9), wire: true, sr: sr)
            setNoise(1, bp: 900 * r, q: 0.6, hp: 150, attack: 0, decay: 0.03 / r, level: 0.25 * hv, sr: sr)
            click = 0.6 * hv; clickDecay = exp(-1 / (0.0014 / r * sr))
            clickBP.set(.bandpass, freq: 1900 * r, q: 0.7, sr: sr)
            tail = p.snareDecay * 1.6 / r
        case .sidestick:
            for (f, a, d) in KitGen.stickModes { addMode(f * r, a * hv * 0.5, d / r, sr: sr, tc: tc * 0.5) }
            addMode(p.snareTune * r, 0.15 * hv, 0.09 / r, sr: sr, tc: tc * 0.5)
            click = 0.5 * hv; clickDecay = exp(-1 / (0.0008 / r * sr))
            clickBP.set(.bandpass, freq: 3200 * r, q: 1, sr: sr)
            tail = 0.12 / r
        case .clap:
            setNoise(0, bp: 1150 * r, q: 1.4, hp: 400, attack: 0, decay: max(0.03, p.clapDecay) / r, level: 1.6 * hv,
                     bursts: (0.0105 / r, 0.0215 / r, 0.0335 / r), sr: sr)
            tail = p.clapDecay * 1.4 / r + 0.05
        case .closedHat, .pedalHat, .openHat:
            let pedal = piece == .pedalHat
            let decay = (piece == .openHat ? 0.25 + p.hatDecay * 0.9 : (pedal ? 0.03 : 0.03 + p.hatDecay * 0.08)) / r
            for (k, f) in KitGen.hatModes.enumerated() {
                let amp = (k < 3 ? 0.15 : (f < 4000 ? 0.4 : 0.55)) * (pedal ? 0.5 : 1)
                addMode(f * tone * r, amp * hv * 0.4, decay * (f > 9000 ? 0.7 : 1), sr: sr, tc: tc * 0.3)
            }
            setNoise(0, bp: (pedal ? 3500 : 9000) * tone * r, q: 0.6, hp: (pedal ? 1500 : 6500) * r, attack: pedal ? 0.004 : 0,
                     decay: decay * 1.1, level: (pedal ? 0.9 : 1.4) * hv, sr: sr)
            if !pedal { click = 0.4 * hv; clickDecay = exp(-1 / (0.0007 * sr)); clickBP.set(.bandpass, freq: 6000 * r, q: 0.8, sr: sr) }
            pan = 0.25
            tail = decay * 1.4
        case .tomLow, .tomMid, .tomHigh:
            let base = piece == .tomLow ? 92.0 : (piece == .tomMid ? 128.0 : 172.0)
            membrane(base * p.tomTune * r, amps: KitGen.tomAmps, decays: KitGen.tomDecays, decay: p.tomDecay, hv * 0.9)
            glide = 0.12; glideTau = 0.05 / r
            click = 0.35 * hv; clickDecay = exp(-1 / (0.0012 * sr))
            clickBP.set(.bandpass, freq: 2500 * r, q: 0.8, sr: sr)
            pan = piece == .tomLow ? -0.25 : (piece == .tomMid ? 0 : 0.2)
            tail = p.tomDecay * 1.3 / r
        case .ride:
            let d = p.cymbalDecay / r
            for (f, a) in KitGen.rideBody { addMode(f * tone * r, a * hv * 0.4, d * 1.6, sr: sr, tc: tc) }
            for f in KitGen.pingModes { addMode(f * tone * r, 0.13 * hv, d * 0.6, sr: sr, tc: tc * 0.4) }
            for f in KitGen.washModes { addMode(f * tone * r, 0.05 * hv, d * 1.1, sr: sr, tc: tc * 0.4) }
            // The wash swells for a moment after the stick.
            setNoise(0, bp: 8500 * r, q: 0.4, hp: 5500 * r, attack: 0.018, decay: d, level: 0.1 * hv, sr: sr)
            click = 0.35 * hv; clickDecay = exp(-1 / (0.0009 * sr))
            clickBP.set(.bandpass, freq: 5000 * r, q: 0.9, sr: sr)
            pan = -0.3
            tail = d * 1.6
        case .rideBell:
            let d = p.cymbalDecay / r
            for (f, a, dd) in KitGen.bellModes { addMode(f * tone * r, a * hv * 0.2, dd * d / 1.5, sr: sr, tc: tc * 0.4) }
            for f in KitGen.washModes[0..<8] { addMode(f * tone * r, 0.03 * hv, d, sr: sr, tc: tc * 0.4) }
            click = 0.3 * hv; clickDecay = exp(-1 / (0.0008 * sr))
            clickBP.set(.bandpass, freq: 4000 * r, q: 0.9, sr: sr)
            pan = -0.3
            tail = d * 1.8
        case .crash:
            let d = p.cymbalDecay * 1.2 / r
            for (k, f) in KitGen.hatModes.enumerated() {
                addMode(f * 0.92 * tone * r, (k < 3 ? 0.12 : 0.18) * hv, d * (f > 8000 ? 0.6 : 1), sr: sr, tc: tc * 0.3)
            }
            for f in KitGen.washModes { addMode(f * 0.97 * r, 0.09 * hv, d * 0.8, sr: sr, tc: tc * 0.3) }
            setNoise(0, bp: 7000 * r, q: 0.35, hp: 3500 * r, attack: 0.003, decay: d, level: 0.45 * hv, sr: sr)
            pan = -0.2
            tail = d * 1.3
        case .cowbell:
            for (f, a, dd) in KitGen.cowbellModes {
                addMode(f * r, a * hv * 0.35, dd / r, sr: sr, tc: tc)
            }
            click = 0.3 * hv; clickDecay = exp(-1 / (0.0008 * sr)); clickBP.set(.bandpass, freq: 2600 * r, q: 1, sr: sr)
            tail = 0.45 / r
        case .tambourine:
            for f in KitGen.jingleModes { addMode(f * r, 0.12 * hv, 0.16 / r, sr: sr, tc: tc * 0.3) }
            setNoise(0, bp: 7500 * r, q: 1.2, hp: 4000 * r, attack: 0, decay: 0.12 / r, level: 0.9 * hv,
                     bursts: (0.009 / r, 0.021 / r, 0.034 / r), sr: sr)
            pan = 0.35
            tail = 0.3 / r
        case .shaker:
            setNoise(0, bp: 6500 * r, q: 0.8, hp: 3000 * r, attack: 0.012 / r, decay: 0.07 / r, level: 3 * pow(vel, 1.2), sr: sr)
            pan = 0.3
            tail = 0.15 / r
        }
        groupCount = (modes + 7) / 8
        for i in modes..<(groupCount * 8) {
            let g = i / 8, lane = i % 8
            re[g][lane] = 0; im[g][lane] = 0; radius[g][lane] = 0; omega[g][lane] = 0
        }
        for g in 0..<groupCount { im[g] = V() }
        updateRotation(sr: sr)
        let a = (clampD(pan, -1, 1) + 1) * Double.pi / 4
        panL = Float(cos(a) * 1.414); panR = Float(sin(a) * 1.414)
        length = Int((tail + 0.02) * sr)
    }

    private func updateRotation(sr: Double) {
        let bend = glide > 0 ? 1 + glide * exp(-Double(t) / (glideTau * sr)) : 1
        glideApplied = bend
        let b = Float(bend)
        for g in 0..<groupCount {
            let w = omega[g] * b
            var c = V(), s = V()
            for lane in 0..<8 { c[lane] = cosf(w[lane]); s[lane] = sinf(w[lane]) }
            cr[g] = radius[g] * c; ci[g] = radius[g] * s
        }
    }

    func chokeNow() { choking = true }

    /// Writes `n` samples; returns false once the hit has finished.
    func render(_ n: Int, p: DrumParams, sr: Double, _ L: Buf, _ R: Buf) -> Bool {
        if done { for s in 0..<n { L[s] = 0; R[s] = 0 }; return false }
        if glide > 0 && Double(t) < glideTau * sr * 6 { updateRotation(sr: sr) }
        var peak: Float = 0
        let drive = 1 + p.drive * 3
        let driveNorm = 1 / tanh(drive)
        for s in 0..<n {
            var m: Float = 0
            for g in 0..<groupCount {
                let a = re[g], b = im[g]
                re[g] = cr[g] * a - ci[g] * b
                im[g] = ci[g] * a + cr[g] * b
                m += im[g].sum()
            }
            var y = Double(m)
            for i in 0..<2 where noise[i].level > 0 {
                var nz = noise[i]
                let ts = t + s
                if ts == nz.bursts.0 || ts == nz.bursts.1 || ts == nz.bursts.2 { nz.env = 1 }
                nz.rise = 1 - (1 - nz.rise) * nz.attackCoef
                nz.env *= nz.decayCoef
                var x = nz.hp.process(nz.bp.process(rng.next())) * nz.env * nz.rise * nz.level
                if nz.wire { x *= 0.35 + min(1.0, abs(y) * 6) }
                y += x
                noise[i] = nz
            }
            if click > 1e-6 {
                y += clickBP.process(rng.next()) * click
                click *= clickDecay
            }
            if choking { choke *= 0.996 }
            y = tanh(y * drive) * driveNorm * Double(choke)
            let o = Float(y)
            L[s] = o * panL; R[s] = o * panR
            peak = max(peak, abs(o))
        }
        t += n
        level = peak
        if t >= length || choke < 0.001 { done = true }
        return !done
    }
}

/// The acoustic kit's room and sampler on a track: a small, bright room around the kit and,
/// with crunch, the 12-bit, reduced-rate grit of breaks lifted from records on an old sampler.
final class KitRoom {
    let room: FDNReverb
    var holdL: Float = 0, holdR: Float = 0, holdPhase = 0.0
    var aaL = Biquad(), aaR = Biquad(), aa2L = Biquad(), aa2R = Biquad()
    var aaKey = -1.0
    let wetL = UnsafeMutablePointer<Float>.allocate(capacity: kBlock)
    let wetR = UnsafeMutablePointer<Float>.allocate(capacity: kBlock)

    init(sr: Double) {
        room = FDNReverb(sr: sr, maxScale: 0.5)
    }
    deinit { wetL.deallocate(); wetR.deallocate() }

    func process(_ L: Buf, _ R: Buf, _ n: Int, p: DrumParams, sr: Double) {
        let amt = clampD(p.room, 0, 1)
        if amt > 0.001 {
            room.configure(scale: 0.22, decay: 0.35 + 0.6 * amt, damping: 0.35, diffusion: 0.7, modulation: 0.1, lowCut: 120, sr: sr)
            for s in 0..<n { wetL[s] = L[s]; wetR[s] = R[s] }
            room.process(wetL, wetR, n)
            let w = Float(amt * 0.5)
            for s in 0..<n { L[s] += wetL[s] * w; R[s] += wetR[s] * w }
        }
        let crunch = clampD(p.crunch, 0, 1)
        guard crunch > 0.001 else { return }
        // Sampler: anti-alias filter, sample-and-hold at a lower rate, fewer bits.
        let rate = 26_040 * (1 - 0.55 * crunch)
        if aaKey != rate + sr {
            aaKey = rate + sr
            aaL.set(.lowpass, freq: rate * 0.42, q: 0.7, sr: sr); aaR = aaL
            aa2L.set(.lowpass, freq: rate * 0.45, q: 0.6, sr: sr); aa2R = aa2L
        }
        let bits = 12 - 4 * crunch
        let steps = Float(pow(2, bits - 1))
        let inc = rate / sr
        for s in 0..<n {
            let l = Float(aaL.process(Double(L[s]))), r = Float(aaR.process(Double(R[s])))
            holdPhase += inc
            if holdPhase >= 1 {
                holdPhase -= 1
                holdL = (l * steps).rounded() / steps
                holdR = (r * steps).rounded() / steps
            }
            L[s] = Float(aa2L.process(Double(holdL))) * 1.05
            R[s] = Float(aa2R.process(Double(holdR))) * 1.05
        }
    }
}
