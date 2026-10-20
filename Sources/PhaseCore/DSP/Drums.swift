import Foundation

enum DrumPiece {
    case kick, snare, clap, rim, closedHat, pedalHat, openHat, tomLow, tomMid, tomHigh, crash, ride, cowbell

    static func forNote(_ note: Int) -> DrumPiece {
        switch note {
        case 35, 36: return .kick
        case 37: return .rim
        case 38, 40: return .snare
        case 39: return .clap
        case 41, 43: return .tomLow
        case 42: return .closedHat
        case 44: return .pedalHat
        case 45, 47: return .tomMid
        case 46: return .openHat
        case 48, 50: return .tomHigh
        case 49, 52, 55, 57: return .crash
        case 51, 53, 59: return .ride
        case 56: return .cowbell
        default:
            // Outside the GM range, map by pitch class so any octave plays a full kit.
            let map: [DrumPiece] = [.kick, .rim, .snare, .clap, .snare, .tomLow, .closedHat, .tomLow, .pedalHat, .tomMid, .openHat, .tomHigh]
            return map[((note % 12) + 12) % 12]
        }
    }

    var isHat: Bool { self == .closedHat || self == .pedalHat }
}

/// One synthesized drum hit. Drums ignore note-off and run until their own envelope ends.
struct DrumGen {
    static let metalRatios = [205.3, 304.4, 369.6, 522.7, 540.0, 800.0]

    var piece = DrumPiece.kick
    var t = 0
    var length = 0
    var phase = 0.0, phase2 = 0.0
    var metal = [Double](repeating: 0, count: 6)
    var rng = Rand(seed: freshSeed())
    var bq1 = Biquad(), bq2 = Biquad()
    var velocity = 1.0
    var choke = 1.0
    var choking = false
    var decay = 0.3
    var done = true

    mutating func start(note: Int, velocity: Double, p: DrumParams, sr: Double) {
        piece = DrumPiece.forNote(note)
        self.velocity = 0.25 + 0.75 * velocity
        t = 0; phase = 0; phase2 = 0; choke = 1; choking = false; done = false
        for i in 0..<6 { metal[i] = rng.unit() }
        bq1.reset(); bq2.reset()
        switch piece {
        case .kick: decay = p.kickDecay
        case .snare: decay = p.snareDecay
            bq1.set(.highpass, freq: 1200, q: 0.7, sr: sr)
        case .clap: decay = p.clapDecay
            bq1.set(.bandpass, freq: 1150, q: 1.8, sr: sr)
        case .rim: decay = 0.05
            bq1.set(.bandpass, freq: 3200, q: 2, sr: sr)
        case .closedHat: decay = 0.035 + p.hatDecay * 0.12
        case .pedalHat: decay = 0.03 + p.hatDecay * 0.05
        case .openHat: decay = 0.15 + p.hatDecay * 0.9
        case .tomLow, .tomMid, .tomHigh: decay = p.tomDecay
        case .crash: decay = p.cymbalDecay
        case .ride: decay = p.cymbalDecay * 0.9
        case .cowbell: decay = 0.35
            bq1.set(.bandpass, freq: 2640, q: 3, sr: sr)
        }
        if [.closedHat, .pedalHat, .openHat, .crash, .ride].contains(piece) {
            let tone = p.hatTone
            let hp = piece == .ride ? 5000 + tone * 2000 : 6500 + tone * 3500
            bq1.set(.bandpass, freq: hp + 1500, q: 0.8, sr: sr)
            bq2.set(.highpass, freq: hp, q: 0.7, sr: sr)
        }
        length = Int(decay * 1.3 * sr) + Int(0.01 * sr)
    }

    mutating func chokeNow() { choking = true }

    /// Writes `n` samples; returns false once the hit has finished.
    mutating func render(_ n: Int, p: DrumParams, sr: Double, _ L: Buf, _ R: Buf) -> Bool {
        if done { for s in 0..<n { L[s] = 0; R[s] = 0 }; return false }
        let sine = SineTable.ptr
        let dk = 6.907755 / max(decay, 0.005)
        let drive = 1 + p.drive * 4
        let driveNorm = 1 / tanh(drive)
        for s in 0..<n {
            let ts = Double(t) / sr
            var y = 0.0
            switch piece {
            case .kick:
                let f = p.kickTune * (1 + p.kickPunch * 7 * exp(-ts / 0.03))
                phase += f / sr
                let body = sineLookup(sine, phase) * exp(-ts * dk)
                let click = rng.next() * p.kickClick * exp(-ts / 0.0015) * 0.6
                y = body + click
            case .snare:
                let f1 = p.snareTune * (1 + 0.4 * exp(-ts / 0.01))
                phase += f1 / sr; phase2 += f1 * 1.62 / sr
                let tone = (sineLookup(sine, phase) * 0.65 + sineLookup(sine, phase2) * 0.35) * exp(-ts * 6.9 / 0.12)
                let noise = bq1.process(rng.next()) * exp(-ts * dk)
                y = tone * (1 - p.snareSnappy * 0.55) + noise * p.snareSnappy * 1.4
            case .clap:
                let n0 = bq1.process(rng.next())
                var e: Double
                if ts < 0.03 { e = exp(-ts.truncatingRemainder(dividingBy: 0.0105) / 0.0025) }
                else { e = exp(-(ts - 0.03) * dk) }
                y = n0 * e * 2.2
            case .rim:
                phase += 1700 / sr
                y = sineLookup(sine, phase) * exp(-ts / 0.006) * 0.8 + bq1.process(rng.next()) * exp(-ts / 0.004) * 1.5
            case .closedHat, .pedalHat, .openHat, .crash, .ride:
                let scale = (piece == .crash || piece == .ride) ? 1.25 : (0.85 + p.hatTone * 0.4)
                var m = 0.0
                for i in 0..<6 {
                    metal[i] += DrumGen.metalRatios[i] * scale / sr
                    if metal[i] >= 1 { metal[i] -= 1 }
                    m += metal[i] < 0.5 ? 1 : -1
                }
                let noiseMix = piece == .ride ? 0.15 : (piece == .crash ? 0.6 : 0.35)
                let raw = m / 6 * (1 - noiseMix) + rng.next() * noiseMix
                let env = piece == .crash ? exp(-ts * dk) * (1 - exp(-ts / 0.001)) : exp(-ts * dk)
                y = bq2.process(bq1.process(raw)) * env * 1.6
            case .tomLow, .tomMid, .tomHigh:
                let base = (piece == .tomLow ? 95.0 : piece == .tomMid ? 135.0 : 185.0) * p.tomTune
                phase += base * (1 + 0.6 * exp(-ts / 0.04)) / sr
                y = sineLookup(sine, phase) * exp(-ts * dk) + rng.next() * 0.08 * exp(-ts / 0.01)
            case .cowbell:
                phase += 540 / sr; phase2 += 800 / sr
                let sq = (phase.truncatingRemainder(dividingBy: 1) < 0.5 ? 1.0 : -1.0) + (phase2.truncatingRemainder(dividingBy: 1) < 0.5 ? 1.0 : -1.0)
                let e = ts < 0.02 ? exp(-ts / 0.012) * 0.6 + 0.4 : 0.4 * exp(-(ts - 0.02) * dk)
                y = bq1.process(sq * 0.5) * e * 2.5
            }
            if choking { choke *= 0.996 }
            y = tanh(y * drive) * driveNorm * velocity * choke
            let o = Float(y)
            L[s] = o; R[s] = o
            t += 1
        }
        if t >= length || choke < 0.001 { done = true }
        return !done
    }
}
