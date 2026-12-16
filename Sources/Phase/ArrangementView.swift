import PhaseCore
import SwiftUI

private let defaultRowHeight: CGFloat = 60

private struct RowHeightKey: EnvironmentKey {
    static let defaultValue = defaultRowHeight
}

extension EnvironmentValues {
    /// Track row height in the arrangement (vertical zoom).
    var arrangeRowHeight: CGFloat {
        get { self[RowHeightKey.self] }
        set { self[RowHeightKey.self] = newValue }
    }
}
private let rulerHeight: CGFloat = 28
private let sectionLaneHeight: CGFloat = 26
private let chordLaneHeight: CGFloat = 24
private let headerWidth: CGFloat = 310
/// Horizontal zoom range in points per beat: from a whole long song on screen to single 16ths.
private let minPPB = 0.5, maxPPB = 80.0

extension Notification.Name {
    /// Posted by the View menu with object "in", "out" or "fit".
    static let arrangeZoom = Notification.Name("PhaseArrangeZoom")
}

/// Bars between labelled ruler ticks / grid lines so they stay at least `minPoints` apart.
func barStride(ppb: Double, beatsPerBar: Double, minPoints: Double) -> Double {
    var step = 1.0
    while step * beatsPerBar * ppb < minPoints && step < 1024 { step *= 2 }
    return step
}

struct ArrangementView: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var model: AppModel
    @AppStorage("arrangeZoom") private var storedPPB: Double = 22
    /// Dev aid: PHASE_ZOOM=<points per beat> starts at that zoom without saving it.
    @State private var testZoom = ProcessInfo.processInfo.environment["PHASE_ZOOM"].flatMap(Double.init)
    private var ppb: Double {
        get { testZoom ?? storedPPB }
        nonmutating set { testZoom = nil; storedPPB = newValue }
    }
    @AppStorage("arrangeRowHeight") private var rowHeight: Double = defaultRowHeight
    @AppStorage("arrangeMode") private var mode = ArrangeMode.timeline.rawValue
    @AppStorage("showChordLane") private var showChords = true
    @State private var laneWidth: Double = 800
    @State private var pinchStart: Double?
    /// How far the track list is scrolled down; the ruler and column header stay pinned by it.
    @StateObject private var horizontal = HorizontalOffset()

    /// Zoom that shows the whole song (plus a bar of air) in the visible lane width.
    private var fitPPB: Double {
        let p = studio.project
        let end = max(p.songEnd, p.loopEnabled ? p.loopEnd : 0, Double(p.beatsPerBar) * 4) + Double(p.beatsPerBar)
        return min(maxPPB, max(minPPB, (laneWidth - 16) / end))
    }

    private func zoom(_ action: String) {
        switch action {
        case "in": ppb = min(maxPPB, ppb * 1.5)
        case "out": ppb = max(minPPB, ppb / 1.5)
        default: ppb = fitPPB
        }
    }

    var body: some View {
        let p = studio.project
        let bpb = Double(p.beatsPerBar)
        // Content always reaches at least the right edge of the window, whatever the zoom.
        let totalBeats = ceil(max(64, p.songEnd + bpb * 4, p.loopEnd + bpb * 2, laneWidth / ppb) / bpb) * bpb
        // In score mode pitched tracks are staves, and bar 1 moves right to make room for clefs.
        // Dev aid: PHASE_ARRANGE=score|timeline overrides the saved choice without saving it.
        let score = (ProcessInfo.processInfo.environment["PHASE_ARRANGE"] ?? mode) == ArrangeMode.score.rawValue
        let g = ScoreMetrics.gap(rowHeight: rowHeight)
        let inset = score ? ScoreMetrics.inset(for: p.tracks, g: g) : 0
        let staves = score ? Dictionary(uniqueKeysWithValues: p.tracks.filter(ScoreMetrics.pitched).map { ($0.id, Notation.staves(for: $0)) }) : [:]
        let heights = p.tracks.map { t in staves[t.id].map { ScoreMetrics(g: g, staves: $0).height } ?? CGFloat(rowHeight) }

        VStack(spacing: 0) {
            if p.tracks.isEmpty && !model.emptyProject {
                EmptyArrangement()
            } else {
                // The column header and ruler sit above the vertical scroll view, so they stay put
                // while the tracks scroll under them; the ruler follows the lanes' horizontal scroll.
                // Above them, the song's sections.
                HStack(spacing: 0) {
                    SectionHeaderCell().frame(width: headerWidth).background(Theme.body).zIndex(1)
                    Hairline(vertical: true).zIndex(1)
                    Color.clear
                        .frame(maxWidth: .infinity)
                        .overlay(alignment: .topLeading) {
                            SectionLane(ppb: ppb, height: sectionLaneHeight)
                                .frame(width: totalBeats * ppb, height: sectionLaneHeight, alignment: .topLeading)
                                .padding(.leading, inset)
                                .offset(x: -horizontal.x)
                        }
                        .clipped()
                }
                .frame(height: sectionLaneHeight)
                Hairline()
                if showChords {
                    HStack(spacing: 0) {
                        ChordHeaderCell().frame(width: headerWidth).background(Theme.body).zIndex(1)
                        Hairline(vertical: true).zIndex(1)
                        Color.clear
                            .frame(maxWidth: .infinity)
                            .overlay(alignment: .topLeading) {
                                ChordLane(ppb: ppb, height: chordLaneHeight)
                                    .frame(width: totalBeats * ppb, height: chordLaneHeight, alignment: .topLeading)
                                    .padding(.leading, inset)
                                    .offset(x: -horizontal.x)
                            }
                            .clipped()
                    }
                    .frame(height: chordLaneHeight)
                    .background(Theme.surface.opacity(0.5))
                    Hairline()
                }
                HStack(spacing: 0) {
                    ColumnHeader().frame(width: headerWidth).background(Theme.body).zIndex(1)
                    Hairline(vertical: true).zIndex(1)
                    // An overlay, so the full-length ruler doesn't widen the layout.
                    Color.clear
                        .frame(maxWidth: .infinity)
                        .overlay(alignment: .topLeading) {
                            ZStack(alignment: .topLeading) {
                                Ruler(ppb: ppb, totalBeats: totalBeats)
                                PlayheadMarker(ppb: ppb)
                            }
                            .padding(.leading, inset)
                            .frame(width: totalBeats * ppb + inset, height: rulerHeight, alignment: .leading)
                            .offset(x: -horizontal.x)
                        }
                        .clipped()
                }
                .frame(height: rulerHeight)
                ScrollView(.vertical) {
                    HStack(alignment: .top, spacing: 0) {
                        VStack(spacing: 0) {
                            ForEach(Array(p.tracks.enumerated()), id: \.element.id) { i, t in
                                TrackHeader(track: t, index: i)
                                    .environment(\.arrangeRowHeight, heights[i])
                            }
                            AddTrackRow()
                        }
                        .frame(width: headerWidth)
                        Hairline(vertical: true)
                        ScrollView(.horizontal) {
                            ZStack(alignment: .topLeading) {
                                VStack(spacing: 0) {
                                    ForEach(Array(p.tracks.enumerated()), id: \.element.id) { i, t in
                                        if let st = staves[t.id] {
                                            ScoreLane(horizontal: horizontal, track: t, index: i, ppb: ppb, totalBeats: totalBeats,
                                                      inset: inset, metrics: ScoreMetrics(g: g, staves: st))
                                        } else {
                                            TrackLane(track: t, index: i, ppb: ppb, totalBeats: totalBeats)
                                                .padding(.leading, inset)
                                        }
                                    }
                                }
                                Playhead(ppb: ppb, height: heights.reduce(0, +))
                                    .padding(.leading, inset)
                            }
                            .frame(width: totalBeats * ppb + inset, alignment: .leading)
                            .background(HorizontalScroller(reveal: studio.reveal, ppb: ppb))
                            .background(PlayheadFollower(ppb: ppb, inset: inset))
                            .background(ScrollWatcher(offset: horizontal))
                        }
                        .simultaneousGesture(
                            MagnificationGesture()
                                .onChanged { scale in
                                    let start = pinchStart ?? ppb
                                    pinchStart = start
                                    ppb = min(maxPPB, max(minPPB, start * Double(scale)))
                                }
                                .onEnded { _ in pinchStart = nil }
                        )
                    }
                }
                .background(GeometryReader { g in
                    Color.clear
                        .onAppear { laneWidth = max(100, g.size.width - headerWidth - 1) }
                        .onValueChange(of: g.size.width) { w in laneWidth = max(100, w - headerWidth - 1) }
                })
                // Switching between timeline and score keeps the playhead in view.
                .onValueChange(of: mode) { _ in studio.revealBeat(studio.live.beat) }
                .onReceive(NotificationCenter.default.publisher(for: .arrangeZoom)) { n in
                    zoom(n.object as? String ?? "fit")
                }
                .environment(\.arrangeRowHeight, rowHeight)
                .background(Theme.body)
                .overlay(alignment: .bottomTrailing) {
                    HStack(spacing: 6) {
                        Button { zoom("fit") } label: {
                            Text("Fit").font(Theme.label(10)).foregroundStyle(Theme.ink2)
                        }
                        .buttonStyle(.plain)
                        .help("Zoom out to show the whole song (⌘0)")
                        Image(systemName: "arrow.left.and.right").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.ink3)
                        BarFader(value: ppb, mapping: ValueMapping(min: minPPB, max: maxPPB, log: true), defaultValue: 22, height: 12) { ppb = $0 }
                            .frame(width: 100)
                            .help("Horizontal zoom: ⌘− / ⌘= or pinch (double-click to reset)")
                        Hairline(vertical: true).frame(height: 12).padding(.horizontal, 4)
                        Image(systemName: "arrow.up.and.down").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.ink3)
                        BarFader(value: rowHeight, mapping: ValueMapping(min: 32, max: 180, log: true), defaultValue: defaultRowHeight, height: 12) { rowHeight = $0 }
                            .frame(width: 60)
                            .help("Track height (double-click to reset)")
                    }
                    .padding(.horizontal, 10).frame(height: 26)
                    .background(Capsule().fill(Theme.surface))
                    .overlay(Capsule().stroke(Theme.line, lineWidth: 1))
                    .padding(10)
                }
            }
        }
        .background(Theme.body)
    }
}

struct ColumnHeader: View {
    @EnvironmentObject var studio: Studio

    var body: some View {
        HStack(spacing: 0) {
            Text("N°").frame(width: 34, alignment: .leading)
            Text("track")
            ArrangeModePicker().padding(.leading, 10)
            Spacer(minLength: 6)
            if studio.anyMutedOrSoloed {
                Button { studio.unmuteAll() } label: {
                    Text("Unmute all")
                        .font(Theme.label(11)).foregroundStyle(Theme.ink)
                        .padding(.horizontal, 9).frame(height: 20)
                        .background(Capsule().fill(Theme.surface))
                        .overlay(Capsule().stroke(Theme.line, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .help("Clear mute and solo on every track (⌥⌘U)")
                .padding(.trailing, 10)
            }
            Text("output")
        }
        .font(Theme.label(10))
        .foregroundStyle(Theme.ink3)
        .padding(.horizontal, 14)
        .frame(height: rulerHeight)
        .background(Theme.body)
        .overlay(alignment: .bottom) { Hairline() }
    }
}

struct EmptyArrangement: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(spacing: 14) {
            Text("Start with a sound").font(.system(size: 22, weight: .semibold)).foregroundStyle(Theme.ink)
            Text("Pick an instrument below, start empty, or ask your agent to write something.").font(Theme.label(12)).foregroundStyle(Theme.ink2)
            HStack(spacing: 8) {
                ForEach(Array(["808 Kit", "Fat Bass", "Warm Pad", "FM E-Piano"].enumerated()), id: \.offset) { i, name in
                    Button { _ = try? studio.addTrack(preset: name) } label: {
                        HStack(spacing: 6) {
                            Circle().fill(Theme.track(i)).frame(width: 8, height: 8)
                            Text(name).font(Theme.label(12)).foregroundStyle(Theme.ink)
                        }
                        .padding(.horizontal, 12).frame(height: 30)
                        .background(Capsule().fill(Theme.surface))
                        .overlay(Capsule().stroke(Theme.line, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
                // The timeline with no tracks, to add, record or import from there.
                Button { model.emptyProject = true } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "square.dashed").font(.system(size: 10))
                        Text("Empty project").font(Theme.label(12))
                    }
                    .foregroundStyle(Theme.ink2)
                    .padding(.horizontal, 12).frame(height: 30)
                    .overlay(Capsule().stroke(Theme.line, style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct AddTrackRow: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var recorder: Recorder
    var body: some View {
        Menu {
            Section("Audio") {
                Button("Audio track (choose its input later)") { studio.addAudioTrack(channel: nil) }
                // One submenu per interface, the Record tab's first.
                ForEach(recorder.devices.sorted { ($0.uid == recorder.device?.uid ? 0 : 1, $0.name) < ($1.uid == recorder.device?.uid ? 0 : 1, $1.name) }) { d in
                    Menu("Audio track · \(d.name)") {
                        ForEach(0..<d.channels, id: \.self) { c in
                            Button("\(String(format: "%02d", c + 1))  \(d.label(c))") { studio.addAudioTrack(channel: c, name: d.label(c), device: d) }
                        }
                    }
                }
            }
            Section("Ensemble (adds several tracks)") {
                ForEach(Ensembles.all, id: \.id) { e in
                    Button("\(e.name): \(e.summary)") { _ = try? studio.addEnsemble(e.id) }
                }
            }
            let groups = Dictionary(grouping: Presets.all, by: \.category).sorted { $0.key < $1.key }
            ForEach(groups, id: \.key) { cat, list in
                Section(cat) {
                    ForEach(list, id: \.name) { pr in
                        Button("\(pr.name) (\(pr.patch.engine.rawValue))") { _ = try? studio.addTrack(preset: pr.name) }
                    }
                }
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "plus").font(.system(size: 10, weight: .bold))
                Text("Add track").font(Theme.label(12))
            }
            .foregroundStyle(Theme.ink2)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
    }
}

// MARK: - Header

struct TrackHeader: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var recorder: Recorder
    @Environment(\.arrangeRowHeight) private var rowHeight
    let track: Track
    let index: Int
    @State private var name = ""
    @State private var editing = false
    @State private var hovering = false
    @FocusState private var nameFocused: Bool

    var body: some View {
        let selected = studio.selectedTrackID == track.id
        let compact = rowHeight < 56
        let color = Theme.track(track.colorIndex)
        HStack(alignment: .top, spacing: 0) {
            Text(String(format: "%02d", index + 1))
                .font(Theme.value(12))
                .foregroundStyle(selected ? Theme.ink : Theme.ink3)
                .frame(width: compact ? 26 : 34, alignment: .leading)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 7) {
                    Circle().fill(color).frame(width: 8, height: 8)
                    if editing {
                        TextField("", text: $name)
                            .textFieldStyle(.plain)
                            .font(Theme.title(13))
                            .foregroundStyle(Theme.ink)
                            .focused($nameFocused)
                            .onSubmit { commitName() }
                            .onValueChange(of: nameFocused) { f in if !f { commitName() } }
                    } else {
                        Text(track.name)
                            .font(Theme.title(13))
                            .foregroundStyle(track.mute ? Theme.ink3 : Theme.ink)
                            .lineLimit(1)
                            .frame(minWidth: compact ? 44 : 0, maxWidth: .infinity, alignment: .leading)
                            .layoutPriority(1)
                            .onTapGesture(count: 2) {
                                if NSEvent.modifierFlags.contains(.option) {
                                    studio.selectedTrackID = track.id
                                    model.editorTab = .effects
                                } else { startRename() }
                            }
                            .help("Double-click to rename. Option-double-click (or right-click › Effects) for the track's effects.")
                    }
                    if let key = track.key, !editing, !compact {
                        Text(key).font(Theme.label(11)).foregroundStyle(Theme.ink3).lineLimit(1)
                            .layoutPriority(-1)
                            .help("Key, from the track's About page")
                    }
                    if track.isAudio {
                        // Short rows put a compact input button among the controls instead.
                        if !compact {
                            AudioInputMenu(track: track, index: index)
                            InputMeter(track: track)
                        }
                    } else if compact {
                        // The MIDI output button in the controls carries the route.
                    } else if let route = track.midiOut {
                        let connected = studio.midiDestinations.contains { $0.name == route.device }
                        Menu { MIDIChannelMenu(index: index, route: route) } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "cable.connector").font(.system(size: 9, weight: .semibold))
                                Text("ch \(route.channel)")
                                Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold))
                            }
                            .font(Theme.label(11))
                            .foregroundStyle(connected ? Theme.blue : Theme.red)
                        }
                        .labelMenuStyle().buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                        .help(connected ? "MIDI out: \(route.device), channel \(route.channel). Click to change the channel." : "\(route.device) is not connected")
                    } else {
                        // Click to play the track's notes on another instrument.
                        Menu { InstrumentChoices(index: index, track: track) } label: {
                            HStack(spacing: 3) {
                                Text(track.patch.instrumentName).font(Theme.label(11)).foregroundStyle(Theme.ink2).lineLimit(1)
                                Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold)).foregroundStyle(Theme.ink3)
                            }
                        }
                        .labelMenuStyle().buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                        .help("Change the instrument playing this track; its notes stay as they are")
                    }
                    if !compact, let bus = track.output.flatMap({ id in studio.project.busList.first { $0.id == id } }) {
                        Text("→ \(bus.name)").font(Theme.label(11)).foregroundStyle(Theme.ink2).lineLimit(1)
                            .layoutPriority(-1)
                            .help("\(track.name) plays into the \(bus.name) bus (right-click › Output to change)")
                    }
                    if compact { controls(compact: true) }
                }
                if !compact { controls(compact: false) }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, min(10, max(4, (rowHeight - 18) / 2)))
        .frame(height: rowHeight, alignment: .top)
        .background(selected ? Theme.surface : (hovering ? Theme.hover : Color.clear))
        .overlay(alignment: .leading) {
            if selected { Rectangle().fill(color).frame(width: 2) }
        }
        .overlay(alignment: .bottom) { Hairline() }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { studio.selectedTrackID = track.id }
        .onValueChange(of: model.renamingTrackID) { id in
            guard id == track.id else { return }
            model.renamingTrackID = nil
            startRename()
        }
        .contextMenu {
            Button("Effects…") { studio.selectedTrackID = track.id; model.editorTab = .effects }
            Button("Rename…") { startRename() }
            if !track.isAudio {
                Menu("Instrument") { InstrumentChoices(index: index, track: track) }
            }
            Divider()
            Button("Duplicate Track") { _ = studio.duplicateTrack(index) }
            Button("Move Up") { studio.moveTrack(from: index, to: index - 1) }.disabled(index == 0)
            Button("Move Down") { studio.moveTrack(from: index, to: index + 1) }.disabled(index == studio.project.tracks.count - 1)
            if !track.isAudio {
                Menu("MIDI Output") { MIDIRouteMenu(index: index, track: track) }
                Menu("MIDI Input Channel") {
                    Button("Any channel") { studio.updateTrack(index) { $0.midiInChannel = nil } }
                    ForEach(1...16, id: \.self) { ch in Button("Channel \(ch)") { studio.updateTrack(index) { $0.midiInChannel = ch } } }
                }
            }
            Menu("Output") { OutputMenuItems(track: track, index: index) }
            if !track.isAudio && track.patch.engine != .drums {
                Menu("Harmonize") {
                    ForEach(Harmonizer.Style.allCases, id: \.self) { st in
                        Button(st.title) { _ = try? studio.harmonize(melody: index, style: st) }
                    }
                }
                Button(track.scaleLock == true ? "✓ Lock to Key" : "Lock to Key") {
                    studio.updateTrack(index) { $0.scaleLock = track.scaleLock == true ? nil : true }
                }
            }
            Menu("Color") {
                ForEach(0..<8, id: \.self) { c in Button("Color \(c + 1)") { studio.updateTrack(index) { $0.colorIndex = c } } }
            }
            Divider()
            Button("Delete Track", role: .destructive) { studio.removeTrack(index) }
        }
    }

    /// Arm, mute, solo, fader, pan and MIDI output. Rows too short for two lines (vertical zoom
    /// out) put them on the name line, slightly smaller, rather than hiding any of them.
    private func controls(compact: Bool) -> some View {
        HStack(spacing: compact ? 5 : 8) {
            ArmButton(on: recorder.isArmed(track.id)) { recorder.toggleArm(track.id) }
                .help(track.isAudio ? "Arm: record this track's input" : "Arm: play and record MIDI input on this track")
            RoundToggle(title: "M", on: track.mute) { studio.updateTrack(index) { $0.mute.toggle() } }
                .help("Mute")
            RoundToggle(title: "S", on: track.solo, onColor: Theme.accent, onText: .white) { studio.updateTrack(index) { $0.solo.toggle() } }
                .help("Solo")
            VStack(spacing: 3) {
                BarFader(value: track.volumeDb, mapping: ValueMapping(min: -48, max: 6, log: false), defaultValue: -6, height: 12) { v in
                    studio.updateTrack(index, coalesce: "vol-\(track.id)") { $0.volumeDb = v }
                }
                LiveMeter(source: .track(track.id)).frame(height: 2)
            }
            .help(String(format: "Volume %+.1f dB", track.volumeDb))
            .frame(minWidth: compact ? 36 : 0, maxWidth: compact ? 36 : .infinity)
            if !compact {
                Text(String(format: "%+.0f", track.volumeDb)).font(Theme.value(10)).foregroundStyle(Theme.ink2).frame(width: 24, alignment: .trailing)
            }
            Knob(label: "pan", value: track.pan, mapping: ValueMapping(min: -1, max: 1, log: false), defaultValue: 0,
                 color: Theme.grey, size: compact ? 18 : 22, showsLabel: false) { v in
                studio.updateTrack(index, coalesce: "pan-\(track.id)") { $0.pan = v }
            }
            .help(String(format: "Pan %.2f", track.pan))
            if track.isAudio && compact {
                AudioInputMenu(track: track, index: index, compact: true)
                InputMeter(track: track, vertical: true)
            }
            if !track.isAudio {
            Menu { MIDIRouteMenu(index: index, track: track) } label: {
                Image(systemName: "cable.connector")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(track.midiOut != nil ? Color.white : Theme.ink2)
                    .frame(width: compact ? 20 : 22, height: compact ? 20 : 22)
                    .background(Circle().fill(track.midiOut != nil ? Theme.blue : Theme.inset))
            }
            .labelMenuStyle().buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help(track.midiOut.map { "MIDI output: \($0.device), channel \($0.channel)" } ?? "MIDI output")
            }
            FXButton(track: track, index: index, compact: compact)
        }

    }

    private func startRename() {
        name = track.name; editing = true; nameFocused = true
    }

    private func commitName() {
        guard editing else { return }
        editing = false
        let n = name.trimmingCharacters(in: .whitespaces)
        if !n.isEmpty && n != track.name { studio.updateTrack(index) { $0.name = n } }
    }
}

/// The track's effects: the chain with bypass toggles, adding an effect, and opening the
/// Effects tab. Filled when the track has effects.
struct FXButton: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var model: AppModel
    let track: Track
    let index: Int
    let compact: Bool

    var body: some View {
        let n = track.effects.count
        let active = track.effects.contains { $0.enabled }
        Menu {
            Button("Open Effects…") { studio.selectedTrackID = track.id; model.editorTab = .effects }
            if n > 0 {
                Section("Chain") {
                    ForEach(Array(track.effects.enumerated()), id: \.element.id) { i, slot in
                        Toggle(slot.title, isOn: Binding(get: { slot.enabled }, set: { on in
                            try? studio.updateEffect(track: index, index: i, enabled: on)
                        }))
                    }
                }
            }
            Menu("Add Effect") { AddEffectMenuItems(target: .track(index)) }
            Menu("Output") { OutputMenuItems(track: track, index: index) }
        } label: {
            Text(n > 0 && !compact ? "fx\(n)" : "fx")
                .font(.system(size: compact ? 8 : 9, weight: .bold, design: .rounded))
                .foregroundStyle(n > 0 && active ? Color.white : Theme.ink2)
                .frame(minWidth: compact ? 20 : 22, minHeight: compact ? 20 : 22)
                .padding(.horizontal, n > 0 && !compact ? 3 : 0)
                .background(Capsule().fill(n > 0 && active ? Theme.accent : Theme.inset))
        }
        .labelMenuStyle().buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help(n == 0 ? "Effects: add one to this track" : "Effects: " + track.effects.map(\.title).joined(separator: " → "))
    }
}

/// Where a track plays: the master, or a submix bus (made here if needed).
struct OutputMenuItems: View {
    @EnvironmentObject var studio: Studio
    let track: Track
    let index: Int

    var body: some View {
        Toggle("Master", isOn: Binding(get: { track.output == nil }, set: { if $0 { studio.route(track: index, to: nil) } }))
        ForEach(studio.project.busList) { b in
            Toggle("Bus: \(b.name)", isOn: Binding(get: { track.output == b.id }, set: { if $0 { studio.route(track: index, to: b.id) } }))
        }
        Divider()
        Button("New Bus") { studio.addBus(tracks: [index]) }
        Button("New Glitch Bus") { _ = try? studio.glitchSubmix(tracks: [index]) }
    }
}

/// Menu items for choosing a track's MIDI channel (1–16).
struct MIDIChannelMenu: View {
    @EnvironmentObject var studio: Studio
    let index: Int
    let route: MIDIRoute

    var body: some View {
        ForEach(1...16, id: \.self) { ch in
            Button {
                var r = route; r.channel = ch
                studio.setMIDIOut(index, r)
            } label: {
                if ch == route.channel { Label("Channel \(ch)", systemImage: "checkmark") } else { Text("Channel \(ch)") }
            }
        }
    }
}

/// Menu items for choosing a track's MIDI output device, channel, and internal-synth layering.
struct MIDIRouteMenu: View {
    @EnvironmentObject var studio: Studio
    let index: Int
    let track: Track

    var body: some View {
        let route = track.midiOut
        Button { studio.setMIDIOut(index, nil) } label: {
            if route == nil { Label("Internal synth only", systemImage: "checkmark") } else { Text("Internal synth only") }
        }
        Section("Send notes to") {
            if studio.midiDestinations.isEmpty { Text("No MIDI devices found") }
            ForEach(studio.midiDestinations) { d in
                Button {
                    studio.setMIDIOut(index, MIDIRoute(device: d.name, channel: route?.channel ?? 1, playInternal: route?.playInternal ?? false))
                } label: {
                    if route?.device == d.name { Label(d.name, systemImage: "checkmark") } else { Text(d.name) }
                }
            }
            if let r = route, !studio.midiDestinations.contains(where: { $0.name == r.device }) {
                Label("\(r.device) (not connected)", systemImage: "checkmark")
            }
        }
        if let r = route {
            Menu("Channel \(r.channel)") { MIDIChannelMenu(index: index, route: r) }
            Button {
                var nr = r; nr.playInternal.toggle()
                studio.setMIDIOut(index, nr)
            } label: {
                if r.playInternal { Label("Also play internal synth", systemImage: "checkmark") } else { Text("Also play internal synth") }
            }
        }
    }
}

// MARK: - Ruler

struct Ruler: View {
    @EnvironmentObject var studio: Studio
    let ppb: Double
    let totalBeats: Double
    /// What the current drag is doing, decided where it starts.
    @State private var drag: DragKind?
    @State private var overEdge = false

    private enum DragKind { case start, end, region }
    /// How close (points) to a loop edge counts as grabbing it.
    private let grab: CGFloat = 8

    var body: some View {
        let p = studio.project
        let bpb = Double(p.beatsPerBar)
        Canvas { ctx, size in
            if p.loopEnd > p.loopStart {
                let r = CGRect(x: p.loopStart * ppb, y: 0, width: (p.loopEnd - p.loopStart) * ppb, height: size.height)
                let c = p.loopEnabled ? Theme.accent : Theme.grey
                ctx.fill(Path(r), with: .color(Theme.accent.opacity(p.loopEnabled ? 0.12 : 0.04)))
                ctx.fill(Path(roundedRect: CGRect(x: r.minX + 1, y: size.height - 5, width: r.width - 2, height: 3), cornerRadius: 1.5),
                         with: .color(c))
                // Grab handles on both ends.
                for x in [r.minX, r.maxX - 4] {
                    ctx.fill(Path(roundedRect: CGRect(x: x, y: size.height - 16, width: 4, height: 14), cornerRadius: 2), with: .color(c))
                }
            }
            let barStep = Int(barStride(ppb: ppb, beatsPerBar: bpb, minPoints: 30))
            let tickStep = Int(barStride(ppb: ppb, beatsPerBar: bpb, minPoints: 6))
            // Bars from the meter map: sections that change meter start a new run of bars.
            let meter = p.meterMap
            // Meter changes are written next to their bar number, whatever the label stride.
            let changes = Dictionary(p.sectionList.filter { $0.beatsPerBar != nil }.map { (($0.start * 1000).rounded(), "\($0.beatsPerBar!)/\($0.beatUnit ?? 4)") },
                                     uniquingKeysWith: { a, _ in a })
            for (beat, index) in meter.bars(from: 0, to: totalBeats) {
                let x = beat * ppb
                let change = meter.isUniform ? nil : changes[(beat * 1000).rounded()]
                if index % barStep == 0 || change != nil {
                    ctx.fill(Path(CGRect(x: x, y: size.height - 9, width: 1, height: 9)), with: .color(change != nil ? Theme.accent : Theme.ink3))
                    var label = Text("\(index + 1)").font(Theme.value(10)).foregroundColor(Theme.ink2)
                    if let change { label = label + Text(" \(change)").font(Theme.value(9)).foregroundColor(Theme.accent) }
                    ctx.draw(label, at: CGPoint(x: x + 7, y: 11), anchor: .leading)
                } else if index % tickStep == 0 {
                    ctx.fill(Path(CGRect(x: x, y: size.height - 5, width: 1, height: 5)), with: .color(Theme.line))
                }
            }
        }
        .frame(height: rulerHeight)
        .background(Theme.body)
        .overlay(alignment: .bottom) { Hairline() }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { g in
                    let p = studio.project
                    if drag == nil {
                        guard abs(g.translation.width) > 3 else { return }
                        let x0 = g.startLocation.x
                        if abs(x0 - p.loopStart * ppb) <= grab { drag = .start }
                        else if abs(x0 - p.loopEnd * ppb) <= grab { drag = .end }
                        else { drag = .region }
                    }
                    let bpb = Double(p.beatsPerBar)
                    // Bars by default; Option snaps to beats.
                    let unit = NSEvent.modifierFlags.contains(.option) ? 1 : bpb
                    let snap = { (x: Double) in max(0, (x / ppb / unit).rounded() * unit) }
                    switch drag {
                    case .start: studio.setLoop(enabled: true, start: min(snap(g.location.x), p.loopEnd - unit), coalesce: "loopdrag")
                    case .end: studio.setLoop(enabled: true, end: max(snap(g.location.x), p.loopStart + unit), coalesce: "loopdrag")
                    case .region:
                        let a = snap(g.startLocation.x), b = snap(g.location.x)
                        if a != b { studio.setLoop(enabled: true, start: min(a, b), end: max(a, b), coalesce: "loopdrag") }
                    case nil: break
                    }
                }
                .onEnded { g in
                    if drag == nil { studio.seek(max(0, (g.location.x / ppb * 4).rounded() / 4)) }
                    drag = nil
                }
        )
        .modifier(EdgeCursor(loopStart: p.loopStart * ppb, loopEnd: p.loopEnd * ppb, grab: grab))
        .contextMenu { LoopMenuItems() }
        .help("Click to move the playhead. Drag to set a loop; drag the loop's ends to resize it (Option: by beats). Right-click for loop options.")
    }
}

/// Shows the resize cursor over the loop's ends (macOS 13+, where hover location is available).
private struct EdgeCursor: ViewModifier {
    let loopStart: Double, loopEnd: Double, grab: CGFloat
    @State private var pushed = false

    func body(content: Content) -> some View {
        if #available(macOS 13.0, *) {
            content.onContinuousHover { phase in
                var near = false
                if case let .active(pt) = phase { near = abs(pt.x - loopStart) <= grab || abs(pt.x - loopEnd) <= grab }
                if near != pushed {
                    if near { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                    pushed = near
                }
            }
        } else {
            content
        }
    }
}

/// Loop choices shared by the ruler's context menu and the transport's loop menu.
struct LoopMenuItems: View {
    @EnvironmentObject var studio: Studio

    var body: some View {
        let p = studio.project
        Button(p.loopFollowsSong == true ? "✓ Loop Whole Song" : "Loop Whole Song") { studio.loopWholeSong() }
        if let id = studio.selectedClipID, let c = studio.clip(id) {
            Button("Loop Selected Clip (\(c.name))") { studio.loopClip(id) }
        }
        Divider()
        Button("Set Loop Start at Playhead") { studio.setLoopEdgeAtPlayhead(end: false) }
        Button("Set Loop End at Playhead") { studio.setLoopEdgeAtPlayhead(end: true) }
        Divider()
        Button(p.loopEnabled ? "Turn Loop Off" : "Turn Loop On") { studio.setLoop(enabled: !p.loopEnabled) }
    }
}

struct Playhead: View {
    @EnvironmentObject var live: LiveState
    let ppb: Double
    let height: CGFloat

    var body: some View {
        Rectangle().fill(Theme.accent)
            .frame(width: 1.5, height: height)
            .offset(x: live.beat * ppb - 0.75)
            .allowsHitTesting(false)
    }
}

/// The playhead's marker on the ruler, with a line down to the first track.
struct PlayheadMarker: View {
    @EnvironmentObject var live: LiveState
    let ppb: Double

    var body: some View {
        ZStack(alignment: .top) {
            Rectangle().fill(Theme.accent).frame(width: 1.5)
            Triangle().fill(Theme.accent).frame(width: 9, height: 6)
        }
        .frame(width: 9, height: rulerHeight)
        .offset(x: live.beat * ppb - 4.5)
        .allowsHitTesting(false)
    }
}

/// Horizontal scroll position of the timeline lanes, which the pinned ruler follows.
final class HorizontalOffset: ObservableObject {
    @Published var x: CGFloat = 0
}

/// Reports the enclosing scroll view's horizontal position whenever it scrolls.
struct ScrollWatcher: NSViewRepresentable {
    let offset: HorizontalOffset

    final class Coordinator {
        var token: NSObjectProtocol?
        deinit { if let token { NotificationCenter.default.removeObserver(token) } }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        guard context.coordinator.token == nil else { return }
        DispatchQueue.main.async {
            guard context.coordinator.token == nil, let clip = view.enclosingScrollView?.contentView else { return }
            clip.postsBoundsChangedNotifications = true
            let offset = self.offset
            context.coordinator.token = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification, object: clip, queue: .main
            ) { _ in
                let x = clip.bounds.origin.x
                if abs(x - offset.x) > 0.25 { offset.x = x }
            }
            offset.x = clip.bounds.origin.x
        }
    }
}

/// While playing, turns the page when the playhead runs off the right edge (or is off to the
/// left), so the timeline keeps up with the song. View › Follow Playhead turns it off.
private struct PlayheadFollower: View {
    @EnvironmentObject var live: LiveState
    @AppStorage("followPlayhead") private var follow = true
    let ppb: Double
    var inset: CGFloat = 0

    var body: some View {
        FollowScroller(x: live.beat * ppb + inset, active: follow && live.isPlaying)
    }
}

/// Scrolling by hand while following parks the follower: the view stays where you put it
/// until the playhead comes back into view (or playback restarts), then following resumes.
struct FollowScroller: NSViewRepresentable {
    let x: Double
    let active: Bool

    final class Coordinator {
        /// Where the follower last left the view; a different position means the user scrolled.
        var expected: CGFloat?
        var parked = false
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        let c = context.coordinator
        guard active, let scroll = view.enclosingScrollView else {
            c.expected = nil; c.parked = false
            return
        }
        let clip = scroll.contentView
        let visible = clip.bounds
        guard visible.width > 40 else { return }
        if let e = c.expected, abs(visible.origin.x - e) > 1 { c.parked = true }
        c.expected = visible.origin.x
        let inView = x >= visible.minX && x <= visible.maxX - 24
        if c.parked {
            guard inView else { return }
            c.parked = false
        }
        if !inView {
            let maxX = max(0, (scroll.documentView?.frame.width ?? 0) - visible.width)
            clip.setBoundsOrigin(NSPoint(x: min(max(0, x - 32), maxX), y: visible.origin.y))
            scroll.reflectScrolledClipView(clip)
            c.expected = clip.bounds.origin.x
        }
    }
}

struct Triangle: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY)); p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

// MARK: - Lane & clips

struct TrackLane: View {
    @EnvironmentObject var studio: Studio
    @Environment(\.arrangeRowHeight) private var rowHeight
    @EnvironmentObject var model: AppModel
    let track: Track
    let index: Int
    let ppb: Double
    let totalBeats: Double

    var body: some View {
        let bpb = Double(studio.project.beatsPerBar)
        let meter = studio.project.meterMap
        ZStack(alignment: .topLeading) {
            Canvas { ctx, size in
                // Beat lines when zoomed in; zoomed out, bar lines thinned so they stay ≥ 8 pt apart.
                let bars = meter.bars(from: 0, to: totalBeats)
                if ppb >= 14 {
                    var beat = 0.0
                    while beat <= totalBeats {
                        ctx.fill(Path(CGRect(x: beat * ppb, y: 0, width: 1, height: size.height)), with: .color(Theme.line.opacity(0.4)))
                        beat += 1
                    }
                    for b in bars { ctx.fill(Path(CGRect(x: b.beat * ppb, y: 0, width: 1, height: size.height)), with: .color(Theme.line)) }
                } else {
                    let stride = Int(barStride(ppb: ppb, beatsPerBar: bpb, minPoints: 8))
                    for b in bars where b.index % stride == 0 {
                        ctx.fill(Path(CGRect(x: b.beat * ppb, y: 0, width: 1, height: size.height)), with: .color(Theme.line))
                    }
                }
            }
            .contentShape(Rectangle())
            .onClicks(single: { loc in
                // A click on empty space selects the track and moves the playhead there (16th grid),
                // so the next Play starts from that point.
                studio.selectedTrackID = track.id
                studio.seek(max(0, (loc.x / ppb * 4).rounded() / 4))
            }, double: { loc in
                let start = floor(loc.x / ppb / bpb) * bpb
                studio.addClip(track: index, start: start, length: bpb * 4)
                model.editorTab = .notes
            })

            ForEach(track.clips) { clip in
                ClipView(clip: clip, track: track, trackIndex: index, ppb: ppb, group: model.clipDrag)
            }
            RecordingBand(track: track, ppb: ppb)
        }
        .frame(height: rowHeight)
        .background(Theme.surface.opacity(studio.selectedTrackID == track.id ? 1 : 0.55))
        .overlay(alignment: .bottom) { Hairline() }
        .help("Click to move the playhead; double-click empty space to create a clip")
    }
}

/// The clip being dragged (or whose edge is), for the other selected clips to follow. Its own
/// object so only the clips redraw while it changes.
@MainActor
final class ClipGroupDrag: ObservableObject {
    struct Move: Equatable { let leader: String; let beats: Double; let height: CGFloat }
    struct Trim: Equatable { let leader: String; let left: Bool; let beats: Double }
    @Published var move: Move?
    @Published var trim: Trim?
}

struct ClipView: View {
    @EnvironmentObject var studio: Studio
    @Environment(\.arrangeRowHeight) private var rowHeight
    @EnvironmentObject var model: AppModel
    let clip: Clip
    let track: Track
    let trackIndex: Int
    let ppb: Double
    @State private var drag: CGSize = .zero
    /// While an edge is dragged: the clip as it will be when the drag ends. Only drawn; the
    /// project changes once, on release (changing it on every move made the clip shift under
    /// the pointer, feeding the drag back into itself).
    @State private var trimPreview: Clip?
    @State private var hoveringEdge = false
    /// The drag of whichever selected clip is being dragged, which the others follow.
    @ObservedObject var group: ClipGroupDrag

    /// The clips that move with this one: the whole selection when this clip is in it.
    private var companions: Set<String> {
        studio.isClipSelected(clip.id) ? studio.selectedClips : [clip.id]
    }

    /// Beats by default; ⌘ held: sixteenths.
    private static func snap(_ beat: Double) -> Double {
        let unit = NSEvent.modifierFlags.contains(.command) ? 0.25 : 1
        return max(0, (beat / unit).rounded() * unit)
    }

    /// A grab strip on the clip's left or right edge: drag to trim (audio and notes stay put).
    private func edge(_ left: Bool) -> some View {
        Rectangle().fill(Color.white.opacity(0.001)).frame(width: 8)
            .onHover { inside in
                guard inside != hoveringEdge else { return }
                hoveringEdge = inside
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            // Measured in window coordinates, so the preview resizing the clip doesn't move them.
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { g in
                if !studio.isClipSelected(clip.id) { studio.selectedClipID = clip.id }
                let dx = g.translation.width / ppb
                let next = left
                    ? studio.trimmed(clip, start: min(Self.snap(clip.start + dx), clip.end - 0.25))
                    : studio.trimmed(clip, end: max(Self.snap(clip.end + dx), clip.start + 0.25))
                if let next, next != trimPreview {
                    trimPreview = next
                    // The other selected clips' edges move by as much as this one's.
                    let d = left ? next.start - clip.start : next.end - clip.end
                    let trim = ClipGroupDrag.Trim(leader: clip.id, left: left, beats: d)
                    if group.trim != trim { group.trim = trim }
                }
            }.onEnded { _ in
                guard let t = trimPreview else { return }
                trimPreview = nil
                group.trim = nil
                guard t != clip else { return }
                let others = companions
                if others.count > 1 {
                    try? studio.trimClips(others, start: left ? t.start - clip.start : nil, end: left ? nil : t.end - clip.end)
                } else {
                    try? studio.trimClip(clip.id, start: t.start, end: t.end)
                }
            })
            .help(left ? "Drag to trim the start (snaps to beats; ⌘ for sixteenths). Trims every selected clip." : "Drag to trim or extend the end (snaps to beats; ⌘ for sixteenths). Trims every selected clip.")
    }

    /// Makes a sampler track from this audio clip and shows its sample in the Synth tab.
    private func slice(_ method: SliceMethod) {
        guard (try? studio.sliceToSampler(clip: clip.id, by: method)) != nil else { return }
        model.editorTab = .synth
    }

    /// While another selected clip's edge is dragged: this clip trimmed to match.
    private var followerTrim: Clip? {
        guard let t = group.trim, t.leader != clip.id, studio.isClipSelected(clip.id), studio.selectedClips.contains(t.leader) else { return nil }
        return t.left ? studio.trimmed(clip, start: clip.start + t.beats) : studio.trimmed(clip, end: clip.end + t.beats)
    }

    /// While another selected clip is dragged: how far this one moves with it (points).
    private var followerMove: CGSize? {
        guard let m = group.move, m.leader != clip.id, studio.isClipSelected(clip.id), studio.selectedClips.contains(m.leader) else { return nil }
        return CGSize(width: m.beats * ppb, height: m.height)
    }

    var body: some View {
        let clip = trimPreview ?? followerTrim ?? self.clip
        let color = Theme.track(track.colorIndex)
        let selected = studio.isClipSelected(clip.id)
        let follow = followerMove
        let snappedDX = follow?.width ?? (Self.snap(clip.start + drag.width / ppb) - clip.start) * ppb
        let dy = follow?.height ?? drag.height
        let moving = drag != .zero || follow != nil
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        ZStack(alignment: .topLeading) {
            shape.fill(color.opacity(track.mute ? 0.35 : 1))
            Text(clip.name)
                .font(Theme.label(11))
                .foregroundStyle(.white)
                .lineLimit(1)
                .padding(.horizontal, 8).padding(.top, 5)
            if let audio = clip.audio {
                AudioWaveform(region: audio, seconds: clip.length * 60 / studio.project.tempo(at: clip.start))
                    .padding(EdgeInsets(top: rowHeight >= 46 ? 20 : 4, leading: 0, bottom: 4, trailing: 0))
            } else if rowHeight >= 46 {
                MiniNotes(clip: clip, drums: track.patch.engine == .drums)
                    .padding(EdgeInsets(top: 22, leading: 6, bottom: 6, trailing: 6))
            }
            HStack(spacing: 0) {
                edge(true)
                Spacer()
                edge(false)
            }
        }
        .clipShape(shape)
        .overlay {
            if selected || moving { shape.inset(by: -2.5).stroke(Theme.ink, lineWidth: 1.5) }
        }
        .frame(width: max(clip.length * ppb - 3, 6), height: rowHeight - 12)
        .offset(x: clip.start * ppb + 1.5 + snappedDX, y: 6 + dy)
        .zIndex(moving ? 1 : 0)
        .gesture(
            DragGesture(minimumDistance: 3, coordinateSpace: .global)
                .onChanged { g in
                    drag = g.translation
                    if !studio.isClipSelected(clip.id) { studio.selectedClipID = clip.id }
                    let beats = Self.snap(clip.start + g.translation.width / ppb) - clip.start
                    let move = ClipGroupDrag.Move(leader: clip.id, beats: beats, height: g.translation.height)
                    if group.move != move { group.move = move }
                }
                .onEnded { g in
                    // Lands on the beat grid (⌘: sixteenths). Option-drag leaves the clip and drops a copy.
                    let start = Self.snap(clip.start + g.translation.width / ppb)
                    let dRows = Int((g.translation.height / rowHeight).rounded())
                    let dest = max(0, min(studio.project.tracks.count - 1, trackIndex + dRows))
                    drag = .zero
                    group.move = nil
                    let others = companions
                    if others.count > 1 {
                        // The selected clips keep their places relative to this one.
                        if NSEvent.modifierFlags.contains(.option) {
                            _ = try? studio.duplicateClips(others, by: start - clip.start, tracks: dRows)
                        } else {
                            try? studio.moveClips(others, by: start - clip.start, tracks: dRows)
                        }
                    } else if NSEvent.modifierFlags.contains(.option) {
                        _ = try? studio.duplicateClip(clip.id, start: start, toTrack: dest == trackIndex ? nil : dest)
                    } else {
                        try? studio.moveClip(clip.id, start: start, toTrack: dest == trackIndex ? nil : dest)
                    }
                }
        )
        .simultaneousGesture(TapGesture().onEnded {
            // ⇧ or ⌘: add the clip to the selection (or take it out), to move or trim several at once.
            if !NSEvent.modifierFlags.intersection([.shift, .command]).isEmpty {
                studio.toggleClipSelection(clip.id)
            } else {
                studio.selectedClipID = clip.id
                studio.selectedClipIDs = []
            }
            studio.selectedTrackID = track.id
        })
        .simultaneousGesture(TapGesture(count: 2).onEnded { model.editorTab = .notes })
        .contextMenu {
            Button("Loop This Clip") { studio.loopClip(clip.id) }
            Button("Split at Playhead") { _ = try? studio.splitClip(clip.id, at: studio.live.beat) }
                .disabled(!(studio.live.beat > clip.start && studio.live.beat < clip.end))
            if clip.audio != nil {
                Menu("Slice to Sampler") {
                    // A sampler track below, cut at the clip's hits, playing them back as notes.
                    Button("At Transients") { slice(.transients(sensitivity: 0.5)) }
                    Button("At More Transients") { slice(.transients(sensitivity: 0.8)) }
                    Button("Every 1/16") { slice(.beats(0.25)) }
                    Button("Every 1/8") { slice(.beats(0.5)) }
                    Button("Every Beat") { slice(.beats(1)) }
                    Button("Every Bar") { slice(.beats(Double(studio.project.beatsPerBar))) }
                    Button("8 Equal Parts") { slice(.equal(count: 8)) }
                    Button("16 Equal Parts") { slice(.equal(count: 16)) }
                }
                Menu("Audio") {
                    Button("Edit Audio…") { studio.selectedClipID = clip.id; studio.selectedTrackID = track.id; model.editorTab = .notes }
                    Divider()
                    ForEach([AudioOp.normalize, .trimSilence, .removeDC, .highpass, .dehum, .declick, .denoise, .stripSilence, .reverse, .invert, .consolidate], id: \.self) { op in
                        Button(op.title) { Task { _ = try? await studio.processAudio(clip.id, op) } }
                    }
                    Menu("Pitch") {
                        ForEach([12, 7, 5, 2, 1, -1, -2, -5, -7, -12], id: \.self) { st in
                            Button(String(format: "%+d semitones", st)) { Task { _ = try? await studio.processAudio(clip.id, .pitch, params: ["semitones": st]) } }
                        }
                    }
                    Menu("Time Stretch") {
                        ForEach([0.5, 0.75, 1.5, 2.0], id: \.self) { r in
                            Button("×\(r.formatted())") { Task { _ = try? await studio.processAudio(clip.id, .stretch, params: ["ratio": r]) } }
                        }
                    }
                    Menu("Render Effect") {
                        ForEach(EffectCatalog.families, id: \.name) { family in
                            Section(family.name) {
                                ForEach(family.kinds, id: \.self) { k in
                                    Button(EffectCatalog.title(k)) {
                                        Task { _ = try? await studio.processAudio(clip.id, .effect, params: ["kind": k.rawValue, "tail": [.reverb, .delay].contains(k) ? 2.0 : 0.0]) }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            Divider()
            Button("Duplicate") { _ = try? studio.duplicateClip(clip.id) }
            ClipRepeatMenu(clip: clip)
            Button("Delete", role: .destructive) { try? studio.removeClip(clip.id) }
        }
    }
}

struct MiniNotes: View {
    let clip: Clip
    let drums: Bool

    var body: some View {
        Canvas { ctx, size in
            guard !clip.notes.isEmpty, clip.length > 0 else { return }
            let lo = clip.notes.map(\.pitch).min()!, hi = clip.notes.map(\.pitch).max()!
            let span = Double(max(hi - lo, drums ? 1 : 11))
            for n in clip.notes where n.start < clip.length {
                let x = n.start / clip.length * size.width
                let w = max(2, min(n.duration, clip.length - n.start) / clip.length * size.width - 1)
                let y = (1 - Double(n.pitch - lo) / span) * (size.height - 2)
                ctx.fill(Path(roundedRect: CGRect(x: x, y: y, width: w, height: 2), cornerRadius: 1),
                         with: .color(.white.opacity(0.45 + 0.55 * n.velocity)))
            }
        }
    }
}

/// Scrolls the timeline's horizontal scroll view when the studio asks for a beat (rewinding),
/// leaving the vertical position alone.
private struct HorizontalScroller: NSViewRepresentable {
    let reveal: Studio.Reveal
    let ppb: Double

    final class Coordinator { var serial = 0 }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        guard reveal.serial != context.coordinator.serial else { return }
        context.coordinator.serial = reveal.serial
        // Find the scroll view after this layout pass.
        DispatchQueue.main.async {
            guard let scroll = view.enclosingScrollView else { return }
            let clip = scroll.contentView
            let x = reveal.beat <= 0 ? 0 : max(0, reveal.beat * ppb - 24)
            let maxX = max(0, (scroll.documentView?.frame.width ?? 0) - clip.bounds.width)
            // Not animated: an animated scroll doesn't report its end position, which the pinned
            // ruler follows.
            clip.setBoundsOrigin(NSPoint(x: min(x, maxX), y: clip.bounds.origin.y))
            scroll.reflectScrolledClipView(clip)
        }
    }
}

/// Repeat: copies of the clip laid end to end after it, a number of times or to the end of the
/// song or loop (copies replace clips they cover on the track).
struct ClipRepeatMenu: View {
    @EnvironmentObject var studio: Studio
    let clip: Clip

    var body: some View {
        Menu("Repeat") {
            if let end = studio.repeatTarget(for: clip.id) {
                Button("To End of Song (bar \(Int(end / Double(studio.project.beatsPerBar)) + 1))") { _ = try? studio.repeatClip(clip.id, until: end) }
            }
            let p = studio.project
            if p.loopEnabled, p.loopEnd > clip.end + 0.01 {
                Button("To End of Loop") { _ = try? studio.repeatClip(clip.id, until: p.loopEnd) }
            }
            Divider()
            ForEach([1, 2, 3, 4, 8, 16], id: \.self) { n in
                Button("\(n) more time\(n == 1 ? "" : "s")") { _ = try? studio.repeatClip(clip.id, times: n) }
            }
        }
    }
}
