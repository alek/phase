import Combine
import AudioToolbox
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
    /// Beats of count-in left before a take starts (0 when not counting in).
    @Published public internal(set) var countIn = 0.0
    /// Pitches held by live input (on-screen keys, computer keyboard, MIDI in), per track id.
    @Published public internal(set) var heldPitches: [String: Set<Int>] = [:]
    /// Meters, scope and loudness: their own object, so the 30 Hz meter updates redraw only the
    /// meters, not every view that follows the transport.
    public let meters = MeterState()
    /// Master loudness while playing.
    public var loudness: Loudness { meters.loudness }
}

public final class MeterState: ObservableObject {
    @Published public internal(set) var masterLevel: Float = 0
    @Published public internal(set) var trackLevels: [String: Float] = [:]
    @Published public internal(set) var busLevels: [String: Float] = [:]
    @Published public internal(set) var scope: [Float] = []
    @Published public internal(set) var loudness = Loudness()
}

/// Master loudness (LUFS) and peaks, live or from a render.
public struct Loudness: Equatable, Sendable {
    public var momentary = -120.0
    public var shortTerm = -120.0
    public var integrated = -120.0
    public var truePeakDb = -120.0
    /// Gain reduction of the master limiter right now (dB).
    public var limiterDb = 0.0
    public init() {}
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
    @Published public var selectedTrackID: String? {
        didSet { if selectedTrackID != oldValue { recorder.refreshMIDIRoute() } }
    }
    @Published public var selectedClipID: String? {
        // Picking a clip outside a multiple selection ends it.
        didSet { if let id = selectedClipID, !selectedClipIDs.contains(id) { selectedClipIDs = [] } else if selectedClipID == nil { selectedClipIDs = [] } }
    }
    /// Every selected clip when more than one is (⇧- or ⌘-click); empty when only `selectedClipID` is.
    @Published public var selectedClipIDs: Set<String> = []
    /// The app's fretboard for set_fretboard (a request) and get_fretboard (nil); unset without a window.
    public var fretboard: (@MainActor (FretboardRequest?) throws -> [String: Any])?
    @Published public private(set) var fileURL: URL?
    @Published public private(set) var activity: [ActivityEntry] = []
    @Published public private(set) var canUndo = false
    @Published public private(set) var canRedo = false
    public let live = LiveState()
    public let recorder = Recorder()
    /// Audio Unit effects in the chains.
    public let plugins = PluginHost()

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
        // Find native plugins before the engine meets a project that uses them.
        _ = NativePlugins.shared.plugins
        if audio {
            let h = AudioHost()
            host = h
            core = h.core
        } else {
            host = nil
            core = EngineCore(sampleRate: 48000)
        }
        midiHub = nil
        plugins.sampleRate = core.sampleRate
        self.project = project ?? Studio.demoProject()
        selectedTrackID = self.project.tracks.first?.id
        selectedClipID = self.project.tracks.first?.clips.first?.id
        sync()
        if midi ?? audio { startMIDI() }
        recorder.attach(self, audio: audio)
        plugins.onChange = { [weak self] in self?.sync() }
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
        hub.route = recorder.router.route
        hub.onNoteInput = { [weak self] pitch, velocity, channel, time, targets in
            self?.recorder.midiInput(pitch: pitch, velocity: velocity, channel: channel, hostTime: time, targets: targets)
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
        if p.loopFollowsSong == true { p.fitLoopToSong() }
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

    /// Sends the project to the engine again, e.g. after native plugins reload.
    public func refreshEngine() {
        objectWillChange.send()
        sync()
    }

    private func sync() {
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
        plugins.sync(project)
        recorder.refreshMIDIRoute()
        core.send(.load(CompiledProject(project, midi: midiHub, plugins: plugins.renders)))
    }

    /// The project with each plugin's current settings written into its slot (they change inside
    /// the plugin, not through the project).
    public func projectWithPluginStates() -> Project {
        var p = project
        let states = plugins.states()
        guard !states.isEmpty else { return p }
        func apply(_ fx: inout [EffectSlot]) {
            for i in fx.indices { if let s = states[fx[i].id] { fx[i].plugin?.state = s } }
        }
        for t in p.tracks.indices { apply(&p.tracks[t].effects) }
        apply(&p.masterEffects)
        if p.buses != nil { for b in p.buses!.indices { apply(&p.buses![b].effects) } }
        return p
    }

    /// Stores the plugins' current settings in the project (before saving, or after editing one).
    public func capturePluginStates() {
        let p = projectWithPluginStates()
        guard p != project else { return }
        project = p // not an undo step: the plugin's own edits aren't undoable here
    }

    private func validateSelection() {
        if let id = selectedTrackID, project.trackIndex(id: id) == nil { selectedTrackID = project.tracks.first?.id }
        if let id = selectedClipID, project.clipLocation(id: id) == nil { selectedClipID = nil }
        if selectedClipIDs.contains(where: { project.clipLocation(id: $0) == nil }) {
            let kept = selectedClipIDs.filter { project.clipLocation(id: $0) != nil }
            selectedClipIDs = kept.count > 1 ? kept : []
        }
    }

    private func poll() {
        host?.watchdog()
        core.collectGarbage()
        let s = core.status
        if live.isPlaying != s.playing { live.isPlaying = s.playing }
        if abs(live.beat - s.beat) > 1e-6 { live.beat = s.beat }
        if abs(live.countIn - s.countIn) > 0.01 || (s.countIn == 0 && live.countIn != 0) { live.countIn = s.countIn }
        // Only what changed is published, so a silent, stopped song redraws nothing.
        let m = live.meters
        if m.masterLevel != s.masterPeak { m.masterLevel = s.masterPeak }
        var levels: [String: Float] = [:]
        for (i, id) in s.trackIDs.enumerated() where i < s.trackPeaks.count { levels[id] = s.trackPeaks[i] }
        if levels != m.trackLevels { m.trackLevels = levels }
        var busLevels: [String: Float] = [:]
        for (i, id) in s.busIDs.enumerated() where i < s.busPeaks.count { busLevels[id] = s.busPeaks[i] }
        if busLevels != m.busLevels { m.busLevels = busLevels }
        if s.scope != m.scope { m.scope = s.scope }
        var l = Loudness()
        l.momentary = s.lufsMomentary; l.shortTerm = s.lufsShortTerm; l.integrated = s.lufsIntegrated
        l.truePeakDb = s.truePeakDb; l.limiterDb = s.masterLimiterDb
        if l != m.loudness { m.loudness = l }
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

    /// Replaces the project with a template's (unsaved, like New Project).
    public func newProject(template: ProjectTemplate) {
        core.send(.stop)
        core.send(.seek(0))
        let p = template.build()
        mutate { $0 = p }
        undoStack.removeAll(); redoStack.removeAll(); canUndo = false
        fileURL = nil
        selectedTrackID = p.tracks.first?.id
        selectedClipID = p.tracks.first?.clips.first?.id
    }

    public func save(to url: URL) throws {
        capturePluginStates()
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
        if recorder.isRecording { recorder.finishTake() }
        core.send(.stop)
        live.isPlaying = false
    }

    /// Starts from the loop's start when the loop follows the song and the playhead is outside
    /// it (before the first clip, or past the end), so a song trimmed to start later starts there.
    public func togglePlay() {
        if live.isPlaying { stop(); return }
        let p = project
        if p.loopEnabled, p.loopFollowsSong == true, live.beat < p.loopStart - 1e-6 || live.beat >= p.loopEnd {
            play(from: p.loopStart)
            live.beat = p.loopStart
        } else {
            play()
        }
    }

    /// Starts playing from `beat` exactly when mach host time `hostTime` sounds, so another app on this Mac
    /// (Basel) can start at the same instant.
    public func play(from beat: Double, atHostTime hostTime: UInt64) {
        if recorder.isRecording { recorder.finishTake() }
        core.send(.playAt(beat: max(0, beat), hostTime: hostTime))
    }

    /// The beat sounding at a recent host time while playing (nil when stopped).
    public var clock: TimeAnchor? { core.status.clock }

    public func seek(_ beat: Double) {
        // A take can't survive a jump in the timeline: punch out first.
        if recorder.isRecording { recorder.finishTake() }
        core.send(.seek(max(0, beat)))
        live.beat = max(0, beat)
    }

    /// Jumps to the start of the loop (with the loop off, where the first clip starts), or with
    /// `zero` to beat 0.
    public func returnToStart(zero: Bool = false) {
        let beat = zero ? 0 : project.loopEnabled ? project.loopStart : project.songStart
        seek(beat)
        revealBeat(beat)
    }

    /// A request for the arrangement to scroll a beat into view; `serial` makes repeats count.
    public struct Reveal: Equatable, Sendable {
        public let beat: Double
        public let serial: Int
    }
    @Published public private(set) var reveal = Reveal(beat: 0, serial: 0)

    /// Scrolls the timeline so `beat` is at its left edge (bar 1 all the way left).
    public func revealBeat(_ beat: Double) {
        reveal = Reveal(beat: beat, serial: reveal.serial + 1)
    }

    public func noteOn(track: String, pitch: Int, velocity: Double = 0.8) {
        core.send(.noteOn(track: track, pitch: pitch, velocity: velocity))
        live.heldPitches[track, default: []].insert(pitch)
    }

    public func noteOff(track: String, pitch: Int) {
        core.send(.noteOff(track: track, pitch: pitch))
        live.heldPitches[track]?.remove(pitch)
    }

    /// Shows a note the engine already got (from the MIDI thread) as held or released.
    func showHeld(track: String, pitch: Int, on: Bool) {
        if on { live.heldPitches[track, default: []].insert(pitch) } else { live.heldPitches[track]?.remove(pitch) }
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

    /// Adds every part of an ensemble as a track: its preset, seat (pan), level and hall reverb.
    /// Returns the new track ids in order.
    @discardableResult
    public func addEnsemble(_ id: String) throws -> [String] {
        guard let e = Ensembles.named(id) else {
            throw StudioError("Unknown ensemble '\(id)'. Ensembles: \(Ensembles.all.map(\.id).joined(separator: ", ")).")
        }
        var ids: [String] = []
        for part in e.parts {
            let tid = try addTrack(name: part.name, preset: part.preset)
            let i = try trackIndex(tid)
            updateTrack(i) { t in
                t.volumeDb = part.volumeDb; t.pan = part.pan
                if t.about == nil { t.about = part.role }
            }
            if part.reverb > 0 {
                _ = try addEffect(track: i, kind: .reverb, params: ["size": 0.82, "damping": 0.45, "width": 1, "mix": part.reverb])
            }
            ids.append(tid)
        }
        return ids
    }

    /// Adds an audio track that records from input `channel` (0-based) of `device` (default: the
    /// Record tab's device). With no channel the track has no input until one is picked.
    @discardableResult
    public func addAudioTrack(channel: Int?, name: String? = nil, device: AudioInputDevice? = nil) -> String {
        let dev = device ?? recorder.device
        let id = mutate { p -> String in
            let id = p.makeId("t")
            let audioCount = p.tracks.filter(\.isAudio).count
            var t = Track(id: id, name: name ?? channel.map { dev?.label($0) ?? "In \($0 + 1)" } ?? "Audio \(audioCount + 1)", colorIndex: p.tracks.count % 8)
            t.audioInput = channel.map { AudioInput(channel: $0, device: dev?.uid, deviceName: dev?.name) } ?? AudioInput.noInput
            t.volumeDb = 0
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
        // Instrument plugin params (plugin.<id>) go to the plugin.
        let (params, pluginParams) = Self.splitPluginParams(params)
        var patch = project.tracks[index].patch
        if let preset {
            guard let pr = Presets.named(preset) else {
                throw StudioError("Unknown preset '\(preset)'. Presets: \(Presets.all.map(\.name).joined(separator: ", ")).")
            }
            patch = pr.patch
        }
        if let engine { patch.engine = engine }
        if patch.engine == .external && patch.external == nil {
            throw StudioError("Pick the instrument plugin to play (plugin), from list_plugins.")
        }
        if !params.isEmpty { patch = try patch.applying(params) }
        if !pluginParams.isEmpty {
            guard patch.engine == .external, let ext = patch.external else {
                throw StudioError("plugin.* params set an instrument plugin's parameters; this track doesn't play one.")
            }
            guard let plugin = NativePlugins.shared.plugin(id: ext.plugin) else {
                throw StudioError("The instrument plugin '\(ext.plugin)' isn't installed.")
            }
            patch.external!.params = try plugin.merge(ext.params, changes: pluginParams)
        }
        mutate(coalesce: coalesce) { $0.tracks[index].patch = patch }
    }

    // MARK: Effects

    /// nil track index = master bus.
    func withEffects<T>(_ target: EffectTarget, coalesce: String? = nil, _ body: (inout [EffectSlot], inout Project) throws -> T) rethrows -> T {
        try mutate(coalesce: coalesce) { p in
            switch target {
            case .track(let t):
                var fx = p.tracks[t].effects
                let r = try body(&fx, &p)
                p.tracks[t].effects = fx
                return r
            case .master:
                var fx = p.masterEffects
                let r = try body(&fx, &p)
                p.masterEffects = fx
                return r
            case .bus(let id):
                let i = p.busIndex(id: id)!
                var fx = p.buses![i].effects
                let r = try body(&fx, &p)
                p.buses![i].effects = fx
                return r
            }
        }
    }

    /// The chain of a track, bus or the master.
    public func effects(of target: EffectTarget) -> [EffectSlot] {
        switch target {
        case .track(let t): return project.tracks.indices.contains(t) ? project.tracks[t].effects : []
        case .master: return project.masterEffects
        case .bus(let id): return project.busIndex(id: id).map { project.buses![$0].effects } ?? []
        }
    }

    /// What a chain is called in messages.
    public func name(of target: EffectTarget) -> String {
        switch target {
        case .track(let t): return project.tracks[t].name
        case .master: return "master"
        case .bus(let id): return project.busList.first { $0.id == id }.map { "bus \($0.name)" } ?? "bus"
        }
    }

    @discardableResult
    public func addEffect(_ target: EffectTarget, kind: EffectKind, params: [String: Any] = [:], position: Int? = nil) throws -> String {
        let merged = try EffectCatalog.merge(kind, base: EffectCatalog.defaults(kind), changes: params)
        return withEffects(target) { fx, p in
            let slot = EffectSlot(id: p.makeId("fx"), kind: kind, params: merged)
            fx.insert(slot, at: min(max(position ?? fx.count, 0), fx.count))
            return slot.id
        }
    }

    @discardableResult
    public func addEffect(track: Int?, kind: EffectKind, params: [String: Any] = [:], position: Int? = nil) throws -> String {
        try addEffect(EffectTarget(track), kind: kind, params: params, position: position)
    }

    /// Inserts an Audio Unit effect on a track, bus or the master.
    @discardableResult
    public func addPlugin(_ target: EffectTarget, _ info: PluginInfo, position: Int? = nil) -> String {
        withEffects(target) { fx, p in
            let slot = EffectSlot(id: p.makeId("fx"), kind: .plugin, params: [:], plugin: info.ref)
            fx.insert(slot, at: min(max(position ?? fx.count, 0), fx.count))
            return slot.id
        }
    }

    @discardableResult
    public func addPlugin(track: Int?, _ info: PluginInfo, position: Int? = nil) -> String {
        addPlugin(EffectTarget(track), info, position: position)
    }

    /// Finds an installed plugin by name ("Valhalla", "AUDelay", "FabFilter Pro-Q 3"…).
    public func findPlugin(_ query: String) throws -> PluginInfo {
        let all = PluginHost.available()
        let q = query.lowercased()
        if let p = all.first(where: { $0.name.lowercased() == q || "\($0.manufacturer) \($0.name)".lowercased() == q })
            ?? all.first(where: { "\($0.manufacturer) \($0.name)".lowercased().contains(q) }) {
            return p
        }
        throw StudioError("No Audio Unit effect matching '\(query)'. Use list_plugins to see what's installed.")
    }

    /// Parameters of a loaded plugin: identifier, name, value, range and unit.
    public func pluginParameters(slot: String) throws -> [AUParameter] {
        guard let unit = plugins.unit(slot) else {
            throw StudioError(plugins.failures[slot] ?? (plugins.isLoading(slot) ? "The plugin is still loading." : "That effect isn't a loaded plugin."))
        }
        return unit.parameterTree?.allParameters ?? []
    }

    /// Sets plugin parameters by identifier or name (case-insensitive).
    public func setPluginParameters(slot: String, _ values: [String: Any]) throws {
        let params = try pluginParameters(slot: slot)
        // Letters and digits only, so "dry wet mix" finds "Dry/Wet Mix".
        func norm(_ s: String) -> String { String(s.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains)) }
        for (k, v) in values {
            let key = norm(k)
            let exact = params.first { (p: AUParameter) in norm(p.identifier) == key || norm(p.displayName) == key }
            guard let p = exact ?? params.first(where: { (p: AUParameter) in norm(p.displayName).contains(key) }) else {
                let names = params.prefix(40).map { (p: AUParameter) in p.displayName }
                throw StudioError("No parameter '\(k)'. Parameters: \(names.joined(separator: ", ")).")
            }
            guard let n = (v as? NSNumber)?.floatValue ?? (v as? String).flatMap(Float.init) else { throw StudioError("'\(k)' expects a number.") }
            p.value = min(max(n, p.minValue), p.maxValue)
        }
        capturePluginStates()
    }

    public func effectIndex(_ target: EffectTarget, ref: Any?) throws -> Int {
        let fx = effects(of: target)
        if let n = ref as? NSNumber, !(ref is Bool), fx.indices.contains(n.intValue) { return n.intValue }
        if let s = ref as? String {
            if let i = fx.firstIndex(where: { $0.id == s }) { return i }
            if let i = fx.firstIndex(where: { $0.kind.rawValue == s.lowercased() }) { return i }
            if let i = fx.firstIndex(where: { $0.plugin?.name.lowercased() == s.lowercased() }) { return i }
        }
        throw StudioError("No effect '\(ref ?? "nil")' on \(name(of: target)). Effects: \(fx.enumerated().map { "\($0.offset): \($0.element.id) \($0.element.kind.rawValue)" }.joined(separator: ", ")).")
    }

    public func effectIndex(track: Int?, ref: Any?) throws -> Int { try effectIndex(EffectTarget(track), ref: ref) }

    public func updateEffect(_ target: EffectTarget, index: Int, params: [String: Any] = [:], enabled: Bool? = nil, coalesce: String? = nil) throws {
        let current = effects(of: target)[index]
        if current.kind == .plugin, !params.isEmpty { try setPluginParameters(slot: current.id, params) }
        let merged = current.kind == .plugin ? current.params
            : current.kind == .native ? try mergeNativeEffect(current, params)
            : try EffectCatalog.merge(current.kind, base: current.params, changes: params)
        withEffects(target, coalesce: coalesce) { fx, _ in
            fx[index].params = merged
            if let enabled { fx[index].enabled = enabled }
        }
    }

    public func updateEffect(track: Int?, index: Int, params: [String: Any] = [:], enabled: Bool? = nil, coalesce: String? = nil) throws {
        try updateEffect(EffectTarget(track), index: index, params: params, enabled: enabled, coalesce: coalesce)
    }

    public func removeEffect(_ target: EffectTarget, index: Int) {
        withEffects(target) { fx, _ in _ = fx.remove(at: index) }
    }

    public func removeEffect(track: Int?, index: Int) { removeEffect(EffectTarget(track), index: index) }

    // MARK: Mastering

    /// Loudness targets: what streaming services normalize to, and louder masters.
    public static let loudnessTargets: [(name: String, lufs: Double)] = [
        ("Spotify, YouTube, Tidal", -14), ("Apple Music", -16), ("Loud (pop, EDM)", -10), ("Club", -8), ("Broadcast (EBU R128)", -23),
    ]

    /// Adds a mastering chain to the master bus: corrective EQ with a sub cut, glue compressor,
    /// gentle multiband, width with mono bass, and a limiter last. Kinds already on the bus are kept, not doubled.
    public func addMasteringChain() {
        var have = Set(project.masterEffects.map(\.kind))
        // An older chain's EQ and compressor count as these.
        if have.contains(.eq) { have.insert(.parametric) }
        if have.contains(.compressor) { have.insert(.glue) }
        let chain: [(EffectKind, [String: Double])] = [
            (.parametric, ["lowCut": 25, "lowFreq": 90, "lowGain": 0.5, "bell1Freq": 300, "bell1Gain": -0.5, "bell1Q": 0.8,
                           "highFreq": 10000, "highGain": 1]),
            (.glue, ["threshold": -16, "ratio": 2, "attack": 30, "release": 200, "knee": 6, "sidechainHP": 80, "makeup": 1]),
            (.multiband, ["lowThresh": -14, "midThresh": -16, "highThresh": -18, "ratio": 2]),
            (.width, ["width": 1.1, "monoBass": 120]),
            (.limiter, ["gain": 3, "ceiling": -1, "release": 120]),
        ]
        withEffects(.master) { fx, p in
            for (kind, params) in chain where !have.contains(kind) {
                var merged = EffectCatalog.defaults(kind)
                for (k, v) in params { merged[k] = v }
                let slot = EffectSlot(id: p.makeId("fx"), kind: kind, params: merged)
                // Everything goes before an existing limiter, which stays last.
                let at = fx.firstIndex { $0.kind == .limiter } ?? fx.count
                fx.insert(slot, at: kind == .limiter ? fx.count : at)
            }
        }
    }

    /// Sets the master limiter's gain so the song's integrated loudness lands on `target` LUFS,
    /// rendering and measuring it (again, since the limiter isn't linear). Quieter than the mix
    /// already is comes off the master volume. Adds a limiter if there's none.
    public func matchLoudness(_ target: Double) async throws -> (before: MixAnalysis, after: MixAnalysis, gainDb: Double) {
        if !project.masterEffects.contains(where: { $0.kind == .limiter && $0.enabled }) {
            _ = try addEffect(track: nil, kind: .limiter, params: ["gain": 0, "ceiling": -1])
        }
        guard let li = project.masterEffects.lastIndex(where: { $0.kind == .limiter && $0.enabled }) else { throw StudioError("No master limiter.") }
        let before = try await analyze()
        guard before.integratedLufs > -70 else { throw StudioError("The song is silent; nothing to master.") }
        var gain = project.masterEffects[li].value("gain")
        var after = before
        for _ in 0..<4 {
            let miss = target - after.integratedLufs
            if abs(miss) < 0.2 { break }
            // The limiter only adds gain; below 0 dB of it the master volume comes down instead.
            var want = gain + miss, volume = project.masterVolumeDb
            if want < 0 { volume += want; want = 0 } else if volume < 0 { let back = min(-volume, want); volume += back; want -= back }
            want = min(want, 24)
            if abs(want - gain) < 0.05 && abs(volume - project.masterVolumeDb) < 0.05 { break } // as far as it goes
            gain = want
            try updateEffect(track: nil, index: li, params: ["gain": gain])
            mutate { $0.masterVolumeDb = clampD(volume, -60, 6) }
            after = try await analyze()
        }
        return (before, after, gain)
    }

    public func moveEffect(track: Int?, index: Int, by delta: Int) { moveEffect(EffectTarget(track), index: index, by: delta) }

    public func moveEffect(_ target: EffectTarget, index: Int, by delta: Int) {
        withEffects(target) { fx, _ in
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

    // MARK: Composing in the piano roll

    /// The clip's track key as a scale, when it parses ("A minor"); otherwise chromatic.
    private func scale(ofClip id: String) -> (Int, [Int])? {
        guard let loc = project.clipLocation(id: id), let key = project.tracks[loc.track].key else { return nil }
        let first = key.components(separatedBy: "→").first?.trimmingCharacters(in: .whitespaces) ?? key
        return try? MusicTheory.parseScale(first)
    }

    /// Appends a variation of the clip's whole content after its last note (the clip grows).
    /// Steps are diatonic in the track's key when it has one.
    public func appendVariation(clip id: String, _ ops: String) throws {
        guard let c = clip(id), !c.notes.isEmpty else { throw StudioError("Write a motif in the clip first.") }
        let motif = Motif.normalized(c.notes)
        let notes = Motif.develop(motif, try Motif.Op.parse(ops), space: Motif.Space(scale: scale(ofClip: id)))
        let first = c.notes.map(\.start).min() ?? 0
        let at = first + Motif.span(motif)
        let end = at + Motif.span(notes)
        let bar = Double(project.beatsPerBar)
        if end > c.length { try updateClip(id) { $0.length = ceil(end / bar) * bar } }
        try editNotes(clip: id) { list, _ in list += notes.map { var n = $0; n.start += at; return n } }
    }

    /// Rewrites the clip as a steady pulse: its notes, grouped by start into single notes or
    /// chords, become a figure repeated every `rate` beats to the clip's end.
    public func pulseClip(_ id: String, rate: Double, accents: String = "Xxxx") throws {
        guard let c = clip(id), !c.notes.isEmpty else { throw StudioError("Write the figure in the clip first.") }
        let groups = Dictionary(grouping: c.notes) { ($0.start * 1000).rounded() }.sorted { $0.key < $1.key }
        var spec = Pulse.Spec(figure: groups.map { $0.value.map(\.pitch).sorted() })
        spec.length = c.length; spec.rate = rate; spec.accents = accents
        let v = c.notes.map(\.velocity).reduce(0, +) / Double(c.notes.count)
        spec.velocity = (v, v)
        let notes = Pulse.generate(spec)
        try editNotes(clip: id) { list, _ in list = notes }
    }

    /// Ramps velocities across the clip in time (crescendo when `to` > `from`).
    public func rampDynamics(clip id: String, from: Double, to: Double) throws {
        try editNotes(clip: id) { list, _ in
            let t0 = list.map(\.start).min() ?? 0, t1 = list.map(\.start).max() ?? 0
            for i in list.indices {
                let f = t1 > t0 ? (list[i].start - t0) / (t1 - t0) : 0
                list[i].velocity = clampD(from + (to - from) * f, 0.01, 1)
            }
        }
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

    /// Sets the loop. Moving either end stops it following the song.
    public func setLoop(enabled: Bool? = nil, start: Double? = nil, end: Double? = nil, coalesce: String? = nil) {
        mutate(coalesce: coalesce) { p in
            if let enabled { p.loopEnabled = enabled }
            if start != nil || end != nil { p.loopFollowsSong = false }
            if let start { p.loopStart = max(0, min(start, (end ?? p.loopEnd) - 0.25)) }
            if let end { p.loopEnd = max(p.loopStart + 0.25, end) }
        }
    }

    /// Loops every bar of the song, and keeps doing so as the song grows.
    public func loopWholeSong() {
        mutate { p in p.loopFollowsSong = true; p.loopEnabled = true; p.fitLoopToSong() }
    }

    /// Loops exactly the bars of a clip.
    public func loopClip(_ id: String) {
        guard let c = clip(id) else { return }
        setLoop(enabled: true, start: c.start, end: c.end)
    }

    /// Moves the loop start (or end) to the bar line nearest the playhead.
    public func setLoopEdgeAtPlayhead(end: Bool) {
        let bar = Double(project.beatsPerBar)
        let b = (live.beat / bar).rounded() * bar
        if end {
            setLoop(enabled: true, end: max(b, project.loopStart + bar))
        } else {
            setLoop(enabled: true, start: min(b, project.loopEnd - bar))
        }
    }

    // MARK: Render

    /// Renders the song to a WAV: 24-bit, or 16-bit with dither (for CD and most distribution).
    public func export(to url: URL, startBeat: Double = 0, endBeat: Double? = nil, tail: Double = 3,
                       sampleRate: Double = 48000, bitDepth: Int = 24) async throws -> MixAnalysis {
        let p = projectWithPluginStates()
        let end = endBeat ?? max(p.songEnd, p.loopEnabled ? p.loopEnd : 0)
        return try await Task.detached(priority: .userInitiated) {
            let plugins = await PluginHost.offlineRenders(PluginHost.slots(p), sampleRate: sampleRate, tempo: p.tempo)
            return try OfflineRenderer.render(p, startBeat: startBeat, endBeat: end, tail: tail, sampleRate: sampleRate, url: url,
                                              bitDepth: bitDepth, plugins: plugins)
        }.value
    }

    public func analyze(startBeat: Double = 0, endBeat: Double? = nil) async throws -> MixAnalysis {
        let p = projectWithPluginStates()
        let end = endBeat ?? max(p.songEnd, p.loopEnabled ? p.loopEnd : 0)
        return try await Task.detached(priority: .userInitiated) {
            let plugins = await PluginHost.offlineRenders(PluginHost.slots(p), sampleRate: 44100, tempo: p.tempo)
            return try OfflineRenderer.render(p, startBeat: startBeat, endBeat: end, tail: 0.5, sampleRate: 44100, plugins: plugins)
        }.value
    }
}
