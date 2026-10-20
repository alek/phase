import Combine
import Foundation

public struct StudioError: LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Fast-changing transport/meter state, split out so only views that show it re-render.
@MainActor
public final class LiveState: ObservableObject {
    @Published public internal(set) var isPlaying = false
    @Published public internal(set) var beat = 0.0
    @Published public internal(set) var masterLevel: Float = 0
    @Published public internal(set) var trackLevels: [String: Float] = [:]
    @Published public internal(set) var scope: [Float] = []
    /// Pitches held by live input (on-screen keys, computer keyboard, MIDI in), per track id.
    @Published public internal(set) var heldPitches: [String: Set<Int>] = [:]
}

public struct ActivityEntry: Identifiable, Sendable {
    public let id = UUID()
    public let date: Date
    public let tool: String
    public let detail: String
    public let ok: Bool
}

/// The single source of truth for the open project. Both the SwiftUI interface and the MCP
/// server mutate the project exclusively through this type.
@MainActor
public final class Studio: ObservableObject {
    @Published public private(set) var project: Project
    @Published public var selectedTrackID: String?
    @Published public var selectedClipID: String?
    @Published public private(set) var fileURL: URL?
    @Published public private(set) var activity: [ActivityEntry] = []
    @Published public private(set) var canUndo = false
    @Published public private(set) var canRedo = false
    public let live = LiveState()

    public let core: EngineCore
    public let host: AudioHost?
    public private(set) var midiHub: MIDIHub?
    @Published public private(set) var midiDestinations: [MIDIDestination] = []
    @Published public private(set) var midiInputs: [String] = []
    private var undoStack: [Project] = []
    private var redoStack: [Project] = []
    private var lastCoalesce: (key: String, at: Date)?
    private var timer: Timer?

    public init(audio: Bool = true, midi: Bool? = nil, project: Project? = nil) {
        WavetableBank.warmUp()
        if audio {
            let h = AudioHost()
            host = h
            core = h.core
        } else {
            host = nil
            core = EngineCore(sampleRate: 48000)
        }
        midiHub = nil
        self.project = project ?? Studio.demoProject()
        selectedTrackID = self.project.tracks.first?.id
        selectedClipID = self.project.tracks.first?.clips.first?.id
        sync()
        if midi ?? audio { startMIDI() }
        if audio {
            timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.poll() }
            }
        }
    }

    /// Creates the CoreMIDI client, enables per-track MIDI output and routes MIDI input to the
    /// selected track. Called from init when `midi` is enabled; safe to call again (no-op).
    public func startMIDI() {
        guard midiHub == nil, let hub = MIDIHub() else { return }
        midiHub = hub
        if let host { host.attachMIDI(hub) } else { core.send(.attachMIDI(MIDISender(port: hub.port), latency: 0)) }
        midiDestinations = hub.destinations()
        midiInputs = hub.inputNames()
        hub.onChange = { [weak self] in
            guard let self, let hub = self.midiHub else { return }
            self.midiDestinations = hub.destinations()
            self.midiInputs = hub.inputNames()
            self.sync() // re-resolve routes to devices that appeared or vanished
        }
        hub.onNoteInput = { [weak self] pitch, velocity in
            guard let self, let id = self.selectedTrackID else { return }
            if velocity > 0 { self.noteOn(track: id, pitch: pitch, velocity: velocity) } else { self.noteOff(track: id, pitch: pitch) }
        }
        sync()
    }

    // MARK: Mutation & undo

    /// Applies `body` to a copy of the project; records undo (coalescing repeated edits with the
    /// same key within 1.5 s, e.g. knob drags) and pushes the result to the audio engine.
    @discardableResult
    public func mutate<T>(coalesce key: String? = nil, _ body: (inout Project) throws -> T) rethrows -> T {
        var p = project
        let result = try body(&p)
        guard p != project else { return result }
        let now = Date()
        if let key, let last = lastCoalesce, last.key == key, now.timeIntervalSince(last.at) < 1.5 {
            // Same gesture: keep the original undo point.
        } else {
            undoStack.append(project)
            if undoStack.count > 300 { undoStack.removeFirst() }
        }
        lastCoalesce = key.map { ($0, now) }
        redoStack.removeAll()
        project = p
        validateSelection()
        sync()
        return result
    }

    public func undo() {
        guard let prev = undoStack.popLast() else { return }
        redoStack.append(project)
        project = prev
        lastCoalesce = nil
        validateSelection()
        sync()
    }

    public func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(project)
        project = next
        lastCoalesce = nil
        validateSelection()
        sync()
    }

    private func sync() {
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
        core.send(.load(CompiledProject(project, midi: midiHub)))
    }

    private func validateSelection() {
        if let id = selectedTrackID, project.trackIndex(id: id) == nil { selectedTrackID = project.tracks.first?.id }
        if let id = selectedClipID, project.clipLocation(id: id) == nil { selectedClipID = nil }
    }

    private func poll() {
        let s = core.status
        if live.isPlaying != s.playing { live.isPlaying = s.playing }
        if abs(live.beat - s.beat) > 1e-6 { live.beat = s.beat }
        live.masterLevel = s.masterPeak
        var levels: [String: Float] = [:]
        for (i, id) in s.trackIDs.enumerated() where i < s.trackPeaks.count { levels[id] = s.trackPeaks[i] }
        live.trackLevels = levels
        live.scope = s.scope
    }

    public func log(_ tool: String, _ detail: String, ok: Bool = true) {
        activity.append(ActivityEntry(date: Date(), tool: tool, detail: detail, ok: ok))
        if activity.count > 500 { activity.removeFirst(activity.count - 500) }
    }

    // MARK: Lookup

    /// Resolves a track by id ("t3"), exact/case-insensitive name, or 0-based index.
    public func trackIndex(_ ref: Any?) throws -> Int {
        guard let ref else { throw StudioError("Missing 'track'. Pass a track id, name, or index.") }
        if let n = ref as? NSNumber, !(ref is Bool) {
            let i = n.intValue
            guard project.tracks.indices.contains(i) else { throw StudioError("Track index \(i) out of range (0..<\(project.tracks.count)).") }
            return i
        }
        guard let s = ref as? String else { throw StudioError("'track' must be a string id/name or an index.") }
        if let i = project.trackIndex(id: s) { return i }
        if let i = project.tracks.firstIndex(where: { $0.name.lowercased() == s.lowercased() }) { return i }
        if let i = Int(s), project.tracks.indices.contains(i) { return i }
        throw StudioError("No track '\(s)'. Tracks: \(project.tracks.map { "\($0.id) (\($0.name))" }.joined(separator: ", ")).")
    }

    public func clipLocation(_ ref: Any?) throws -> (track: Int, clip: Int) {
        guard let s = ref as? String else { throw StudioError("Missing 'clip' id (e.g. \"c4\").") }
        if let loc = project.clipLocation(id: s) { return loc }
        throw StudioError("No clip '\(s)'. Call get_project to list clip ids.")
    }

    // MARK: Project

    public func newProject(name: String = "Untitled", tempo: Double = 120) {
        mutate { p in
            p = Project(name: name, tempo: clampD(tempo, 20, 300))
        }
        undoStack.removeAll(); redoStack.removeAll(); canUndo = false
        fileURL = nil
        selectedTrackID = nil
        selectedClipID = nil
        core.send(.stop)
        core.send(.seek(0))
    }

    public func save(to url: URL) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(project).write(to: url, options: .atomic)
        fileURL = url
        if project.name == "Untitled" || project.name == "Demo" {
            mutate { $0.name = url.deletingPathExtension().lastPathComponent }
        }
    }

    public func open(url: URL) throws {
        let data = try Data(contentsOf: url)
        let p = try JSONDecoder().decode(Project.self, from: data)
        core.send(.stop)
        mutate { $0 = p }
        undoStack.removeAll(); redoStack.removeAll(); canUndo = false
        fileURL = url
        selectedTrackID = p.tracks.first?.id
        selectedClipID = p.tracks.first?.clips.first?.id
    }

    // MARK: Transport

    public func play(from beat: Double? = nil) {
        if let beat { core.send(.seek(beat)) }
        core.send(.play)
        live.isPlaying = true
    }

    public func stop() {
        core.send(.stop)
        live.isPlaying = false
    }

    public func togglePlay() { live.isPlaying ? stop() : play() }

    public func seek(_ beat: Double) {
        core.send(.seek(max(0, beat)))
        live.beat = max(0, beat)
    }

    public func returnToStart() {
        seek(project.loopEnabled ? project.loopStart : 0)
    }

    public func noteOn(track: String, pitch: Int, velocity: Double = 0.8) {
        core.send(.noteOn(track: track, pitch: pitch, velocity: velocity))
        live.heldPitches[track, default: []].insert(pitch)
    }

    public func noteOff(track: String, pitch: Int) {
        core.send(.noteOff(track: track, pitch: pitch))
        live.heldPitches[track]?.remove(pitch)
    }

    /// Releases everything held by live input on every track.
    public func releaseLiveNotes() {
        for (track, pitches) in live.heldPitches { for p in pitches { core.send(.noteOff(track: track, pitch: p)) } }
        live.heldPitches = [:]
    }

    public func audition(track: String, notes: [(offset: Double, pitch: Int, velocity: Double, duration: Double)]) {
        core.send(.audition(track: track, notes: notes))
    }

    public func panic() {
        core.send(.panic)
        live.heldPitches = [:]
    }

    // MARK: Tracks

    @discardableResult
    public func addTrack(name: String? = nil, engine: EngineKind? = nil, preset: String? = nil) throws -> String {
        var patch = SynthPatch()
        var label = name
        if let preset {
            guard let pr = Presets.named(preset) else {
                throw StudioError("Unknown preset '\(preset)'. Presets: \(Presets.all.map(\.name).joined(separator: ", ")).")
            }
            patch = pr.patch
            label = label ?? pr.name
        }
        if let engine, engine != patch.engine {
            patch = Presets.all.first { $0.patch.engine == engine }?.patch ?? patch
            patch.engine = engine
        }
        let id = mutate { p -> String in
            let id = p.makeId("t")
            var t = Track(id: id, name: label ?? (engine?.label ?? "Track \(p.tracks.count + 1)"), colorIndex: p.tracks.count % 8, patch: patch)
            if patch.engine == .drums { t.volumeDb = -4 }
            p.tracks.append(t)
            return id
        }
        selectedTrackID = id
        return id
    }

    /// Clears mute (and solo, which silences everything else) on every track.
    public func unmuteAll() {
        mutate { p in
            for i in p.tracks.indices { p.tracks[i].mute = false; p.tracks[i].solo = false }
        }
    }

    public var anyMutedOrSoloed: Bool { project.tracks.contains { $0.mute || $0.solo } }

    /// Routes a track's notes to a MIDI destination (nil = internal synth only).
    public func setMIDIOut(_ index: Int, _ route: MIDIRoute?) {
        mutate { $0.tracks[index].midiOut = route }
    }

    public func removeTrack(_ index: Int) {
        mutate { p in _ = p.tracks.remove(at: index) }
    }

    public func duplicateTrack(_ index: Int) -> String {
        mutate { p -> String in
            var t = p.tracks[index]
            t.id = p.makeId("t")
            t.name += " copy"
            t.colorIndex = (t.colorIndex + 1) % 8
            for i in t.clips.indices { t.clips[i].id = p.makeId("c") }
            for i in t.effects.indices { t.effects[i].id = p.makeId("fx") }
            p.tracks.insert(t, at: index + 1)
            return t.id
        }
    }

    public func moveTrack(from: Int, to: Int) {
        mutate { p in
            let t = p.tracks.remove(at: from)
            p.tracks.insert(t, at: min(max(to, 0), p.tracks.count))
        }
    }

    public func updateTrack(_ index: Int, coalesce: String? = nil, _ edit: (inout Track) -> Void) {
        mutate(coalesce: coalesce) { p in edit(&p.tracks[index]) }
    }

    /// Applies preset, then engine switch, then individual params (in that order).
    public func setSynth(_ index: Int, engine: EngineKind? = nil, preset: String? = nil, params: [String: Any] = [:], coalesce: String? = nil) throws {
        var patch = project.tracks[index].patch
        if let preset {
            guard let pr = Presets.named(preset) else {
                throw StudioError("Unknown preset '\(preset)'. Presets: \(Presets.all.map(\.name).joined(separator: ", ")).")
            }
            patch = pr.patch
        }
        if let engine { patch.engine = engine }
        if !params.isEmpty { patch = try patch.applying(params) }
        mutate(coalesce: coalesce) { $0.tracks[index].patch = patch }
    }

    // MARK: Effects

    /// nil track index = master bus.
    private func withEffects<T>(_ track: Int?, coalesce: String? = nil, _ body: (inout [EffectSlot], inout Project) throws -> T) rethrows -> T {
        try mutate(coalesce: coalesce) { p in
            if let t = track {
                var fx = p.tracks[t].effects
                let r = try body(&fx, &p)
                p.tracks[t].effects = fx
                return r
            } else {
                var fx = p.masterEffects
                let r = try body(&fx, &p)
                p.masterEffects = fx
                return r
            }
        }
    }

    @discardableResult
    public func addEffect(track: Int?, kind: EffectKind, params: [String: Any] = [:], position: Int? = nil) throws -> String {
        let merged = try EffectCatalog.merge(kind, base: EffectCatalog.defaults(kind), changes: params)
        return withEffects(track) { fx, p in
            let slot = EffectSlot(id: p.makeId("fx"), kind: kind, params: merged)
            fx.insert(slot, at: min(max(position ?? fx.count, 0), fx.count))
            return slot.id
        }
    }

    public func effectIndex(track: Int?, ref: Any?) throws -> Int {
        let fx = track.map { project.tracks[$0].effects } ?? project.masterEffects
        if let n = ref as? NSNumber, !(ref is Bool), fx.indices.contains(n.intValue) { return n.intValue }
        if let s = ref as? String {
            if let i = fx.firstIndex(where: { $0.id == s }) { return i }
            if let i = fx.firstIndex(where: { $0.kind.rawValue == s.lowercased() }) { return i }
        }
        throw StudioError("No effect '\(ref ?? "nil")' on \(track.map { project.tracks[$0].name } ?? "master"). Effects: \(fx.enumerated().map { "\($0.offset): \($0.element.id) \($0.element.kind.rawValue)" }.joined(separator: ", ")).")
    }

    public func updateEffect(track: Int?, index: Int, params: [String: Any] = [:], enabled: Bool? = nil, coalesce: String? = nil) throws {
        let current = track.map { project.tracks[$0].effects[index] } ?? project.masterEffects[index]
        let merged = try EffectCatalog.merge(current.kind, base: current.params, changes: params)
        withEffects(track, coalesce: coalesce) { fx, _ in
            fx[index].params = merged
            if let enabled { fx[index].enabled = enabled }
        }
    }

    public func removeEffect(track: Int?, index: Int) {
        withEffects(track) { fx, _ in _ = fx.remove(at: index) }
    }

    public func moveEffect(track: Int?, index: Int, by delta: Int) {
        withEffects(track) { fx, _ in
            let to = index + delta
            guard fx.indices.contains(to) else { return }
            fx.swapAt(index, to)
        }
    }

    // MARK: Clips

    @discardableResult
    public func addClip(track: Int, start: Double? = nil, length: Double? = nil, name: String? = nil, notes: [Note] = []) -> String {
        let id = mutate { p -> String in
            let bar = Double(p.beatsPerBar)
            let s = start ?? (p.tracks[track].clips.map(\.end).max() ?? 0)
            let id = p.makeId("c")
            let len = length ?? bar * 4
            p.tracks[track].clips.append(Clip(id: id, name: name ?? "Clip \(p.tracks[track].clips.count + 1)",
                                              start: max(0, s), length: max(len, 0.25), notes: notes))
            p.tracks[track].clips.sort { $0.start < $1.start }
            return id
        }
        selectedClipID = id
        selectedTrackID = project.tracks[track].id
        return id
    }

    public func updateClip(_ id: String, coalesce: String? = nil, _ edit: (inout Clip) -> Void) throws {
        let loc = try clipLocation(id)
        mutate(coalesce: coalesce) { p in
            edit(&p.tracks[loc.track].clips[loc.clip])
            p.tracks[loc.track].clips[loc.clip].start = max(0, p.tracks[loc.track].clips[loc.clip].start)
            p.tracks[loc.track].clips[loc.clip].length = max(0.25, p.tracks[loc.track].clips[loc.clip].length)
            p.tracks[loc.track].clips.sort { $0.start < $1.start }
        }
    }

    /// Moves a clip, optionally to a different track.
    public func moveClip(_ id: String, start: Double, toTrack: Int? = nil, coalesce: String? = nil) throws {
        let loc = try clipLocation(id)
        mutate(coalesce: coalesce) { p in
            var clip = p.tracks[loc.track].clips.remove(at: loc.clip)
            clip.start = max(0, start)
            let dest = toTrack ?? loc.track
            p.tracks[dest].clips.append(clip)
            p.tracks[dest].clips.sort { $0.start < $1.start }
        }
    }

    @discardableResult
    public func duplicateClip(_ id: String, start: Double? = nil, toTrack: Int? = nil) throws -> String {
        let loc = try clipLocation(id)
        let newId = mutate { p -> String in
            var c = p.tracks[loc.track].clips[loc.clip]
            c.id = p.makeId("c")
            c.start = start ?? c.end
            let dest = toTrack ?? loc.track
            p.tracks[dest].clips.append(c)
            p.tracks[dest].clips.sort { $0.start < $1.start }
            return c.id
        }
        selectedClipID = newId
        return newId
    }

    public func removeClip(_ id: String) throws {
        let loc = try clipLocation(id)
        mutate { p in _ = p.tracks[loc.track].clips.remove(at: loc.clip) }
    }

    public func clip(_ id: String) -> Clip? {
        guard let loc = project.clipLocation(id: id) else { return nil }
        return project.tracks[loc.track].clips[loc.clip]
    }

    public func editNotes(clip id: String, coalesce: String? = nil, _ edit: (inout [Note], Double) -> Void) throws {
        let loc = try clipLocation(id)
        mutate(coalesce: coalesce) { p in
            let len = p.tracks[loc.track].clips[loc.clip].length
            edit(&p.tracks[loc.track].clips[loc.clip].notes, len)
            p.tracks[loc.track].clips[loc.clip].notes.sort { ($0.start, $0.pitch) < ($1.start, $1.pitch) }
        }
    }

    // MARK: Song settings

    public func setLoop(enabled: Bool? = nil, start: Double? = nil, end: Double? = nil) {
        mutate { p in
            if let enabled { p.loopEnabled = enabled }
            if let start { p.loopStart = max(0, start) }
            if let end { p.loopEnd = max(p.loopStart + 0.25, end) }
        }
    }

    // MARK: Render

    public func export(to url: URL, startBeat: Double = 0, endBeat: Double? = nil, tail: Double = 3) async throws -> MixAnalysis {
        let p = project
        let end = endBeat ?? max(p.songEnd, p.loopEnabled ? p.loopEnd : 0)
        return try await Task.detached(priority: .userInitiated) {
            try OfflineRenderer.render(p, startBeat: startBeat, endBeat: end, tail: tail, url: url)
        }.value
    }

    public func analyze(startBeat: Double = 0, endBeat: Double? = nil) async throws -> MixAnalysis {
        let p = project
        let end = endBeat ?? max(p.songEnd, p.loopEnabled ? p.loopEnd : 0)
        return try await Task.detached(priority: .userInitiated) {
            try OfflineRenderer.render(p, startBeat: startBeat, endBeat: end, tail: 0.5, sampleRate: 44100)
        }.value
    }
}
