import AppKit
import PhaseCore
import SwiftUI

struct TransportBar: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var live: LiveState

    var body: some View {
        HStack(spacing: 16) {
            Text("phase")
                .font(.system(size: 16, weight: .semibold))
                .tracking(-0.3)
                .foregroundStyle(Theme.ink)
                .fixedSize()
                .padding(.leading, 80) // clear the traffic lights

            HStack(spacing: 8) {
                CircleButton(symbol: "backward.end.fill", size: 28) {
                    studio.returnToStart(zero: NSEvent.modifierFlags.contains(.option))
                }
                .help("Return to the start of the loop, where the song starts (Return). Option-click: bar 1.")
                CircleButton(symbol: live.isPlaying ? "stop.fill" : "play.fill", size: 36, filled: true,
                             fill: live.isPlaying ? Theme.accent : Theme.ink, glyph: live.isPlaying ? .white : Theme.onInk) {
                    studio.togglePlay()
                }
                .help("Play / stop (Space)")
                RecordButton(size: 28)
                CountInMenu()
                PillToggle(title: "loop", on: studio.project.loopEnabled, onColor: Theme.accent, onText: .white) {
                    studio.setLoop(enabled: !studio.project.loopEnabled)
                }
                .fixedSize()
                .help("Loop between the markers on the ruler (⌘L)")
                LoopRange()
            }

            PositionDisplay().fixedSize()

            HStack(alignment: .firstTextBaseline, spacing: 18) {
                field("bpm") {
                    TempoField()
                }
                field("meter") {
                    Menu {
                        ForEach([2, 3, 4, 5, 6, 7], id: \.self) { n in
                            Button("\(n)/4") { studio.mutate { $0.beatsPerBar = n; $0.beatUnit = 4 } }
                        }
                        Button("6/8") { studio.mutate { $0.beatsPerBar = 6; $0.beatUnit = 8 } }
                    } label: {
                        Text("\(studio.project.beatsPerBar)/\(studio.project.beatUnit)").font(Theme.value(15)).foregroundStyle(Theme.ink)
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                }
            }
            .fixedSize()

            Spacer(minLength: 8)

            if let msg = model.exportMessage {
                Text(msg).font(Theme.label(11)).foregroundStyle(Theme.ink2)
            }

            // The scope shrinks first when the window is narrow.
            LiveScope()
                .frame(minWidth: 0, maxWidth: 120, minHeight: 26, maxHeight: 26)
                .layoutPriority(-1)
                .contentShape(Rectangle())
                .onTapGesture { model.visualizer.toggle() }
                .help("Click for the visualizer: the live waveforms as particle fields (⇧⌘V)")

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("master").font(Theme.label(10)).foregroundStyle(Theme.ink2)
                    Spacer()
                    Text(String(format: "%+.1f", studio.project.masterVolumeDb)).font(Theme.value(10)).foregroundStyle(Theme.ink2)
                }
                BarFader(value: studio.project.masterVolumeDb, mapping: ValueMapping(min: -36, max: 6, log: false), defaultValue: 0, height: 12) { v in
                    studio.mutate(coalesce: "master") { $0.masterVolumeDb = v }
                }
                LiveMeter(source: .master).frame(height: 3)
            }
            .frame(width: 116)

            MCPStatusPill()
                .padding(.trailing, 14)
        }
        .frame(height: 64)
        // The bar stands in for the hidden title bar: drag it to move the window, double-click it
        // to zoom (as System Settings › Desktop & Dock sets).
        .background(TitleBarArea())
        .background(Theme.body)
    }

    private func field<C: View>(_ label: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            content()
            Text(label).font(Theme.label(10)).foregroundStyle(Theme.ink3)
        }
    }
}

/// Large bar.beat.tick numerals with elapsed time beneath.
/// Bars of metronome before a take that starts from a stopped transport.
struct CountInMenu: View {
    @EnvironmentObject var recorder: Recorder

    var body: some View {
        let n = recorder.countInBars
        Menu {
            Section("Count-in before recording") {
                ForEach([0, 1, 2, 4], id: \.self) { bars in
                    Toggle(bars == 0 ? "Off" : "\(bars) bar\(bars == 1 ? "" : "s")", isOn: Binding(get: { n == bars }, set: { if $0 { recorder.countInBars = bars } }))
                }
            }
        } label: {
            HStack(spacing: 2) {
                Image(systemName: "metronome").font(.system(size: 11, weight: .semibold))
                if n > 0 { Text("\(n)").font(Theme.value(11)) }
            }
            .foregroundStyle(n > 0 ? Theme.accent : Theme.ink3)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help(n > 0 ? "Count-in: \(n) bar\(n == 1 ? "" : "s") of metronome before recording starts" : "Count-in before recording: off")
    }
}

/// The tempo at the playhead. With section tempos it edits the section setting the tempo there
/// (and shows the ramp), else the song's tempo.
private struct TempoField: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var live: LiveState

    var body: some View {
        let p = studio.project
        let setter = p.sectionList.last { $0.start <= live.beat + 1e-9 && ($0.tempo != nil || $0.rampTo != nil) }
        let shown = p.sections == nil ? p.tempo : p.tempo(at: live.beat)
        DragNumber(value: shown.rounded(), range: 20...300, font: Theme.value(15)) { v in
            if let s = setter {
                studio.updateSection(s.id, coalesce: "tempo") { $0.tempo = v }
            } else {
                studio.mutate(coalesce: "tempo") { $0.tempo = v }
            }
        }
        .foregroundStyle(setter?.rampTo != nil ? Theme.accent : Theme.ink)
        .help(setter.map { "Tempo of \($0.name)\($0.rampTo != nil ? ", ramping to \(Int($0.rampTo!))" : "")" } ?? "Song tempo")
    }
}

struct PositionDisplay: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var live: LiveState

    var body: some View {
        // Bars and time follow section meters and tempos.
        let pos = studio.project.meterMap.position(at: live.beat)
        let bar = pos.bar + 1
        let beatIn = pos.beatInBar
        let beat = Int(beatIn) + 1
        let tick = Int((beatIn - floor(beatIn)) * 100)
        let secs = studio.project.seconds(at: live.beat)
        VStack(alignment: .leading, spacing: 0) {
            if live.countIn > 0 {
                // Counting in before a take: beats left.
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("count-in").font(Theme.label(12)).foregroundStyle(Theme.red)
                    Text("\(Int(ceil(live.countIn - 0.001)))").font(Theme.display(30)).foregroundStyle(Theme.red)
                }
            } else {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(String(format: "%03d", bar)).foregroundStyle(Theme.ink)
                Text(".").foregroundStyle(Theme.ink3)
                Text("\(beat)").foregroundStyle(Theme.ink)
                Text(".").foregroundStyle(Theme.ink3)
                Text(String(format: "%02d", tick)).foregroundStyle(live.isPlaying ? Theme.accent : Theme.ink3)
            }
            .font(Theme.display(30))
            .trackingIfAvailable(-0.5)
            }
            Text(String(format: "%d:%05.2f", Int(secs) / 60, secs.truncatingRemainder(dividingBy: 60)))
                .font(Theme.value(10))
                .foregroundStyle(Theme.ink3)
                .padding(.leading, 2)
        }
        .frame(width: 150, alignment: .leading)
    }
}

/// Minimal oscilloscope of the master output, auto-scaled and zero-cross triggered.
struct Scope: View {
    let samples: [Float]

    var body: some View {
        Canvas { ctx, size in
            var mid = Path()
            mid.move(to: CGPoint(x: 0, y: size.height / 2)); mid.addLine(to: CGPoint(x: size.width, y: size.height / 2))
            ctx.stroke(mid, with: .color(Theme.line), lineWidth: 1)
            guard samples.count > 2 else { return }
            let half = samples.count / 2
            var start = 0
            for i in 1..<half where samples[i - 1] <= 0 && samples[i] > 0 { start = i; break }
            let peak = max(samples.map { abs($0) }.max() ?? 0, 0.02)
            let gain = 0.9 / peak
            var path = Path()
            for i in 0..<half {
                let s = samples[min(start + i, samples.count - 1)]
                let x = size.width * CGFloat(i) / CGFloat(half - 1)
                let y = size.height / 2 - CGFloat(max(-1, min(1, s * gain))) * size.height / 2
                i == 0 ? path.move(to: CGPoint(x: x, y: y)) : path.addLine(to: CGPoint(x: x, y: y))
            }
            ctx.stroke(path, with: .color(Theme.ink), style: StrokeStyle(lineWidth: 1.2, lineJoin: .round))
        }
    }
}

struct MCPStatusPill: View {
    @EnvironmentObject var model: AppModel

    var body: some View { ClaudeToggle(session: model.claude) }
}

/// Shows and hides the Claude window; the studio window resizes around it.
private struct ClaudeToggle: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var studio: Studio
    @ObservedObject var session: ClaudeSession
    @Environment(\.openClaude) private var openClaude

    var body: some View {
        let name = session.backend.shortName
        let (color, text): (Color, String) = {
            switch model.serverState {
            case .starting: return (Theme.grey, name.lowercased())
            case .listening: return (Theme.green, name.lowercased())
            case .failed: return (Theme.red, "agent offline")
            }
        }()
        let recent = studio.activity.last.map { Date().timeIntervalSince($0.date) < 2 } ?? false
        let on = session.isShown
        let dot = recent ? Theme.accent : color
        Button { session.toggle { openClaude() } } label: {
            // A narrow window gets the dot and a "c" instead of the full label.
            if #available(macOS 13, *) {
                ViewThatFits(in: .horizontal) {
                    pill(dot: dot, text: text, on: on)
                    pill(dot: dot, text: String(name.lowercased().prefix(1)), on: on, compact: true)
                }
            } else {
                pill(dot: dot, text: text, on: on)
            }
        }
        .buttonStyle(.plain)
        .help(on ? "Hide \(name); the studio grows to fill the screen (⌘K opens it again)"
                 : "Open \(name) beside the studio, which shrinks to make room (⌘K). Choose Claude Code or OpenCode, or set up other agents, in the Agent tab.")
    }

    private func pill(dot: Color, text: String, on: Bool, compact: Bool = false) -> some View {
        HStack(spacing: compact ? 4 : 7) {
            Circle().fill(dot).frame(width: 7, height: 7)
            Text(text).font(Theme.label(12)).foregroundStyle(on ? Theme.onInk : Theme.ink)
        }
        .padding(.horizontal, compact ? 8 : 12).frame(height: 28)
        .background(Capsule().fill(on ? Theme.ink : Theme.surface))
        .overlay(Capsule().stroke(on ? Theme.ink : Theme.line, lineWidth: 1))
        .fixedSize()
    }
}

/// The loop's bars, editable by dragging the numbers, with a menu of quick choices.
struct LoopRange: View {
    @EnvironmentObject var studio: Studio

    var body: some View {
        let p = studio.project
        let bar = Double(p.beatsPerBar)
        let first = p.loopStart / bar + 1, last = p.loopEnd / bar
        HStack(spacing: 4) {
            DragNumber(value: first, range: 1...max(1, last), step: 1, format: "%.0f", font: Theme.value(13)) { v in
                studio.setLoop(enabled: true, start: (v.rounded() - 1) * bar, coalesce: "loopstart")
            }
            .help("First bar of the loop (drag up or down)")
            Text("–").font(Theme.value(13)).foregroundStyle(Theme.ink3)
            DragNumber(value: last, range: max(1, first)...999, step: 1, format: "%.0f", font: Theme.value(13)) { v in
                studio.setLoop(enabled: true, end: max(v.rounded(), first) * bar, coalesce: "loopend")
            }
            .help("Last bar of the loop (drag up or down)")
            Button { studio.loopWholeSong() } label: {
                Image(systemName: "arrow.left.and.right.square")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(p.loopFollowsSong == true ? Theme.accent : Theme.ink2)
            }
            .buttonStyle(.plain)
            .help(p.loopFollowsSong == true
                  ? "The loop covers the whole song and grows with it"
                  : "Reset the loop to the whole song (⇧⌘L)")
            Menu {
                LoopMenuItems()
            } label: {
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
                    .foregroundStyle(p.loopFollowsSong == true ? Theme.accent : Theme.ink2)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help(p.loopFollowsSong == true ? "Loop options. The loop covers the whole song and grows with it (orange)." : "Loop options")
        }
        .opacity(p.loopEnabled ? 1 : 0.5)
        .fixedSize()
    }
}
