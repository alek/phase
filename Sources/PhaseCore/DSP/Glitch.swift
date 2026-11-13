import Foundation

/// An effect that wants the transport position: told before each block, `beat` nil when stopped.
protocol TransportAware: AnyObject {
    func transport(beat: Double?)
}

/// Beat-synced buffer glitcher. Everything that passes through is written to a ring buffer; on
/// each grid step a seeded die decides whether an event starts, which kind (by weight), and for how
/// many steps. Events replay the buffer: stutter (repeating slices, accelerating, pitching, decaying),
/// reverse, tape stop, varispeed pitch, scatter (an earlier step), freeze (a looping grain), chop
/// (rhythmic gate), crush, filter sweep and dropout. Seeded per step, so a render repeats exactly.
final class GlitchFX: EffectProcessor, TransportAware {
    enum Kind: Int, CaseIterable { case stutter, reverse, tapestop, pitch, scatter, freeze, chop, crush, filter, dropout }

    private struct Event {
        var kind: Kind
        var start: Int          // absolute write index when it began
        var len: Int            // samples
        var t = 0               // samples elapsed
        var phase = 0.0         // read position (relative), for rate-based kinds
        var rate = 1.0
        var base = 0.0          // read origin (absolute) for pitch/scatter/freeze
        var slice = 0.0         // stutter: source span of the current repeat
        var repeatIndex = 0
        var gain: Float = 1
        var panL: Float = 1, panR: Float = 1
        var filterFreq = 1000.0
        var bits = 8.0, downsample = 4.0
    }

    private let sr: Double
    private let size = 1 << 19 // ~11 s at 48 kHz
    private let mask: Int
    private let bufL: UnsafeMutablePointer<Float>
    private let bufR: UnsafeMutablePointer<Float>
    private var w = 0
    private var tempo = 120.0
    private var blockBeat: Double?
    private var freeBeat = 0.0
    private var lastStep = Int.min
    private var ev: Event?
    // Chop gate smoothing, crush hold, filter state.
    private var gate: Float = 1
    private var holdL: Float = 0, holdR: Float = 0, holdCount = 0.0
    private var s1L = 0.0, s2L = 0.0, s1R = 0.0, s2R = 0.0
    private var fa1 = 0.0, fa2 = 0.0, fa3 = 0.0, fk = 1.0

    // Parameters
    private var grid = 3.0, chance = 0.35, maxSteps = 2.0
    private var weights = [Double](repeating: 0, count: Kind.allCases.count)
    private var sliceIdx = 5.0, accel = 0.0, repPitch = 0.0, repDecay = 0.0
    private var stopTime = 0.6, pitchRange = 12.0, scatterRange = 4.0, grainMs = 60.0
    private var chopRate = 4.0, chopDuty = 0.5, bits = 6.0, downsample = 8.0
    private var filterFreq = 2000.0, filterSweep = -0.6, resonance = 0.6
    private var spread = 0.5, chaos = 0.3, seed = 1.0, xfadeMs = 3.0, mix = 1.0, output: Float = 1

    init(sr: Double) {
        self.sr = sr
        mask = size - 1
        bufL = .allocate(capacity: size); bufL.initialize(repeating: 0, count: size)
        bufR = .allocate(capacity: size); bufR.initialize(repeating: 0, count: size)
    }

    deinit { bufL.deallocate(); bufR.deallocate() }

    func update(_ slot: EffectSlot, ctx: RenderContext) {
        tempo = max(ctx.tempo, 1)
        let v = slot.value
        grid = v("grid"); chance = v("chance"); maxSteps = v("steps")
        weights = [v("stutter"), v("reverse"), v("tapestop"), v("pitch"), v("scatter"), v("freeze"),
                   v("chop"), v("crush"), v("filter"), v("dropout")]
        sliceIdx = v("slice"); accel = v("accel"); repPitch = v("repPitch"); repDecay = v("repDecay")
        stopTime = v("stopTime"); pitchRange = v("pitchRange"); scatterRange = v("scatterRange"); grainMs = v("grain")
        chopRate = v("chopRate"); chopDuty = v("chopDuty"); bits = v("bits"); downsample = v("downsample")
        filterFreq = v("filterFreq"); filterSweep = v("filterSweep"); resonance = v("resonance")
        spread = v("spread"); chaos = v("chaos"); seed = v("seed"); xfadeMs = v("xfade"); mix = v("mix")
        output = Float(dbToGain(v("output")))
    }

    func transport(beat: Double?) { blockBeat = beat }

    /// Grid index → beats: 0 whole note (4 beats), 1 half, 2 quarter … 7 1/128.
    private static func noteBeats(_ idx: Double) -> Double { 4 / pow(2, idx.rounded()) }

    /// Seeded uniform 0..<1 for (step, salt).
    private func rand(_ step: Int, _ salt: UInt64) -> Double {
        var z = UInt64(bitPattern: Int64(step)) &* 0x9E37_79B9_7F4A_7C15 ^ (UInt64(seed.rounded()) << 32) ^ (salt &* 0xBF58_476D_1CE4_E5B9)
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return Double(z >> 11) / Double(1 << 53)
    }

    @inline(__always) private func read(_ buf: UnsafeMutablePointer<Float>, _ pos: Double) -> Float {
        // Never ahead of the write head, never further back than the buffer holds.
        let p = min(max(pos, Double(w - size + 4)), Double(w))
        let i = Int(p.rounded(.down)), f = Float(p - Double(i))
        let a = buf[i & mask], b = buf[(i + 1) & mask]
        return a + (b - a) * f
    }

    private func start(step: Int, stepSamples: Double) {
        let total = weights.reduce(0, +)
        guard total > 0, rand(step, 1) < chance else { return }
        var pick = rand(step, 2) * total
        var kind = Kind.stutter
        for k in Kind.allCases { pick -= weights[k.rawValue]; if pick < 0 { kind = k; break } }
        // Chaos varies each event's settings around the knobs.
        func jitter(_ salt: UInt64) -> Double { (rand(step, salt) * 2 - 1) * chaos }
        let steps = 1 + Int(rand(step, 3) * maxSteps.rounded()).clamped(0, Int(maxSteps.rounded()) - 1)
        var e = Event(kind: kind, start: w, len: max(64, Int(Double(steps) * stepSamples)))
        let pan = (rand(step, 4) * 2 - 1) * spread
        e.panL = Float(min(1, 1 - pan)); e.panR = Float(min(1, 1 + pan))
        let spb = 60 / tempo * sr
        switch kind {
        case .stutter:
            let idx = (sliceIdx + (jitter(5) * 2).rounded()).clamped(2, 7)
            e.slice = max(64, GlitchFX.noteBeats(idx) * spb)
        case .pitch:
            let semis = ((rand(step, 6) * 2 - 1) * pitchRange).rounded()
            e.rate = pow(2, semis / 12)
            e.base = e.rate > 1 ? Double(w) - (e.rate - 1) * Double(e.len) : Double(w)
        case .scatter:
            let back = Double(1 + Int(rand(step, 7) * scatterRange.rounded())) * stepSamples
            e.base = Double(w) - min(back, Double(size - e.len - 8))
        case .freeze:
            e.slice = max(64, grainMs * (1 + jitter(8) * 0.5) / 1000 * sr)
            e.base = Double(w) - e.slice
        case .crush:
            e.bits = (bits + jitter(9) * 4).clamped(1, 16)
            e.downsample = max(1, downsample * pow(2, jitter(10) * 2))
        case .filter:
            e.filterFreq = filterFreq * pow(2, jitter(11) * 2)
            s1L = 0; s2L = 0; s1R = 0; s2R = 0
        default: break
        }
        ev = e
    }

    private func setFilter(_ fc: Double) {
        let g = tan(Double.pi * min(max(fc, 20), sr * 0.45) / sr)
        fk = 2 - 1.96 * resonance
        fa1 = 1 / (1 + g * (g + fk)); fa2 = g * fa1; fa3 = g * fa2
    }

    @inline(__always) private func svf(_ x: Double, _ s1: inout Double, _ s2: inout Double) -> Double {
        let v3 = x - s2
        let v1 = fa1 * s1 + fa2 * v3
        let v2 = s2 + fa2 * s1 + fa3 * v3
        s1 = 2 * v1 - s1; s2 = 2 * v2 - s2
        return v2
    }

    func process(_ l: Buf, _ r: Buf, _ n: Int) {
        let stepBeats = GlitchFX.noteBeats(grid.clamped(0, 6))
        let bps = tempo / 60 / sr
        let stepSamples = stepBeats / bps
        let xf = max(8, xfadeMs / 1000 * sr)
        let wet = Float(mix), dry = 1 - wet
        let b0 = blockBeat ?? freeBeat
        for i in 0..<n {
            let inL = l[i], inR = r[i]
            bufL[w & mask] = inL; bufR[w & mask] = inR

            let step = Int((b0 + Double(i) * bps) / stepBeats + 1e-9)
            if step != lastStep {
                lastStep = step
                if ev == nil { start(step: step, stepSamples: stepSamples) }
            }

            var oL = inL, oR = inR
            if var e = ev {
                var eL: Float = 0, eR: Float = 0
                let t = Double(e.t)
                switch e.kind {
                case .stutter:
                    // Repeats replay the first slice; each can be shorter (accel), higher (pitch) and quieter (decay).
                    let pos = Double(e.start) + e.phase
                    let edge = Float(min(1, e.phase / 32, max(0, e.slice - e.phase) / 32))
                    eL = read(bufL, pos) * e.gain * edge; eR = read(bufR, pos) * e.gain * edge
                    e.phase += e.repeatIndex == 0 ? 1 : e.rate
                    if e.phase >= e.slice {
                        e.repeatIndex += 1
                        e.phase = 0
                        e.slice = max(32, e.slice * (1 - accel * 0.3))
                        e.rate = pow(2, Double(e.repeatIndex) * repPitch / 12)
                        e.gain = Float(pow(1 - repDecay * 0.6, Double(e.repeatIndex)))
                    }
                case .reverse:
                    let pos = Double(e.start) - t - 1
                    eL = read(bufL, pos); eR = read(bufR, pos)
                case .tapestop:
                    let stopLen = max(1, stopTime * Double(e.len))
                    let rate = pow(max(0, 1 - t / stopLen), 1.5)
                    e.phase += rate
                    let fade = Float(min(1, rate * 8))
                    eL = read(bufL, Double(e.start) + e.phase) * fade; eR = read(bufR, Double(e.start) + e.phase) * fade
                case .pitch:
                    e.phase += e.rate
                    eL = read(bufL, e.base + e.phase); eR = read(bufR, e.base + e.phase)
                case .scatter:
                    eL = read(bufL, e.base + t); eR = read(bufR, e.base + t)
                case .freeze:
                    // Two overlapping Hann-windowed grains looping the moment before the event.
                    let g = e.slice
                    let p1 = t.truncatingRemainder(dividingBy: g), p2 = (t + g / 2).truncatingRemainder(dividingBy: g)
                    let w1 = Float(pow(sin(Double.pi * p1 / g), 2)), w2 = Float(pow(sin(Double.pi * p2 / g), 2))
                    eL = read(bufL, e.base + p1) * w1 + read(bufL, e.base + p2) * w2
                    eR = read(bufR, e.base + p1) * w1 + read(bufR, e.base + p2) * w2
                case .chop:
                    let sub = max(16, stepSamples / max(1, chopRate.rounded()))
                    let on: Float = t.truncatingRemainder(dividingBy: sub) < chopDuty * sub ? 1 : 0
                    gate += (on - gate) * Float(1 - exp(-1 / (0.0015 * sr)))
                    eL = inL * gate; eR = inR * gate
                case .crush:
                    holdCount += 1
                    if holdCount >= e.downsample { holdCount -= e.downsample; holdL = inL; holdR = inR }
                    let q = Float(pow(2, e.bits.rounded()) / 2)
                    eL = (holdL * q).rounded() / q; eR = (holdR * q).rounded() / q
                case .filter:
                    if e.t % 32 == 0 { setFilter(e.filterFreq * pow(2, filterSweep * 4 * t / Double(e.len))) }
                    eL = Float(svf(Double(inL), &s1L, &s2L)); eR = Float(svf(Double(inR), &s1R, &s2R))
                case .dropout:
                    eL = 0; eR = 0
                }
                let env = Float(min(1, t / xf, Double(e.len - e.t) / xf))
                oL = inL * (1 - env) + eL * e.panL * env
                oR = inR * (1 - env) + eR * e.panR * env
                e.t += 1
                ev = e.t >= e.len ? nil : e
            }
            l[i] = (inL * dry + oL * wet) * output
            r[i] = (inR * dry + oR * wet) * output
            w &+= 1
        }
        if blockBeat == nil { freeBeat += Double(n) * bps }
    }
}

private extension Comparable {
    func clamped(_ lo: Self, _ hi: Self) -> Self { min(max(self, lo), hi) }
}
