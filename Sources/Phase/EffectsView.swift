import AVFoundation
import AppKit
import CoreAudioKit
import PhaseCore
import SwiftUI

struct EffectsView: View {
    @EnvironmentObject var studio: Studio
    /// A bus being edited instead of the selected track.
    @State private var selectedBus: String?

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ChainList(selectedBus: $selectedBus)
            Hairline(vertical: true)
            if let id = selectedBus, let bus = studio.project.busList.first(where: { $0.id == id }) {
                VStack(spacing: 0) {
                    BusControls(bus: bus)
                    Hairline()
                    EffectChain(title: bus.name, subtitle: "bus inserts", target: .bus(bus.id), slots: bus.effects)
                }
            } else if let i = studio.selectedTrackIndex {
                let t = studio.project.tracks[i]
                EffectChain(title: t.name, subtitle: "track inserts", target: .track(i), slots: t.effects)
            } else {
                Text("Select a track").font(Theme.label(12)).foregroundStyle(Theme.ink2).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Hairline(vertical: true)
            VStack(spacing: 0) {
                MasteringPanel()
                Hairline()
                EffectChain(title: "Master", subtitle: "bus", target: .master, slots: studio.project.masterEffects)
            }
            .frame(width: 400)
        }
        .background(Theme.body)
        .onValueChange(of: studio.project.busList.count) { _ in
            // Dev aid: PHASE_EFFECTS_BUS=1 shows a bus as soon as there is one (for screenshots).
            if ProcessInfo.processInfo.environment["PHASE_EFFECTS_BUS"] != nil { selectedBus = studio.project.busList.first?.id }
        }
    }
}

struct EffectChain: View {
    @EnvironmentObject var studio: Studio
    let title: String
    let subtitle: String
    let target: EffectTarget
    let slots: [EffectSlot]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title).font(Theme.title(13)).foregroundStyle(Theme.ink)
                Text(subtitle).font(Theme.label(11)).foregroundStyle(Theme.ink3)
                Spacer()
                Menu {
                    AddEffectMenuItems(target: target)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "plus").font(.system(size: 9, weight: .bold))
                        Text("Add effect").font(Theme.label(12))
                    }
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, 12).frame(height: 28)
                    .background(Capsule().fill(Theme.surface))
                    .overlay(Capsule().stroke(Theme.line, lineWidth: 1))
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
            .padding(.horizontal, 14).frame(height: 46)
            ScrollView(.vertical) {
                if slots.isEmpty {
                    Text("No effects. The signal passes straight through.")
                        .font(Theme.label(12)).foregroundStyle(Theme.ink3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14).padding(.top, 6)
                }
                CardGrid(spacing: 10) {
                    ForEach(Array(slots.enumerated()), id: \.element.id) { i, slot in
                        EffectCard(target: target, index: i, count: slots.count, slot: slot, color: effectColor(slot.kind))
                    }
                }
                .padding(.horizontal, 14).padding(.bottom, 14)
            }
        }
    }
}

/// Every track's chain at a glance: click one to edit it beside the list.
struct ChainList: View {
    @EnvironmentObject var studio: Studio
    @Binding var selectedBus: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("channels").font(Theme.label(11)).foregroundStyle(Theme.ink3)
                .padding(.horizontal, 14).frame(height: 46, alignment: .center)
            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    ForEach(Array(studio.project.tracks.enumerated()), id: \.element.id) { i, t in
                        ChainRow(track: t, index: i, selected: selectedBus == nil && studio.selectedTrackID == t.id) { selectedBus = nil }
                    }
                    HStack {
                        Text("buses").font(Theme.label(11)).foregroundStyle(Theme.ink3)
                        Spacer()
                        Menu {
                            Button("Empty Bus") { selectedBus = studio.addBus() }
                            if let i = studio.selectedTrackIndex {
                                Button("Bus from \(studio.project.tracks[i].name)") { selectedBus = studio.addBus(tracks: [i]) }
                                Button("Glitch Bus from \(studio.project.tracks[i].name)") {
                                    selectedBus = try? studio.glitchSubmix(tracks: [i]).bus
                                }
                            }
                        } label: {
                            Image(systemName: "plus").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.ink2)
                        }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .help("Add a submix bus: route tracks into it to process them together")
                    }
                    .padding(.horizontal, 14).padding(.top, 16).padding(.bottom, 6)
                    if studio.project.busList.isEmpty {
                        Text("Route tracks into a bus to process them together, e.g. glitch a group while the rest stays clean.")
                            .font(Theme.label(10)).foregroundStyle(Theme.ink3)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 14).padding(.bottom, 10)
                    }
                    ForEach(studio.project.busList) { b in
                        BusRow(bus: b, selected: selectedBus == b.id) { selectedBus = b.id }
                    }
                }
            }
        }
        .frame(width: 190)
        .onValueChange(of: studio.selectedTrackID) { _ in selectedBus = nil }
    }
}

private struct BusRow: View {
    @EnvironmentObject var studio: Studio
    let bus: Bus
    let selected: Bool
    let select: () -> Void
    @State private var hovering = false

    var body: some View {
        let color = Theme.track(bus.colorIndex)
        let members = studio.project.members(of: bus.id)
        HStack(alignment: .top, spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8).padding(.top, 4)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(bus.name).font(Theme.title(12)).foregroundStyle(bus.mute ? Theme.ink3 : Theme.ink).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(bus.effects.isEmpty ? "–" : "\(bus.effects.count)").font(Theme.value(10)).foregroundStyle(Theme.ink3)
                }
                Text(members.isEmpty ? "no tracks" : "← " + members.map(\.name).joined(separator: ", "))
                    .font(Theme.label(10)).foregroundStyle(Theme.ink2).lineLimit(2)
                if !bus.effects.isEmpty {
                    Text(bus.effects.map(\.title).joined(separator: " · ")).font(Theme.label(10)).foregroundStyle(Theme.ink3).lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(selected ? Theme.surface : (hovering ? Theme.hover : Color.clear))
        .overlay(alignment: .leading) { if selected { Rectangle().fill(color).frame(width: 2) } }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { select() }
        .contextMenu {
            Menu("Add Effect") { AddEffectMenuItems(target: .bus(bus.id)) }
            Divider()
            Button("Delete Bus", role: .destructive) { studio.removeBus(bus.id) }
        }
    }
}

/// A bus's level, pan, mute and the tracks routed into it.
struct BusControls: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var live: LiveState
    let bus: Bus
    @State private var name = ""

    var body: some View {
        let tracks = studio.project.tracks
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                TextField("Bus name", text: $name)
                    .textFieldStyle(.plain).font(Theme.title(13)).foregroundStyle(Theme.ink)
                    .frame(maxWidth: 160)
                    .onSubmit { let n = name.trimmingCharacters(in: .whitespaces); if !n.isEmpty { studio.updateBus(bus.id) { $0.name = n } } }
                RoundToggle(title: "M", on: bus.mute) { studio.updateBus(bus.id) { $0.mute.toggle() } }.help("Mute the bus")
                VStack(spacing: 3) {
                    BarFader(value: bus.volumeDb, mapping: ValueMapping(min: -48, max: 12, log: false), defaultValue: 0, height: 12) { v in
                        studio.updateBus(bus.id, coalesce: "busvol-\(bus.id)") { $0.volumeDb = v }
                    }
                    LevelMeter(level: live.busLevels[bus.id] ?? 0).frame(height: 2)
                }
                .frame(maxWidth: 160)
                .help(String(format: "Bus level %+.1f dB", bus.volumeDb))
                Text(String(format: "%+.0f", bus.volumeDb)).font(Theme.value(10)).foregroundStyle(Theme.ink2).frame(width: 24, alignment: .trailing)
                Knob(label: "pan", value: bus.pan, mapping: ValueMapping(min: -1, max: 1, log: false), defaultValue: 0,
                     color: Theme.grey, size: 22, showsLabel: false) { v in studio.updateBus(bus.id, coalesce: "buspan-\(bus.id)") { $0.pan = v } }
                Spacer(minLength: 0)
            }
            // Which tracks play into the bus: click to route a track in or back to the master.
            FlowStack(spacing: 6, minWidth: 90) {
                ForEach(Array(tracks.enumerated()), id: \.element.id) { i, t in
                    let on = t.output == bus.id
                    Button { studio.route(track: i, to: on ? nil : bus.id) } label: {
                        HStack(spacing: 5) {
                            Circle().fill(Theme.track(t.colorIndex)).frame(width: 6, height: 6)
                            Text(t.name).font(Theme.label(11)).lineLimit(1)
                        }
                        .foregroundStyle(on ? Theme.ink : Theme.ink3)
                        .padding(.horizontal, 9).frame(height: 22)
                        .background(Capsule().fill(on ? Theme.surface : Color.clear))
                        .overlay(Capsule().stroke(on ? Theme.ink2 : Theme.line, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .help(on ? "\(t.name) plays into \(bus.name). Click to send it back to the master." :
                          t.output != nil ? "\(t.name) plays into another bus. Click to move it here." : "Click to route \(t.name) into \(bus.name)")
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .onAppear { name = bus.name }
        .onValueChange(of: bus.id) { _ in name = bus.name }
    }
}

private struct ChainRow: View {
    @EnvironmentObject var studio: Studio
    let track: Track
    let index: Int
    let selected: Bool
    let picked: () -> Void
    @State private var hovering = false

    var body: some View {
        let color = Theme.track(track.colorIndex)
        HStack(alignment: .top, spacing: 8) {
            Circle().fill(color).frame(width: 7, height: 7).padding(.top, 5)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(track.name).font(Theme.title(12)).foregroundStyle(Theme.ink).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(track.effects.isEmpty ? "–" : "\(track.effects.count)")
                        .font(Theme.value(10)).foregroundStyle(Theme.ink3)
                }
                Text(track.effects.isEmpty ? "no effects" : track.effects.map(\.title).joined(separator: " · "))
                    .font(Theme.label(10)).foregroundStyle(track.effects.isEmpty ? Theme.ink3 : Theme.ink2)
                    .lineLimit(2)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(selected ? Theme.surface : (hovering ? Theme.hover : Color.clear))
        .overlay(alignment: .leading) { if selected { Rectangle().fill(color).frame(width: 2) } }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { studio.selectedTrackID = track.id; picked() }
        .contextMenu {
            Menu("Add Effect") { AddEffectMenuItems(target: .track(index)) }
        }
    }
}

/// The effect catalogue by family, then Audio Unit plug-ins, adding to a track (or the master).
struct AddEffectMenuItems: View {
    @EnvironmentObject var studio: Studio
    let target: EffectTarget

    var body: some View {
        ForEach(EffectCatalog.families, id: \.name) { family in
            Section(family.name) {
                ForEach(family.kinds, id: \.self) { k in
                    Button("\(EffectCatalog.title(k)): \(EffectCatalog.summary(k))") { _ = try? studio.addEffect(target, kind: k) }
                }
            }
        }
        NativeEffectMenu(target: target)
        PluginMenu(target: target)
    }
}

/// Effect cards in equal columns as wide as the widest card, rows as tall as their tallest card,
/// so cards line up and never overlap.
struct CardGrid<Content: View>: View {
    var spacing: CGFloat = 10
    @ViewBuilder let content: () -> Content

    var body: some View {
        if #available(macOS 13, *) {
            GridFlow(spacing: spacing) { content() }
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 360), spacing: spacing, alignment: .topLeading)],
                      alignment: .leading, spacing: spacing) { content() }
        }
    }
}

@available(macOS 13, *)
private struct GridFlow: Layout {
    var spacing: CGFloat

    private func grid(_ width: CGFloat, _ subviews: Subviews) -> (cols: Int, colW: CGFloat, rows: [CGFloat]) {
        let widest = max(1, subviews.map { $0.sizeThatFits(.unspecified).width }.filter(\.isFinite).max() ?? 1)
        // SwiftUI also asks with an unbounded width: then everything fits on one row at its ideal width.
        guard width.isFinite else {
            let h = subviews.map { $0.sizeThatFits(ProposedViewSize(width: widest, height: nil)).height }.max() ?? 0
            return (max(1, subviews.count), widest, subviews.isEmpty ? [] : [h])
        }
        let cols = max(1, min(subviews.count, Int((width + spacing) / (widest + spacing))))
        let colW = cols == 1 ? width : (width - spacing * CGFloat(cols - 1)) / CGFloat(cols)
        var rows: [CGFloat] = []
        for (i, s) in subviews.enumerated() {
            let h = s.sizeThatFits(ProposedViewSize(width: colW, height: nil)).height
            if i % cols == 0 { rows.append(h) } else { rows[rows.count - 1] = max(rows[rows.count - 1], h) }
        }
        return (cols, colW, rows)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let g = grid(proposal.width ?? .infinity, subviews)
        let h = g.rows.reduce(0, +) + spacing * CGFloat(max(0, g.rows.count - 1))
        let w = proposal.width.flatMap { $0.isFinite ? $0 : nil }
            ?? (g.colW * CGFloat(g.cols) + spacing * CGFloat(max(0, g.cols - 1)))
        return CGSize(width: w, height: h)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let g = grid(bounds.width, subviews)
        var y = bounds.minY
        for (i, s) in subviews.enumerated() {
            let r = i / g.cols, c = i % g.cols
            if c == 0 && r > 0 { y += g.rows[r - 1] + spacing }
            s.place(at: CGPoint(x: bounds.minX + CGFloat(c) * (g.colW + spacing), y: y),
                    proposal: ProposedViewSize(width: g.colW, height: g.rows[r]))
        }
    }
}

/// Knobs in balanced rows: at most five a row, fewer when the width doesn't fit five.
struct KnobRows<Content: View>: View {
    var spacing: CGFloat = 4
    var rowSpacing: CGFloat = 8
    @ViewBuilder let content: () -> Content

    var body: some View {
        if #available(macOS 13, *) {
            BalancedRows(spacing: spacing, rowSpacing: rowSpacing) { content() }
        } else {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(60), spacing: spacing), count: 5), alignment: .leading, spacing: rowSpacing) { content() }
        }
    }
}

@available(macOS 13, *)
private struct BalancedRows: Layout {
    var spacing: CGFloat
    var rowSpacing: CGFloat
    var maxPerRow = 5

    private func perRow(_ width: CGFloat?, _ subviews: Subviews) -> (n: Int, cell: CGSize) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let cell = CGSize(width: sizes.map(\.width).max() ?? 0, height: sizes.map(\.height).max() ?? 0)
        guard !subviews.isEmpty else { return (1, cell) }
        var fit = maxPerRow
        if let w = width, w.isFinite { fit = max(1, min(maxPerRow, Int((w + spacing) / (cell.width + spacing)))) }
        let rows = Int(ceil(Double(subviews.count) / Double(fit)))
        return (Int(ceil(Double(subviews.count) / Double(rows))), cell)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let (n, cell) = perRow(proposal.width, subviews)
        let rows = subviews.isEmpty ? 0 : Int(ceil(Double(subviews.count) / Double(n)))
        let cols = min(n, subviews.count)
        return CGSize(width: CGFloat(cols) * cell.width + CGFloat(max(0, cols - 1)) * spacing,
                      height: CGFloat(rows) * cell.height + CGFloat(max(0, rows - 1)) * rowSpacing)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (n, cell) = perRow(bounds.width, subviews)
        for (i, s) in subviews.enumerated() {
            let x = bounds.minX + CGFloat(i % n) * (cell.width + spacing)
            let y = bounds.minY + CGFloat(i / n) * (cell.height + rowSpacing)
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(cell))
        }
    }
}

struct EffectCard: View {
    @EnvironmentObject var studio: Studio
    let target: EffectTarget
    let index: Int
    let count: Int
    let slot: EffectSlot
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(String(format: "%02d", index + 1)).font(Theme.value(11)).foregroundStyle(Theme.ink3)
                Circle().fill(slot.enabled ? color : Theme.grey).frame(width: 7, height: 7)
                Text(slot.title).font(Theme.title(12)).foregroundStyle(slot.enabled ? Theme.ink : Theme.ink3).lineLimit(1)
                PillToggle(title: slot.enabled ? "on" : "bypassed", on: slot.enabled, onColor: Theme.ink) {
                    try? studio.updateEffect(target, index: index, enabled: !slot.enabled)
                }
                .fixedSize()
                Spacer(minLength: 8)
                iconButton("chevron.left", disabled: index == 0) { studio.moveEffect(target, index: index, by: -1) }
                iconButton("chevron.right", disabled: index == count - 1) { studio.moveEffect(target, index: index, by: 1) }
                iconButton("xmark", disabled: false) { studio.removeEffect(target, index: index) }
            }
            if slot.kind == .plugin {
                PluginBody(slot: slot)
            }
            if slot.kind == .native {
                NativeEffectBody(slot: slot)
            }
            // Balanced rows of at most five knobs, fewer when the card is narrow, so big
            // processors (EQ, multiband) wrap instead of spilling out of the card.
            let specs = EffectCatalog.specs(for: slot)
            KnobRows(spacing: 4, rowSpacing: 8) {
                ForEach(specs, id: \.name) { spec in
                    Knob(label: spec.label, value: slot.value(spec.name), mapping: ValueMapping(min: spec.min, max: spec.max, log: spec.log),
                         unit: spec.unit, defaultValue: spec.defaultValue, color: slot.enabled ? color : Theme.grey) { v in
                        try? studio.updateEffect(target, index: index, params: [spec.name: v], coalesce: "\(slot.id)-\(spec.name)")
                    }
                    .help(spec.help.isEmpty ? spec.label : spec.help)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.line, lineWidth: 1))
    }

    private func iconButton(_ symbol: String, disabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 9, weight: .bold)).foregroundStyle(disabled ? Theme.ink3.opacity(0.5) : Theme.ink2)
                .frame(width: 20, height: 20)
                .background(Circle().fill(Theme.inset))
        }
        .buttonStyle(.plain).disabled(disabled)
    }
}

/// Encoder color by effect family: space blue, tone green, dynamics and dirt orange.
func effectColor(_ k: EffectKind) -> Color {
    switch k {
    case .chorus, .phaser, .delay, .reverb, .hall, .ensemble: return Theme.blue
    case .eq, .parametric, .exciter, .autofilter, .width: return Theme.green
    case .drive, .bitcrush, .tape, .compressor, .glue, .multiband, .deesser, .transient, .gate, .clipper, .limiter: return Theme.orange
    case .utility: return Theme.ink2
    case .plugin, .glitch, .native: return Theme.accent
    }
}

/// Master loudness meters and one-click mastering: a basic chain, and matching a loudness target.
struct MasteringPanel: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var live: LiveState
    @State private var busy = false
    @State private var result: String?

    var body: some View {
        let l = live.loudness
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Mastering").font(Theme.title(13)).foregroundStyle(Theme.ink)
                Text("loudness").font(Theme.label(11)).foregroundStyle(Theme.ink3)
                Spacer()
                Button {
                    studio.addMasteringChain()
                } label: {
                    Text("Add chain").font(Theme.label(11)).foregroundStyle(Theme.ink)
                        .padding(.horizontal, 10).frame(height: 24)
                        .background(Capsule().fill(Theme.surface))
                        .overlay(Capsule().stroke(Theme.line, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .help("Add EQ, a glue compressor, stereo width with mono bass, and a limiter to the master bus")
                Menu {
                    ForEach(Studio.loudnessTargets, id: \.name) { t in
                        Button("\(t.name)  ·  \(Int(t.lufs)) LUFS") { match(t.lufs) }
                    }
                } label: {
                    Text(busy ? "Measuring…" : "Match loudness").font(Theme.label(11)).foregroundStyle(.white)
                        .padding(.horizontal, 10).frame(height: 24)
                        .background(Capsule().fill(busy ? Theme.grey : Theme.accent))
                }
                .labelMenuStyle().buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .disabled(busy)
                .help("Render the song, measure its integrated loudness, and set the master limiter so it lands on the target")
            }
            HStack(spacing: 14) {
                meter("M", l.momentary, "Momentary loudness (400 ms)")
                meter("S", l.shortTerm, "Short-term loudness (3 s)")
                meter("I", l.integrated, "Integrated loudness since playback started (gated, EBU R128)")
                VStack(alignment: .leading, spacing: 2) {
                    Text(l.truePeakDb > -100 ? String(format: "%.1f", l.truePeakDb) : "–")
                        .font(Theme.value(15)).foregroundStyle(l.truePeakDb > -1 ? Theme.red : Theme.ink)
                    Text("dBTP").font(Theme.label(10)).foregroundStyle(Theme.ink3)
                }
                .help("True peak since playback started. Keep it under -1 dBTP so encoding to MP3/AAC doesn't clip.")
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(format: "%.1f", -l.limiterDb)).font(Theme.value(15)).foregroundStyle(l.limiterDb > 6 ? Theme.orange : Theme.ink)
                    Text("limit dB").font(Theme.label(10)).foregroundStyle(Theme.ink3)
                }
                .help("How hard the master limiter is working right now. Much past -6 dB starts to flatten the drums.")
            }
            if let result {
                Text(result).font(Theme.label(11)).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
    }

    private func meter(_ label: String, _ v: Double, _ help: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(v > -70 ? String(format: "%.1f", v) : "–").font(Theme.value(15)).foregroundStyle(Theme.ink)
            Text("\(label) LUFS").font(Theme.label(10)).foregroundStyle(Theme.ink3)
        }
        .help(help)
    }

    private func match(_ target: Double) {
        busy = true
        result = nil
        Task {
            defer { busy = false }
            do {
                let r = try await studio.matchLoudness(target)
                result = String(format: "%.1f → %.1f LUFS (target %.0f), true peak %.1f dBTP, limiter gain %.1f dB.",
                                r.before.integratedLufs, r.after.integratedLufs, target, r.after.truePeakDb, r.gainDb)
                if abs(r.after.integratedLufs - target) > 1 {
                    result! += " That's as far as the limiter goes without crushing the mix: turn tracks up or add compression."
                }
            } catch {
                result = error.localizedDescription
            }
        }
    }
}

/// Audio Unit effects installed on this Mac, by manufacturer.
struct PluginMenu: View {
    @EnvironmentObject var studio: Studio
    let target: EffectTarget

    var body: some View {
        let all = PluginHost.available()
        let groups = Dictionary(grouping: all, by: \.manufacturer).sorted { $0.key.lowercased() < $1.key.lowercased() }
        Menu("Audio Units (\(all.count))") {
            if all.isEmpty { Text("No Audio Unit effects installed") }
            ForEach(groups, id: \.key) { maker, list in
                Menu(maker) {
                    ForEach(list) { p in
                        Button(p.name) {
                            let id = studio.addPlugin(target, p)
                            PluginWindows.shared.open(slot: id, title: p.name, studio: studio, delay: true)
                        }
                    }
                }
            }
        }
    }
}

/// A plugin card's body: who makes it, whether it's loaded, and the button to its editor.
private struct PluginBody: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var host: PluginHost
    let slot: EffectSlot

    var body: some View {
        HStack(spacing: 10) {
            Text(slot.plugin?.manufacturer ?? "").font(Theme.label(11)).foregroundStyle(Theme.ink3).lineLimit(1)
            Spacer(minLength: 8)
            if let failure = host.failures[slot.id] {
                Label(failure, systemImage: "exclamationmark.triangle.fill").font(Theme.label(11)).foregroundStyle(Theme.red).lineLimit(2)
            } else if host.renders[slot.id] == nil {
                Text("loading…").font(Theme.label(11)).foregroundStyle(Theme.ink3)
            } else {
                Button {
                    PluginWindows.shared.open(slot: slot.id, title: slot.title, studio: studio)
                } label: {
                    Text("Open editor").font(Theme.label(11)).foregroundStyle(Theme.ink)
                        .padding(.horizontal, 10).frame(height: 24)
                        .background(Capsule().fill(Theme.inset))
                }
                .buttonStyle(.plain)
            }
        }
        .frame(minWidth: 240)
    }
}

/// One window per plugin editor: the plugin's own view, or sliders for its parameters when it has none.
@MainActor
final class PluginWindows: NSObject, NSWindowDelegate {
    static let shared = PluginWindows()
    private var windows: [String: NSWindow] = [:]
    private weak var studio: Studio?

    func open(slot: String, title: String, studio: Studio, delay: Bool = false) {
        self.studio = studio
        if let w = windows[slot] { w.makeKeyAndOrderFront(nil); return }
        guard let unit = studio.plugins.unit(slot) else {
            // Just added: open once it has loaded.
            if delay {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                    guard studio.plugins.failures[slot] == nil, studio.plugins.renders[slot] != nil || studio.plugins.isLoading(slot) else { return }
                    self?.open(slot: slot, title: title, studio: studio, delay: studio.plugins.isLoading(slot))
                }
            }
            return
        }
        unit.requestViewController { [weak self] vc in
            DispatchQueue.main.async {
                guard let self, self.windows[slot] == nil else { return }
                let controller: NSViewController = vc ?? NSHostingController(rootView: GenericPluginView(unit: unit))
                let w = NSWindow(contentViewController: controller)
                w.title = title
                w.styleMask = vc == nil ? [.titled, .closable, .miniaturizable, .resizable] : [.titled, .closable, .miniaturizable]
                if let vc, vc.preferredContentSize.width > 0 { w.setContentSize(vc.preferredContentSize) }
                if vc == nil { w.setContentSize(NSSize(width: 420, height: 480)) }
                w.isReleasedWhenClosed = false
                w.delegate = self
                w.identifier = NSUserInterfaceItemIdentifier(slot)
                self.windows[slot] = w
                w.center()
                w.makeKeyAndOrderFront(nil)
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let w = notification.object as? NSWindow, let slot = w.identifier?.rawValue else { return }
        windows[slot] = nil
        studio?.capturePluginStates()
    }
}

/// Sliders for every parameter of a plugin without its own editor.
private struct GenericPluginView: View {
    let unit: AUAudioUnit
    @State private var values: [String: Float] = [:]

    var body: some View {
        let params = unit.parameterTree?.allParameters.filter { $0.flags.contains(.flag_IsWritable) } ?? []
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if params.isEmpty { Text("This plugin has no adjustable parameters.").font(Theme.label(12)).foregroundStyle(Theme.ink2) }
                ForEach(params, id: \.address) { p in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(p.displayName).font(Theme.label(12)).foregroundStyle(Theme.ink)
                            Spacer()
                            Text(Self.text(p, values[p.identifier] ?? p.value)).font(Theme.value(11)).foregroundStyle(Theme.ink2)
                        }
                        Slider(value: Binding(get: { values[p.identifier] ?? p.value },
                                              set: { p.value = $0; values[p.identifier] = $0 }),
                               in: p.minValue...max(p.maxValue, p.minValue + 0.0001))
                    }
                }
            }
            .padding(16)
        }
        .background(Theme.body)
    }

    static func text(_ p: AUParameter, _ v: Float) -> String {
        var value = v
        let t = p.string(fromValue: &value)
        return t.isEmpty ? String(format: "%.2f", v) + (p.unitName.map { " \($0)" } ?? "") : t
    }
}
