import Accelerate
import Foundation

/// Uniformly partitioned FFT convolution of a mono input with a stereo impulse response
/// (overlap-save, 32-sample partitions, so the wet output runs 32 samples late). Cheap enough
/// for a few hundred milliseconds of response on every block.
final class StereoConvolver {
    static let B = 32
    static let N = 64
    let partitions: Int
    /// IR partition spectra, packed real FFT (B complex bins: DC in real[0], Nyquist in imag[0]).
    let hRe: [UnsafeMutablePointer<Float>], hIm: [UnsafeMutablePointer<Float>]
    /// Frequency-domain delay line of input spectra.
    let xRe: UnsafeMutablePointer<Float>, xIm: UnsafeMutablePointer<Float>
    var head = 0
    let setupF: vDSP_DFT_Setup, setupI: vDSP_DFT_Setup
    // Time-domain buffers.
    var inBuf = [Float](repeating: 0, count: 2 * B)
    var fill = 0
    var outL = [Float](repeating: 0, count: B), outR = [Float](repeating: 0, count: B)
    var outPos = 0
    var tRe = [Float](repeating: 0, count: B), tIm = [Float](repeating: 0, count: B)
    var aRe = [Float](repeating: 0, count: B), aIm = [Float](repeating: 0, count: B)
    var yRe = [Float](repeating: 0, count: B), yIm = [Float](repeating: 0, count: B)
    var scale: Float = 1

    /// `left`/`right`: the two impulse responses, the same length.
    init(left: [Float], right: [Float]) {
        let B = StereoConvolver.B
        partitions = max(1, (max(left.count, right.count) + B - 1) / B)
        setupF = vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(StereoConvolver.N), .FORWARD)!
        setupI = vDSP_DFT_zrop_CreateSetup(setupF, vDSP_Length(StereoConvolver.N), .INVERSE)!
        var hr: [UnsafeMutablePointer<Float>] = [], hi: [UnsafeMutablePointer<Float>] = []
        for ir in [left, right] {
            let re = UnsafeMutablePointer<Float>.allocate(capacity: partitions * B)
            let im = UnsafeMutablePointer<Float>.allocate(capacity: partitions * B)
            hr.append(re); hi.append(im)
        }
        hRe = hr; hIm = hi
        xRe = .allocate(capacity: partitions * B); xRe.initialize(repeating: 0, count: partitions * B)
        xIm = .allocate(capacity: partitions * B); xIm.initialize(repeating: 0, count: partitions * B)
        for (c, ir) in [left, right].enumerated() {
            for p in 0..<partitions {
                var block = [Float](repeating: 0, count: StereoConvolver.N)
                for i in 0..<B where p * B + i < ir.count { block[i] = ir[p * B + i] }
                forward(block, hRe[c] + p * B, hIm[c] + p * B)
            }
        }
        // vDSP's packed real transforms scale by 2 forward and N inverse.
        scale = 1 / Float(4 * StereoConvolver.N)
    }

    deinit {
        for p in hRe + hIm { p.deallocate() }
        xRe.deallocate(); xIm.deallocate()
        vDSP_DFT_DestroySetup(setupF); vDSP_DFT_DestroySetup(setupI)
    }

    private func forward(_ x: [Float], _ re: UnsafeMutablePointer<Float>, _ im: UnsafeMutablePointer<Float>) {
        let B = StereoConvolver.B
        var er = [Float](repeating: 0, count: B), ei = [Float](repeating: 0, count: B)
        for i in 0..<B { er[i] = x[2 * i]; ei[i] = x[2 * i + 1] }
        vDSP_DFT_Execute(setupF, er, ei, re, im)
    }

    func reset() {
        xRe.update(repeating: 0, count: partitions * StereoConvolver.B)
        xIm.update(repeating: 0, count: partitions * StereoConvolver.B)
        for i in 0..<inBuf.count { inBuf[i] = 0 }
        for i in 0..<StereoConvolver.B { outL[i] = 0; outR[i] = 0 }
        fill = 0; outPos = 0
    }

    /// Feeds one input sample and returns one wet stereo sample (32 samples behind).
    @inline(__always) func process(_ x: Float) -> (Float, Float) {
        let B = StereoConvolver.B
        inBuf[B + fill] = x
        let o = (outL[outPos], outR[outPos])
        fill += 1; outPos += 1
        if fill == B { block(); fill = 0; outPos = 0 }
        return o
    }

    private func block() {
        let B = StereoConvolver.B
        // Spectrum of the last 2B input samples into the delay line's head slot.
        head = (head + partitions - 1) % partitions
        for i in 0..<B { tRe[i] = inBuf[2 * i]; tIm[i] = inBuf[2 * i + 1] }
        vDSP_DFT_Execute(setupF, tRe, tIm, xRe + head * B, xIm + head * B)
        for i in 0..<B { inBuf[i] = inBuf[B + i] }

        for c in 0..<2 {
            for i in 0..<B { aRe[i] = 0; aIm[i] = 0 }
            var dc: Float = 0, ny: Float = 0
            aRe.withUnsafeMutableBufferPointer { ar in
                aIm.withUnsafeMutableBufferPointer { ai in
                    var acc = DSPSplitComplex(realp: ar.baseAddress!, imagp: ai.baseAddress!)
                    for p in 0..<partitions {
                        let slot = (head + p) % partitions
                        let xr = xRe + slot * B, xi = xIm + slot * B
                        let hr = hRe[c] + p * B, hi = hIm[c] + p * B
                        // DC and Nyquist are packed in bin 0 and are real.
                        dc += xr[0] * hr[0]; ny += xi[0] * hi[0]
                        var xs = DSPSplitComplex(realp: xr + 1, imagp: xi + 1)
                        var hs = DSPSplitComplex(realp: hr + 1, imagp: hi + 1)
                        var a1 = DSPSplitComplex(realp: acc.realp + 1, imagp: acc.imagp + 1)
                        vDSP_zvma(&xs, 1, &hs, 1, &a1, 1, &a1, 1, vDSP_Length(B - 1))
                    }
                    acc.realp[0] = dc; acc.imagp[0] = ny
                }
            }
            vDSP_DFT_Execute(setupI, aRe, aIm, &yRe, &yIm)
            // Overlap-save: keep the second half (samples B..<2B, interleaved in yRe/yIm).
            let out = c == 0 ? 0 : 1
            for i in 0..<(B / 2) {
                let v0 = yRe[B / 2 + i] * scale, v1 = yIm[B / 2 + i] * scale
                if out == 0 { outL[2 * i] = v0; outL[2 * i + 1] = v1 } else { outR[2 * i] = v0; outR[2 * i + 1] = v1 }
            }
        }
    }
}
