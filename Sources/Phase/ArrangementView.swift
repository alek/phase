import PhaseCore
import SwiftUI

private let rowHeight: CGFloat = 60
private let rulerHeight: CGFloat = 28
private let headerWidth: CGFloat = 280

struct ArrangementView: View {
    @EnvironmentObject var studio: Studio
    @AppStorage("arrangeZoom") private var ppb: Double = 22

    var body: some View {
        let p = studio.project
        let bpb = Double(p.beatsPerBar)
        let totalBeats = ceil(max(64, p.songEnd + bpb * 4, p.loopEnd + bpb * 2) / bpb) * bpb

        VStack(spacing: 0) {
            if p.tracks.isEmpty {
                EmptyArrangement()
            } else {
                ScrollView(.vertical) {
                    HStack(alignment: .top, spacing: 0) {
                        VStack(spacing: 0) {
                            ColumnHeader()
                            ForEach(Array(p.tracks.enumerated()), id: \.element.id) { i, t in
                                TrackHeader(track: t, index: i)
                            }
                            AddTrackRow()
                        }
                        .frame(width: headerWidth)
                        Hairline(vertical: true)
                        ScrollView(.horizontal) {
                            ZStack(alignment: .topLeading) {
                                VStack(spacing: 0) {
                                    Ruler(ppb: ppb, totalBeats: totalBeats)
                                    ForEach(Array(p.tracks.enumerated()), id: \.element.id) { i, t in
                                        TrackLane(track: t, index: i, ppb: ppb, totalBeats: totalBeats)
                                    }
                                }
                                Playhead(ppb: ppb, height: rulerHeight + rowHeight * CGFloat(p.tracks.count))
                            }
                            .frame(width: totalBeats * ppb, alignment: .leading)
                        }
                    }
                }
                .background(Theme.body)
                .overlay(alignment: .bottomTrailing) {
                    HStack(spacing: 6) {
                        Image(systemName: "minus").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.ink3)
                        BarFader(value: ppb, mapping: ValueMapping(min: 8, max: 80, log: true), defaultValue: 22, height: 12) { ppb = $0 }
                            .frame(width: 90)
                        Image(systemName: "plus").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.ink3)
                    }
                    .padding(.horizontal, 10).frame(height: 26)
                    .background(Capsule().fill(Theme.surface))
                    .overlay(Capsule().stroke(Theme.line, lineWidth: 1))
                    .padding(10)
                    .help("Zoom")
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
            Spacer()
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
        .overlay(alignment: .bottom) { Hairline() }
    }
}

struct EmptyArrangement: View {
    @EnvironmentObject var studio: Studio
    var body: some View {
        VStack(spacing: 14) {
            Text("Start with a sound").font(.system(size: 22, weight: .semibold)).foregroundStyle(Theme.ink)
            Text("Pick an instrument below, or ask your agent to write something.").font(Theme.label(12)).foregroundStyle(Theme.ink2)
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
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct AddTrackRow: View {
    @EnvironmentObject var studio: Studio
    var body: some View {
        Menu {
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
    @EnvironmentObject var live: LiveState
    let track: Track
    let index: Int
    @State private var name = ""
    @State private var editing = false
    @State private var hovering = false
    @FocusState private var nameFocused: Bool

    var body: some View {
        let selected = studio.selectedTrackID == track.id
        let color = Theme.track(track.colorIndex)
        HStack(alignment: .top, spacing: 0) {
            Text(String(format: "%02d", index + 1))
                .font(Theme.value(12))
                .foregroundStyle(selected ? Theme.ink : Theme.ink3)
                .frame(width: 34, alignment: .leading)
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
                            .onChange(of: nameFocused) { _, f in if !f { commitName() } }
                    } else {
                        Text(track.name)
                            .font(Theme.title(13))
                            .foregroundStyle(track.mute ? Theme.ink3 : Theme.ink)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .onTapGesture(count: 2) { name = track.name; editing = true; nameFocused = true }
                            .help("Double-click to rename")
                    }
                    if let route = track.midiOut {
                        let connected = studio.midiDestinations.contains { $0.name == route.device }
                        HStack(spacing: 3) {
                            Image(systemName: "cable.connector").font(.system(size: 9, weight: .semibold))
                            Text("ch \(route.channel)")
                        }
                        .font(Theme.label(11))
                        .foregroundStyle(connected ? Theme.blue : Theme.red)
                        .help(connected ? "MIDI out: \(route.device), channel \(route.channel)" : "\(route.device) is not connected")
                    } else {
                        Text(track.patch.engine.rawValue).font(Theme.label(11)).foregroundStyle(Theme.ink2)
                    }
                }
                HStack(spacing: 8) {
                    RoundToggle(title: "M", on: track.mute) { studio.updateTrack(index) { $0.mute.toggle() } }
                        .help("Mute")
                    RoundToggle(title: "S", on: track.solo, onColor: Theme.accent, onText: .white) { studio.updateTrack(index) { $0.solo.toggle() } }
                        .help("Solo")
                    VStack(spacing: 3) {
                        BarFader(value: track.volumeDb, mapping: ValueMapping(min: -48, max: 6, log: false), defaultValue: -6, height: 12) { v in
                            studio.updateTrack(index, coalesce: "vol-\(track.id)") { $0.volumeDb = v }
                        }
                        LevelMeter(level: live.trackLevels[track.id] ?? 0).frame(height: 2)
                    }
                    .help(String(format: "Volume %+.1f dB", track.volumeDb))
                    Text(String(format: "%+.0f", track.volumeDb)).font(Theme.value(10)).foregroundStyle(Theme.ink2).frame(width: 24, alignment: .trailing)
                    Knob(label: "pan", value: track.pan, mapping: ValueMapping(min: -1, max: 1, log: false), defaultValue: 0,
                         color: Theme.grey, size: 22, showsLabel: false) { v in
                        studio.updateTrack(index, coalesce: "pan-\(track.id)") { $0.pan = v }
                    }
                    .help(String(format: "Pan %.2f", track.pan))
                    Menu { MIDIRouteMenu(index: index, track: track) } label: {
                        Image(systemName: "cable.connector")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(track.midiOut != nil ? Color.white : Theme.ink2)
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(track.midiOut != nil ? Theme.blue : Theme.inset))
                    }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                    .help("MIDI output")
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(height: rowHeight, alignment: .top)
        .background(selected ? Theme.surface : (hovering ? Theme.hover : Color.clear))
        .overlay(alignment: .leading) {
            if selected { Rectangle().fill(color).frame(width: 2) }
        }
        .overlay(alignment: .bottom) { Hairline() }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { studio.selectedTrackID = track.id }
        .contextMenu {
            Button("Duplicate Track") { _ = studio.duplicateTrack(index) }
            Button("Move Up") { studio.moveTrack(from: index, to: index - 1) }.disabled(index == 0)
            Button("Move Down") { studio.moveTrack(from: index, to: index + 1) }.disabled(index == studio.project.tracks.count - 1)
            Menu("MIDI Output") { MIDIRouteMenu(index: index, track: track) }
            Menu("Color") {
                ForEach(0..<8, id: \.self) { c in Button("Color \(c + 1)") { studio.updateTrack(index) { $0.colorIndex = c } } }
            }
            Divider()
            Button("Delete Track", role: .destructive) { studio.removeTrack(index) }
        }
    }

    private func commitName() {
        guard editing else { return }
        editing = false
        let n = name.trimmingCharacters(in: .whitespaces)
        if !n.isEmpty && n != track.name { studio.updateTrack(index) { $0.name = n } }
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
            Menu("Channel \(r.channel)") {
                ForEach(1...16, id: \.self) { ch in
                    Button {
                        var nr = r; nr.channel = ch
                        studio.setMIDIOut(index, nr)
                    } label: {
                        if ch == r.channel { Label("Channel \(ch)", systemImage: "checkmark") } else { Text("Channel \(ch)") }
                    }
                }
            }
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

    var body: some View {
        let p = studio.project
        let bpb = Double(p.beatsPerBar)
        Canvas { ctx, size in
            if p.loopEnd > p.loopStart {
                let r = CGRect(x: p.loopStart * ppb, y: 0, width: (p.loopEnd - p.loopStart) * ppb, height: size.height)
                ctx.fill(Path(r), with: .color(Theme.accent.opacity(p.loopEnabled ? 0.12 : 0.04)))
                ctx.fill(Path(roundedRect: CGRect(x: r.minX + 1, y: size.height - 5, width: r.width - 2, height: 3), cornerRadius: 1.5),
                         with: .color(p.loopEnabled ? Theme.accent : Theme.grey))
            }
            let barStep = ppb * bpb < 30 ? 4.0 : (ppb * bpb < 60 ? 2.0 : 1.0)
            var bar = 0.0
            while bar * bpb <= totalBeats {
                let x = bar * bpb * ppb
                if bar.truncatingRemainder(dividingBy: barStep) == 0 {
                    ctx.fill(Path(CGRect(x: x, y: size.height - 9, width: 1, height: 9)), with: .color(Theme.ink3))
                    ctx.draw(Text("\(Int(bar) + 1)").font(Theme.value(10)).foregroundColor(Theme.ink2),
                             at: CGPoint(x: x + 5, y: 11), anchor: .leading)
                } else {
                    ctx.fill(Path(CGRect(x: x, y: size.height - 5, width: 1, height: 5)), with: .color(Theme.line))
                }
                bar += 1
            }
        }
        .frame(height: rulerHeight)
        .background(Theme.body)
        .overlay(alignment: .bottom) { Hairline() }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { g in
                    guard abs(g.translation.width) > 4 else { return }
                    let snap = { (x: Double) in max(0, (x / ppb / bpb).rounded() * bpb) }
                    let a = snap(g.startLocation.x), b = snap(g.location.x)
                    if a != b {
                        studio.mutate(coalesce: "loopdrag") { p in
                            p.loopStart = min(a, b); p.loopEnd = max(a, b); p.loopEnabled = true
                        }
                    }
                }
                .onEnded { g in
                    if abs(g.translation.width) <= 4 { studio.seek(max(0, (g.location.x / ppb * 4).rounded() / 4)) }
                }
        )
        .help("Click to move the playhead; drag to set the loop")
    }
}

struct Playhead: View {
    @EnvironmentObject var live: LiveState
    let ppb: Double
    let height: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            Triangle().fill(Theme.accent).frame(width: 9, height: 6)
            Rectangle().fill(Theme.accent).frame(width: 1.5)
        }
        .frame(width: 9, height: height)
        .offset(x: live.beat * ppb - 4.5)
        .allowsHitTesting(false)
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
    @EnvironmentObject var model: AppModel
    let track: Track
    let index: Int
    let ppb: Double
    let totalBeats: Double

    var body: some View {
        let bpb = Double(studio.project.beatsPerBar)
        ZStack(alignment: .topLeading) {
            Canvas { ctx, size in
                var beat = 0.0
                while beat <= totalBeats {
                    let isBar = beat.truncatingRemainder(dividingBy: bpb) == 0
                    if isBar || ppb >= 14 {
                        ctx.fill(Path(CGRect(x: beat * ppb, y: 0, width: 1, height: size.height)),
                                 with: .color(isBar ? Theme.line : Theme.line.opacity(0.4)))
                    }
                    beat += 1
                }
            }
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture(count: 2).onEnded { e in
                let start = floor(e.location.x / ppb / bpb) * bpb
                studio.addClip(track: index, start: start, length: bpb * 4)
                model.editorTab = .notes
            })
            .simultaneousGesture(SpatialTapGesture().onEnded { e in
                // A click on empty space selects the track and moves the playhead there (16th grid),
                // so the next Play starts from that point.
                studio.selectedTrackID = track.id
                studio.seek(max(0, (e.location.x / ppb * 4).rounded() / 4))
            })

            ForEach(track.clips) { clip in
                ClipView(clip: clip, track: track, trackIndex: index, ppb: ppb)
            }
        }
        .frame(height: rowHeight)
        .background(Theme.surface.opacity(studio.selectedTrackID == track.id ? 1 : 0.55))
        .overlay(alignment: .bottom) { Hairline() }
        .help("Click to move the playhead; double-click empty space to create a clip")
    }
}

struct ClipView: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var model: AppModel
    let clip: Clip
    let track: Track
    let trackIndex: Int
    let ppb: Double
    @State private var drag: CGSize = .zero
    @State private var resizeStart: Double?

    var body: some View {
        let color = Theme.track(track.colorIndex)
        let selected = studio.selectedClipID == clip.id
        let snappedDX = (drag.width / ppb).rounded() * ppb
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        ZStack(alignment: .topLeading) {
            shape.fill(color.opacity(track.mute ? 0.35 : 1))
            Text(clip.name)
                .font(Theme.label(11))
                .foregroundStyle(.white)
                .lineLimit(1)
                .padding(.horizontal, 8).padding(.top, 5)
            MiniNotes(clip: clip, drums: track.patch.engine == .drums)
                .padding(EdgeInsets(top: 22, leading: 6, bottom: 6, trailing: 6))
            HStack {
                Spacer()
                Rectangle().fill(Color.white.opacity(0.001)).frame(width: 8)
                    .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
                    .gesture(DragGesture(minimumDistance: 1).onChanged { g in
                        if resizeStart == nil { resizeStart = clip.length }
                        let len = max(1, ((resizeStart! * ppb + g.translation.width) / ppb).rounded())
                        try? studio.updateClip(clip.id, coalesce: "resize-\(clip.id)") { $0.length = len }
                    }.onEnded { _ in resizeStart = nil })
            }
        }
        .clipShape(shape)
        .overlay {
            if selected { shape.inset(by: -2.5).stroke(Theme.ink, lineWidth: 1.5) }
        }
        .frame(width: max(clip.length * ppb - 3, 6), height: rowHeight - 12)
        .shadow(color: .black.opacity(drag == .zero ? 0 : 0.18), radius: 8, y: 4)
        .offset(x: clip.start * ppb + 1.5 + snappedDX, y: 6 + drag.height)
        .zIndex(drag == .zero ? 0 : 1)
        .gesture(
            DragGesture(minimumDistance: 3)
                .onChanged { g in drag = g.translation; studio.selectedClipID = clip.id }
                .onEnded { g in
                    let dBeats = (g.translation.width / ppb).rounded()
                    let dRows = Int((g.translation.height / rowHeight).rounded())
                    let dest = max(0, min(studio.project.tracks.count - 1, trackIndex + dRows))
                    drag = .zero
                    try? studio.moveClip(clip.id, start: clip.start + dBeats, toTrack: dest == trackIndex ? nil : dest)
                }
        )
        .simultaneousGesture(TapGesture().onEnded {
            studio.selectedClipID = clip.id
            studio.selectedTrackID = track.id
        })
        .simultaneousGesture(TapGesture(count: 2).onEnded { model.editorTab = .notes })
        .contextMenu {
            Button("Duplicate") { _ = try? studio.duplicateClip(clip.id) }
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
