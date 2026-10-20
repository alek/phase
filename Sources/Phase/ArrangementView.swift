import PhaseCore
import SwiftUI

private let rowHeight: CGFloat = 62
private let rulerHeight: CGFloat = 26
private let headerWidth: CGFloat = 250

struct ArrangementView: View {
    @EnvironmentObject var studio: Studio
    @AppStorage("arrangeZoom") private var ppb: Double = 22

    var body: some View {
        let p = studio.project
        let bpb = Double(p.beatsPerBar)
        let totalBeats = ceil(max(64, p.songEnd + bpb * 4, p.loopEnd + bpb * 2) / bpb) * bpb

        VStack(spacing: 0) {
            HStack(spacing: 10) {
                AddTrackMenu()
                Spacer()
                Image(systemName: "minus.magnifyingglass").foregroundStyle(Theme.dim).font(.system(size: 11))
                Slider(value: $ppb, in: 8...80).frame(width: 110).controlSize(.mini)
                Image(systemName: "plus.magnifyingglass").foregroundStyle(Theme.dim).font(.system(size: 11))
            }
            .padding(.horizontal, 10).frame(height: 30)
            Rectangle().fill(Theme.line).frame(height: 1)

            if p.tracks.isEmpty {
                EmptyArrangement()
            } else {
                ScrollView(.vertical) {
                    HStack(alignment: .top, spacing: 0) {
                        VStack(spacing: 0) {
                            Color.clear.frame(height: rulerHeight)
                            ForEach(Array(p.tracks.enumerated()), id: \.element.id) { i, t in
                                TrackHeader(track: t, index: i)
                            }
                        }
                        .frame(width: headerWidth)
                        .background(Theme.panel)
                        Rectangle().fill(Theme.line).frame(width: 1)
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
                .background(Theme.well)
            }
        }
        .background(Theme.panel)
    }
}

struct EmptyArrangement: View {
    @EnvironmentObject var studio: Studio
    var body: some View {
        VStack(spacing: 10) {
            Text("No tracks yet").font(Theme.heading(18)).foregroundStyle(Theme.text)
            Text("Add a track, or ask your agent to start a song.").font(.system(size: 12)).foregroundStyle(Theme.dim)
            HStack {
                ForEach(["808 Kit", "Fat Bass", "Warm Pad", "FM E-Piano"], id: \.self) { name in
                    Button(name) { _ = try? studio.addTrack(preset: name) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.well)
    }
}

struct AddTrackMenu: View {
    @EnvironmentObject var studio: Studio
    var body: some View {
        Menu {
            let groups = Dictionary(grouping: Presets.all, by: \.category).sorted { $0.key < $1.key }
            ForEach(groups, id: \.key) { cat, list in
                Section(cat) {
                    ForEach(list, id: \.name) { pr in
                        Button("\(pr.name)  ·  \(pr.patch.engine.label)") { _ = try? studio.addTrack(preset: pr.name) }
                    }
                }
            }
        } label: {
            Label("Add track", systemImage: "plus").font(Theme.heading(12)).foregroundStyle(Theme.text)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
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
    @FocusState private var nameFocused: Bool

    var body: some View {
        let selected = studio.selectedTrackID == track.id
        HStack(spacing: 0) {
            Rectangle().fill(Theme.track(track.colorIndex)).frame(width: 4)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    if editing {
                        TextField("", text: $name)
                            .textFieldStyle(.plain)
                            .font(Theme.heading(14))
                            .foregroundStyle(Theme.text)
                            .focused($nameFocused)
                            .onSubmit { commitName() }
                            .onChange(of: nameFocused) { _, f in if !f { commitName() } }
                    } else {
                        Text(track.name)
                            .font(Theme.heading(14))
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .onTapGesture(count: 2) { name = track.name; editing = true; nameFocused = true }
                            .help("Double-click to rename")
                    }
                    Text(track.patch.engine.label).font(Theme.legend(10)).foregroundStyle(Theme.dim)
                    LatchButton(title: "M", on: track.mute, onColor: Theme.dim) { studio.updateTrack(index) { $0.mute.toggle() } }
                        .help("Mute")
                    LatchButton(title: "S", on: track.solo) { studio.updateTrack(index) { $0.solo.toggle() } }
                        .help("Solo")
                }
                HStack(spacing: 8) {
                    Slider(value: Binding(get: { track.volumeDb },
                                          set: { v in studio.updateTrack(index, coalesce: "vol-\(track.id)") { $0.volumeDb = v } }),
                           in: -48...6)
                        .controlSize(.mini)
                        .help(String(format: "Volume %+.1f dB", track.volumeDb))
                    Text(String(format: "%+.0f", track.volumeDb)).font(Theme.readout(9)).foregroundStyle(Theme.dim).frame(width: 24)
                    Knob(label: "", value: track.pan, mapping: ValueMapping(min: -1, max: 1, log: false), defaultValue: 0,
                         color: Theme.track(track.colorIndex), size: 22, showsLabel: false) { v in
                        studio.updateTrack(index, coalesce: "pan-\(track.id)") { $0.pan = v }
                    }
                    .help(String(format: "Pan %.2f", track.pan))
                }
                LevelMeter(level: live.trackLevels[track.id] ?? 0).frame(height: 3)
            }
            .padding(.horizontal, 8)
        }
        .frame(height: rowHeight)
        .background(selected ? Theme.raised : Theme.panel)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 0.5) }
        .contentShape(Rectangle())
        .onTapGesture { studio.selectedTrackID = track.id }
        .contextMenu {
            Button("Duplicate Track") { _ = studio.duplicateTrack(index) }
            Button("Move Up") { studio.moveTrack(from: index, to: index - 1) }.disabled(index == 0)
            Button("Move Down") { studio.moveTrack(from: index, to: index + 1) }.disabled(index == studio.project.tracks.count - 1)
            Menu("Color") {
                ForEach(0..<8, id: \.self) { c in Button("Color \(c + 1)") { studio.updateTrack(index) { $0.colorIndex = c } } }
            }
            Divider()
            Button("Delete Track", role: .destructive) { studio.removeTrack(index) }
        }
    }
}

extension TrackHeader {
    fileprivate func commitName() {
        guard editing else { return }
        editing = false
        let n = name.trimmingCharacters(in: .whitespaces)
        if !n.isEmpty && n != track.name { studio.updateTrack(index) { $0.name = n } }
    }
}

// MARK: - Ruler

struct Ruler: View {
    @EnvironmentObject var studio: Studio
    let ppb: Double
    let totalBeats: Double
    @State private var dragStartBeat: Double?

    var body: some View {
        let p = studio.project
        let bpb = Double(p.beatsPerBar)
        Canvas { ctx, size in
            if p.loopEnabled || p.loopEnd > p.loopStart {
                let r = CGRect(x: p.loopStart * ppb, y: 0, width: (p.loopEnd - p.loopStart) * ppb, height: size.height)
                ctx.fill(Path(r), with: .color(Theme.phosphor.opacity(p.loopEnabled ? 0.16 : 0.05)))
                ctx.fill(Path(CGRect(x: r.minX, y: size.height - 3, width: r.width, height: 3)),
                         with: .color(Theme.phosphor.opacity(p.loopEnabled ? 0.8 : 0.25)))
            }
            let barStep = ppb * bpb < 30 ? 4.0 : (ppb * bpb < 60 ? 2.0 : 1.0)
            var bar = 0.0
            while bar * bpb <= totalBeats {
                let x = bar * bpb * ppb
                var line = Path()
                line.move(to: CGPoint(x: x, y: 10)); line.addLine(to: CGPoint(x: x, y: size.height))
                ctx.stroke(line, with: .color(Theme.faint), lineWidth: 0.5)
                if bar.truncatingRemainder(dividingBy: barStep) == 0 {
                    ctx.draw(Text("\(Int(bar) + 1)").font(Theme.readout(9)).foregroundColor(Theme.dim),
                             at: CGPoint(x: x + 4, y: 9), anchor: .leading)
                }
                bar += 1
            }
        }
        .frame(height: rulerHeight)
        .background(Theme.panel)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 0.5) }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { g in
                    let snap = { (x: Double) in max(0, (x / ppb / bpb).rounded() * bpb) }
                    if abs(g.translation.width) > 4 {
                        let a = snap(g.startLocation.x), b = snap(g.location.x)
                        if a != b {
                            studio.mutate(coalesce: "loopdrag") { p in
                                p.loopStart = min(a, b); p.loopEnd = max(a, b); p.loopEnabled = true
                            }
                        }
                    }
                }
                .onEnded { g in
                    if abs(g.translation.width) <= 4 {
                        studio.seek(max(0, (g.location.x / ppb * 4).rounded() / 4))
                    }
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
        Rectangle()
            .fill(Theme.phosphor)
            .frame(width: 1.5, height: height)
            .shadow(color: Theme.phosphor.opacity(0.6), radius: 3)
            .offset(x: live.beat * ppb)
            .allowsHitTesting(false)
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
                    let x = beat * ppb
                    let isBar = beat.truncatingRemainder(dividingBy: bpb) == 0
                    if isBar || ppb >= 14 {
                        var l = Path()
                        l.move(to: CGPoint(x: x, y: 0)); l.addLine(to: CGPoint(x: x, y: size.height))
                        ctx.stroke(l, with: .color(isBar ? Theme.line : Theme.line.opacity(0.35)), lineWidth: isBar ? 0.75 : 0.5)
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
            .simultaneousGesture(TapGesture().onEnded { studio.selectedTrackID = track.id })

            ForEach(track.clips) { clip in
                ClipView(clip: clip, track: track, trackIndex: index, ppb: ppb)
            }
        }
        .frame(height: rowHeight)
        .background(studio.selectedTrackID == track.id ? Theme.panel.opacity(0.55) : Color.clear)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 0.5) }
        .help("Double-click empty space to create a clip")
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
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 4)
                .fill(color.opacity(selected ? 0.42 : 0.26))
            RoundedRectangle(cornerRadius: 4)
                .stroke(selected ? Theme.text : color.opacity(0.8), lineWidth: selected ? 1.5 : 1)
            Text(clip.name)
                .font(Theme.legend(11))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .padding(.horizontal, 5).padding(.top, 2)
            MiniNotes(clip: clip, color: color, drums: track.patch.engine == .drums)
                .padding(EdgeInsets(top: 17, leading: 3, bottom: 4, trailing: 3))
            HStack {
                Spacer()
                Rectangle().fill(Color.white.opacity(0.001)).frame(width: 7)
                    .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
                    .gesture(DragGesture(minimumDistance: 1).onChanged { g in
                        if resizeStart == nil { resizeStart = clip.length }
                        let len = max(0.25, ((resizeStart! * ppb + g.translation.width) / ppb).rounded())
                        try? studio.updateClip(clip.id, coalesce: "resize-\(clip.id)") { $0.length = max(1, len) }
                    }.onEnded { _ in resizeStart = nil })
            }
        }
        .frame(width: max(clip.length * ppb - 2, 6), height: rowHeight - 8)
        .offset(x: clip.start * ppb + 1 + snappedDX, y: 4 + drag.height)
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
    let color: Color
    let drums: Bool

    var body: some View {
        Canvas { ctx, size in
            guard !clip.notes.isEmpty, clip.length > 0 else { return }
            let lo = clip.notes.map(\.pitch).min()!, hi = clip.notes.map(\.pitch).max()!
            let span = Double(max(hi - lo, drums ? 1 : 11))
            for n in clip.notes where n.start < clip.length {
                let x = n.start / clip.length * size.width
                let w = max(1.5, min(n.duration, clip.length - n.start) / clip.length * size.width)
                let y = (1 - Double(n.pitch - lo) / span) * (size.height - 2)
                ctx.fill(Path(CGRect(x: x, y: y, width: w, height: 2)), with: .color(color.opacity(0.4 + 0.6 * n.velocity)))
            }
        }
    }
}
