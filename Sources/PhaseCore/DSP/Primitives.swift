import Foundation

/// Audio is processed in blocks of at most this many frames (control-rate granularity).
let kBlock = 32

@inline(__always) func clampD(_ v: Double, _ lo: Double, _ hi: Double) -> Double { v < lo ? lo : (v > hi ? hi : v) }
@inline(__always) func dbToGain(_ db: Double) -> Double { pow(10, db / 20) }
@inline(__always) func gainToDb(_ g: Double) -> Double { g > 1e-9 ? 20 * log10(g) : -180 }
@inline(__always) func midiToHz(_ n: Double) -> Double { 440 * pow(2, (n - 69) / 12) }

/// Shared 4096-point sine table with a guard point; phase is in cycles.
enum SineTable {
    static let size = 4096
    static let ptr: UnsafeMutablePointer<Float> = {
        let p = UnsafeMutablePointer<Float>.allocate(capacity: size + 1)
        for i in 0...size { p[i] = Float(sin(2 * Double.pi * Double(i) / Double(size))) }
        return p
    }()
}

@inline(__always) func sineLookup(_ t: UnsafeMutablePointer<Float>, _ phase: Double) -> Double {
    let p = phase - floor(phase)
    let x = p * 4096
    let i = Int(x)
    let f = Float(x - Double(i))
    return Double(t[i] + (t[i + 1] - t[i]) * f)
}

/// xorshift32 noise source.
struct Rand {
    var state: UInt32
    init(seed: UInt32 = 0x9E37_79B9) { state = seed == 0 ? 1 : seed }
    @inline(__always) mutating func nextU() -> UInt32 {
        state ^= state << 13; state ^= state >> 17; state ^= state << 5
        return state
    }
    /// Uniform in [-1, 1).
    @inline(__always) mutating func next() -> Double { Double(nextU()) / 2_147_483_648.0 - 1 }
    /// Uniform in [0, 1).
    @inline(__always) mutating func unit() -> Double { Double(nextU()) / 4_294_967_296.0 }
}

var globalSeed: UInt32 = 0x1234_5678
func freshSeed() -> UInt32 {
    globalSeed = globalSeed &* 1_664_525 &+ 1_013_904_223
    return globalSeed | 1
}

@inline(__always) func polyBlep(_ t: Double, _ dt: Double) -> Double {
    if t < dt {
        let x = t / dt
        return x + x - x * x - 1
    } else if t > 1 - dt {
        let x = (t - 1) / dt
        return x * x + x + x + 1
    }
    return 0
}

/// Band-limited (PolyBLEP) oscillator sample. `t` is phase in [0,1), `dt` phase increment.
@inline(__always) func oscSample(_ wave: OscWave, _ t: Double, _ dt: Double, _ pw: Double, _ sine: UnsafeMutablePointer<Float>, _ rng: inout Rand) -> Double {
    switch wave {
    case .sine: return sineLookup(sine, t)
    case .triangle: return 1 - 4 * abs(t - 0.5)
    case .saw: return 2 * t - 1 - polyBlep(t, dt)
    case .square, .pulse:
        let w = wave == .square ? 0.5 : pw
        var v = t < w ? 1.0 : -1.0
        v += polyBlep(t, dt)
        var t2 = t - w
        if t2 < 0 { t2 += 1 }
        v -= polyBlep(t2, dt)
        return v
    case .noise: return rng.next()
    }
}

// MARK: - Envelope

struct ADSR {
    enum Stage { case idle, attack, decay, sustain, release }
    var stage = Stage.idle
    var value = 0.0
    private var aInc = 0.0, dCoef = 0.0, rCoef = 0.0, sus = 0.0

    @inline(__always) static func coef(_ time: Double, _ sr: Double) -> Double {
        exp(-6.907755 / (max(time, 0.0005) * sr)) // reach -60 dB after `time`
    }

    mutating func configure(attack: Double, decay: Double, sustain: Double, release: Double, sr: Double) {
        aInc = 1 / (max(attack, 0.0005) * sr)
        dCoef = ADSR.coef(decay, sr)
        rCoef = ADSR.coef(release, sr)
        sus = clampD(sustain, 0, 1)
    }

    mutating func configure(_ p: EnvelopeParams, sr: Double) {
        configure(attack: p.attack, decay: p.decay, sustain: p.sustain, release: p.release, sr: sr)
    }

    /// Starts (or restarts from the current level, to avoid clicks).
    mutating func gateOn() { stage = .attack }
    mutating func gateOff() { if stage != .idle { stage = .release } }
    mutating func reset() { stage = .idle; value = 0 }
    var isIdle: Bool { stage == .idle }

    @inline(__always) mutating func next() -> Double {
        switch stage {
        case .idle: return 0
        case .attack:
            value += aInc
            if value >= 1 { value = 1; stage = .decay }
        case .decay:
            value = sus + (value - sus) * dCoef
            if value - sus < 1e-4 { value = sus; stage = .sustain }
        case .sustain:
            value = sus
        case .release:
            value *= rCoef
            if value < 1e-5 { value = 0; stage = .idle }
        }
        return value
    }
}

// MARK: - LFO

struct LFO {
    var phase = 0.0
    var held = 0.0
    var rng = Rand(seed: freshSeed())

    /// Returns the current value in [-1, 1] and advances by `n` samples.
    mutating func advance(_ n: Int, rate: Double, sr: Double, shape: LFOShape) -> Double {
        let v: Double
        switch shape {
        case .sine: v = sin(2 * .pi * phase)
        case .triangle: v = 1 - 4 * abs(phase - 0.5)
        case .saw: v = 2 * phase - 1
        case .square: v = phase < 0.5 ? 1 : -1
        case .random: v = held
        }
        phase += rate * Double(n) / sr
        if phase >= 1 {
            phase -= floor(phase)
            held = rng.next()
        }
        return v
    }
}

// MARK: - Filters

struct Biquad {
    var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
    var z1 = 0.0, z2 = 0.0

    enum Kind { case lowpass, highpass, bandpass, peak, lowShelf, highShelf }

    mutating func set(_ kind: Kind, freq: Double, q: Double, gainDb: Double = 0, sr: Double) {
        let f = clampD(freq, 10, sr * 0.49)
        let w = 2 * Double.pi * f / sr
        let cw = cos(w), sw = sin(w)
        let alpha = sw / (2 * max(q, 0.05))
        let A = pow(10, gainDb / 40)
        var nb0 = 0.0, nb1 = 0.0, nb2 = 0.0, na0 = 1.0, na1 = 0.0, na2 = 0.0
        switch kind {
        case .lowpass:
            nb0 = (1 - cw) / 2; nb1 = 1 - cw; nb2 = nb0; na0 = 1 + alpha; na1 = -2 * cw; na2 = 1 - alpha
        case .highpass:
            nb0 = (1 + cw) / 2; nb1 = -(1 + cw); nb2 = nb0; na0 = 1 + alpha; na1 = -2 * cw; na2 = 1 - alpha
        case .bandpass:
            nb0 = alpha; nb1 = 0; nb2 = -alpha; na0 = 1 + alpha; na1 = -2 * cw; na2 = 1 - alpha
        case .peak:
            nb0 = 1 + alpha * A; nb1 = -2 * cw; nb2 = 1 - alpha * A; na0 = 1 + alpha / A; na1 = -2 * cw; na2 = 1 - alpha / A
        case .lowShelf:
            let s = 2 * sqrt(A) * alpha
            nb0 = A * ((A + 1) - (A - 1) * cw + s); nb1 = 2 * A * ((A - 1) - (A + 1) * cw); nb2 = A * ((A + 1) - (A - 1) * cw - s)
            na0 = (A + 1) + (A - 1) * cw + s; na1 = -2 * ((A - 1) + (A + 1) * cw); na2 = (A + 1) + (A - 1) * cw - s
        case .highShelf:
            let s = 2 * sqrt(A) * alpha
            nb0 = A * ((A + 1) + (A - 1) * cw + s); nb1 = -2 * A * ((A - 1) + (A + 1) * cw); nb2 = A * ((A + 1) + (A - 1) * cw - s)
            na0 = (A + 1) - (A - 1) * cw + s; na1 = 2 * ((A - 1) - (A + 1) * cw); na2 = (A + 1) - (A - 1) * cw - s
        }
        b0 = nb0 / na0; b1 = nb1 / na0; b2 = nb2 / na0; a1 = na1 / na0; a2 = na2 / na0
    }

    @inline(__always) mutating func process(_ x: Double) -> Double {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }

    mutating func reset() { z1 = 0; z2 = 0 }
}

/// Per-block filter coefficients for the synth voice filter.
struct FilterCoeffs {
    var type: FilterType = .off
    var a1 = 0.0, a2 = 0.0, a3 = 0.0, k = 2.0
    var a1b = 0.0, a2b = 0.0, a3b = 0.0, kb = 1.414
    var ladderF = 0.0, ladderFb = 0.0, ladderScale = 0.0
    var drive = 1.0, driveNorm = 1.0, useDrive = false

    init() {}

    init(type: FilterType, cutoff: Double, resonance: Double, drive: Double, sr: Double) {
        self.type = type
        let fc = clampD(cutoff, 16, sr * 0.45)
        let res = clampD(resonance, 0, 1)
        useDrive = drive > 0.001
        self.drive = 1 + drive * 8
        driveNorm = 1 / tanh(self.drive)
        switch type {
        case .off: break
        case .ladder:
            let f = min(fc * 1.16 / (sr / 2), 1.0)
            ladderF = f
            ladderFb = res * 4.1 * (1 - 0.15 * f * f)
            ladderScale = 0.35013 * (f * f) * (f * f)
        default:
            let g = tan(Double.pi * fc / sr)
            k = 2 - 1.96 * res
            a1 = 1 / (1 + g * (g + k)); a2 = g * a1; a3 = g * a2
            kb = 1.414
            a1b = 1 / (1 + g * (g + kb)); a2b = g * a1b; a3b = g * a2b
        }
    }
}

struct FilterState {
    var ic1 = 0.0, ic2 = 0.0, ic1b = 0.0, ic2b = 0.0
    var in1 = 0.0, in2 = 0.0, in3 = 0.0, in4 = 0.0
    var o1 = 0.0, o2 = 0.0, o3 = 0.0, o4 = 0.0

    mutating func reset() { self = FilterState() }

    @inline(__always) mutating func process(_ xIn: Double, _ c: FilterCoeffs) -> Double {
        var x = xIn
        if c.useDrive { x = tanh(x * c.drive) * c.driveNorm }
        switch c.type {
        case .off:
            return x
        case .ladder:
            var input = x - tanh(o4) * c.ladderFb
            input *= c.ladderScale
            let f1 = 1 - c.ladderF
            o1 = input + 0.3 * in1 + f1 * o1; in1 = input
            o2 = o1 + 0.3 * in2 + f1 * o2; in2 = o1
            o3 = o2 + 0.3 * in3 + f1 * o3; in3 = o2
            o4 = o3 + 0.3 * in4 + f1 * o4; in4 = o3
            return o4 * (1 + c.ladderFb * 0.25)
        default:
            let v3 = x - ic2
            let v1 = c.a1 * ic1 + c.a2 * v3
            let v2 = ic2 + c.a2 * ic1 + c.a3 * v3
            ic1 = 2 * v1 - ic1; ic2 = 2 * v2 - ic2
            switch c.type {
            case .lowpass12: return v2
            case .highpass12: return x - c.k * v1 - v2
            case .bandpass: return v1 * c.k
            case .notch: return x - c.k * v1
            case .lowpass24:
                let w3 = v2 - ic2b
                let w1 = c.a1b * ic1b + c.a2b * w3
                let w2 = ic2b + c.a2b * ic1b + c.a3b * w3
                ic1b = 2 * w1 - ic1b; ic2b = 2 * w2 - ic2b
                return w2
            default: return v2
            }
        }
    }
}

/// One-pole lowpass smoother.
struct OnePole {
    var y = 0.0
    var a = 1.0
    mutating func setCutoff(_ fc: Double, sr: Double) { a = 1 - exp(-2 * Double.pi * clampD(fc, 1, sr * 0.49) / sr) }
    @inline(__always) mutating func process(_ x: Double) -> Double { y += a * (x - y); return y }
}
