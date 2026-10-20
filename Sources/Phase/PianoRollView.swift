import PhaseCore
import SwiftUI

private let keyWidth: CGFloat = 64
private let topPitch = 108
private let bottomPitch = 21

struct PianoRollView: View {
    @EnvironmentObject var studio: Studio

    var body: some View {
        if let id = studio.selectedClipID, let loc = studio.project.clipLocation(id: id) {
            let track = studio.project.tracks[loc.track]
            PianoRoll(clip: track.clips[loc.clip], track: track)
                .id(id)
        } else {
            VStack(spacing: 8) {
                Text("Select a clip to edit its notes").font(Theme.heading(16)).foregroundStyle(Theme.text)
                Text("Double-click an empty lane in the arrangement to create one.").font(.system(size: 12)).foregroundStyle(Theme.dim)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.well)
        }
    }
}

private enum DragMode { case move, resize, create }

struct PianoRoll: View {
    @EnvironmentObject var studio: Studio
    let clip: Clip
    let track: Track

    @AppStorage("rollZoom") private var ppb: Double = 64
    @AppStorage("rollRowHeight") private var rowH: Double = 13
    @AppStorage("rollGrid") private var grid: Double = 0.25
    @State private var newVelocity = 0.8
    @State private var mode: DragMode?
    @State private var base: [Note] = []
    @State private var editIndex = 0
    @State private var origin = Note(pitch: 60, start: 0, duration: 0.25)
    @State private var lastLength = 0.25

    private var drums: Bool { track.patch.engine == .drums }

    var body: some View {
        let color = Theme.track(track.colorIndex)
        VStack(spacing: 0) {
            toolbar
            Rectangle().fill(Theme.line).frame(height: 1)
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    HStack(alignment: .top, spacing: 0) {
                        keys
                        Rectangle().fill(Theme.line).frame(width: 1)
                        ScrollView(.horizontal) {
                            ZStack(alignment: .topLeading) {
                                gridCanvas(color: color)
                                    .gesture(editGesture)
                                ClipPlayhead(clipStart: clip.start, clipLength: clip.length, ppb: ppb,
                                             height: CGFloat(topPitch - bottomPitch + 1) * rowH)
                            }
                            .frame(width: max(clip.length * ppb, 200), height: CGFloat(topPitch - bottomPitch + 1) * rowH)
                        }
                    }
                    .overlay(alignment: .topLeading) {
                        // Invisible anchors per pitch for initial scrolling.
                        VStack(spacing: 0) {
                            ForEach((bottomPitch...topPitch).reversed(), id: \.self) { p in
                                Color.clear.frame(width: 1, height: rowH).id(p)
                            }
                        }
                        .allowsHitTesting(false)
                    }
                }
                .onAppear {
                    let pitches = clip.notes.map(\.pitch)
                    let center = pitches.isEmpty ? (drums ? 42 : 60) : (pitches.min()! + pitches.max()!) / 2
                    proxy.scrollTo(min(max(center + 6, bottomPitch), topPitch), anchor: .center)
                }
            }
            .background(Theme.well)
        }
    }

    private var toolbar: some View {
        HStack(spacing: 14) {
            Text(clip.name).font(Theme.heading(13)).foregroundStyle(Theme.text)
            HStack(spacing: 4) {
                Text("Length").font(Theme.legend(11)).foregroundStyle(Theme.dim)
                DragNumber(value: clip.length, range: 1...512, step: 1, format: "%.0f", suffix: " beats") { v in
                    try? studio.updateClip(clip.id, coalesce: "len-\(clip.id)") { $0.length = v }
                }
            }
            Picker("Grid", selection: $grid) {
                Text("1/4").tag(1.0); Text("1/8").tag(0.5); Text("1/16").tag(0.25); Text("1/32").tag(0.125)
                Text("1/8T").tag(1.0 / 3); Text("1/16T").tag(1.0 / 6)
            }
            .pickerStyle(.menu).frame(width: 110).controlSize(.small)
            HStack(spacing: 4) {
                Text("Velocity").font(Theme.legend(11)).foregroundStyle(Theme.dim)
                Slider(value: $newVelocity, in: 0.1...1).frame(width: 70).controlSize(.mini)
            }
            Button("Quantize") {
                try? studio.editNotes(clip: clip.id) { list, _ in
                    for i in list.indices { list[i].start = (list[i].start / grid).rounded() * grid }
                }
            }
            .controlSize(.small)
            Spacer()
            Text("Click to add · drag to move · drag the end to resize · click a note to delete")
                .font(.system(size: 11)).foregroundStyle(Theme.faint)
            Slider(value: $ppb, in: 16...240).frame(width: 90).controlSize(.mini)
        }
        .padding(.horizontal, 10).frame(height: 34)
    }

    private var keys: some View {
        Canvas { ctx, size in
            for p in bottomPitch...topPitch {
                let y = CGFloat(topPitch - p) * rowH
                let black = [1, 3, 6, 8, 10].contains(p % 12)
                let r = CGRect(x: 0, y: y, width: size.width, height: rowH)
                ctx.fill(Path(r), with: .color(black ? Color(hex: 0x1A1E24) : Color(hex: 0xD9D4C8)))
                ctx.stroke(Path(CGRect(x: 0, y: y + rowH, width: size.width, height: 0)), with: .color(.black.opacity(0.35)), lineWidth: 0.5)
                let label: String? = drums ? MusicTheory.drumDisplayNames[p] : (p % 12 == 0 ? MusicTheory.noteName(p) : nil)
                if let label, rowH >= 9 {
                    ctx.draw(Text(label).font(Theme.legend(min(10, rowH - 2))).foregroundColor(black ? Theme.dim : Color(hex: 0x3A3F47)),
                             at: CGPoint(x: size.width - 4, y: y + rowH / 2), anchor: .trailing)
                }
            }
        }
        .frame(width: keyWidth, height: CGFloat(topPitch - bottomPitch + 1) * rowH)
        .gesture(SpatialTapGesture().onEnded { e in
            let pitch = topPitch - Int(e.location.y / rowH)
            studio.audition(track: track.id, notes: [(0, pitch, 0.8, 0.4)])
        })
    }

    private func gridCanvas(color: Color) -> some View {
        let bpb = Double(studio.project.beatsPerBar)
        return Canvas { ctx, size in
            for p in bottomPitch...topPitch {
                let y = CGFloat(topPitch - p) * rowH
                if [1, 3, 6, 8, 10].contains(p % 12) {
                    ctx.fill(Path(CGRect(x: 0, y: y, width: size.width, height: rowH)), with: .color(.black.opacity(0.22)))
                }
                if p % 12 == 0 {
                    ctx.fill(Path(CGRect(x: 0, y: y + rowH - 0.5, width: size.width, height: 0.5)), with: .color(Theme.line))
                }
            }
            var t = 0.0
            while t <= clip.length + 1e-9 {
                let x = t * ppb
                let isBar = abs(t.truncatingRemainder(dividingBy: bpb)) < 1e-6
                let isBeat = abs(t - t.rounded()) < 1e-6
                if isBar || isBeat || grid * ppb >= 10 {
                    ctx.fill(Path(CGRect(x: x, y: 0, width: isBar ? 1 : 0.5, height: size.height)),
                             with: .color(isBar ? Theme.faint : (isBeat ? Theme.line : Theme.line.opacity(0.4))))
                }
                t += grid
            }
            for n in clip.notes {
                let r = CGRect(x: n.start * ppb + 0.5, y: CGFloat(topPitch - n.pitch) * rowH + 1,
                               width: max(n.duration * ppb - 1, 3), height: rowH - 2)
                let path = Path(roundedRect: r, cornerRadius: 2.5)
                ctx.fill(path, with: .color(color.opacity(0.35 + 0.65 * n.velocity)))
                ctx.stroke(path, with: .color(.black.opacity(0.45)), lineWidth: 0.75)
            }
            if clip.length * ppb < size.width {
                ctx.fill(Path(CGRect(x: clip.length * ppb, y: 0, width: size.width, height: size.height)), with: .color(.black.opacity(0.35)))
            }
        }
    }

    private func hit(_ loc: CGPoint) -> (Int, Bool)? {
        let pitch = topPitch - Int(loc.y / rowH)
        let beat = loc.x / ppb
        for (i, n) in clip.notes.enumerated().reversed() where n.pitch == pitch && beat >= n.start && beat <= n.start + n.duration {
            let edge = (n.start + n.duration - beat) * ppb < 7
            return (i, edge)
        }
        return nil
    }

    private var editGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { g in
                if mode == nil {
                    base = clip.notes
                    if let (i, edge) = hit(g.startLocation) {
                        editIndex = i
                        origin = base[i]
                        mode = edge ? .resize : .move
                    } else {
                        let pitch = topPitch - Int(g.startLocation.y / rowH)
                        let start = max(0, floor(g.startLocation.x / ppb / grid) * grid)
                        guard start < clip.length else { return }
                        origin = Note(pitch: pitch, start: start, duration: lastLength, velocity: newVelocity)
                        base.append(origin)
                        editIndex = base.count - 1
                        mode = .create
                        studio.audition(track: track.id, notes: [(0, pitch, newVelocity, 0.25)])
                        write(base)
                    }
                    return
                }
                var notes = base
                var n = origin
                switch mode! {
                case .move:
                    n.start = max(0, origin.start + ((g.translation.width / ppb) / grid).rounded() * grid)
                    let newPitch = max(bottomPitch, min(topPitch, origin.pitch - Int((g.translation.height / rowH).rounded())))
                    if newPitch != notes[editIndex].pitch && newPitch != n.pitch {
                        studio.audition(track: track.id, notes: [(0, newPitch, n.velocity, 0.15)])
                    }
                    n.pitch = newPitch
                case .resize, .create:
                    let end = origin.start + origin.duration + g.translation.width / ppb
                    n.duration = max(grid, ((end - origin.start) / grid).rounded() * grid)
                }
                notes[editIndex] = n
                write(notes)
            }
            .onEnded { g in
                defer { mode = nil }
                let moved = abs(g.translation.width) > 2 || abs(g.translation.height) > 2
                if mode == .move && !moved {
                    var notes = base
                    notes.remove(at: editIndex)
                    write(notes)
                } else if mode == .resize || mode == .create, editIndex < base.count {
                    let end = origin.start + origin.duration + g.translation.width / ppb
                    lastLength = max(grid, ((end - origin.start) / grid).rounded() * grid)
                }
            }
    }

    private func write(_ notes: [Note]) {
        try? studio.editNotes(clip: clip.id, coalesce: "roll-\(clip.id)") { list, _ in list = notes }
    }
}

struct ClipPlayhead: View {
    @EnvironmentObject var live: LiveState
    let clipStart: Double
    let clipLength: Double
    let ppb: Double
    let height: CGFloat

    var body: some View {
        let local = live.beat - clipStart
        if local >= 0 && local <= clipLength {
            Rectangle().fill(Theme.phosphor).frame(width: 1.5, height: height)
                .offset(x: local * ppb)
                .allowsHitTesting(false)
        }
    }
}
