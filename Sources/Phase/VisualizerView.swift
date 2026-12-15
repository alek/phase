import Accelerate
import PhaseCore
import SwiftUI

/// What the visualizer listens to.
enum VisualSource: String, CaseIterable {
    case both = "Input + Output", input = "Input", output = "Output"
}

/// Full-window visuals: the live waveforms, coming apart into particle fields. Loud stretches
/// of the wave shed particles, attacks burst, bass pushes the field outward, treble makes it
/// shimmer, and the spectrum's balance sets the colours. Driven by the input (a guitar, a mic)
/// and/or Phase's own output, in real time.
struct VisualizerView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var recorder: Recorder
    @AppStorage("visualSource") private var sourceRaw = VisualSource.both.rawValue
    @AppStorage("visualDensity") private var density = 0.6
    @AppStorage("visualTrails") private var trails = 0.5
    /// Stepped and drawn in the canvas's own render pass, once per display frame.
    @State private var field = ParticleField()

    private var source: VisualSource { VisualSource(rawValue: sourceRaw) ?? .both }

    var body: some View {
        ZStack(alignment: .top) {
            TimelineView(.animation) { timeline in
                Canvas { ctx, size in
                    step(timeline.date)
                    field.draw(in: &ctx, size: size)
                }
            }
            .background(Color(hex: 0x07070A))
            controls
        }
        .onAppear { recorder.setVisualizerOpen(true) }
        .onDisappear { recorder.setVisualizerOpen(false) }
    }

    private func step(_ date: Date) {
        let input = source == .output ? nil : recorder.liveInput(count: 1024)
        let output = source == .input ? nil : studio.core.status.scope
        field.step(now: date.timeIntervalSinceReferenceDate, input: input?.samples, output: output,
                   density: density, trails: trails)
    }

    private var controls: some View {
        HStack(spacing: 14) {
            Segmented(items: VisualSource.allCases, selection: source, title: { $0.rawValue }, help: { _ in "What the visuals follow" }) {
                sourceRaw = $0.rawValue
            }
            .fixedSize()
            HStack(spacing: 6) {
                Text("Particles").font(Theme.label(11)).foregroundStyle(.white.opacity(0.6))
                Slider(value: $density, in: 0.1...1).frame(width: 110)
            }
            HStack(spacing: 6) {
                Text("Trails").font(Theme.label(11)).foregroundStyle(.white.opacity(0.6))
                Slider(value: $trails, in: 0...1).frame(width: 110)
            }
            if source != .output {
                Text(recorder.liveInput(count: 1)?.name ?? "No input open: pick one on the Record tab")
                    .font(Theme.label(11)).foregroundStyle(.white.opacity(0.45)).lineLimit(1)
            }
            Spacer()
            Button { model.visualizer = false } label: {
                Label("Close", systemImage: "xmark").font(Theme.label(12)).foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 12).frame(height: 26)
                    .background(Capsule().fill(.white.opacity(0.1)))
            }
            .buttonStyle(.plain)
            .help("Back to the studio (Esc)")
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .top, endPoint: .bottom))
    }
}

/// The particle simulation and its drawing. A class so 60 updates a second mutate in place.
final class ParticleField {
    struct Particle {
        var x, y, vx, vy: Float
        var life: Float      // 1 → 0
        var fade: Float      // life lost per second
        var hue: Float
        var size: Float
        var fromInput: Bool
    }

    private(set) var particles: [Particle] = []
    private var last: Double?
    private var size = CGSize(width: 800, height: 500)
    private var inputWave: [Float] = [], outputWave: [Float] = []
    private var level: Float = 0, bass: Float = 0, treble: Float = 0, brightness: Float = 0.5
    private var avgLevel: Float = 0
    private var flash: Float = 0
    private var time: Float = 0
    private var trails: Float = 0.5
    private var rng = SystemRandomNumberGenerator()

    static let maxParticles = 9000

    init() { particles.reserveCapacity(Self.maxParticles) }

    func step(now: Double, input: [Float]?, output: [Float]?, density: Double, trails: Double) {
        let dt = Float(min(0.05, max(0.001, now - (last ?? now - 1.0 / 60))))
        last = now
        time += dt
        self.trails = Float(trails)
        inputWave = input ?? []
        outputWave = output ?? []

        // What's sounding: level, bass/treble balance, and whether something just hit.
        let mixed = inputWave.count >= outputWave.count ? inputWave : outputWave
        let other = inputWave.count >= outputWave.count ? outputWave : inputWave
        let bands = Self.bands(mixed, other)
        let rms = bands.rms
        level += (rms - level) * min(1, dt * 18)
        bass += (bands.low - bass) * min(1, dt * 10)
        treble += (bands.high - treble) * min(1, dt * 10)
        brightness += (bands.centroid - brightness) * min(1, dt * 4)
        let onset = rms > avgLevel * 1.8 + 0.01
        avgLevel += (rms - avgLevel) * min(1, dt * 2)
        flash = max(flash * expf(-dt * 6), onset ? min(1, rms * 6) : 0)

        // Shed particles from the waves where they're loud.
        let w = Float(size.width), h = Float(size.height)
        let budget = Int(Float(density) * 260 * (0.15 + min(1, level * 8)) * dt * 60)
        func shed(_ wave: [Float], input: Bool, count: Int, yCentre: Float) {
            guard wave.count > 8, count > 0 else { return }
            for _ in 0..<count where particles.count < Self.maxParticles {
                let i = Int.random(in: 0..<wave.count, using: &rng)
                let a = wave[i]
                // Louder samples shed more often.
                guard Float.random(in: 0...1, using: &rng) < min(1, abs(a) * 6 + 0.04) else { continue }
                let x = Float(i) / Float(wave.count - 1) * w
                let y = yCentre - a * h * 0.38
                let push = (a >= 0 ? -1 : 1) * (40 + abs(a) * 900)
                let hue = fmodf((input ? 0.52 : 0.08) + brightness * 0.35 + Float(i) / Float(wave.count) * 0.12, 1)
                particles.append(Particle(x: x, y: y, vx: Float.random(in: -30...30, using: &rng), vy: push * Float.random(in: 0.3...1, using: &rng),
                                          life: 1, fade: Float.random(in: 0.25...0.7, using: &rng) * (1.2 - self.trails),
                                          hue: hue, size: 0.8 + abs(a) * 5 + Float.random(in: 0...1.2, using: &rng), fromInput: input))
            }
        }
        let both = !inputWave.isEmpty && !outputWave.isEmpty
        shed(inputWave, input: true, count: both ? budget / 2 : budget, yCentre: both ? h * 0.38 : h * 0.5)
        shed(outputWave, input: false, count: both ? budget / 2 : budget, yCentre: both ? h * 0.66 : h * 0.5)
        // An attack bursts from the centre of the wave.
        if onset {
            let n = Int(Float(density) * 400 * min(1, rms * 5))
            for _ in 0..<n where particles.count < Self.maxParticles {
                let ang = Float.random(in: 0..<(2 * .pi), using: &rng), sp = Float.random(in: 120...620, using: &rng) * (0.5 + rms * 3)
                particles.append(Particle(x: w / 2 + Float.random(in: -w * 0.3...w * 0.3, using: &rng), y: h / 2,
                                          vx: cosf(ang) * sp, vy: sinf(ang) * sp, life: 1, fade: 0.6 * (1.2 - self.trails),
                                          hue: fmodf(0.85 + brightness * 0.4, 1), size: Float.random(in: 1...3.5, using: &rng), fromInput: true))
            }
        }

        // Move: a slowly turning flow field, bass pushing out from the centre, treble jitter, drag.
        let cx = w / 2, cy = h / 2
        let swirl = 70 + bass * 900, out = bass * 2600, jitter = treble * 2400
        let drag = expf(-dt * 1.6)
        var k = 0
        for i in particles.indices {
            var p = particles[i]
            let nx = p.x / max(w, 1) * 5, ny = p.y / max(h, 1) * 5
            let angle = sinf(nx * 1.3 + time * 0.35) * 2.2 + cosf(ny * 1.7 - time * 0.27) * 2.2
            p.vx += (cosf(angle) * swirl + Float.random(in: -1...1, using: &rng) * jitter) * dt
            p.vy += (sinf(angle) * swirl + Float.random(in: -1...1, using: &rng) * jitter) * dt
            let dx = p.x - cx, dy = p.y - cy, dist = max(30, (dx * dx + dy * dy).squareRoot())
            p.vx += dx / dist * out * dt
            p.vy += dy / dist * out * dt
            p.vx *= drag; p.vy *= drag
            p.x += p.vx * dt; p.y += p.vy * dt
            p.life -= p.fade * dt
            if p.life > 0, p.x > -40, p.x < w + 40, p.y > -40, p.y < h + 40 {
                particles[k] = p
                k += 1
            }
        }
        particles.removeLast(particles.count - k)
    }

    func draw(in ctx: inout GraphicsContext, size: CGSize) {
        self.size = size
        let w = size.width, h = size.height
        // A glow behind everything on attacks.
        if flash > 0.01 {
            ctx.fill(Path(CGRect(origin: .zero, size: size)),
                     with: .radialGradient(Gradient(colors: [Color(hue: Double(fmodf(0.85 + brightness * 0.4, 1)), saturation: 0.7, brightness: 1).opacity(Double(flash) * 0.25), .clear]),
                                           center: CGPoint(x: w / 2, y: h / 2), startRadius: 0, endRadius: max(w, h) * 0.6))
        }
        ctx.blendMode = .plusLighter
        // Particles, batched by hue and fade so a few thousand draw in a handful of fills.
        var buckets: [Int: Path] = [:]
        for p in particles {
            let hueBin = Int(p.hue * 12) % 12, alphaBin = min(3, Int(p.life * 4))
            let r = CGFloat(p.size) * (0.6 + CGFloat(p.life) * 0.6)
            buckets[hueBin * 4 + alphaBin, default: Path()].addEllipse(in: CGRect(x: CGFloat(p.x) - r, y: CGFloat(p.y) - r, width: 2 * r, height: 2 * r))
        }
        for (key, path) in buckets {
            let hue = Double(key / 4) / 12 + 1.0 / 24, alpha = (Double(key % 4) + 0.5) / 4
            ctx.fill(path, with: .color(Color(hue: hue, saturation: 0.65, brightness: 1).opacity(alpha * 0.55)))
        }
        // The waves themselves, on top.
        let both = !inputWave.isEmpty && !outputWave.isEmpty
        func wave(_ samples: [Float], y: CGFloat, hue: Double) {
            guard samples.count > 1 else { return }
            var path = Path()
            for (i, a) in samples.enumerated() {
                let pt = CGPoint(x: CGFloat(i) / CGFloat(samples.count - 1) * w, y: y - CGFloat(a) * h * 0.38)
                if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
            }
            let c = Color(hue: hue, saturation: 0.55, brightness: 1)
            ctx.stroke(path, with: .color(c.opacity(0.25)), style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
            ctx.stroke(path, with: .color(c.opacity(0.9)), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
        }
        wave(inputWave, y: both ? h * 0.38 : h * 0.5, hue: Double(fmodf(0.52 + brightness * 0.35, 1)))
        wave(outputWave, y: both ? h * 0.66 : h * 0.5, hue: Double(fmodf(0.08 + brightness * 0.35, 1)))
    }

    /// RMS, low (< 250 Hz) and high (> 3 kHz) energy, and the spectral centroid (0…1) of the
    /// louder signal (and a bit of the other).
    static func bands(_ a: [Float], _ b: [Float]) -> (rms: Float, low: Float, high: Float, centroid: Float) {
        let n = 512
        guard a.count >= 64 else { return (0, 0, 0, 0.5) }
        var x = [Float](repeating: 0, count: n)
        let src = Array(a.suffix(n))
        for i in 0..<src.count { x[n - src.count + i] = src[i] }
        if b.count >= n / 2 { let s = Array(b.suffix(n)); for i in 0..<s.count { x[n - s.count + i] += s[i] * 0.5 } }
        var rms: Float = 0
        vDSP_rmsqv(x, 1, &rms, vDSP_Length(n))
        guard let setup = FFT.setup else { return (rms, 0, 0, 0.5) }
        var window = [Float](repeating: 0, count: n)
        vDSP_hann_window(&window, vDSP_Length(n), Int32(vDSP_HANN_NORM))
        vDSP_vmul(x, 1, window, 1, &x, 1, vDSP_Length(n))
        var re = [Float](repeating: 0, count: n / 2), im = [Float](repeating: 0, count: n / 2)
        var mags = [Float](repeating: 0, count: n / 2)
        re.withUnsafeMutableBufferPointer { rp in
            im.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                x.withUnsafeBufferPointer { xp in
                    xp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) { vDSP_ctoz($0, 2, &split, 1, vDSP_Length(n / 2)) }
                }
                vDSP_fft_zrip(setup, &split, 1, 9, FFTDirection(FFT_FORWARD))
                vDSP_zvabs(&split, 1, &mags, 1, vDSP_Length(n / 2))
            }
        }
        // 48 kHz / 512: ~94 Hz a bin.
        var low: Float = 0, high: Float = 0, total: Float = 0, weighted: Float = 0
        for k in 1..<(n / 2) {
            let m = mags[k] / Float(n)
            total += m; weighted += m * Float(k)
            if k <= 3 { low += m } else if k >= 32 { high += m }
        }
        let centroid = total > 0 ? min(1, (weighted / total) / 60) : 0.5
        return (rms, min(1, low * 4), min(1, high * 1.5), centroid)
    }

    private enum FFT {
        static let setup = vDSP_create_fftsetup(9, FFTRadix(kFFTRadix2))
    }
}
