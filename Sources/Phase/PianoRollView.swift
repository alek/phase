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
            if track.clips[loc.clip].audio != nil {
                AudioClipEditor(clip: track.clips[loc.clip], track: track)
                    .id(id)
            } else {
                PianoRoll(clip: track.clips[loc.clip], track: track)
                    .id(id)
            }
        } else {
            VStack(spacing: 8) {
                Text("No clip selected").font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.ink)
                Text("Select a clip, or double-click an empty lane to create one.").font(Theme.label(12)).foregroundStyle(Theme.ink2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.body)
        }
    }
}

private enum DragMode { case move, resize, create }

struct PianoRoll: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var live: LiveState
    @EnvironmentObject var typing: MusicalTyping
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
            Hairline()
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    HStack(alignment: .top, spacing: 0) {
                        keys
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
            .background(Theme.surface)
        }
    }

    /// Scrolls sideways when the window is too narrow for every control, instead of clipping them.
    private var toolbar: some View {
        GeometryReader { g in
            ScrollView(.horizontal, showsIndicators: false) {
                toolbarRow.frame(minWidth: g.size.width, minHeight: 40, maxHeight: 40)
            }
        }
        .frame(height: 40)
        .background(Theme.body)
    }

    private var toolbarRow: some View {
        HStack(spacing: 14) {
            Text(clip.name).font(Theme.title(13)).foregroundStyle(Theme.ink).lineLimit(1)
            labeled("length") {
                DragNumber(value: clip.length, range: 1...512, step: 1, format: "%.0f beats", font: Theme.value(12)) { v in
                    try? studio.updateClip(clip.id, coalesce: "len-\(clip.id)") { $0.length = v }
                }
            }
            Segmented(items: [1.0, 0.5, 0.25, 0.125, 1.0 / 3, 1.0 / 6], selection: grid, title: { g in
                switch g {
                case 1.0: return "1/4"
                case 0.5: return "1/8"
                case 0.25: return "1/16"
                case 0.125: return "1/32"
                case 1.0 / 3: return "1/8t"
                default: return "1/16t"
                }
            }) { grid = $0 }
            .fixedSize()
            labeled("velocity") {
                BarFader(value: newVelocity, mapping: ValueMapping(min: 0.1, max: 1, log: false), height: 12) { newVelocity = $0 }
                    .frame(width: 70)
            }
            Button {
                try? studio.editNotes(clip: clip.id) { list, _ in
                    for i in list.indices { list[i].start = (list[i].start / grid).rounded() * grid }
                }
            } label: {
                Text("Quantize").font(Theme.label(12)).foregroundStyle(Theme.ink)
                    .padding(.horizontal, 12).frame(height: 24)
                    .background(Capsule().fill(Theme.inset))
            }
            .buttonStyle(.plain)
            .fixedSize()
            if !drums {
                developMenu
                harmonyControls
            }
            Spacer(minLength: 0)
            // The hint gives way first when the window is narrow.
            Text("Click to add, drag to move or resize, click a note to delete")
                .font(Theme.label(11)).foregroundStyle(Theme.ink3)
                .lineLimit(1)
                .layoutPriority(-1)
            BarFader(value: ppb, mapping: ValueMapping(min: 16, max: 240, log: true), defaultValue: 64, height: 12) { ppb = $0 }
                .frame(width: 80)
                .help("Zoom")
        }
        .padding(.horizontal, 14)
    }

    /// Motif development on the whole clip: append a variation, turn it into a pulse, shape dynamics.
    private var developMenu: some View {
        Menu {
            Section("Append a variation of the clip") {
                ForEach([("Repeat", "original"), ("Up a step", "transpose:1"), ("Down a step", "transpose:-1"),
                         ("Inversion", "invert"), ("Retrograde", "retrograde"), ("Retrograde inversion", "retrograde_inversion"),
                         ("Augmentation (twice as slow)", "augment"), ("Diminution (twice as fast)", "diminish"),
                         ("Octave down", "octave:-1"), ("Sequence of first two notes, falling", "fragment:2+sequence:3:-1")], id: \.1) { label, ops in
                    Button(label) { try? studio.appendVariation(clip: clip.id, ops) }
                }
            }
            Section("Pulse") {
                Button("Repeat the figure as 8th-note pulses") { try? studio.pulseClip(clip.id, rate: 0.5) }
                Button("Repeat the figure as 16th-note pulses") { try? studio.pulseClip(clip.id, rate: 0.25, accents: "Xxxxxxxx") }
                Button("Repeat the figure as quarter-note pulses") { try? studio.pulseClip(clip.id, rate: 1, accents: "Xxxx") }
            }
            Section("Dynamics") {
                Button("Crescendo across the clip") { try? studio.rampDynamics(clip: clip.id, from: 0.35, to: 1) }
                Button("Diminuendo across the clip") { try? studio.rampDynamics(clip: clip.id, from: 1, to: 0.35) }
            }
        } label: {
            Text("Develop").font(Theme.label(12)).foregroundStyle(Theme.ink)
                .padding(.horizontal, 12).frame(height: 24)
                .background(Capsule().fill(Theme.inset))
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("Develop the clip as a motif: append variations (diatonic in the track's key), make it a pulse, shape its dynamics")
    }

    /// Key regions of this clip in song beats, while the track is locked to its key.
    private var lockedRegions: [(start: Double, end: Double, scale: HarmonicSpace.Scale?)] {
        guard track.scaleLock == true, !drums else { return [] }
        return studio.project.keyRegions(from: clip.start, to: clip.end, track: track)
    }

    /// Key lock (entered notes snap into the key at that point of the song, following section key
    /// changes), and harmonizing: write a harmony track for this one, or rewrite this harmony.
    private var harmonyControls: some View {
        let locked = track.scaleLock == true
        let regions = studio.project.keyRegions(from: clip.start, to: clip.end, track: track)
        let keyText = regions.compactMap { $0.scale?.spelledName }.reduce(into: [String]()) { if $0.last != $1 { $0.append($1) } }.joined(separator: " → ")
        let melody = track.harmonyOf.flatMap { id in studio.project.tracks.first { $0.id == id } }
        return HStack(spacing: 8) {
            Button {
                if let i = studio.project.trackIndex(id: track.id) { studio.updateTrack(i) { $0.scaleLock = locked ? nil : true } }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: locked ? "lock.fill" : "lock.open").font(.system(size: 10, weight: .semibold))
                    Text(locked ? (keyText.isEmpty ? "key lock" : keyText) : "key lock").lineLimit(1)
                }
                .font(Theme.label(12)).foregroundStyle(locked ? Color.white : Theme.ink)
                .padding(.horizontal, 12).frame(height: 24)
                .background(Capsule().fill(locked ? Theme.accent : Theme.inset))
            }
            .buttonStyle(.plain).fixedSize()
            .disabled(regions.allSatisfy { $0.scale == nil })
            .help(regions.allSatisfy { $0.scale == nil }
                  ? "Give the track or the song's sections a key to lock notes to it"
                  : "Only notes in the key (\(keyText)) can be entered; it follows the sections' key changes")
            Menu {
                if let melody, let mi = studio.project.trackIndex(id: melody.id), let ti = studio.project.trackIndex(id: track.id) {
                    Section("Rewrite as a harmony of \(melody.name)") {
                        ForEach(Harmonizer.Style.allCases, id: \.self) { st in
                            Button(st.title) { try? studio.harmonize(melody: mi, style: st, into: ti) }
                        }
                    }
                }
                Section("New harmony track for \(track.name)") {
                    ForEach(Harmonizer.Style.allCases, id: \.self) { st in
                        Button(st.title) {
                            if let i = studio.project.trackIndex(id: track.id) { _ = try? studio.harmonize(melody: i, style: st) }
                        }
                    }
                }
                if !locked, let i = studio.project.trackIndex(id: track.id) {
                    Divider()
                    Button("Move Notes into Key") { studio.updateTrack(i) { $0.scaleLock = true }; studio.snapToKey(track: i) }
                }
            } label: {
                Text(melody != nil ? "Harmony of \(melody!.name)" : "Harmonize").font(Theme.label(12)).foregroundStyle(Theme.ink)
                    .padding(.horizontal, 12).frame(height: 24)
                    .background(Capsule().fill(Theme.inset))
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("Write a harmony part (thirds, sixths, chords, counter-melody) in the key of each section")
        }
    }

    private func labeled<C: View>(_ label: String, @ViewBuilder _ c: () -> C) -> some View {
        HStack(spacing: 6) {
            Text(label).font(Theme.label(11)).foregroundStyle(Theme.ink3).fixedSize()
            c()
        }
    }

    private var keys: some View {
        let held = live.heldPitches[track.id] ?? []
        let color = Theme.track(track.colorIndex)
        return Canvas { ctx, size in
            for p in bottomPitch...topPitch {
                let y = CGFloat(topPitch - p) * rowH
                let black = [1, 3, 6, 8, 10].contains(p % 12)
                let r = CGRect(x: 0, y: y, width: size.width, height: rowH)
                ctx.fill(Path(r), with: .color(held.contains(p) ? color : (black ? Theme.ink.opacity(0.82) : Theme.surface)))
                if let k = typing.letter(for: p, drums: drums), rowH >= 9 {
                    ctx.draw(Text(k).font(.system(size: min(9, rowH - 3), weight: .semibold)).foregroundColor(black ? Theme.onInk.opacity(0.7) : Theme.ink3),
                             at: CGPoint(x: 8, y: y + rowH / 2), anchor: .leading)
                }
                ctx.fill(Path(CGRect(x: 0, y: y + rowH - 0.5, width: size.width, height: 0.5)), with: .color(Theme.line))
                let label: String? = drums ? MusicTheory.drumDisplayNames[p] : (p % 12 == 0 ? MusicTheory.noteName(p) : nil)
                if let label, rowH >= 9 {
                    ctx.draw(Text(label).font(Theme.label(min(10, rowH - 2))).foregroundColor(black ? Theme.onInk : Theme.ink2),
                             at: CGPoint(x: size.width - 4, y: y + rowH / 2), anchor: .trailing)
                }
            }
        }
        .frame(width: keyWidth, height: CGFloat(topPitch - bottomPitch + 1) * rowH)
        .overlay(alignment: .trailing) { Hairline(vertical: true) }
        .onClicks(single: { loc in
            let pitch = topPitch - Int(loc.y / rowH)
            studio.audition(track: track.id, notes: [(0, pitch, 0.8, 0.4)])
        })
    }

    private func gridCanvas(color: Color) -> some View {
        let meter = studio.project.meterMap
        let bars = Set(meter.bars(from: clip.start, to: clip.end).map { (($0.beat - clip.start) * 1000).rounded() })
        let regions = lockedRegions
        return Canvas { ctx, size in
            for p in bottomPitch...topPitch {
                let y = CGFloat(topPitch - p) * rowH
                if [1, 3, 6, 8, 10].contains(p % 12) {
                    ctx.fill(Path(CGRect(x: 0, y: y, width: size.width, height: rowH)), with: .color(Theme.inset.opacity(0.55)))
                }
                if p % 12 == 0 {
                    ctx.fill(Path(CGRect(x: 0, y: y + rowH - 0.5, width: size.width, height: 0.5)), with: .color(Theme.line))
                }
            }
            // Key lock: rows outside the key at that point are greyed; the tonic row is tinted.
            for r in regions {
                guard let sc = r.scale else { continue }
                let x0 = (r.start - clip.start) * ppb, w = (r.end - r.start) * ppb
                for p in bottomPitch...topPitch {
                    let y = CGFloat(topPitch - p) * rowH
                    if !Harmonizer.inKey(p, sc) {
                        ctx.fill(Path(CGRect(x: x0, y: y, width: w, height: rowH)), with: .color(Theme.ink.opacity(0.13)))
                    } else if (p - sc.root) % 12 == 0 {
                        ctx.fill(Path(CGRect(x: x0, y: y, width: w, height: rowH)), with: .color(Theme.accent.opacity(0.08)))
                    }
                }
                if r.start > clip.start {
                    ctx.fill(Path(CGRect(x: x0 - 1, y: 0, width: 2, height: size.height)), with: .color(Theme.accent.opacity(0.5)))
                }
            }
            var t = 0.0
            while t <= clip.length + 1e-9 {
                let x = t * ppb
                let isBar = bars.contains((t * 1000).rounded())
                let isBeat = abs(t - t.rounded()) < 1e-6
                if isBar || isBeat || grid * ppb >= 10 {
                    ctx.fill(Path(CGRect(x: x, y: 0, width: 1, height: size.height)),
                             with: .color(isBar ? Theme.ink3.opacity(0.6) : (isBeat ? Theme.line : Theme.line.opacity(0.45))))
                }
                t += grid
            }
            for n in clip.notes {
                let r = CGRect(x: n.start * ppb + 0.5, y: CGFloat(topPitch - n.pitch) * rowH + 1,
                               width: max(n.duration * ppb - 1, 3), height: rowH - 2)
                let path = Path(roundedRect: r, cornerRadius: 3, style: .continuous)
                ctx.fill(path, with: .color(color.opacity(0.4 + 0.6 * n.velocity)))
            }
            if clip.length * ppb < size.width {
                ctx.fill(Path(CGRect(x: clip.length * ppb, y: 0, width: size.width, height: size.height)), with: .color(Theme.body.opacity(0.7)))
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
                        let start = max(0, floor(g.startLocation.x / ppb / grid) * grid)
                        guard start < clip.length else { return }
                        // A key-locked track takes the nearest note in key.
                        let pitch = studio.project.constrain(topPitch - Int(g.startLocation.y / rowH), at: clip.start + start, track: track)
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
                    let raw = max(bottomPitch, min(topPitch, origin.pitch - Int((g.translation.height / rowH).rounded())))
                    let newPitch = raw == origin.pitch ? raw : studio.project.constrain(raw, at: clip.start + n.start, track: track)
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
            Rectangle().fill(Theme.accent).frame(width: 1.5, height: height)
                .offset(x: local * ppb)
                .allowsHitTesting(false)
        }
    }
}
