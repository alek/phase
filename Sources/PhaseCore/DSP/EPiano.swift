import Foundation

/// Physically modelled electric piano voice.
///
/// A Rhodes note is a tine (a thin steel rod, clamped at one end) screwed to a tone bar that
/// rings with it like the other prong of a tuning fork. The neoprene hammer sets the tine
/// moving: its fundamental, a second cantilever mode high above it that is heard as the bell
/// and dies in a fraction of a second, and a faint third mode. The tone bar sits a hair off
/// the tine's pitch, so the two beat slowly and carry the long sustain.
///
/// The tine's tip moves in front of an electromagnetic pickup whose field falls off to either
/// side of the pole: the voltage is the rate of change of that field, Φ(u) = 1 / (1 + (u − s)²),
/// where u is the tip's displacement and s how far off the pole axis the tine rests (the
/// voicing). Off-axis, small swings are nearly linear and sound round; hit harder and the tip
/// sweeps over the curve's shoulder, adding the harmonics heard as bark and growl (mostly
/// even ones, from the curve's bend). A tine centred on the pole doubles its own frequency
/// (hollow, nasal); at the curve's inflection the swing is most linear (pure, round).
///
/// The Wurlitzer has a steel reed instead (cantilever modes 1, 6.27, 17.55) and an
/// electrostatic pickup, whose capacitance rises sharply as the reed nears the plate.
final class EPianoGen {
    static let maxModes = 5
    // Mode state: rotation (re, im), per-sample coefficients, decay per sample.
    let re = UnsafeMutablePointer<Double>.allocate(capacity: maxModes)
    let im = UnsafeMutablePointer<Double>.allocate(capacity: maxModes)
    let cosw = UnsafeMutablePointer<Double>.allocate(capacity: maxModes)
    let sinw = UnsafeMutablePointer<Double>.allocate(capacity: maxModes)
    let lnRing = UnsafeMutablePointer<Double>.allocate(capacity: maxModes)
    let lnDamp = UnsafeMutablePointer<Double>.allocate(capacity: maxModes)
    let cr = UnsafeMutablePointer<Double>.allocate(capacity: maxModes)
    let ci = UnsafeMutablePointer<Double>.allocate(capacity: maxModes)
    var modeCount = 0
    var dampApplied = -1.0
    var keyDown = true

    // Pickup
    var drive = 1.0, offset = 0.6, norm = 1.0, prevPhi = 0.0, wurli = false
    var onset = 0.0, onsetCoef = 0.0
    var gl: Float = 1, gr: Float = 1

    // Hammer and damper noise
    var click = 0.0, clickDecay = 0.0
    var clickBP = Biquad()
    var thump = 0.0, thumpPhase = 0.0, thumpInc = 0.0, thumpDecay = 0.0
    var damperNoise = 0.0
    var rng = Rand(seed: freshSeed())
    var mechanics = 0.0
    var level: Float = 0
    var quietBlocks = 0
    var t = 0

    init() {
        for p in [re, im, cosw, sinw, lnRing, lnDamp, cr, ci] { p.initialize(repeating: 0, count: EPianoGen.maxModes) }
    }

    deinit { for p in [re, im, cosw, sinw, lnRing, lnDamp, cr, ci] { p.deallocate() } }

    /// Ring time (to −60 dB) of a Rhodes tine's fundamental by note.
    static func ringTime(_ note: Double) -> Double {
        PianoGen.logInterp(note, ringTable)
    }
    private static let ringTable: [(Double, Double)] = [(28, 16), (40, 12), (52, 9), (64, 6.5), (76, 4), (88, 2.2), (100, 1.2), (108, 0.9)]

    /// The bell partial's ratio to the fundamental: the tuning spring's mass near the tip
    /// lowers the fundamental more than the second mode, most in the bass.
    static func bellRatio(_ note: Double) -> Double {
        PianoGen.logInterp(note, [(28, 7.6), (52, 7.0), (76, 6.2), (100, 5.3)])
    }

    func start(note: Int, freq: Double, velocity: Double, p: EPianoParams, sr: Double) {
        let key = Double(note)
        let vel = clampD(velocity, 0.01, 1)
        let model = p.model
        wurli = model == .wurlitzer
        keyDown = true
        dampApplied = -1
        quietBlocks = 0
        t = 0

        let hard = clampD(p.hardness + (model == .dyno ? 0.3 : 0), 0, 1)
        let cents = clampD(p.detune, 0, 30) * PianoGen.keyRandom(note, 7)
        let f0 = freq * pow(2, cents / 1200)
        var ring = EPianoGen.ringTime(key) * clampD(p.decay, 0.1, 5)
        if wurli { ring *= 0.55 }
        if model == .mk2 { ring *= 0.9 }
        let damperT = max(0.01, p.damper) * (key < 40 ? 1.5 : 1)
        let nyq = sr * 0.45

        // Bell amount: harder hammers and harder playing excite the second mode more.
        var bell = clampD(p.bell, 0, 1) * (0.25 + 0.75 * hard) * pow(vel, 0.7)
        switch model {
        case .suitcase: break
        case .stage: bell *= 0.8
        case .mk2: bell *= 1.2
        case .dyno: bell *= 2.2
        case .wurlitzer: bell *= 0.5
        }
        // Contact time of the hammer: it rounds off the onset and the highest mode.
        let tc = (0.0018 - 0.0012 * hard) * (1.25 - 0.5 * vel) * (wurli ? 0.7 : 1)
        onset = 0
        onsetCoef = exp(-1 / (max(tc, 0.0002) * 0.5 * sr))

        // Modes: (ratio, amplitude, ring time). Amplitudes are of displacement; the pickup
        // differentiates, so a mode at k × f0 sounds k times stronger.
        let r2 = wurli ? 6.27 : EPianoGen.bellRatio(key)
        let r3 = wurli ? 17.55 : r2 * 2.6
        let bellRing = clampD(0.9 - 0.007 * (key - 28), 0.12, 0.9) * (wurli ? 0.4 : 1)
        let bar = wurli ? 0.0 : 0.3
        let barCents = 0.6 + 0.8 * abs(PianoGen.keyRandom(note, 11))
        let modes: [(Double, Double, Double)] = [
            (1, 1, ring),
            (pow(2, barCents / 1200), bar, ring * 1.5),
            (r2, bell * 0.09, bellRing),
            (r3, bell * 0.012 * hard, bellRing * 0.25),
        ]
        modeCount = 0
        for (ratio, amp, rt) in modes where amp > 0 {
            let f = f0 * ratio
            guard f < nyq else { continue }
            let i = modeCount
            let w = 2 * Double.pi * f / sr
            cosw[i] = cos(w); sinw[i] = sin(w)
            re[i] = amp; im[i] = 0
            lnRing[i] = -6.9078 / (max(rt, 0.02) * sr)
            lnDamp[i] = -6.9078 / (damperT * sr) * (1 + 0.5 * (ratio - 1) / 6)
            modeCount += 1
        }
        updateRadii(damp: 0)

        // Pickup: velocity swings the tine further across the field's curve.
        var k = 0.15 + 1.1 * clampD(p.bark, 0, 1)
        switch model {
        case .suitcase: break
        case .stage: k *= 1.1
        case .mk2: k *= 0.9
        case .dyno: k *= 0.75
        case .wurlitzer: k *= 0.8
        }
        drive = k * pow(vel, 1.1)
        if wurli {
            offset = 0
            norm = 1 / max(drive, 1e-4) * sr / (2 * Double.pi * f0)
        } else {
            // 0 → nearly centred on the pole (even harmonics, hollow); 1 → at the field's
            // inflection, where the swing is most linear (pure, round).
            offset = 0.08 + 0.47 * pow(clampD(p.voicing, 0, 1), 0.8)
            let s = offset
            let slope = 2 * s / ((1 + s * s) * (1 + s * s))
            norm = 1 / (max(drive, 1e-4) * max(slope, 0.18)) * sr / (2 * Double.pi * f0)
        }
        // Even out the keyboard: the treble's small tines read quieter through the pickup.
        norm *= pow(10, (0.12 * (key - 60)) / 20) * 0.35 * pow(vel, 0.25)
        prevPhi = phi(0)

        // Stereo spread across the keys.
        let pan = clampD((key - 64) / 36, -1, 1) * clampD(p.width, 0, 1)
        let a = (pan + 1) * Double.pi / 4
        gl = Float(cos(a) * 1.414); gr = Float(sin(a) * 1.414)

        // Hammer: a short knock of neoprene on steel, and the key's thump.
        mechanics = clampD(p.mechanics, 0, 1)
        click = mechanics * vel * 0.05 * (0.5 + hard)
        clickDecay = exp(-1 / (0.003 * sr))
        clickBP = Biquad()
        clickBP.set(.bandpass, freq: min(2200 + key * 20, sr * 0.4), q: 1.5, sr: sr)
        thump = mechanics * vel * 0.04
        thumpPhase = 0
        thumpInc = 90 / sr
        thumpDecay = exp(-1 / (0.02 * sr))
        damperNoise = 0
    }

    @inline(__always) private func phi(_ u: Double) -> Double {
        if wurli {
            // Electrostatic: charge follows 1 / (gap − x); the reed swings toward the plate.
            let x = min(u, 0.85)
            return x / (1 - 0.55 * x)
        }
        let d = u - offset
        return 1 / (1 + d * d)
    }

    private func updateRadii(damp: Double) {
        for i in 0..<modeCount {
            let r = exp(lnRing[i] + lnDamp[i] * damp)
            cr[i] = r * cosw[i]; ci[i] = r * sinw[i]
        }
        dampApplied = damp
    }

    func release() { keyDown = false }

    /// Renders `n` samples into L/R; returns false once the note has died away.
    func render(_ n: Int, p: EPianoParams, sr: Double, _ L: Buf, _ R: Buf) -> Bool {
        let pedal = clampD(p.pedal, 0, 1)
        let damp = keyDown ? 0 : (1 - pedal) * (1 - pedal)
        if abs(damp - dampApplied) > 0.01 {
            if damp > dampApplied + 0.2 && damperNoise == 0 { damperNoise = mechanics * 0.006 }
            updateRadii(damp: damp)
        }
        var peak: Float = 0
        let mc = modeCount
        let re = self.re, im = self.im, cr = self.cr, ci = self.ci
        var on = onset, prev = prevPhi
        let oc = onsetCoef, dr = drive, nm = wurli ? -norm : norm
        for s in 0..<n {
            var x = 0.0
            for i in 0..<mc {
                let a = re[i], b = im[i]
                re[i] = cr[i] * a - ci[i] * b
                let nb = ci[i] * a + cr[i] * b
                im[i] = nb
                x += nb
            }
            on = 1 - (1 - on) * oc
            let ph = phi(dr * x * on)
            var y = (ph - prev) * nm
            prev = ph
            if click > 1e-7 || thump > 1e-7 || damperNoise > 1e-7 {
                y += clickBP.process(rng.next()) * click + sin(2 * Double.pi * thumpPhase) * thump + rng.next() * damperNoise
                thumpPhase += thumpInc
                click *= clickDecay; thump *= thumpDecay; damperNoise *= 0.997
            }
            let o = Float(y)
            L[s] = o * gl; R[s] = o * gr
            peak = max(peak, abs(o))
        }
        onset = on; prevPhi = prev
        t += n
        level = peak
        quietBlocks = peak < 2e-5 ? quietBlocks + 1 : 0
        return quietBlocks < 64
    }
}

/// The electric piano's preamp and speaker on a track: tone, tube drive, the suitcase's
/// stereo tremolo (or the Wurlitzer's mono one) and the cabinet's roll-off.
final class EPianoAmp {
    var phase = 0.0
    var lowL = Biquad(), lowR = Biquad(), highL = Biquad(), highR = Biquad(), cabL = Biquad(), cabR = Biquad()
    var dcL = 0.0, dcR = 0.0, dcInL = 0.0, dcInR = 0.0
    var configured: (EPianoModel, Double, Double)?

    private func configure(_ p: EPianoParams, sr: Double) {
        let key = (p.model, p.tone, sr)
        if let c = configured, c == key { return }
        configured = key
        let tone = clampD(p.tone, 0, 1) - 0.5
        var cab: Double
        var bassDb = -tone * 6, trebleDb = tone * 14
        switch p.model {
        case .suitcase: cab = 6500; bassDb += 2.5
        case .stage: cab = 4800
        case .mk2: cab = 8000; trebleDb += 2
        case .dyno: cab = 12000; trebleDb += 5; bassDb -= 1
        case .wurlitzer: cab = 5500; bassDb -= 1.5; trebleDb += 1
        }
        lowL.set(.lowShelf, freq: 180, q: 0.7, gainDb: bassDb, sr: sr); lowR = lowL
        highL.set(.highShelf, freq: 2500, q: 0.7, gainDb: trebleDb, sr: sr); highR = highL
        cabL.set(.lowpass, freq: cab, q: 0.8, sr: sr); cabR = cabL
    }

    func process(_ L: Buf, _ R: Buf, _ n: Int, p: EPianoParams, sr: Double) {
        configure(p, sr: sr)
        let drive = clampD(p.drive, 0, 1)
        let g = 1 + drive * 5
        // Asymmetric tube stage: even harmonics, normalised to unity at low level.
        let bias = 0.15 * drive
        let off = tanh(bias)
        let normG = 1 / (g * (1 - off * off))
        let depth = clampD(p.tremolo, 0, 1)
        let inc = clampD(p.tremoloRate, 0.1, 15) / sr
        let mono = p.model == .wurlitzer
        for s in 0..<n {
            var l = Double(L[s]), r = Double(R[s])
            if drive > 0.001 {
                l = (tanh(l * g + bias) - off) * normG
                r = (tanh(r * g + bias) - off) * normG
            }
            // DC blocker after the asymmetric stage.
            let yl = l - dcInL + 0.9995 * dcL; dcInL = l; dcL = yl
            let yr = r - dcInR + 0.9995 * dcR; dcInR = r; dcR = yr
            l = cabL.process(highL.process(lowL.process(yl)))
            r = cabR.process(highR.process(lowR.process(yr)))
            if depth > 0.001 {
                let lfo = sin(2 * Double.pi * phase)
                if mono {
                    let gn = 1 - depth * 0.5 * (1 + lfo)
                    l *= gn; r *= gn
                } else {
                    // Suitcase "vibrato": the two speaker sides swap in level.
                    let gL = 1 - depth * 0.5 * (1 + lfo), gR = 1 - depth * 0.5 * (1 - lfo)
                    let m = (l + r) * 0.5
                    l = (l * (1 - depth) + m * depth) * gL * (1 + depth * 0.4)
                    r = (r * (1 - depth) + m * depth) * gR * (1 + depth * 0.4)
                }
            }
            phase += inc
            if phase >= 1 { phase -= 1 }
            L[s] = Float(l); R[s] = Float(r)
        }
    }
}
