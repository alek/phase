import Accelerate
import Foundation

/// Band-limited morphing wavetables, built once via inverse DFT. Each table has `frames`
/// morph frames, each with `levels` mip levels (level L holds 1024 >> L harmonics).
enum WavetableBank {
    static let size = 2048
    static let frames = 8
    static let levels = 11
    static let stride = size + 1

    static let tables: [UnsafeMutablePointer<Float>] = WavetableKind.allCases.map(build)

    static func warmUp() { _ = tables.count }

    static func table(_ kind: WavetableKind) -> UnsafeMutablePointer<Float> {
        tables[WavetableKind.allCases.firstIndex(of: kind)!]
    }

    @inline(__always) static func level(forIncrement inc: Double) -> Int {
        // Highest harmonic allowed below Nyquist: 1 / (2 * inc).
        let maxH = 0.5 / max(inc, 1e-9)
        if maxH >= 1024 { return 0 }
        let l = Int(ceil(log2(1024 / maxH)))
        return min(max(l, 0), levels - 1)
    }

    @inline(__always) static func sample(_ t: UnsafeMutablePointer<Float>, phase: Double, frame: Double, level: Int) -> Double {
        let fp = clampD(frame, 0, 1) * Double(frames - 1)
        let f0 = min(Int(fp), frames - 1)
        let f1 = min(f0 + 1, frames - 1)
        let fr = Float(fp - Double(f0))
        let p = phase - floor(phase)
        let x = p * Double(size)
        let i = Int(x)
        let frac = Float(x - Double(i))
        let b0 = t + (f0 * levels + level) * stride
        let b1 = t + (f1 * levels + level) * stride
        let s0 = b0[i] + (b0[i + 1] - b0[i]) * frac
        let s1 = b1[i] + (b1[i + 1] - b1[i]) * frac
        return Double(s0 + (s1 - s0) * fr)
    }

    // MARK: Spectra

    /// Amplitudes for harmonics 1...count at morph position x in [0,1].
    static func spectrum(_ kind: WavetableKind, x: Double, frame: Int, count: Int) -> [Double] {
        var a = [Double](repeating: 0, count: count + 1)
        switch kind {
        case .basic:
            func shape(_ s: Int, _ k: Int) -> Double {
                switch s {
                case 0: return k == 1 ? 1 : 0
                case 1: return k % 2 == 1 ? (8 / (Double.pi * Double.pi)) / Double(k * k) * (((k - 1) / 2) % 2 == 0 ? 1 : -1) : 0
                case 2: return (2 / Double.pi) / Double(k)
                default: return k % 2 == 1 ? (4 / Double.pi) / Double(k) : 0
                }
            }
            let seg = x * 3
            let s0 = min(Int(seg), 2), fr = seg - Double(s0)
            for k in 1...count { a[k] = shape(s0, k) * (1 - fr) + shape(s0 + 1, k) * fr }
        case .pwm:
            let d = 0.5 - 0.46 * x
            for k in 1...count { a[k] = (2 / (Double(k) * .pi)) * sin(Double(k) * .pi * d) }
        case .vocal:
            let vowels: [[Double]] = [[730, 1090, 2440], [530, 1840, 2480], [270, 2290, 3010], [570, 840, 2410], [300, 870, 2240]]
            let gains = [1.0, 0.55, 0.3], bws = [90.0, 120.0, 160.0]
            let seg = x * 4
            let v0 = min(Int(seg), 3), fr = seg - Double(v0)
            let f0 = 110.0
            for k in 1...count {
                let fk = Double(k) * f0
                var amp = 0.0
                for j in 0..<3 {
                    let F = vowels[v0][j] * (1 - fr) + vowels[v0 + 1][j] * fr
                    let z = (fk - F) / bws[j]
                    amp += gains[j] * exp(-z * z)
                }
                a[k] = amp + 0.25 / Double(k * k)
            }
        case .sweep:
            let h = 1 + x * 23
            for k in 1...count {
                let z = (Double(k) - h) / 1.6
                a[k] = exp(-z * z) / sqrt(Double(k)) + (k == 1 ? 0.35 : 0)
            }
        case .digital:
            var rng = Rand(seed: UInt32(7919 &* (frame + 3)))
            let density = 0.15 + 0.7 * x
            for k in 1...count {
                let keep = k == 1 || rng.unit() < density * (k < 64 ? 1 : 0.35)
                a[k] = keep ? (0.4 + 0.6 * rng.unit()) / pow(Double(k), 0.75) : 0
            }
        case .organ:
            let bars: [(Int, Double)] = [(1, 0), (2, 0.15), (3, 0.3), (4, 0.45), (6, 0.6), (8, 0.7), (10, 0.8), (12, 0.88), (16, 0.95)]
            for (k, threshold) in bars where k <= count {
                a[k] = clampD((x - threshold) * 8 + (k == 1 ? 1 : 0), 0, 1) / sqrt(Double(k))
            }
        }
        return a
    }

    private static func build(_ kind: WavetableKind) -> UnsafeMutablePointer<Float> {
        let n = size
        let out = UnsafeMutablePointer<Float>.allocate(capacity: frames * levels * stride)
        out.initialize(repeating: 0, count: frames * levels * stride)
        guard let setup = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(n), .INVERSE) else { return out }
        defer { vDSP_DFT_DestroySetup(setup) }
        var ir = [Float](repeating: 0, count: n), ii = [Float](repeating: 0, count: n)
        var or = [Float](repeating: 0, count: n), oi = [Float](repeating: 0, count: n)

        for f in 0..<frames {
            let x = Double(f) / Double(frames - 1)
            let spec = spectrum(kind, x: x, frame: f, count: 1024)
            var peak: Float = 0
            for l in 0..<levels {
                let maxH = 1024 >> l
                for i in 0..<n { ir[i] = 0; ii[i] = 0 }
                for k in 1...maxH where k < n / 2 {
                    let amp = Float(spec[k])
                    ii[k] = -amp / 2
                    ii[n - k] = amp / 2
                }
                vDSP_DFT_Execute(setup, ir, ii, &or, &oi)
                if l == 0 {
                    var m: Float = 0
                    vDSP_maxmgv(or, 1, &m, vDSP_Length(n))
                    peak = max(m, 1e-6)
                }
                let base = out + (f * levels + l) * stride
                for i in 0..<n { base[i] = or[i] / peak * 0.9 }
                base[n] = base[0]
            }
        }
        return out
    }
}
