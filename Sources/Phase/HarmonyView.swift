import PhaseCore
import SwiftUI

typealias HS = HarmonicSpace

/// State of the harmony explorer: the walk so far (its last step is the center of the map),
/// the neighborhood around it, and the scale lens. Lives on AppModel so it survives tab switches.
@MainActor
final class HarmonyModel: ObservableObject {
    struct Step: Identifiable, Equatable {
        let id = UUID()
        let chord: HS.Chord
        let voicing: [Int]
    }

    @Published private(set) var path: [Step]
    @Published private(set) var neighbors: [HS.Neighbor] = []
    @Published var reach = 2 { didSet { refresh() } }
    @Published var tier: HS.Tier = .sevenths { didSet { refresh() } }
    @Published var lens: HS.Scale?
    @Published var follow = false
    @Published var focus: String?
    @Published var hover: String?
    @Published var message: String?

    enum Mode: String, CaseIterable {
        case keys, map, fretboard
        /// Shows the notes to play over the harmony (keyboard or guitar), not the chord map.
        var showsNotes: Bool { self != .map }
        var title: String { self == .fretboard ? "guitar" : rawValue }
    }
    enum FretLabels: String, CaseIterable { case intervals, notes }
    /// The piano keyboard by default; the chord map and the guitar neck are a click away.
    @Published var mode: Mode = Mode(rawValue: UserDefaults.standard.string(forKey: "harmonyMode") ?? "") ?? .keys {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "harmonyMode") }
    }
    @Published var fretLabels: FretLabels = .intervals
    @Published var showScaleTones = true
    @Published var tunings: [String: Tuning] = [:]
    /// How much each pitch class sounds in the song near the playhead; picks the fretboard's scale.
    @Published private(set) var weights = [Double](repeating: 0, count: 12)
    /// Key of the instrument track: the one written on its About page if it reads as a scale,
    /// else the one its notes fit best. Chords outside it are dimmed on the map.
    @Published private(set) var trackKey: HS.Scale?
    /// The key came from the song section at the playhead, not the track.
    @Published private(set) var keyFromSection = false
    /// Scale of the instrument track's chart mark at the last sync, if the mark names one.
    @Published private(set) var chartScale: HS.Scale?
    /// Track the view last synced to, so a selection the view already handled isn't read twice.
    private(set) var syncedTrackID: String?
    /// Set when Claude put a chord up (set_fretboard), so reopening the tab doesn't replace it.
    var pinned = false

    private var layoutKey = ""
    private var layoutCache: [String: CGPoint] = [:]

    init() {
        let c = HS.chord("C")!
        path = [Step(chord: c, voicing: HS.voice(c, from: nil))]
        refresh()
    }

    var center: HS.Chord { path[path.count - 1].chord }
    var voicing: [Int] { path[path.count - 1].voicing }
    var previous: HS.Chord? { path.count > 1 ? path[path.count - 2].chord : nil }

    /// The neighbor shown in the inspector: hovered, else clicked.
    var inspected: HS.Neighbor? {
        guard let id = hover ?? focus else { return nil }
        return neighbors.first { $0.id == id }
    }

    private func refresh() {
        neighbors = HS.neighbors(of: center, reach: reach, tier: tier)
        if let f = focus, !neighbors.contains(where: { $0.id == f }) { focus = nil }
    }

    // MARK: Walking

    func move(to chord: HS.Chord) {
        guard chord != center else { return }
        path.append(Step(chord: chord, voicing: HS.voice(chord, from: voicing)))
        focus = nil
        hover = nil
        refresh()
    }

    func jump(to index: Int) {
        guard index < path.count - 1 else { return }
        path.removeSubrange((index + 1)...)
        focus = nil
        refresh()
    }

    func clear() {
        path = [path[path.count - 1]]
    }

    /// Recenters on the instrument track's harmony at `beat`: on the map, the chord the track
    /// itself plays there, else the chord the song sounds there, else its key's tonic. On the
    /// keys and the fretboard, the song's chord there as the chord lane names it; when the lane
    /// has none, the other tracks' notes, so it shows what to play over everything else.
    /// Returns false when there is nothing to read.
    @discardableResult
    func syncToSong(_ studio: Studio, beat: Double) -> Bool {
        let track = instrument(studio)?.track
        syncedTrackID = studio.selectedTrackID
        pinned = false
        weights = HS.pitchWeights(in: studio.project, around: beat)
        // A section's key (song form) wins over the track's own.
        let sectionKey = studio.project.sectionKey(at: beat).flatMap(HS.scale)
        keyFromSection = sectionKey != nil
        trackKey = sectionKey ?? track.flatMap { Self.key(of: $0, weights: weights) }
        let own = mode.showsNotes ? track?.id : nil
        let heard = HS.pitches(in: studio.project, at: beat, excluding: own)
        // The track's chart, when Claude wrote one, says what the part plays over, unless the
        // notes have changed since and no longer fit it.
        let mark = track?.chart?.mark(at: beat).flatMap { m in HS.chord(m.chord).map { (m, $0) } }
            .flatMap { HS.agrees($0.1, with: heard) ? $0 : nil }
        chartScale = mark?.0.scale.flatMap(HS.scale)
        let fromTrack = mode == .map ? track.flatMap { HS.chord(of: $0, at: beat, span: 1) } : nil
        // Over the keys and the neck, the song's chord at the playhead, as the chord lane reads it.
        let fromSong = mode.showsNotes ? ChordCache.shared.song(studio.project).span(at: beat).flatMap(HS.chord(of:)) : nil
        guard let chord = mark?.1
                ?? fromTrack
                ?? fromSong
                ?? HS.identify(heard)
                ?? HS.identify(HS.pitches(in: studio.project, at: beat))
                ?? trackKey.flatMap(HS.tonic(of:)) else { return false }
        if chord != center {
            path = [Step(chord: chord, voicing: HS.voice(chord, from: voicing))]
            focus = nil
            refresh()
        }
        return true
    }

    /// Shows `chord` without reading the song.
    func show(_ chord: HS.Chord) {
        if chord != center {
            path = [Step(chord: chord, voicing: HS.voice(chord, from: voicing))]
            focus = nil
            refresh()
        }
        pinned = true
    }

    /// The track's key near the playhead. "D dorian → F lydian" or "A minor, then C major"
    /// names several: the one the song's notes around the playhead fit best.
    static func key(of track: Track, weights: [Double]) -> HS.Scale? {
        let named = (track.key ?? "").components(separatedBy: CharacterSet(charactersIn: "→,;/()"))
            .compactMap { HS.scale($0.replacingOccurrences(of: "then ", with: "").trimmingCharacters(in: .whitespaces)) }
        func fit(_ s: HS.Scale) -> Double { (0..<12).reduce(0.0) { $0 + (s.mask & (1 << $1) != 0 ? weights[$1] : -1.5 * weights[$1]) } }
        if let first = named.first, named.count > 1 { return named.dropFirst().reduce(first) { fit($1) > fit($0) + 1e-9 ? $1 : $0 } }
        return named.first ?? HS.keys(of: track, limit: 1).first?.scale
    }

    /// Scale that tints and dims the map: the chosen lens, else the track's key.
    var keyLens: HS.Scale? { lens ?? trackKey }

    /// The key note names are spelled in: the fretboard's scale on the keys and the neck, the
    /// map's key on the map.
    var spellingKey: HS.Scale? { mode.showsNotes ? fretScale : keyLens }
    func label(_ chord: HS.Chord) -> String { chord.symbol(in: spellingKey) }

    // MARK: Fretboard

    /// The scale the fretboard shows: the chosen lens, else the track's key when it holds the
    /// chord, else the one that best fits the song.
    var fretScale: HS.Scale? {
        lens ?? (chartScale.map { $0.contains(center) } == true ? chartScale
                 : trackKey.map { $0.contains(center) } == true ? trackKey : songScale)
    }
    var songScale: HS.Scale? { HS.bestScale(for: center, weights: weights) }

    func tuning(for track: Track) -> Tuning { tunings[track.id] ?? Tuning.suggested(for: track) }

    func setMode(_ m: Mode, studio: Studio) {
        mode = m
        hover = nil
        // Read the song unless a walk on the map is in progress.
        if m.showsNotes {
            if path.count == 1 { syncToSong(studio, beat: studio.live.beat) } else { weights = HS.pitchWeights(in: studio.project, around: studio.live.beat) }
        }
    }

    func play(pitch: Int, studio: Studio) {
        guard let t = instrument(studio)?.track else { return }
        studio.audition(track: t.id, notes: [(0, pitch, 0.8, 0.6)])
    }

    // MARK: Sound

    /// The track that plays auditions: the selected track unless it is a drum kit, else the first pitched track.
    func instrument(_ studio: Studio) -> (index: Int, track: Track)? {
        let pitched = { (t: Track) in t.patch.engine != .drums && !t.isAudio }
        if let i = studio.selectedTrackIndex, pitched(studio.project.tracks[i]) { return (i, studio.project.tracks[i]) }
        return studio.project.tracks.enumerated().first { pitched($0.element) }.map { ($0.offset, $0.element) }
    }

    func voicing(for chord: HS.Chord) -> [Int] { chord == center ? voicing : HS.voice(chord, from: voicing) }

    func play(_ chord: HS.Chord, studio: Studio) {
        guard let t = instrument(studio)?.track else { return say("Add a pitched track to hear chords.") }
        let notes = voicing(for: chord).enumerated().map { (Double($0.offset) * 0.012, $0.element, 0.72, 1.4) }
        studio.audition(track: t.id, notes: notes)
    }

    func play(_ scale: HS.Scale, studio: Studio) {
        guard let t = instrument(studio)?.track else { return say("Add a pitched track to hear scales.") }
        let base = 60 + scale.root - (scale.root > 6 ? 12 : 0)
        let pitches = scale.type.intervals.map { base + $0 } + [base + 12]
        let step = min(0.18, 30 / studio.project.tempo)
        studio.audition(track: t.id, notes: pitches.enumerated().map { (Double($0.offset) * step, $0.element, 0.7, step * 0.95) })
    }

    func playPath(studio: Studio) {
        guard let t = instrument(studio)?.track else { return say("Add a pitched track to hear the path.") }
        let dur = 2 * 60 / studio.project.tempo
        var notes: [(offset: Double, pitch: Int, velocity: Double, duration: Double)] = []
        for (k, s) in path.enumerated() {
            for p in s.voicing { notes.append((Double(k) * dur, p, 0.7, dur * 0.95)) }
        }
        studio.audition(track: t.id, notes: notes)
    }

    /// Writes the path as block chords, one bar each, into a new clip on the instrument track.
    func writePath(studio: Studio) {
        guard let (index, track) = instrument(studio) else { return say("Add a pitched track first.") }
        let bar = Double(studio.project.beatsPerBar)
        let notes = path.enumerated().flatMap { k, s in s.voicing.map { Note(pitch: $0, start: Double(k) * bar, duration: bar, velocity: 0.7) } }
        studio.addClip(track: index, length: Double(path.count) * bar, name: path.map { label($0.chord) }.joined(separator: " "), notes: notes)
        say("Wrote \(path.count) chords to \(track.name).")
    }

    private func say(_ text: String) {
        message = text
        Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if message == text { message = nil }
        }
    }

    // MARK: Layout

    /// The map is an ellipse filling the pane: `t` runs from 0 at the center to 1 at the outer ring.
    struct Frame {
        let center: CGPoint
        let rx: CGFloat
        let ry: CGFloat

        func point(_ angle: Double, _ t: CGFloat, pad: CGFloat = 0) -> CGPoint {
            CGPoint(x: center.x + (rx * t + pad) * cos(angle), y: center.y + (ry * t + pad) * sin(angle))
        }
    }

    func frame(_ size: CGSize) -> Frame {
        Frame(center: CGPoint(x: size.width / 2, y: size.height / 2), rx: max(80, size.width / 2 - 44), ry: max(60, size.height / 2 - 30))
    }

    /// Angle of a root on the circle of fifths, with the center's root at twelve o'clock.
    func angle(ofRoot root: Int) -> Double { Double(HS.fifths(root - center.root)) / 12 * 2 * .pi - .pi / 2 }

    static func labelSize(_ chord: HS.Chord, center: Bool, distance: Int = 1) -> CGSize {
        if center { return CGSize(width: CGFloat(chord.symbol.count) * 12 + 40, height: 44) }
        return distance <= 1 ? CGSize(width: CGFloat(chord.symbol.count) * 7.6 + 20, height: 24)
                             : CGSize(width: CGFloat(chord.symbol.count) * 6.6 + 14, height: 20)
    }

    /// Node positions: radius is voice-leading distance, angle is the root on the circle of
    /// fifths, then a short relaxation pulls overlapping labels apart.
    func positions(in size: CGSize) -> [String: CGPoint] {
        let key = "\(center.id)|\(reach)|\(tier)|\(Int(size.width))x\(Int(size.height))"
        if key == layoutKey { return layoutCache }
        let f = frame(size)
        var groups: [String: [HS.Neighbor]] = [:]
        for n in neighbors { groups["\(n.chord.root)-\(n.distance)", default: []].append(n) }
        var ids: [String] = [center.id], targets: [CGPoint] = [f.center], sizes: [CGSize] = [Self.labelSize(center, center: true)]
        for (_, g) in groups {
            for (k, n) in g.enumerated() {
                let t = CGFloat(n.distance) / CGFloat(reach)
                let spread = min(.pi / 6 * 0.8, 46 / max(min(f.rx, f.ry) * t, 1))
                let a = angle(ofRoot: n.chord.root) + (Double(k) - Double(g.count - 1) / 2) * spread / Double(max(g.count - 1, 1))
                ids.append(n.id)
                targets.append(f.point(a, t))
                sizes.append(Self.labelSize(n.chord, center: false, distance: n.distance))
            }
        }
        var pts = targets
        for _ in 0..<80 {
            for i in 0..<pts.count {
                for j in (i + 1)..<pts.count {
                    let dx = pts[j].x - pts[i].x, dy = pts[j].y - pts[i].y
                    let ox = (sizes[i].width + sizes[j].width) / 2 + 4 - abs(dx)
                    let oy = (sizes[i].height + sizes[j].height) / 2 + 3 - abs(dy)
                    guard ox > 0, oy > 0 else { continue }
                    // Separate along the axis of least overlap; the center node never moves.
                    let wi: CGFloat = i == 0 ? 0 : 0.5, wj: CGFloat = i == 0 ? 1 : 0.5
                    // Labels pinned against the top or bottom edge can only make room sideways.
                    let pinned = [pts[i], pts[j]].enumerated().contains { k, p in
                        let h = sizes[k == 0 ? i : j].height / 2 + 6
                        return p.y <= h || p.y >= size.height - h
                    }
                    if pinned || ox / sizes[i].width < oy / sizes[i].height {
                        let s: CGFloat = dx >= 0 ? 1 : -1
                        pts[i].x -= s * ox * wi; pts[j].x += s * ox * wj
                    } else {
                        let s: CGFloat = dy >= 0 ? 1 : -1
                        pts[i].y -= s * oy * wi; pts[j].y += s * oy * wj
                    }
                }
            }
            for i in 1..<pts.count {
                pts[i].x += (targets[i].x - pts[i].x) * 0.04
                pts[i].y += (targets[i].y - pts[i].y) * 0.04
                pts[i].x = min(max(pts[i].x, sizes[i].width / 2 + 4), size.width - sizes[i].width / 2 - 4)
                pts[i].y = min(max(pts[i].y, sizes[i].height / 2 + 4), size.height - sizes[i].height / 2 - 4)
            }
        }
        layoutKey = key
        layoutCache = Dictionary(uniqueKeysWithValues: zip(ids, pts))
        return layoutCache
    }
}

extension HarmonicSpace.Family {
    var color: Color {
        switch self {
        case .major: return Theme.orange
        case .minor: return Theme.blue
        case .dominant: return Theme.green
        case .diminished: return Color(hex: 0x77776F)
        case .suspended: return Color(hex: 0x7C5CFF)
        }
    }
}

private let romanNumerals = ["I", "♭II", "II", "♭III", "III", "IV", "♯IV", "V", "♭VI", "VI", "♭VII", "VII"]

// MARK: - Views

struct HarmonyView: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var space: HarmonyModel

    var body: some View {
        VStack(spacing: 0) {
            HarmonyToolbar()
            Hairline()
            HStack(spacing: 0) {
                Group {
                    switch space.mode {
                    case .map: HarmonyMap()
                    case .fretboard: FretboardView()
                    case .keys: KeysView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.surface)
                Hairline(vertical: true)
                HarmonyInspector()
                    .frame(width: 270)
            }
            if space.mode == .map {
                Hairline()
                PathBar()
            }
        }
        .background(Theme.body)
        .background(FollowDriver())
        // Open on the selected track's harmony, and follow it to other tracks, unless a walk is in progress.
        .onAppear { if space.path.count == 1 && !space.pinned { space.syncToSong(studio, beat: studio.live.beat) } }
        .onValueChange(of: studio.selectedTrackID) { id in
            guard id != space.syncedTrackID else { return }
            withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) { _ = space.syncToSong(studio, beat: studio.live.beat) }
        }
        .onValueChange(of: space.instrument(studio)?.track.key ?? "") { _ in
            if space.path.count == 1 && !space.pinned { space.syncToSong(studio, beat: studio.live.beat) }
        }
        .onValueChange(of: space.instrument(studio)?.track.chart) { _ in
            if space.path.count == 1 && !space.pinned { space.syncToSong(studio, beat: studio.live.beat) }
        }
    }
}

/// Recenters on the song's harmony while playing (and, on the fretboard, when the playhead is
/// moved). Kept separate so playhead ticks re-render only this view, not the map.
private struct FollowDriver: View {
    @EnvironmentObject var live: LiveState
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var space: HarmonyModel

    var body: some View {
        Color.clear.onValueChange(of: live.beat) { beat in
            guard space.follow, live.isPlaying || space.mode.showsNotes else { return }
            withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) { _ = space.syncToSong(studio, beat: beat) }
        }
    }
}

private struct HarmonyToolbar: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var space: HarmonyModel

    // Fretboard controls make the row wider than a narrow window; it scrolls sideways then
    // instead of growing past the pane and pushing the whole editor off to the left.
    var body: some View {
        GeometryReader { g in
            ScrollView(.horizontal, showsIndicators: false) {
                row.padding(.horizontal, 14).frame(minWidth: g.size.width, minHeight: 40, maxHeight: 40)
            }
        }
        .frame(height: 40)
        .background(Theme.body)
    }

    private var row: some View {
        HStack(spacing: 14) {
            Segmented(items: HarmonyModel.Mode.allCases, selection: space.mode, title: { $0.title },
                      help: { $0 == .map ? "Chords reachable from here" : $0 == .keys ? "Notes to play over the harmony, on a piano keyboard"
                                                                      : "Notes to play over the harmony, on a guitar (or bass) neck" }) { m in
                space.setMode(m, studio: studio)
            }
            .fixedSize()
            Button {
                withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) {
                    if !space.syncToSong(studio, beat: studio.live.beat) { space.message = "Nothing pitched is sounding at the playhead." }
                }
            } label: {
                Label("From playhead", systemImage: "scope").font(Theme.label(12)).foregroundStyle(Theme.ink)
                    .padding(.horizontal, 12).frame(height: 24)
                    .background(Capsule().fill(Theme.inset))
            }
            .buttonStyle(.plain).fixedSize()
            .help(space.mode == .map ? "Center the map on the selected track's chord at the playhead"
                                     : "Read the chord at the playhead from the other tracks")
            Button { space.follow.toggle() } label: {
                Label("Follow", systemImage: space.mode.showsNotes ? "music.note" : "waveform.path").font(Theme.label(12))
                    .foregroundStyle(space.follow ? Color.white : Theme.ink)
                    .padding(.horizontal, 12).frame(height: 24)
                    .background(Capsule().fill(space.follow ? Theme.accent : Theme.inset))
            }
            .buttonStyle(.plain).fixedSize()
            .help("Keep up with the song's harmony as it plays")
            if space.mode == .map {
                Segmented(items: HS.Tier.allCases, selection: space.tier, title: { $0 == .sevenths ? "+7ths" : $0.rawValue }) { t in
                    withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) { space.tier = t }
                }
                .fixedSize()
                HStack(spacing: 6) {
                    Text("reach").font(Theme.label(11)).foregroundStyle(Theme.ink3).fixedSize()
                    Segmented(items: [1, 2, 3, 4, 5], selection: space.reach, title: { "\($0)" },
                              help: { "Chords up to \($0) semitone\($0 == 1 ? "" : "s") of voice motion away" }) { r in
                        withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) { space.reach = r }
                    }
                    .fixedSize()
                }
            } else {
                fretControls
            }
            if let lens = space.lens {
                Button { space.lens = nil } label: {
                    HStack(spacing: 5) {
                        Text("in \(lens.name)")
                        Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                    }
                    .font(Theme.label(12)).foregroundStyle(.white)
                    .padding(.horizontal, 10).frame(height: 22)
                    .background(Capsule().fill(Theme.ink))
                }
                .buttonStyle(.plain).fixedSize()
                .help("Clear the scale lens")
            }
            Spacer(minLength: 0)
            Text(space.message ?? (space.mode == .map ? "Click to hear · double-click to move" : "Click a note to hear it"))
                .font(Theme.label(11)).foregroundStyle(space.message == nil ? Theme.ink3 : Theme.ink)
                .lineLimit(1).layoutPriority(-1)
            if let t = space.instrument(studio)?.track {
                HStack(spacing: 5) {
                    Circle().fill(Theme.track(t.colorIndex)).frame(width: 7, height: 7)
                    Text(t.name).font(Theme.label(11)).foregroundStyle(Theme.ink2).lineLimit(1)
                    if let key = space.trackKey {
                        Text(key.name).font(Theme.label(11)).foregroundStyle(Theme.ink).lineLimit(1)
                    }
                }
                .fixedSize()
                .help(space.mode == .map ? "Auditions play on this track" : "Shows what this track can play over the others. Select another track to switch.")
            }
        }
    }

    @ViewBuilder private var fretControls: some View {
        if space.mode == .fretboard, let t = space.instrument(studio)?.track {
            let tuning = space.tuning(for: t)
            Menu {
                ForEach(Tuning.all) { option in
                    Button {
                        space.tunings[t.id] = option
                    } label: {
                        if option == tuning { Label(option.name, systemImage: "checkmark") } else { Text(option.name) }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(tuning.name)
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
                }
                .font(Theme.label(12)).foregroundStyle(Theme.ink)
                .padding(.horizontal, 12).frame(height: 24)
                .background(Capsule().fill(Theme.inset))
            }
            .labelMenuStyle().buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help("Instrument and tuning for \(t.name)")
        }
        Segmented(items: [false, true], selection: space.showScaleTones, title: { $0 ? "+ scale" : "chord" },
                  help: { $0 ? "Chord tones and the scale around them" : "Chord tones only" }) { space.showScaleTones = $0 }
            .fixedSize()
        Segmented(items: HarmonyModel.FretLabels.allCases, selection: space.fretLabels, title: { $0.rawValue }) { space.fretLabels = $0 }
            .fixedSize()
    }
}

private struct HarmonyMap: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var space: HarmonyModel

    var body: some View {
        GeometryReader { geo in
            let pos = space.positions(in: geo.size)
            let frame = space.frame(geo.size)
            let pathIDs = Set(space.path.map(\.chord.id))
            ZStack {
                backdrop(frame: frame, pos: pos)
                    .contentShape(Rectangle())
                    .onTapGesture { space.focus = nil }
                // One ForEach keyed by chord, so a chord glides into the middle when the walk moves to it.
                ForEach([(space.center, 0)] + space.neighbors.map { ($0.chord, $0.distance) }, id: \.0.id) { chord, distance in
                    node(chord, distance: distance, isCenter: chord == space.center, pos: pos, onPath: pathIDs.contains(chord.id))
                }
            }
            .animation(.spring(response: 0.5, dampingFraction: 0.84), value: space.center)
        }
        .clipped()
    }

    private func node(_ chord: HS.Chord, distance: Int, isCenter: Bool, pos: [String: CGPoint], onPath: Bool) -> some View {
        let dimmed = space.keyLens.map { !$0.contains(chord) } ?? false
        let marked = space.focus == chord.id || space.hover == chord.id
        return ChordNode(chord: chord, name: space.label(chord), distance: distance, isCenter: isCenter, dimmed: dimmed, marked: marked, onPath: onPath && !isCenter)
            .onHover { inside in
                if inside { space.hover = isCenter ? nil : chord.id } else if space.hover == chord.id { space.hover = nil }
            }
            .onTapGesture(count: 2) {
                withAnimation(.spring(response: 0.5, dampingFraction: 0.84)) { space.move(to: chord) }
            }
            .simultaneousGesture(TapGesture().onEnded {
                space.play(chord, studio: studio)
                if !isCenter { space.focus = chord.id }
            })
            .overlay(alignment: .top) {
                if isCenter, let key = space.keyLens {
                    Text("\(HS.numeral(of: chord, in: key)) in \(key.spelledName)")
                        .font(Theme.label(11)).foregroundStyle(Theme.ink2).fixedSize()
                        .offset(y: 50)
                        .allowsHitTesting(false)
                }
            }
            .help(isCenter ? "\(space.label(chord)): click to hear" : "\(space.label(chord)): click to hear, double-click to move here")
            .position(pos[chord.id] ?? pos[space.center.id] ?? .zero)
            .zIndex(isCenter ? 2 : (marked ? 1 : 0))
            .transition(.opacity.combined(with: .scale(scale: 0.6)))
    }

    private func backdrop(frame f: HarmonyModel.Frame, pos: [String: CGPoint]) -> some View {
        let center = space.center, reach = space.reach, lens = space.keyLens
        let neighbors = space.neighbors, previous = space.previous
        let marked = space.hover ?? space.focus
        return Canvas { ctx, _ in
            let c = f.center

            // Sectors around the circle of fifths: lens tint, boundaries, root names and degrees.
            for k in 0..<12 {
                let interval = HarmonicSpace.fifths(k) // k steps of a fifth
                let root = (center.root + interval) % 12
                let a = Double(k) / 12 * 2 * .pi - .pi / 2
                if let lens, lens.pitchClasses.contains(root) {
                    var wedge = Path()
                    wedge.move(to: c)
                    for s in 0...8 { wedge.addLine(to: f.point(a - .pi / 12 + Double(s) / 8 * .pi / 6, 1, pad: 8)) }
                    wedge.closeSubpath()
                    ctx.fill(wedge, with: .color(Theme.accent.opacity(0.06)))
                }
                var spoke = Path()
                spoke.move(to: f.point(a + .pi / 12, 0, pad: 30))
                spoke.addLine(to: f.point(a + .pi / 12, 1, pad: 8))
                ctx.stroke(spoke, with: .color(Theme.line.opacity(0.7)), lineWidth: 0.5)
                let home = k == 0
                let label = Text(HS.name(root, in: space.keyLens)).font(.system(size: 12, weight: home ? .bold : .semibold))
                    .foregroundColor(home ? Theme.accent : Theme.ink2)
                    + Text(" " + romanNumerals[interval]).font(.system(size: 9, weight: .medium)).foregroundColor(Theme.ink3)
                ctx.draw(label, at: f.point(a, 1, pad: 18))
            }

            // Rings of equal voice-leading distance.
            for d in 1...reach {
                let t = CGFloat(d) / CGFloat(reach)
                let ring = Path(ellipseIn: CGRect(x: c.x - f.rx * t, y: c.y - f.ry * t, width: 2 * f.rx * t, height: 2 * f.ry * t))
                ctx.stroke(ring, with: .color(Theme.line), style: StrokeStyle(lineWidth: d == reach ? 1 : 0.75, dash: d == reach ? [] : [2, 4]))
                ctx.draw(Text("\(d)").font(Theme.value(9)).foregroundColor(Theme.ink3), at: f.point(.pi / 2 + .pi / 12, t, pad: 7))
            }

            // Neo-Riemannian moves from the center, labeled P / L / R.
            for n in neighbors {
                guard let p = pos[n.id], let tag = n.relations.first(where: { ["P", "L", "R"].contains($0.prefix(1)) && $0.dropFirst().hasPrefix(" ") }) else { continue }
                var line = Path()
                line.move(to: c)
                line.addLine(to: p)
                ctx.stroke(line, with: .color(n.chord.quality.family.color.opacity(0.35)), lineWidth: 1.2)
                let mid = CGPoint(x: (c.x + p.x) / 2, y: (c.y + p.y) / 2)
                ctx.fill(Path(ellipseIn: CGRect(x: mid.x - 7, y: mid.y - 7, width: 14, height: 14)), with: .color(Theme.surface))
                ctx.stroke(Path(ellipseIn: CGRect(x: mid.x - 7, y: mid.y - 7, width: 14, height: 14)), with: .color(Theme.line), lineWidth: 1)
                ctx.draw(Text(String(tag.prefix(1))).font(.system(size: 8, weight: .bold)).foregroundColor(Theme.ink2), at: mid)
            }

            // Where the walk came from.
            if let previous, let p = pos[previous.id] {
                var line = Path()
                line.move(to: p)
                line.addLine(to: c)
                ctx.stroke(line, with: .color(Theme.ink2), style: StrokeStyle(lineWidth: 1.2, dash: [3, 3]))
            }

            // The move under the pointer.
            if let marked, let p = pos[marked], let n = neighbors.first(where: { $0.id == marked }) {
                var line = Path()
                line.move(to: c)
                line.addLine(to: p)
                ctx.stroke(line, with: .color(n.chord.quality.family.color), lineWidth: 2)
            }
        }
    }
}

private struct ChordNode: View {
    let chord: HS.Chord
    let name: String
    let distance: Int
    let isCenter: Bool
    let dimmed: Bool
    let marked: Bool
    let onPath: Bool

    var body: some View {
        let color = chord.quality.family.color
        let size = HarmonyModel.labelSize(chord, center: isCenter, distance: distance)
        Text(name)
            .font(.system(size: isCenter ? 20 : (distance <= 1 ? 13 : 11), weight: .semibold))
            .foregroundStyle(isCenter ? Theme.onInk : (dimmed ? Theme.ink3 : Color.white))
            .lineLimit(1)
            .frame(width: size.width, height: size.height)
            .background(Capsule().fill(isCenter ? Theme.ink : (dimmed ? Theme.surface : color)))
            .overlay(Capsule().stroke(isCenter ? color : color.opacity(dimmed ? 0.5 : 0), lineWidth: isCenter ? 3 : 1))
            .overlay {
                if marked || onPath {
                    Capsule().stroke(Theme.ink, style: StrokeStyle(lineWidth: marked ? 1.5 : 1, dash: marked ? [] : [2, 2])).padding(-3)
                }
            }
            .scaleEffect(marked ? 1.1 : 1)
            .contentShape(Capsule())
    }
}

private struct HarmonyInspector: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var space: HarmonyModel

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 18) {
                chordCard
                scales
            }
            .padding(14)
        }
        .background(Theme.body)
    }

    private var chordCard: some View {
        let n = space.inspected
        let chord = n?.chord ?? space.center
        let voicing = space.voicing(for: chord)
        let names = HS.spelling(for: space.spellingKey)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle().fill(chord.quality.family.color).frame(width: 9, height: 9)
                Text(space.label(chord)).font(.system(size: 22, weight: .semibold)).foregroundStyle(Theme.ink)
                Spacer()
                if let n {
                    Text("\(n.distance) st").font(Theme.value(12)).foregroundStyle(Theme.ink2)
                        .help("Total semitones the voices move")
                } else {
                    Text("here").font(Theme.label(11)).foregroundStyle(Theme.ink3)
                }
            }
            Text(voicing.map { HS.noteName($0, in: space.spellingKey, chord: chord) }.joined(separator: "  "))
                .font(Theme.value(12)).foregroundStyle(Theme.ink2)
            if let key = space.keyLens {
                keyContext(chord, key: key)
            }
            if let n {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(n.motions, id: \.self) { m in
                        HStack(spacing: 6) {
                            Text(names[m.from]).frame(width: 26, alignment: .leading)
                            Image(systemName: "arrow.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.ink3)
                            Text(names[(m.to % 12 + 12) % 12]).frame(width: 26, alignment: .leading)
                            Text(m.delta > 0 ? "+\(m.delta)" : "\(m.delta)").foregroundStyle(Theme.ink3)
                        }
                        .font(Theme.value(12)).foregroundStyle(Theme.ink)
                    }
                    Text(n.commonTones == 1 ? "1 common tone" : "\(n.commonTones) common tones")
                        .font(Theme.label(11)).foregroundStyle(Theme.ink3)
                }
                if !n.relations.isEmpty {
                    FlowStack(spacing: 5, minWidth: 110) {
                        ForEach(n.relations, id: \.self) { r in
                            Text(r).font(Theme.label(11)).foregroundStyle(Theme.ink)
                                .padding(.horizontal, 8).frame(height: 20)
                                .background(Capsule().fill(Theme.inset))
                        }
                    }
                }
            } else {
                Text(space.mode == .map
                     ? "The map shows every chord a few semitones of voice motion away. Distance from the center is how far the voices move; the angle is the root's place on the circle of fifths."
                     : "Land on chord tones; scale tones pass between them. Avoid notes sit a half step above a chord tone and clash if you hold them. Pick a scale below to change it.")
                    .font(Theme.label(11)).foregroundStyle(Theme.ink3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                pill("Play", filled: false) { space.play(chord, studio: studio) }
                if n != nil {
                    pill("Move here", filled: true) {
                        withAnimation(.spring(response: 0.5, dampingFraction: 0.84)) { space.move(to: chord) }
                    }
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.line, lineWidth: 1))
    }

    /// Where the chord sits in the track's key: its numeral, or which keys it leads out to.
    private func keyContext(_ chord: HS.Chord, key: HS.Scale) -> some View {
        let text: String
        if key.contains(chord) {
            text = "\(HS.numeral(of: chord, in: key)) in \(key.spelledName)"
        } else {
            // Nearest keys (fewest changed notes) that do hold it: where moving here points.
            let homes = HS.scales(containing: chord)
                // A dominant on V of a minor key lives in its harmonic minor (G#7 → C# minor).
                .filter { ["major", "minor", "harmonic minor"].contains($0.type.name) }
                .sorted { ($0.mask ^ key.mask).nonzeroBitCount < ($1.mask ^ key.mask).nonzeroBitCount }
                .prefix(2)
                .map { "\(HS.numeral(of: chord, in: $0)) in \($0.spelledName)" }
            text = "Outside \(key.spelledName)" + (homes.isEmpty ? "" : ": " + homes.joined(separator: ", "))
        }
        return Text(text)
            .font(Theme.label(12)).foregroundStyle(key.contains(chord) ? Theme.ink : Theme.orange)
            .fixedSize(horizontal: false, vertical: true)
            .help(key.contains(chord) ? "Stays in the track's key" : "Leaves the track's key: borrowed color, or a pivot into the keys named")
    }

    private var scales: some View {
        let center = space.center
        let list = HarmonicSpace.scales(containing: center)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Scales over \(space.label(center))").font(Theme.title(12)).foregroundStyle(Theme.ink)
                Spacer()
                Text("\(list.count)").font(Theme.value(11)).foregroundStyle(Theme.ink3)
            }
            Text("Click one to hear it and light up the chords it holds.")
                .font(Theme.label(11)).foregroundStyle(Theme.ink3).padding(.bottom, 4)
            ForEach(list) { s in
                let on = space.lens == s
                let fromSong = space.mode.showsNotes && space.lens == nil && space.songScale == s
                Button {
                    space.lens = on ? nil : s
                    if !on { space.play(s, studio: studio) }
                } label: {
                    HStack(spacing: 8) {
                        Text(s.spelledName).font(Theme.label(12)).foregroundStyle(Theme.ink).lineLimit(1)
                        if fromSong { Text("song").font(Theme.label(10)).foregroundStyle(Theme.ink3) }
                        Spacer(minLength: 4)
                        ScaleStrip(scale: s, chord: center)
                    }
                    .padding(.horizontal, 8).frame(height: 26)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(on ? Theme.surface : Color.clear))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(on ? Theme.ink : (fromSong ? Theme.line : Color.clear), lineWidth: 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func pill(_ title: String, filled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(Theme.label(12)).foregroundStyle(filled ? Theme.onInk : Theme.ink)
                .padding(.horizontal, 12).frame(height: 24)
                .background(Capsule().fill(filled ? Theme.ink : Theme.inset))
        }
        .buttonStyle(.plain)
    }
}

/// Twelve semitones from the scale's root: scale tones filled, chord tones in the chord's color.
private struct ScaleStrip: View {
    let scale: HS.Scale
    let chord: HS.Chord

    var body: some View {
        let inScale = Set(scale.pitchClasses), inChord = Set(chord.pitchClasses)
        HStack(spacing: 2) {
            ForEach(0..<12, id: \.self) { i in
                let pc = (scale.root + i) % 12
                Circle()
                    .fill(inChord.contains(pc) ? chord.quality.family.color : (inScale.contains(pc) ? Theme.ink2 : Color.clear))
                    .overlay(Circle().stroke(inScale.contains(pc) ? Color.clear : Theme.line, lineWidth: 1))
                    .frame(width: 5, height: 5)
            }
        }
    }
}

private struct PathBar: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var space: HarmonyModel

    var body: some View {
        HStack(spacing: 12) {
            Text("path").font(Theme.label(11)).foregroundStyle(Theme.ink3)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(space.path.enumerated()), id: \.element.id) { k, step in
                            if k > 0 {
                                let d = HS.neighbor(of: space.path[k - 1].chord, step.chord).distance
                                VStack(spacing: 0) {
                                    Text("\(d)").font(Theme.value(9)).foregroundStyle(Theme.ink3)
                                    Image(systemName: "arrow.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.ink3)
                                }
                            }
                            let last = k == space.path.count - 1
                            Button {
                                withAnimation(.spring(response: 0.5, dampingFraction: 0.84)) { space.jump(to: k) }
                                space.play(step.chord, studio: studio)
                            } label: {
                                Text(space.label(step.chord)).font(Theme.title(12))
                                    .foregroundStyle(last ? Theme.onInk : Theme.ink)
                                    .padding(.horizontal, 10).frame(height: 24)
                                    .background(Capsule().fill(last ? Theme.ink : Theme.surface))
                                    .overlay(Capsule().stroke(step.chord.quality.family.color, lineWidth: last ? 0 : 1.5))
                            }
                            .buttonStyle(.plain)
                            .help(last ? "Current chord" : "Go back to \(space.label(step.chord))")
                            .id(step.id)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .onValueChange(of: space.path.count) { _ in
                    if let id = space.path.last?.id { withAnimation { proxy.scrollTo(id, anchor: .trailing) } }
                }
            }
            Spacer(minLength: 0)
            action("Play", "play.fill", enabled: space.path.count > 1) { space.playPath(studio: studio) }
                .help("Hear the path, two beats per chord")
            action("Write to clip", "square.and.arrow.down", enabled: space.path.count > 1) { space.writePath(studio: studio) }
                .help("Add the path as a new clip, one bar per chord")
            action("Clear", "xmark", enabled: space.path.count > 1) { space.clear() }
                .help("Keep only the current chord")
        }
        .padding(.horizontal, 14).frame(height: 46)
        .background(Theme.body)
    }

    private func action(_ title: String, _ icon: String, enabled: Bool, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Label(title, systemImage: icon).font(Theme.label(12)).foregroundStyle(enabled ? Theme.ink : Theme.ink3)
                .padding(.horizontal, 12).frame(height: 24)
                .background(Capsule().fill(Theme.inset))
        }
        .buttonStyle(.plain).fixedSize()
        .disabled(!enabled)
    }
}

// MARK: - Fretboard over MCP

extension AppModel {
    /// set_fretboard (with a request) and get_fretboard (nil): applies what Claude asked for, then
    /// reports what the fretboard shows.
    func fretboard(_ request: FretboardRequest?) throws -> [String: Any] {
        let space = harmony
        if let r = request {
            if r.show {
                editorTab = .harmony
                // Keep the note view the user chose; a tuning asks for the guitar neck.
                if r.tuning != nil { space.setMode(.fretboard, studio: studio) }
                else if !space.mode.showsNotes { space.setMode(.keys, studio: studio) }
            }
            if let name = r.tuning, let tuning = Tuning.named(name), let t = space.instrument(studio)?.track {
                space.tunings[t.id] = tuning
            }
            if let v = r.labels, let l = HarmonyModel.FretLabels(rawValue: v) { space.fretLabels = l }
            if let v = r.scaleTones { space.showScaleTones = v }
            if let v = r.scale { space.lens = v.isEmpty ? nil : HS.scale(v) }
            if let sym = r.chord, let chord = HS.chord(sym) {
                space.syncToSong(studio, beat: studio.live.beat)
                space.show(chord)
                space.follow = r.follow ?? false
            } else {
                if let v = r.follow { space.follow = v }
                space.syncToSong(studio, beat: r.beat ?? studio.live.beat)
            }
        }
        return state(of: space)
    }

    private func state(of space: HarmonyModel) -> [String: Any] {
        let chord = space.center, scale = space.fretScale
        let names = HS.spelling(for: scale, chord: chord)
        var out: [String: Any] = [
            "visible": editorTab == .harmony && space.mode.showsNotes,
            "chord": chord.symbol(in: scale),
            "chord_tones": chord.pitchClasses.map { names[$0] },
            "labels": space.fretLabels.rawValue,
            "scale_tones_shown": space.showScaleTones,
            "follow": space.follow,
            "instruments": Tuning.all.map(\.name),
        ]
        if let scale {
            out["scale"] = scale.spelledName
            out["scale_from"] = space.lens != nil ? "chosen" : scale == space.chartScale ? "track chart"
                : scale == space.trackKey ? (space.keyFromSection ? "section key" : "track key") : "song"
            out["scale_tones"] = scale.pitchClasses.map { names[$0] }
            out["avoid_notes"] = scale.pitchClasses.filter { HS.role(of: $0, chord: chord, scale: scale) == .avoid }.map { names[$0] }
            out["numeral"] = HS.numeral(of: chord, in: scale)
        }
        if let t = space.instrument(studio)?.track {
            let tuning = space.tuning(for: t)
            var d: [String: Any] = ["id": t.id, "name": t.name, "instrument": tuning.name,
                                    "strings": tuning.strings.map(MusicTheory.noteName)]
            if let key = t.key { d["key"] = key }
            if let chart = t.chart {
                d["chart"] = chart.marks.map { m -> [String: Any] in
                    var e: [String: Any] = ["beat": m.beat, "chord": m.chord]
                    if let sc = m.scale { e["scale"] = sc }
                    return e
                }
                if let loop = chart.loop { d["chart_loop"] = loop }
            }
            out["track"] = d
        } else {
            out["track"] = NSNull()
        }
        return out
    }
}
