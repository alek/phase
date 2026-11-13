import Foundation

/// Modulation amounts summed from the mod matrix for one control block.
struct ModValues {
    var pitch = 0.0, cutoff = 0.0, resonance = 0.0, volume = 0.0, pan = 0.0
    var pulseWidth = 0.0, wtPosition = 0.0, fmAmount = 0.0, osc2Pitch = 0.0, noise = 0.0
    var lfo1Rate = 0.0, lfo2Rate = 0.0
}

typealias Buf = UnsafeMutablePointer<Float>

@inline(__always) func unisonLayout(_ i: Int, _ count: Int, detune: Double, spread: Double) -> (ratio: Double, gl: Double, gr: Double) {
    guard count > 1 else { return (1, 1, 1) }
    let pos = Double(i) / Double(count - 1) * 2 - 1
    let pan = pos * spread
    return (pow(2, pos * detune / 1200), min(1, 1 - pan), min(1, 1 + pan))
}

// MARK: - Analog

struct AnalogGen {
    var ph1 = [Double](repeating: 0, count: 7)
    var ph2 = [Double](repeating: 0, count: 7)
    var subPhase = 0.0
    var rng = Rand(seed: freshSeed())

    mutating func start() {
        for i in 0..<7 { ph1[i] = rng.unit(); ph2[i] = rng.unit() }
        subPhase = 0
    }

    mutating func render(_ n: Int, freq: Double, m: ModValues, p: AnalogParams, sr: Double, _ L: Buf, _ R: Buf) {
        let sine = SineTable.ptr
        let u = Int(clampD(p.unison, 1, 7))
        let norm = 1 / sqrt(Double(u))
        for s in 0..<n { L[s] = 0; R[s] = 0 }
        for oi in 0..<2 {
            let o = oi == 0 ? p.osc1 : p.osc2
            guard o.level > 0.0001 else { continue }
            let extraSemis = oi == 0 ? 0 : m.osc2Pitch * 12
            let base = freq * pow(2, o.octave + (o.semitone + extraSemis) / 12 + o.detune / 1200)
            let pw = clampD(o.pulseWidth + m.pulseWidth * 0.45, 0.03, 0.97)
            for v in 0..<u {
                let lay = unisonLayout(v, u, detune: p.unisonDetune, spread: p.unisonSpread)
                let dt = min(base * lay.ratio / sr, 0.49)
                let gL = Float(lay.gl * norm * o.level), gR = Float(lay.gr * norm * o.level)
                var t = oi == 0 ? ph1[v] : ph2[v]
                for s in 0..<n {
                    let x = Float(oscSample(o.wave, t, dt, pw, sine, &rng))
                    L[s] += x * gL; R[s] += x * gR
                    t += dt
                    if t >= 1 { t -= 1 }
                }
                if oi == 0 { ph1[v] = t } else { ph2[v] = t }
            }
        }
        let f1 = freq * pow(2, p.osc1.octave + p.osc1.semitone / 12)
        if p.subLevel > 0.0001 {
            let dt = min(f1 * 0.5 / sr, 0.49), g = Float(p.subLevel)
            var t = subPhase
            for s in 0..<n {
                let x = Float(oscSample(.square, t, dt, 0.5, sine, &rng)) * g
                L[s] += x; R[s] += x
                t += dt
                if t >= 1 { t -= 1 }
            }
            subPhase = t
        }
        let nl = clampD(p.noiseLevel + m.noise, 0, 1)
        if nl > 0.0001 {
            let g = Float(nl)
            for s in 0..<n {
                L[s] += Float(rng.next()) * g; R[s] += Float(rng.next()) * g
            }
        }
    }
}

// MARK: - Wavetable

struct WavetableGen {
    var ph = [Double](repeating: 0, count: 7)
    var subPhase = 0.0
    var rng = Rand(seed: freshSeed())

    mutating func start() {
        for i in 0..<7 { ph[i] = rng.unit() }
        subPhase = 0
    }

    mutating func render(_ n: Int, freq: Double, m: ModValues, p: WavetableParams, sr: Double, _ L: Buf, _ R: Buf) {
        let table = WavetableBank.table(p.table)
        let u = Int(clampD(p.unison, 1, 7))
        let norm = 1 / sqrt(Double(u))
        let pos = clampD(p.position + m.wtPosition, 0, 1)
        let base = freq * pow(2, p.octave + p.semitone / 12)
        for s in 0..<n { L[s] = 0; R[s] = 0 }
        for v in 0..<u {
            let lay = unisonLayout(v, u, detune: p.unisonDetune, spread: p.unisonSpread)
            let dt = min(base * lay.ratio / sr, 0.49)
            let level = WavetableBank.level(forIncrement: dt)
            let gL = Float(lay.gl * norm), gR = Float(lay.gr * norm)
            var t = ph[v]
            for s in 0..<n {
                let x = Float(WavetableBank.sample(table, phase: t, frame: pos, level: level))
                L[s] += x * gL; R[s] += x * gR
                t += dt
                if t >= 1 { t -= 1 }
            }
            ph[v] = t
        }
        let sine = SineTable.ptr
        if p.subLevel > 0.0001 {
            let dt = base * 0.5 / sr, g = p.subLevel
            var t = subPhase
            for s in 0..<n {
                let x = Float(sineLookup(sine, t) * g)
                L[s] += x; R[s] += x
                t += dt
                if t >= 1 { t -= 1 }
            }
            subPhase = t
        }
        let nl = clampD(p.noiseLevel + m.noise, 0, 1)
        if nl > 0.0001 {
            for s in 0..<n { L[s] += Float(rng.next() * nl); R[s] += Float(rng.next() * nl) }
        }
    }
}

// MARK: - FM

struct FMGen {
    /// For each algorithm: modulators of each operator (0-based) and carrier set.
    static let algorithms: [(mods: [[Int]], carriers: [Int])] = [
        ([[1], [2], [3], []], [0]),          // 1: 4>3>2>1
        ([[1], [2, 3], [], []], [0]),        // 2: (3+4)>2>1
        ([[1, 2], [], [3], []], [0]),        // 3: 4>3>1, 2>1
        ([[1], [], [3], []], [0, 2]),        // 4: 2>1, 4>3
        ([[3], [3], [3], []], [0, 1, 2]),    // 5: 4>(1,2,3)
        ([[], [], [3], []], [0, 1, 2]),      // 6: 4>3, carriers 1,2,3
        ([[2], [2], [3], []], [0, 1]),       // 7: 4>3>(1,2)
        ([[], [], [], []], [0, 1, 2, 3]),    // 8: additive
    ]

    var phase = [Double](repeating: 0, count: 4)
    var env = [ADSR](repeating: ADSR(), count: 4)
    var out = [Double](repeating: 0, count: 4)
    var fb1 = 0.0, fb2 = 0.0
    var velocity = 1.0
    var inc = [Double](repeating: 0, count: 4)
    var depth = [Double](repeating: 0, count: 4)
    var gain = [Double](repeating: 0, count: 4)
    var isCarrier = [Bool](repeating: false, count: 4)

    mutating func start(velocity: Double, p: FMParams, sr: Double, retrigger: Bool) {
        self.velocity = velocity
        for i in 0..<4 {
            if retrigger { phase[i] = 0 }
            env[i].configure(attack: p.ops[i].attack, decay: p.ops[i].decay, sustain: p.ops[i].sustain, release: p.ops[i].release, sr: sr)
            env[i].gateOn()
        }
        if retrigger { fb1 = 0; fb2 = 0 }
    }

    mutating func release() { for i in 0..<4 { env[i].gateOff() } }

    mutating func render(_ n: Int, freq: Double, m: ModValues, p: FMParams, sr: Double, _ L: Buf, _ R: Buf) {
        let sine = SineTable.ptr
        let algo = FMGen.algorithms[Int(clampD(p.algorithm, 1, 8)) - 1]
        let fmScale = max(0, 1 + m.fmAmount)
        for i in 0..<4 {
            let op = p.ops[i]
            env[i].configure(attack: op.attack, decay: op.decay, sustain: op.sustain, release: op.release, sr: sr)
            inc[i] = freq * op.ratio * pow(2, op.detune / 1200) / sr
            let vel = 1 - op.velocity + op.velocity * velocity
            depth[i] = op.level * op.level * 1.6 * vel * fmScale
            gain[i] = op.level * vel
        }
        for i in 0..<4 { isCarrier[i] = false }
        for c in algo.carriers { isCarrier[c] = true }
        let carrierNorm = 1 / sqrt(Double(algo.carriers.count))
        let fbAmt = p.feedback * 0.35
        for s in 0..<n {
            var sum = 0.0
            for i in stride(from: 3, through: 0, by: -1) {
                var pm = 0.0
                for j in algo.mods[i] { pm += out[j] * depth[j] }
                if i == 3 { pm += fbAmt * (fb1 + fb2) }
                let e = env[i].next()
                let y = sineLookup(sine, phase[i] + pm) * e
                out[i] = y
                if isCarrier[i] { sum += y * gain[i] }
                phase[i] += inc[i]
                if phase[i] >= 1 { phase[i] -= floor(phase[i]) }
            }
            fb2 = fb1; fb1 = out[3]
            let x = Float(sum * carrierNorm)
            L[s] = x; R[s] = x
        }
    }
}

// MARK: - Additive

struct AdditiveGen {
    var phase = [Double](repeating: 0, count: 16)
    var amps = [Double](repeating: 0, count: 16)

    mutating func start() { for i in 0..<16 { phase[i] = 0 } }

    mutating func render(_ n: Int, freq: Double, m: ModValues, p: AdditiveParams, sr: Double, _ L: Buf, _ R: Buf) {
        let sine = SineTable.ptr
        for s in 0..<n { L[s] = 0 }
        let bright = clampD(p.brightness + m.wtPosition, -1, 1) * 1.5
        for i in 0..<16 { amps[i] = 0 }
        var sum = 0.0
        for i in 0..<min(16, p.harmonics.count) {
            let k = Double(i + 1)
            var a = p.harmonics[i] * pow(k, bright)
            if (i + 1) % 2 == 0 { a *= p.evenLevel }
            amps[i] = a
            sum += a
        }
        let norm = 1 / max(1, sum * 0.7)
        for i in 0..<16 where amps[i] > 0.0001 {
            let k = Double(i + 1)
            let fk = freq * k * sqrt(1 + p.stretch * k * k)
            guard fk < sr * 0.45 else { continue }
            let dt = fk / sr
            let g = Float(amps[i] * norm)
            var t = phase[i]
            for s in 0..<n {
                L[s] += Float(sineLookup(sine, t)) * g
                t += dt
                if t >= 1 { t -= 1 }
            }
            phase[i] = t
        }
        for s in 0..<n { R[s] = L[s] }
    }
}

// MARK: - Karplus-Strong pluck

struct PluckGen {
    static let size = 4096
    var buf = [Float](repeating: 0, count: PluckGen.size)
    var w = 0
    var loopLP = 0.0
    var excLP = 0.0
    var exciteLeft = 0
    var excAmp = 1.0
    var rng = Rand(seed: freshSeed())

    mutating func start(freq: Double, velocity: Double, sr: Double) {
        for i in 0..<PluckGen.size { buf[i] = 0 }
        w = 0; loopLP = 0; excLP = 0
        exciteLeft = Int(clampD(sr / freq, 2, 4000))
        excAmp = 0.3 + 0.7 * velocity
    }

    @inline(__always) func read(_ pos: Double) -> Double {
        var p = pos
        while p < 0 { p += Double(PluckGen.size) }
        let i = Int(p), f = p - Double(i)
        let a = Double(buf[i & (PluckGen.size - 1)]), b = Double(buf[(i + 1) & (PluckGen.size - 1)])
        return a + (b - a) * f
    }

    mutating func render(_ n: Int, freq: Double, p: PluckParams, sr: Double, _ L: Buf, _ R: Buf) {
        let a = 1 - clampD(p.damping, 0, 1) * 0.92
        let lpDelay = (1 - a) / a
        let period = clampD(sr / freq, 2, 4000)
        let delay = max(period - lpDelay - 0.5, 1)
        let g = pow(10, -3 / (max(p.decay, 0.05) * freq))
        let b = 0.04 + 0.96 * clampD(p.brightness, 0, 1)
        let pick = clampD(p.pickPosition, 0.01, 0.5) * period
        for s in 0..<n {
            let y = read(Double(w) - delay)
            loopLP += a * (y - loopLP)
            var x = loopLP * g
            if exciteLeft > 0 {
                excLP += b * (rng.next() - excLP)
                x += excLP * excAmp
                exciteLeft -= 1
            }
            buf[w] = Float(x)
            w = (w + 1) & (PluckGen.size - 1)
            let o = Float((x - read(Double(w - 1) - pick) * 0.8) * 1.2)
            L[s] = o; R[s] = o
        }
    }
}

// MARK: - Modal resonator bank

struct ModalGen {
    static let maxModes = 24

    static let materials: [ModalMaterial: (ratios: [Double], amps: [Double])] = [
        .bar: ([1, 3.99, 10.65, 19.4], [1, 0.45, 0.18, 0.06]),
        .bell: ([0.5, 1, 1.183, 1.506, 2, 2.514, 2.662, 3.011], [0.6, 1, 0.8, 0.5, 0.6, 0.35, 0.3, 0.25]),
        .glass: ([1, 2.32, 4.25, 6.63, 9.38], [1, 0.6, 0.35, 0.2, 0.1]),
        .membrane: ([1, 1.59, 2.14, 2.30, 2.65, 2.92, 3.16, 3.50], [1, 0.7, 0.5, 0.45, 0.35, 0.3, 0.25, 0.2]),
        .string: ([1, 2, 3, 4, 5, 6, 7, 8], [1, 0.5, 0.33, 0.25, 0.2, 0.17, 0.14, 0.12]),
        .tube: ([1, 3, 5, 7, 9, 11], [1, 0.33, 0.2, 0.14, 0.11, 0.09]),
        .piano: piano(),
        // A bolt adds mass at one point: partials shift unevenly and the string turns clangy.
        .prepared: ([1, 1.0021, 2.13, 2.137, 2.91, 3.62, 3.627, 4.48, 5.27, 6.35, 6.36, 7.12, 8.41, 9.7, 11.3, 13.2],
                    [1, 0.9, 0.7, 0.6, 0.55, 0.5, 0.45, 0.4, 0.35, 0.3, 0.28, 0.25, 0.2, 0.18, 0.14, 0.1]),
        .plate: plate(),
        .pipe: ([1, 2.756, 5.404, 8.933, 13.34, 18.64, 1.02, 2.81], [1, 0.8, 0.6, 0.45, 0.3, 0.2, 0.5, 0.35]),
        .anvil: ([1, 1.47, 2.09, 2.56, 3.37, 4.21, 5.03, 6.11, 7.4, 8.8], [0.6, 1, 0.8, 0.9, 0.6, 0.5, 0.45, 0.35, 0.25, 0.2]),
    ]

    /// Twelve hammered partials, each on two strings tuned a cent apart (the beating gives the
    /// piano's two-stage decay); the hammer at 1/8 of the string thins the 8th partial.
    private static func piano() -> ([Double], [Double]) {
        var r: [Double] = [], a: [Double] = []
        for k in 1...12 {
            let d = Double(k)
            let amp = pow(d, -0.9) * (0.25 + abs(sin(Double.pi * d / 8)))
            r += [d * 0.99971, d * 1.00029]; a += [amp * 0.5, amp * 0.5]
        }
        return (r, a)
    }

    /// Rectangular plate modes (m² + 1.6 n²), lowest 24.
    private static func plate() -> ([Double], [Double]) {
        var f: [Double] = []
        for m in 1...7 { for n in 1...7 { f.append(Double(m * m) + 1.6 * Double(n * n)) } }
        f.sort()
        let base = f[0]
        let r = f.prefix(24).map { $0 / base }
        return (Array(r), r.enumerated().map { i, _ in 0.5 + 0.5 * abs(sin(Double(i) * 2.3)) })
    }

    /// Materials whose hammer gets brighter with velocity, like a piano's.
    private static let velocityBright: Set<ModalMaterial> = [.piano, .prepared]

    var re = [Double](repeating: 0, count: maxModes)
    var im = [Double](repeating: 0, count: maxModes)
    var r = [Double](repeating: 0, count: maxModes)
    var amp = [Double](repeating: 0, count: maxModes)
    var ratios = [Double](repeating: 0, count: maxModes)
    var count = 0
    var exciteLen = 1
    var exciteIdx = 0
    var excAmp = 1.0
    var hardness = 0.5
    var cs = [Double](repeating: 0, count: maxModes)
    var sn = [Double](repeating: 0, count: maxModes)
    var live = [Bool](repeating: false, count: maxModes)
    var rng = Rand(seed: freshSeed())
    var excitation = ModalExcitation.strike
    /// Friction level, scaled so a held bow settles around the strike's level.
    var bowGain = 0.0
    var bowRamp = 0.0, bowRampStep = 0.0
    var bowLP = 0.0, bowCoef = 0.5
    var grain = 0.0
    var rattle = 0.0

    mutating func start(freq: Double, velocity: Double, p: ModalParams, sr: Double) {
        let mat = ModalGen.materials[p.material]!
        count = min(mat.ratios.count, ModalGen.maxModes)
        hardness = clampD(p.hardness, 0, 1)
        if ModalGen.velocityBright.contains(p.material) { hardness *= 0.45 + 0.55 * velocity }
        // Stiffness: f_k = k·f·sqrt(1 + B·k²), B rising toward the treble like real strings.
        let B = p.inharmonicity * p.inharmonicity * 0.004 * pow(2, (log2(max(freq, 20) / 261.6)) * 0.5)
        var total = 0.0
        for k in 0..<ModalGen.maxModes {
            re[k] = 0; im[k] = 0
            guard k < count else { amp[k] = 0; ratios[k] = 0; continue }
            let base = mat.ratios[k]
            ratios[k] = base * sqrt(1 + B * base * base)
            let t60 = max(p.decay, 0.02) / (1 + p.damping * (ratios[k] - 1) * 1.5)
            r[k] = exp(-6.907755 / (t60 * sr))
            amp[k] = mat.amps[k] * pow(ratios[k], -(1 - hardness) * 1.5)
            total += amp[k]
        }
        for k in 0..<count { amp[k] /= max(total, 1e-6) / 1.4 }
        // Mallet contact time; kept under ~1/3 period so the strike doesn't cancel the fundamental.
        let contact = (0.0004 + (1 - hardness) * 0.006) * sr
        exciteLen = max(1, Int(min(contact, 0.33 * sr / max(freq, 1))))
        exciteIdx = 0
        excAmp = 0.3 + 0.7 * velocity
        excitation = p.excitation
        rattle = p.rattle
        // A resonator driven by noise grows by 1/sqrt(1 - r²); scale the friction by the
        // fundamental's to keep long and short decays at a similar level.
        bowGain = sqrt(max(1 - r[0] * r[0], 1e-9)) * 2.2 * excAmp
        bowRamp = 0; bowRampStep = 1 / (0.04 * sr)
        bowCoef = 0.08 + hardness * 0.85
        if excitation != .strike { exciteIdx = exciteLen } // no hammer
    }

    mutating func render(_ n: Int, freq: Double, sr: Double, held: Bool, _ L: Buf, _ R: Buf) {
        for k in 0..<count {
            let w = 2 * Double.pi * freq * ratios[k] / sr
            live[k] = w < Double.pi * 0.9
            cs[k] = cos(w) * r[k]; sn[k] = sin(w) * r[k]
        }
        let norm = 2 / Double(exciteLen)
        for s in 0..<n {
            var x = 0.0
            if exciteIdx < exciteLen {
                let ph = Double(exciteIdx) / Double(exciteLen)
                x = (0.5 - 0.5 * cos(2 * Double.pi * ph)) * norm * excAmp
                x += rng.next() * hardness * 0.25 * norm * excAmp
                exciteIdx += 1
            } else if excitation != .strike {
                // Friction: low-passed noise (hardness = brighter), faded in, stopping on release.
                bowRamp = held ? min(1, bowRamp + bowRampStep) : max(0, bowRamp - bowRampStep * 0.5)
                if bowRamp > 0 {
                    bowLP += (rng.next() - bowLP) * bowCoef
                    var f = bowLP
                    if excitation == .scrape {
                        // Stick-slip: the contact catches and lets go at random, in uneven bursts.
                        if rng.unit() < 0.0025 { grain = 0.5 + rng.unit() * 2.5 }
                        grain *= 0.996
                        f *= (0.25 + grain) * 0.5
                    }
                    x = f * bowGain * bowRamp
                }
            }
            var y = 0.0
            for k in 0..<count where live[k] {
                let nr = re[k] * cs[k] - im[k] * sn[k] + x
                let ni = re[k] * sn[k] + im[k] * cs[k]
                re[k] = nr; im[k] = ni
                y += ni * amp[k]
            }
            // Something loose buzzing against it: noise that follows the vibration.
            if rattle > 0 { y += rng.next() * abs(y) * rattle * 1.2 }
            let o = Float(y)
            L[s] = o; R[s] = o
        }
    }
}
