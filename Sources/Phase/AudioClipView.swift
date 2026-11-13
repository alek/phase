import PhaseCore
import SwiftUI

/// Editing a recorded clip: gain and fades (non-destructive), trim and split, and processing
/// (clean-up, level, time and pitch, rendering an effect), each undoable.
struct AudioClipEditor: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var live: LiveState
    let clip: Clip
    let track: Track

    @State private var busy: AudioOp?
    @State private var message: String?
    @State private var analysis: AudioAnalysis?
    // Processing settings
    @State private var highpass = 80.0
    @State private var lowpass = 8000.0
    @State private var humFreq = 0.0 // 0 = auto
    @State private var declickSens = 0.5
    @State private var noiseReduction = 12.0
    @State private var noiseSens = 0.5
    @State private var silenceThreshold = -45.0
    @State private var peak = -1.0
    @State private var stretch = 1.0
    @State private var semitones = 0.0
    @State private var speed = 1.0
    @State private var effectKind: EffectKind = .reverb
    @State private var tail = 2.0

    var body: some View {
        let region = clip.audio!
        let seconds = clip.length * 60 / studio.project.tempo
        let color = Theme.track(track.colorIndex)
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(clip.name).font(Theme.title(13)).foregroundStyle(Theme.ink)
                Text(String(format: "%.2f s · %.2f beats", seconds, clip.length)).font(Theme.value(11)).foregroundStyle(Theme.ink3)
                Spacer()
                if let message {
                    Text(message).font(Theme.label(11)).foregroundStyle(Theme.ink2).lineLimit(1).truncationMode(.middle)
                }
                if busy != nil { ProgressView().controlSize(.small) }
            }
            .padding(.horizontal, 14).frame(height: 40)
            Hairline()
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10).fill(color.opacity(0.85))
                        AudioWaveform(region: region, seconds: seconds).padding(.vertical, 8)
                        FadeOverlay(fadeIn: (region.fadeIn ?? 0) / max(seconds, 0.001), fadeOut: (region.fadeOut ?? 0) / max(seconds, 0.001))
                    }
                    .frame(height: 96)
                    .clipShape(RoundedRectangle(cornerRadius: 10))

                    clipControls(region: region, seconds: seconds)
                    if let a = analysis { analysisRow(a) }

                    CardGrid(spacing: 10) {
                        card("Clean up", [
                            OpRow(op: .removeDC, busy: busy) { run(.removeDC) },
                            OpRow(op: .highpass, busy: busy, knobs: [KnobSpec(label: "Hz", value: $highpass, min: 20, max: 500, log: true)]) {
                                run(.highpass, ["freq": highpass])
                            },
                            OpRow(op: .dehum, busy: busy, knobs: [KnobSpec(label: humFreq == 0 ? "auto" : "\(Int(humFreq)) Hz", value: $humFreq, min: 0, max: 60, steps: [0, 50, 60])]) {
                                run(.dehum, humFreq == 0 ? [:] : ["freq": humFreq])
                            },
                            OpRow(op: .declick, busy: busy, knobs: [KnobSpec(label: "sens", value: $declickSens, min: 0, max: 1)]) {
                                run(.declick, ["sensitivity": declickSens])
                            },
                            OpRow(op: .denoise, busy: busy, knobs: [KnobSpec(label: "dB", value: $noiseReduction, min: 3, max: 40),
                                                                   KnobSpec(label: "sens", value: $noiseSens, min: 0, max: 1)]) {
                                run(.denoise, ["reduction_db": noiseReduction, "sensitivity": noiseSens])
                            },
                            OpRow(op: .lowpass, busy: busy, knobs: [KnobSpec(label: "Hz", value: $lowpass, min: 1000, max: 20000, log: true)]) {
                                run(.lowpass, ["freq": lowpass])
                            },
                        ])
                        card("Level and silence", [
                            OpRow(op: .normalize, busy: busy, knobs: [KnobSpec(label: "peak", value: $peak, min: -24, max: 0)]) {
                                run(.normalize, ["peak_db": peak])
                            },
                            OpRow(op: .stripSilence, busy: busy, knobs: [KnobSpec(label: "thr", value: $silenceThreshold, min: -80, max: -10)]) {
                                run(.stripSilence, ["threshold_db": silenceThreshold])
                            },
                            OpRow(op: .trimSilence, busy: busy) { run(.trimSilence) },
                            OpRow(op: .invert, busy: busy) { run(.invert) },
                            OpRow(op: .consolidate, busy: busy) { run(.consolidate) },
                        ])
                        card("Time and pitch", [
                            OpRow(op: .stretch, busy: busy, knobs: [KnobSpec(label: "×", value: $stretch, min: 0.25, max: 4, log: true)]) {
                                run(.stretch, ["ratio": stretch])
                            },
                            OpRow(op: .pitch, busy: busy, knobs: [KnobSpec(label: "st", value: $semitones, min: -24, max: 24, integer: true)]) {
                                run(.pitch, ["semitones": semitones])
                            },
                            OpRow(op: .speed, busy: busy, knobs: [KnobSpec(label: "×", value: $speed, min: 0.25, max: 4, log: true)]) {
                                run(.speed, ["ratio": speed])
                            },
                            OpRow(op: .reverse, busy: busy) { run(.reverse) },
                        ])
                        card("Render an effect", [effectRow])
                    }
                }
                .padding(14)
            }
        }
        .background(Theme.body)
    }

    // MARK: Pieces

    private func clipControls(region: AudioRegion, seconds: Double) -> some View {
        HStack(spacing: 14) {
            Knob(label: "gain", value: region.gainDb ?? 0, mapping: ValueMapping(min: -24, max: 24, log: false), unit: "dB", defaultValue: 0,
                 color: Theme.accent) { v in try? studio.setAudioClip(clip.id, gainDb: v, coalesce: "cgain-\(clip.id)") }
                .help("Clip gain (applied at playback)")
            Knob(label: "fade in", value: region.fadeIn ?? 0, mapping: ValueMapping(min: 0, max: max(0.05, seconds / 2), log: false), unit: "s",
                 defaultValue: 0, color: Theme.accent) { v in try? studio.setAudioClip(clip.id, fadeIn: v, coalesce: "cfi-\(clip.id)") }
            Knob(label: "fade out", value: region.fadeOut ?? 0, mapping: ValueMapping(min: 0, max: max(0.05, seconds / 2), log: false), unit: "s",
                 defaultValue: 0, color: Theme.accent) { v in try? studio.setAudioClip(clip.id, fadeOut: v, coalesce: "cfo-\(clip.id)") }
            Hairline(vertical: true).frame(height: 36)
            smallButton("Split at Playhead", disabled: !(live.beat > clip.start && live.beat < clip.end)) {
                do { try studio.splitClip(clip.id, at: live.beat); message = "Split at beat \(String(format: "%.2f", live.beat))." }
                catch { message = error.localizedDescription }
            }
            smallButton("Analyze", disabled: false) {
                analysis = try? studio.analyzeAudioClip(clip.id)
            }
            Spacer()
        }
    }

    private func analysisRow(_ a: AudioAnalysis) -> some View {
        let items: [(String, String)] = [
            ("peak", String(format: "%.1f dB", a.peakDb)), ("rms", String(format: "%.1f dB", a.rmsDb)),
            ("noise floor", String(format: "%.0f dB", a.noiseFloorDb)), ("DC", String(format: "%.4f", a.dcOffset)),
            ("clipped", "\(a.clippedSamples)"), ("hum 50/60", String(format: "%.0f / %.0f dB", a.hum50Db, a.hum60Db)),
            ("silence", String(format: "%.2f s / %.2f s", a.silenceStart, a.silenceEnd)),
        ]
        return FlowStack(spacing: 14, minWidth: 100) {
            ForEach(items, id: \.0) { item in
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.1).font(Theme.value(12)).foregroundStyle(Theme.ink)
                    Text(item.0).font(Theme.label(10)).foregroundStyle(Theme.ink3)
                }
            }
        }
    }

    private var effectRow: OpRow {
        OpRow(op: .effect, busy: busy, knobs: [KnobSpec(label: "tail s", value: $tail, min: 0, max: 10)], picker: AnyView(
            Menu {
                ForEach(EffectCatalog.families, id: \.name) { family in
                    Section(family.name) {
                        ForEach(family.kinds, id: \.self) { k in Button(EffectCatalog.title(k)) { effectKind = k } }
                    }
                }
            } label: {
                HStack(spacing: 3) {
                    Text(EffectCatalog.title(effectKind)).font(Theme.label(11))
                    Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold))
                }
                .foregroundStyle(Theme.ink)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        )) {
            run(.effect, ["kind": effectKind.rawValue, "tail": tail])
        }
    }

    private func card(_ title: String, _ rows: [OpRow]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(Theme.title(12)).foregroundStyle(Theme.ink)
            ForEach(Array(rows.enumerated()), id: \.offset) { _, r in r }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.line, lineWidth: 1))
    }

    private func smallButton(_ title: String, disabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(Theme.label(11)).foregroundStyle(disabled ? Theme.ink3 : Theme.ink)
                .padding(.horizontal, 10).frame(height: 24)
                .background(Capsule().fill(Theme.surface))
                .overlay(Capsule().stroke(Theme.line, lineWidth: 1))
        }
        .buttonStyle(.plain).disabled(disabled)
    }

    private func run(_ op: AudioOp, _ params: [String: Any] = [:]) {
        guard busy == nil else { return }
        busy = op
        message = "\(op.title)…"
        let id = clip.id
        Task {
            do {
                message = try await studio.processAudio(id, op, params: params)
                if analysis != nil { analysis = try? studio.analyzeAudioClip(id) }
            } catch {
                message = error.localizedDescription
            }
            busy = nil
        }
    }
}

struct KnobSpec {
    let label: String
    let value: Binding<Double>
    let min: Double
    let max: Double
    var log = false
    var integer = false
    /// Snap to these values (a picker as a knob).
    var steps: [Double]?
}

/// One processing step: its name and what it does, its settings, and Apply.
struct OpRow: View {
    let op: AudioOp
    let busy: AudioOp?
    var knobs: [KnobSpec] = []
    var picker: AnyView?
    let apply: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(op.title).font(Theme.label(12)).foregroundStyle(Theme.ink)
                Text(op.summary).font(Theme.label(10)).foregroundStyle(Theme.ink3).lineLimit(1)
            }
            // A modest ideal width, so the cards sit side by side in the grid.
            .frame(minWidth: 120, idealWidth: 200, maxWidth: .infinity, alignment: .leading)
            .help(op.summary)
            if let picker { picker }
            ForEach(Array(knobs.enumerated()), id: \.offset) { _, k in
                Knob(label: k.label, value: k.value.wrappedValue, mapping: ValueMapping(min: k.min, max: k.max, log: k.log),
                     integer: k.integer, color: Theme.grey, size: 24) { v in
                    if let steps = k.steps { k.value.wrappedValue = steps.min { abs($0 - v) < abs($1 - v) }! }
                    else { k.value.wrappedValue = k.integer ? v.rounded() : v }
                }
            }
            Button(action: apply) {
                Text(busy == op ? "…" : "Apply").font(Theme.label(11)).foregroundStyle(busy == nil ? Theme.ink : Theme.ink3)
                    .padding(.horizontal, 10).frame(height: 22)
                    .background(Capsule().fill(Theme.inset))
            }
            .buttonStyle(.plain).disabled(busy != nil)
        }
    }
}

/// Fade ramps drawn over the waveform.
private struct FadeOverlay: View {
    let fadeIn: Double
    let fadeOut: Double

    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            if fadeIn > 0 {
                var p = Path()
                p.move(to: CGPoint(x: 0, y: h)); p.addLine(to: CGPoint(x: w * fadeIn, y: 0)); p.addLine(to: CGPoint(x: 0, y: 0)); p.closeSubpath()
                ctx.fill(p, with: .color(.black.opacity(0.35)))
            }
            if fadeOut > 0 {
                var p = Path()
                p.move(to: CGPoint(x: w, y: h)); p.addLine(to: CGPoint(x: w * (1 - fadeOut), y: 0)); p.addLine(to: CGPoint(x: w, y: 0)); p.closeSubpath()
                ctx.fill(p, with: .color(.black.opacity(0.35)))
            }
        }
        .allowsHitTesting(false)
    }
}
