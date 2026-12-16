import Foundation

/// Plays one slice of a sample at a pitch: 4-point Hermite interpolation, short fades at the
/// slice's ends so cuts don't click, forwards or backwards, once or looping.
final class SamplerGen {
    private var data: SampleData?
    /// Read position, in samples of the file.
    private var pos = 0.0
    /// The slice, in samples: playback runs from `from` towards `to` (backwards when reversed).
    private var from = 0.0, to = 0.0
    private var reverse = false
    private var gain: Float = 1
    /// Semitones of the slice itself (its pitch); the note and the patch add theirs.
    private(set) var slicePitch = 0.0
    private var fadeSamples = 1.0
    private(set) var done = true

    /// Picks the slice `note` plays and starts at its beginning. False when the key has no slice
    /// (or nothing is loaded): the voice stays silent.
    @discardableResult
    func start(note: Int, velocity: Double, p: SamplerParams, data: SampleData?) -> Bool {
        done = true
        guard let data, data.count > 1 else { self.data = nil; return false }
        let slices = p.effectiveSlices(seconds: data.seconds)
        guard let i = p.sliceIndex(for: note, count: slices.count) else { return false }
        let s = slices[i]
        let a = max(0, min(Double(data.count - 1), s.start * data.sampleRate))
        let b = max(0, min(Double(data.count - 1), s.end * data.sampleRate))
        guard b - a >= 2 else { return false }
        self.data = data
        reverse = s.reverse
        from = reverse ? b : a
        to = reverse ? a : b
        pos = from
        gain = Float(pow(10, s.gainDb / 20))
        slicePitch = s.pitch
        fadeSamples = max(1, min((b - a) / 2, p.fade / 1000 * data.sampleRate))
        done = false
        return true
    }

    func stop() { done = true }

    /// Renders `n` samples at `semitones` from the recorded pitch (slice, patch, note and
    /// modulation together). `held`: the key is still down (a loop keeps going while it is).
    /// Returns false once the slice has ended.
    func render(_ n: Int, semitones: Double, loop: Bool, sr: Double, _ outL: Buf, _ outR: Buf) -> Bool {
        guard !done, let d = data else {
            for s in 0..<n { outL[s] = 0; outR[s] = 0 }
            return false
        }
        let step = pow(2, semitones / 12) * d.sampleRate / sr * (reverse ? -1 : 1)
        let span = abs(to - from)
        let last = d.count - 1
        let x = d.samples
        @inline(__always) func at(_ k: Int) -> Float { x[max(0, min(last, k))] }
        for s in 0..<n {
            let past = reverse ? pos <= to : pos >= to
            if past {
                if loop && span > 2 {
                    pos -= (to - from)
                } else {
                    done = true
                    for r in s..<n { outL[r] = 0; outR[r] = 0 }
                    return false
                }
            }
            let k = Int(floor(pos))
            let t = Float(pos - Double(k))
            let y0 = at(k - 1), y1 = at(k), y2 = at(k + 1), y3 = at(k + 2)
            let c1 = 0.5 * (y2 - y0)
            let c2 = y0 - 2.5 * y1 + 2 * y2 - 0.5 * y3
            let c3 = 0.5 * (y3 - y0) + 1.5 * (y1 - y2)
            var v = ((c3 * t + c2) * t + c1) * t + y1
            // Fades at both ends (a looping slice fades across its seam too).
            let into = abs(pos - from), left = abs(to - pos)
            let edge = min(into, left)
            if edge < fadeSamples { v *= Float(edge / fadeSamples) }
            v *= gain
            outL[s] = v
            outR[s] = v
            pos += step
        }
        return true
    }
}
