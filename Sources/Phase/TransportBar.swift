import PhaseCore
import SwiftUI

struct TransportBar: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var live: LiveState

    var body: some View {
        HStack(spacing: 14) {
            Text("Phase")
                .font(.custom("Avenir Next Condensed", size: 20).weight(.heavy))
                .foregroundStyle(Theme.text)
                .padding(.leading, 78) // clear the traffic lights

            HStack(spacing: 6) {
                transportButton("backward.end.fill", help: "Return to start (Return)") { studio.returnToStart() }
                transportButton(live.isPlaying ? "stop.fill" : "play.fill", help: "Play / stop (Space)", prominent: true) { studio.togglePlay() }
                LatchButton(title: "Loop", on: studio.project.loopEnabled) { studio.setLoop(enabled: !studio.project.loopEnabled) }
                    .help("Loop between the markers on the ruler (⌘L)")
            }

            LCD()

            VStack(alignment: .leading, spacing: 2) {
                Text("Tempo").font(Theme.legend(10)).foregroundStyle(Theme.dim)
                DragNumber(value: studio.project.tempo, range: 20...300, step: 1, format: "%.0f", suffix: " bpm") { v in
                    studio.mutate(coalesce: "tempo") { $0.tempo = v }
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Meter").font(Theme.legend(10)).foregroundStyle(Theme.dim)
                Menu {
                    ForEach([2, 3, 4, 5, 6, 7], id: \.self) { n in
                        Button("\(n)/4") { studio.mutate { $0.beatsPerBar = n; $0.beatUnit = 4 } }
                    }
                    Button("6/8") { studio.mutate { $0.beatsPerBar = 6; $0.beatUnit = 8 } }
                } label: {
                    Text("\(studio.project.beatsPerBar)/\(studio.project.beatUnit)").font(Theme.readout(12)).foregroundStyle(Theme.phosphor)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden)
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 4).fill(Theme.well))
                .fixedSize()
            }

            Spacer(minLength: 8)

            if let msg = model.exportMessage {
                Text(msg).font(Theme.legend(12)).foregroundStyle(Theme.dim)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text("Master").font(Theme.legend(10)).foregroundStyle(Theme.dim)
                    Spacer()
                    Text(String(format: "%+.1f dB", studio.project.masterVolumeDb)).font(Theme.readout(9)).foregroundStyle(Theme.dim)
                }
                Slider(value: Binding(get: { studio.project.masterVolumeDb },
                                      set: { v in studio.mutate(coalesce: "master") { $0.masterVolumeDb = v } }), in: -36...6)
                    .controlSize(.mini)
                LevelMeter(level: live.masterLevel).frame(height: 4)
            }
            .frame(width: 140)

            MCPStatusPill()
                .padding(.trailing, 12)
        }
        .frame(height: 58)
        .background(Theme.panel)
    }

    private func transportButton(_ symbol: String, help: String, prominent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: prominent ? 14 : 11, weight: .bold))
                .foregroundStyle(prominent && live.isPlaying ? Color.black.opacity(0.85) : Theme.text)
                .frame(width: prominent ? 38 : 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 5).fill(prominent && live.isPlaying ? Theme.phosphor : Theme.raised))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Theme.line, lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// Phosphor display: bar.beat position, loop range, and a live oscilloscope of the master output.
struct LCD: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var live: LiveState

    var body: some View {
        let bpb = Double(studio.project.beatsPerBar)
        let bar = Int(live.beat / bpb) + 1
        let beatIn = live.beat.truncatingRemainder(dividingBy: bpb)
        let beat = Int(beatIn) + 1
        let tick = Int((beatIn - floor(beatIn)) * 100)
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(String(format: "%03d.%d.%02d", bar, beat, tick))
                    .font(.system(size: 19, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Theme.phosphor)
                    .shadow(color: Theme.phosphor.opacity(0.55), radius: 4)
                let spb = 60 / studio.project.tempo
                let secs = live.beat * spb
                Text(String(format: "%d:%05.2f", Int(secs) / 60, secs.truncatingRemainder(dividingBy: 60)))
                    .font(Theme.readout(10))
                    .foregroundStyle(Theme.phosphor.opacity(0.55))
            }
            Scope(samples: live.scope)
                .frame(width: 150, height: 36)
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(LinearGradient(colors: [Color(hex: 0x1A1408), Color(hex: 0x100C05)], startPoint: .top, endPoint: .bottom))
        )
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(hex: 0x3A2E14), lineWidth: 1))
    }
}

struct Scope: View {
    let samples: [Float]

    var body: some View {
        Canvas { ctx, size in
            // Faint graticule
            var grid = Path()
            for i in 1..<4 { let x = size.width * CGFloat(i) / 4; grid.move(to: CGPoint(x: x, y: 0)); grid.addLine(to: CGPoint(x: x, y: size.height)) }
            grid.move(to: CGPoint(x: 0, y: size.height / 2)); grid.addLine(to: CGPoint(x: size.width, y: size.height / 2))
            ctx.stroke(grid, with: .color(Theme.phosphor.opacity(0.1)), lineWidth: 0.5)
            guard samples.count > 2 else { return }
            // Trigger on a rising zero crossing for a stable trace.
            let half = samples.count / 2
            var start = 0
            for i in 1..<half where samples[i - 1] <= 0 && samples[i] > 0 { start = i; break }
            let count = half
            let peak = max(samples.map { abs($0) }.max() ?? 0, 0.02)
            let gain = 0.9 / peak
            var path = Path()
            for i in 0..<count {
                let s = samples[min(start + i, samples.count - 1)]
                let x = size.width * CGFloat(i) / CGFloat(count - 1)
                let y = size.height / 2 - CGFloat(max(-1, min(1, s * gain))) * size.height / 2
                i == 0 ? path.move(to: CGPoint(x: x, y: y)) : path.addLine(to: CGPoint(x: x, y: y))
            }
            ctx.addFilter(.shadow(color: Theme.phosphor.opacity(0.7), radius: 3))
            ctx.stroke(path, with: .color(Theme.phosphor), lineWidth: 1.3)
        }
    }
}

struct MCPStatusPill: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var studio: Studio

    var body: some View {
        let (color, text): (Color, String) = {
            switch model.serverState {
            case .starting: return (Theme.dim, "Agent: starting")
            case .listening(let p): return (Theme.ok, "Agent link :\(String(p))")
            case .failed: return (Theme.danger, "Agent link failed")
            }
        }()
        let recent = studio.activity.last.map { Date().timeIntervalSince($0.date) < 2 } ?? false
        Button { model.editorTab = .agent } label: {
            HStack(spacing: 6) {
                Circle().fill(recent ? Theme.phosphor : color).frame(width: 7, height: 7)
                    .shadow(color: (recent ? Theme.phosphor : color).opacity(0.8), radius: recent ? 4 : 1)
                Text(text).font(Theme.legend(12)).foregroundStyle(Theme.text)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Capsule().fill(Theme.raised))
            .overlay(Capsule().stroke(Theme.line, lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .help("MCP server for AI agents. Click for setup and activity.")
    }
}
