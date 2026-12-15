import AVFoundation
import Combine
import Foundation

/// Record mode: arms tracks, captures audio inputs (one mono file per channel) and MIDI input
/// (by channel) while the song plays, and places the takes on the timeline in sync with the
/// sequenced notes and the MIDI being sent out.
@MainActor
public final class Recorder: ObservableObject {
    private weak var studio: Studio?
    private var audioEnabled = false

    @Published public private(set) var devices: [AudioInputDevice] = []
    /// The interface the Record tab shows. Each audio track records from its own interface
    /// (`AudioInput.device`), so tracks on several interfaces can record in one take.
    @Published public private(set) var device: AudioInputDevice?
    /// Peak level per input channel of `device`.
    @Published public private(set) var levels: [Float] = []
    /// Peak level per channel of every open input, by device UID (for track meters).
    @Published public private(set) var inputLevels: [String: [Float]] = [:]
    /// Listening on every interface to find which channel has signal (`detectInput`).
    @Published public private(set) var detecting = false
    @Published public private(set) var message: String?
    /// Track ids armed for recording (audio tracks record their input channel, others record MIDI).
    @Published public private(set) var armed: Set<String> = [] {
        didSet { refreshMIDIRoute() }
    }
    /// Routes MIDI input to tracks on the MIDI thread, so a note reaches the engine without
    /// waiting for the main thread.
    nonisolated public let router = LiveMIDIRouter()
    @Published public private(set) var isRecording = false
    /// Beat where the current take began.
    @Published public private(set) var takeStart: Double?
    /// Last time a note arrived on each MIDI channel (1–16), for activity lights.
    @Published public private(set) var midiSeen: [Int: Date] = [:]
    /// Shifts recorded audio earlier by this many milliseconds, to cancel the round trip through
    /// external gear that CoreAudio can't see. Remembered per input device.
    @Published public var offsetMs: Double = 0 {
        didSet { if let uid = device?.uid { UserDefaults.standard.set(offsetMs, forKey: "recordOffsetMs.\(uid)") } }
    }
    /// After a take onto tracks fed by a MIDI track's synth, mute that MIDI track so playback
    /// doesn't sound the part twice (the synth live and the recording).
    @Published public var muteSourcesAfterTake: Bool = UserDefaults.standard.object(forKey: "recordMuteSources") as? Bool ?? true {
        didSet { UserDefaults.standard.set(muteSourcesAfterTake, forKey: "recordMuteSources") }
    }
    /// When the current take began, for its elapsed time (the beat wraps when looping).
    @Published public private(set) var takeStartedAt: Date?
    /// Bars of metronome before a take starts from a stopped transport (0 = off; 4 until changed). Remembered.
    @Published public var countInBars: Int = UserDefaults.standard.object(forKey: "recordCountIn") == nil ? 4 : UserDefaults.standard.integer(forKey: "recordCountIn") {
        didSet { UserDefaults.standard.set(countInBars, forKey: "recordCountIn") }
    }
    @Published public private(set) var permission: AVAuthorizationStatus = .notDetermined
    @Published public private(set) var calibrating = false

    /// Open inputs by device UID: the Record tab's device while it shows, and every device an armed
    /// audio track records from.
    private var captures: [String: AudioCapture] = [:]
    /// The Record tab's device, when open.
    private var capture: AudioCapture? { device.flatMap { captures[$0.uid] } }

    /// Latency CoreAudio reports for the open input, in seconds.
    public var inputLatency: Double? { capture?.inputLatency }
    private var meterTimer: Timer?
    private var panelOpen = false
    private var takeCount = 0
    /// Loop region the current take wraps around, if the loop was on and ahead of the playhead.
    private var takeLoop: (start: Double, end: Double)?
    /// Synth source tracks of the armed audio tracks, with whether each was muted before the take.
    private var takeSources: [String: Bool] = [:]
    /// MIDI being recorded per track: finished notes (host times) and notes still held.
    private var midiNotes: [String: [(pitch: Int, velocity: Double, on: UInt64, off: UInt64)]] = [:]
    private var midiHeld: [String: [Int: (velocity: Double, on: UInt64)]] = [:]
    /// Live input notes per (pitch): tracks they were sent to, so the note-off reaches the same ones.

    /// The selected audio track: its input stays open so its meter shows what's coming in.
    private var monitoredTrackID: String?
    private var selection: AnyCancellable?
    private var detectPeaks: [String: [Float]] = [:]
    /// The loop was following the song when the take began; it's off during the take (so a
    /// recording past the song's end keeps going instead of wrapping) and back on after.
    private var resumeLoop = false

    init() {}

    private func loadOffset() {
        offsetMs = device.map { offset(for: $0.uid) } ?? 0
    }

    /// The calibrated offset for an input device, in ms.
    private func offset(for uid: String) -> Double {
        uid == device?.uid ? offsetMs : UserDefaults.standard.object(forKey: "recordOffsetMs.\(uid)") as? Double ?? 0
    }

    func attach(_ studio: Studio, audio: Bool) {
        self.studio = studio
        audioEnabled = audio
        router.core = studio.core
        refreshMIDIRoute()
        guard audio else { return }
        permission = AVCaptureDevice.authorizationStatus(for: .audio)
        selection = studio.$selectedTrackID.removeDuplicates().sink { [weak self] id in
            DispatchQueue.main.async { self?.monitoredTrackID = id; self?.updateInput() }
        }
        refreshDevices()
        AudioDevices.observe { [weak self] in
            MainActor.assumeIsolated { self?.refreshDevices() }
        }
    }

    // MARK: Devices

    public func refreshDevices() {
        devices = AudioDevices.inputs()
        for uid in captures.keys where !devices.contains(where: { $0.uid == uid }) { captures[uid] = nil }
        if let d = device, !devices.contains(where: { $0.uid == d.uid }) {
            closeInput()
            device = nil
        }
        if device == nil {
            let saved = UserDefaults.standard.string(forKey: "recordInputUID")
            let def = AudioDevices.defaultInputID()
            device = devices.first { $0.uid == saved } ?? devices.first { $0.id == def } ?? devices.first
            loadOffset()
        }
        updateInput()
    }

    public func select(_ d: AudioInputDevice) {
        guard d.uid != device?.uid, !isRecording else { return }
        closeInput()
        device = d
        loadOffset()
        UserDefaults.standard.set(d.uid, forKey: "recordInputUID")
        updateInput()
    }

    /// The visualizer is showing: keep the input open so it can draw what comes in.
    public func setVisualizerOpen(_ open: Bool) {
        visualizerOpen = open
        updateInput()
    }
    private var visualizerOpen = false

    /// What's coming in right now: the last `count` samples of the selected audio track's input
    /// (or, without one, the loudest channel of the record input), and the input's name.
    public func liveInput(count: Int) -> (samples: [Float], name: String)? {
        if let id = monitoredTrackID, let t = studio?.project.tracks.first(where: { $0.id == id }), t.isAudio,
           let d = inputDevice(of: t), let ch = t.audioInput?.channel, let cap = captures[d.uid] {
            return (cap.recentSamples(channel: ch, count: count), "\(t.name) · \(d.label(ch))")
        }
        guard let d = device, let cap = captures[d.uid] else { return nil }
        let lv = cap.levels()
        let ch = lv.indices.max { lv[$0] < lv[$1] } ?? 0
        return (cap.recentSamples(channel: ch, count: count), "\(d.name) · \(d.label(ch))")
    }

    /// The record panel is showing: keep the input open so its meters move.
    public func setPanelOpen(_ open: Bool) {
        panelOpen = open
        updateInput()
    }

    /// The interface `track` records from: its own device (by UID, else by name on another Mac),
    /// or the Record tab's device when it has none or that one isn't connected.
    public func inputDevice(of track: Track) -> AudioInputDevice? {
        guard let input = track.audioInput, input.isAssigned else { return nil }
        if let uid = input.device, let d = devices.first(where: { $0.uid == uid }) { return d }
        if let name = input.deviceName, let d = devices.first(where: { $0.name == name }) { return d }
        return device
    }

    /// Whether `track`'s interface is missing, so it falls back to the Record tab's device.
    public func inputMissing(_ track: Track) -> Bool {
        guard let input = track.audioInput, input.isAssigned, input.device != nil || input.deviceName != nil else { return false }
        return !devices.contains { $0.uid == input.device || $0.name == input.deviceName }
    }

    /// Records `track` from `channel` of `d`, and shows that interface in the Record tab.
    public func setInput(_ trackID: String, device d: AudioInputDevice, channel: Int) {
        guard let studio, !isRecording, let i = studio.project.trackIndex(id: trackID) else { return }
        studio.updateTrack(i) { t in
            t.audioInput?.channel = channel
            t.audioInput?.device = d.uid
            t.audioInput?.deviceName = d.name
            t.audioInput?.unassigned = nil
        }
        select(d)
        updateInput()
    }

    /// Unbinds `track` from its input: it keeps playing its clips but records nothing.
    public func clearInput(_ trackID: String) {
        guard let studio, !isRecording, let i = studio.project.trackIndex(id: trackID) else { return }
        armed.remove(trackID)
        studio.updateTrack(i) { t in
            let source = t.audioInput?.source
            t.audioInput = AudioInput.noInput
            t.audioInput?.source = source
        }
        updateInput()
    }

    /// Opens each input while anyone needs it (the panel, an armed audio track, a take) and closes
    /// it otherwise, so the microphone indicator is only on when it should be.
    private func updateInput() {
        guard audioEnabled else { return }
        var wanted: [String: AudioInputDevice] = [:]
        if (panelOpen || isRecording || visualizerOpen), let d = device { wanted[d.uid] = d }
        for t in armedAudioTracks { if let d = inputDevice(of: t) { wanted[d.uid] = d } }
        if let id = monitoredTrackID, let t = studio?.project.tracks.first(where: { $0.id == id }), t.isAudio, let d = inputDevice(of: t) {
            wanted[d.uid] = d
        }
        if detecting { for d in devices { wanted[d.uid] = d } }
        for uid in captures.keys where wanted[uid] == nil { captures[uid] = nil }
        if captures.isEmpty { meterTimer?.invalidate(); meterTimer = nil; levels = []; inputLevels = [:] }
        let missing = wanted.values.filter { captures[$0.uid] == nil }.sorted { $0.name < $1.name }
        guard !missing.isEmpty else { startMeters(); return }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { _ in
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.permission = AVCaptureDevice.authorizationStatus(for: .audio)
                    if self.permission == .authorized { self.updateInput() }
                }
            }
            return
        case .authorized:
            permission = .authorized
        default:
            permission = AVCaptureDevice.authorizationStatus(for: .audio)
            message = "Phase can't hear the inputs: allow it under System Settings › Privacy & Security › Microphone."
            return
        }
        for d in missing {
            do {
                captures[d.uid] = try AudioCapture(device: d)
                if !detecting { message = nil }
            } catch {
                if !detecting { message = error.localizedDescription }
            }
        }
        // An input that opened after the take began (e.g. once microphone access was allowed)
        // joins it; its own first-sample time keeps it in sync.
        if isRecording { _ = beginCaptureTakes() }
        startMeters()
    }

    /// Polls every open input's levels while any is open.
    private func startMeters() {
        guard !captures.isEmpty, meterTimer == nil else { return }
        meterTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 24, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.levels = self.capture?.levels() ?? []
                let all = self.captures.mapValues { $0.levels() }
                self.inputLevels = all
                if self.detecting {
                    for (uid, l) in all {
                        var peaks = self.detectPeaks[uid] ?? Array(repeating: 0, count: l.count)
                        for i in l.indices where i < peaks.count { peaks[i] = max(peaks[i], l[i]) }
                        self.detectPeaks[uid] = peaks
                    }
                }
            }
        }
    }

    /// What `track` has recorded so far in the current take: peaks, beats per peak, and the beat
    /// (on the take's unwrapped timeline) its first peak belongs to. Timed exactly as the finished
    /// take will be placed (the transport's start, input latency, the recording offset), so the
    /// count-in and anything before the take's start fall before `firstBeat` + the skipped peaks.
    /// Nil until the transport has started (during the count-in).
    public func livePeaks(for track: Track) -> (peaks: [Float], beatsPerPeak: Double, firstBeat: Double)? {
        guard isRecording, armed.contains(track.id), let d = inputDevice(of: track), let cap = captures[d.uid],
              let ch = track.audioInput?.channel, let anchor = studio?.core.status.recordAnchor else { return nil }
        let first = cap.takeFirstHostTime
        guard first != 0, let peaks = cap.livePeaks(channel: ch) else { return nil }
        let spb = 60 / anchor.tempo
        let latency = cap.inputLatency + offset(for: d.uid) / 1000
        let firstSeconds = (Double(first) - Double(anchor.hostTime)) / TimeAnchor.ticksPerSecond - latency
        return (peaks, Double(AudioCapture.peakBucket) / cap.sampleRate / spb, anchor.beat + firstSeconds / spb)
    }

    /// How far the take has got, in beats on its unwrapped timeline (past the loop end when it
    /// wraps). Nil during the count-in, before the transport starts.
    public var takeElapsedBeats: Double? {
        guard isRecording, let anchor = studio?.core.status.recordAnchor else { return nil }
        return max(0, anchor.beat(at: mach_absolute_time()) - anchor.beat)
    }

    /// The loop the current take wraps around, if any.
    public var takeLoopRegion: (start: Double, end: Double)? { takeLoop }

    /// Live input level of `track`'s channel, or nil when its input isn't open.
    public func inputLevel(of track: Track) -> Float? {
        guard let d = inputDevice(of: track), let l = inputLevels[d.uid], let ch = track.audioInput?.channel, ch < l.count else { return nil }
        return l[ch]
    }

    /// Whether `channel` of `d` has signal right now (above about −50 dBFS).
    public func hasSignal(_ d: AudioInputDevice, _ channel: Int) -> Bool {
        guard let l = inputLevels[d.uid], channel < l.count else { return false }
        return l[channel] > 0.003
    }

    /// Listens on every interface for a few seconds while the user plays, then sets `trackID`'s
    /// input to the channel with the most signal.
    public func detectInput(_ trackID: String, seconds: Double = 3) {
        guard !isRecording, !detecting else { return }
        refreshDevices()
        detecting = true
        detectPeaks = [:]
        message = "Listening on every input for \(Int(seconds)) seconds: play your instrument now."
        updateInput()
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in self?.finishDetect(trackID) }
    }

    private func finishDetect(_ trackID: String) {
        guard detecting else { return }
        detecting = false
        var best: (d: AudioInputDevice, ch: Int, peak: Float)?
        for (uid, peaks) in detectPeaks {
            guard let d = devices.first(where: { $0.uid == uid }) else { continue }
            for (c, pk) in peaks.enumerated() where pk > (best?.peak ?? 0.003) { best = (d, c, pk) }
        }
        detectPeaks = [:]
        if let b = best {
            setInput(trackID, device: b.d, channel: b.ch)
            message = String(format: "Found it: %@ input %d (%@), peaking at %.0f dB.", b.d.name, b.ch + 1, b.d.label(b.ch), 20 * log10(Double(b.peak)))
        } else {
            message = "No signal on any input. Check the cable, the interface's gain knob and its input switch (line/instrument), then try again."
        }
        updateInput()
    }

    /// Closes the Record tab's device (armed tracks reopen it if they record from it).
    private func closeInput() {
        meterTimer?.invalidate()
        meterTimer = nil
        if let d = device { captures[d.uid] = nil }
        levels = []
    }

    // MARK: Arming

    public func isArmed(_ trackID: String) -> Bool { armed.contains(trackID) }

    public func setArmed(_ trackID: String, _ on: Bool) {
        if on, let t = studio?.project.tracks.first(where: { $0.id == trackID }), let input = t.audioInput, !input.isAssigned {
            message = "Choose an input for \(t.name) first: click its input button, or pick it on an input in Record."
            return
        }
        if on { armed.insert(trackID) } else { armed.remove(trackID) }
        updateInput()
    }

    public func toggleArm(_ trackID: String) { setArmed(trackID, !armed.contains(trackID)) }

    /// Arms the audio track recording from `channel` of the Record tab's device, creating one if there isn't any.
    public func armInput(_ channel: Int, _ on: Bool) {
        guard let studio else { return }
        let existing = tracks(for: channel)
        if on {
            let id = existing.first?.id ?? studio.addAudioTrack(channel: channel, name: device?.label(channel), device: device)
            setArmed(id, true)
        } else {
            for t in existing { setArmed(t.id, false) }
        }
    }

    /// Records `channel` from `sourceID`'s synth (nil: plain input), making an audio track for it if needed.
    public func setSource(channel: Int, _ sourceID: String?) {
        guard let studio else { return }
        let src = sourceID.flatMap { id in studio.project.tracks.first { $0.id == id } }
        var existing = tracks(for: channel)
        if existing.isEmpty {
            _ = studio.addAudioTrack(channel: channel, name: src.map { "\($0.name) audio" } ?? device?.label(channel), device: device)
            existing = tracks(for: channel)
        }
        studio.mutate { p in
            for t in existing {
                guard let i = p.trackIndex(id: t.id) else { continue }
                p.tracks[i].audioInput?.source = src?.id
            }
        }
    }

    /// Audio tracks that record a MIDI track's external synth.
    public var synthTracks: [Track] {
        studio?.project.tracks.filter { t in t.audioInput?.source.map { id in studio?.project.trackIndex(id: id) != nil } ?? false } ?? []
    }

    /// Arms (or disarms) every audio track that records a synth.
    public func armSynths(_ on: Bool) {
        for t in synthTracks { setArmed(t.id, on) }
    }

    /// Audio tracks recording `channel` of the Record tab's device.
    public func tracks(for channel: Int) -> [Track] {
        studio?.project.tracks.filter { t in
            t.audioInput.map { $0.isAssigned && $0.channel == channel } ?? false && inputDevice(of: t)?.uid == device?.uid
        } ?? []
    }

    var armedAudioTracks: [Track] {
        studio?.project.tracks.filter { $0.isAudio && armed.contains($0.id) } ?? []
    }

    /// Tells the MIDI router which tracks take live MIDI now: the armed MIDI tracks listening on
    /// a note's channel, or the selected track when none are armed.
    func refreshMIDIRoute() {
        guard let studio else { return }
        let armedTracks = armedMIDITracks.map { (id: $0.id, channel: $0.midiInChannel) }
        let sel = studio.selectedTrackID.flatMap { id in studio.project.trackIndex(id: id).map { studio.project.tracks[$0] } }
        router.update(armed: armedTracks, fallback: sel.flatMap { $0.isAudio ? nil : $0.id })
    }

    var armedMIDITracks: [Track] {
        studio?.project.tracks.filter { !$0.isAudio && armed.contains($0.id) } ?? []
    }

    // MARK: Takes

    /// Starts a take (and the transport, if it's stopped). While playing this punches in.
    public func startTake() {
        guard let studio, !isRecording else { return }
        if armed.isEmpty { autoArm() }
        if armed.isEmpty {
            message = "Arm a track or an input first."
            return
        }
        // Without microphone access the inputs stay closed (or deliver silence): ask first, and
        // start the take once it's allowed, rather than recording nothing.
        if !armedAudioTracks.isEmpty && audioEnabled {
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized: break
            case .notDetermined:
                message = "Allow Phase to use the audio inputs; the take starts as soon as you do."
                AVCaptureDevice.requestAccess(for: .audio) { ok in
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        self.permission = AVCaptureDevice.authorizationStatus(for: .audio)
                        if ok { self.message = nil; self.startTake() } else {
                            self.message = "Phase can't hear the inputs: allow it under System Settings › Privacy & Security › Microphone."
                        }
                    }
                }
                return
            default:
                permission = AVCaptureDevice.authorizationStatus(for: .audio)
                message = "Phase can't hear the inputs: allow it under System Settings › Privacy & Security › Microphone, then record again."
                return
            }
        }
        isRecording = true
        updateInput()
        let audioTracks = armedAudioTracks
        let unheard = beginCaptureTakes()
        if !unheard.isEmpty {
            message = message ?? "No audio input is open for \(unheard.sorted().joined(separator: ", ")); recording the rest."
        }
        midiNotes = [:]
        midiHeld = [:]
        if studio.project.loopFollowsSong == true && studio.project.loopEnabled {
            resumeLoop = true
            studio.mutate(coalesce: "take-loop") { $0.loopEnabled = false }
        }
        let p = studio.project
        takeLoop = p.loopEnabled && p.loopEnd > p.loopStart && studio.live.beat < p.loopEnd ? (p.loopStart, p.loopEnd) : nil
        // The synths being recorded have to play: unmute their MIDI tracks for the take.
        takeSources = [:]
        for t in audioTracks {
            if let id = t.audioInput?.source, let i = p.trackIndex(id: id) { takeSources[id] = p.tracks[i].mute }
        }
        if takeSources.values.contains(true) {
            studio.mutate { p in for id in takeSources.keys { if let i = p.trackIndex(id: id) { p.tracks[i].mute = false } } }
        }
        studio.core.send(.setRecording(true))
        takeStart = studio.live.beat
        takeStartedAt = Date()
        if !studio.live.isPlaying {
            // The take's anchor is set when the transport actually starts, after the count-in.
            if countInBars > 0 { studio.countIn(bars: countInBars) } else { studio.play() }
        }
    }

    /// Starts the take on every open input with armed tracks that isn't taking yet. Returns the
    /// names of armed tracks whose input isn't open.
    private func beginCaptureTakes() -> [String] {
        var unheard: [String] = []
        for (uid, list) in Dictionary(grouping: armedAudioTracks, by: { inputDevice(of: $0)?.uid ?? "" }) {
            guard let cap = captures[uid] else { unheard += list.map(\.name); continue }
            guard !cap.isTaking else { continue }
            var names: [Int: String] = [:]
            for t in list { names[t.audioInput!.channel] = names[t.audioInput!.channel] ?? t.name }
            do {
                try cap.beginTake(channels: Array(Set(names.keys)).sorted(), directory: recordingsFolder(), names: names)
            } catch {
                message = error.localizedDescription
            }
        }
        return unheard
    }

    /// Record pressed with nothing armed: arm the selected track if it can record, or the only
    /// audio track that has an input.
    private func autoArm() {
        guard let studio else { return }
        let tracks = studio.project.tracks
        if let id = studio.selectedTrackID, let t = tracks.first(where: { $0.id == id }), !t.isAudio || (t.audioInput?.isAssigned ?? false) {
            setArmed(t.id, true)
            return
        }
        let ready = tracks.filter { $0.isAudio && ($0.audioInput?.isAssigned ?? false) }
        if ready.count == 1 { setArmed(ready[0].id, true) }
    }

    /// Ends the take and places what was recorded; the transport keeps going (punch out).
    public func finishTake() {
        guard let studio, isRecording else { return }
        isRecording = false
        let stopHost = mach_absolute_time()
        let takes = captures.map { uid, cap in (uid: uid, channels: cap.endTake(), latency: cap.inputLatency) }
        studio.core.send(.setRecording(false))
        let anchor = studio.core.status.recordAnchor
        takeStart = nil
        takeStartedAt = nil
        updateInput()
        guard let anchor else {
            resumeSongLoop()
            restoreSources(recorded: [])
            message = studio.live.countIn > 0 ? "Stopped during the count-in; nothing was recorded."
                : "Nothing was recorded: the audio engine isn't running."
            return
        }
        takeCount += 1
        place(takes, midiUntil: stopHost, anchor: anchor)
        resumeSongLoop()
    }

    /// Puts the song loop back on after a take (it then covers what was just recorded).
    private func resumeSongLoop() {
        guard resumeLoop, let studio else { return }
        resumeLoop = false
        if studio.project.loopFollowsSong == true { studio.mutate(coalesce: "take-loop") { $0.loopEnabled = true } }
    }

    public func toggleTake() { isRecording ? finishTake() : startTake() }

    private func place(_ takes: [(uid: String, channels: [TakeChannel], latency: Double)], midiUntil stopHost: UInt64, anchor: TimeAnchor) {
        guard let studio else { return }
        let spb = 60 / anchor.tempo
        // Close notes still held at the end of the take.
        for (track, held) in midiHeld {
            for (pitch, h) in held { midiNotes[track, default: []].append((pitch, h.velocity, h.on, stopHost)) }
        }
        midiHeld = [:]

        var placed: [String] = []
        var silent: [String] = []
        var recordedSources: Set<String> = []
        var passes = 0
        let loop = takeLoop.flatMap { anchor.beat < $0.end ? $0 : nil }
        studio.mutate { p in
            for take in takes {
                let latency = take.latency + offset(for: take.uid) / 1000
                for ch in take.channels {
                    for ti in p.tracks.indices where p.tracks[ti].audioInput?.channel == ch.channel && armed.contains(p.tracks[ti].id)
                        && inputDevice(of: p.tracks[ti])?.uid == take.uid {
                        let n = studio.recorderPlaceAudio(&p, track: ti, take: ch, anchor: anchor, latency: latency, spb: spb,
                                                          loop: loop, name: "Take \(takeCount)")
                        guard n > 0 else { continue }
                        passes = max(passes, n)
                        placed.append(p.tracks[ti].name)
                        if ch.peak < 0.0005 { silent.append("\(p.tracks[ti].name) (input \(ch.channel + 1))") }
                        if let src = p.tracks[ti].audioInput?.source { recordedSources.insert(src) }
                    }
                }
            }
            let bpb = Double(p.beatsPerBar)
            for (trackID, notes) in midiNotes where !notes.isEmpty {
                guard let ti = p.trackIndex(id: trackID) else { continue }
                // Looping folds each pass onto the loop; the last pass that played anything is kept.
                var beats = notes.map { n -> (pitch: Int, velocity: Double, on: Double, off: Double, pass: Int) in
                    let on = anchor.beat(at: n.on), off = anchor.beat(at: n.off)
                    guard let loop, on >= loop.end else { return (n.pitch, n.velocity, on, loop.map { min(off, $0.end) } ?? off, 0) }
                    let len = loop.end - loop.start
                    let k = ((on - loop.end) / len).rounded(.down)
                    let folded = loop.start + (on - loop.end - k * len)
                    return (n.pitch, n.velocity, folded, min(folded + (off - on), loop.end), Int(k) + 1)
                }
                let lastPass = beats.map(\.pass).max()!
                passes = max(passes, lastPass + 1)
                beats = beats.filter { $0.pass == lastPass }
                let first = max(0, beats.map(\.on).min()!), last = beats.map(\.off).max()!
                let start = floor(first / bpb) * bpb
                let end = max(start + bpb, ceil(last / bpb) * bpb)
                let id = p.makeId("c")
                let clipNotes = beats.map { Note(pitch: $0.pitch, start: max(0, $0.on - start), duration: max(0.01, $0.off - $0.on), velocity: $0.velocity) }
                    .sorted { ($0.start, $0.pitch) < ($1.start, $1.pitch) }
                p.tracks[ti].clips.append(Clip(id: id, name: "Take \(takeCount)", start: start, length: end - start, notes: clipNotes))
                p.tracks[ti].clips.sort { $0.start < $1.start }
                placed.append(p.tracks[ti].name)
            }
        }
        midiNotes = [:]
        let muted = restoreSources(recorded: recordedSources)
        if placed.isEmpty {
            message = "Take \(takeCount): nothing came in."
        } else {
            var m = "Take \(takeCount) → \(Array(Set(placed)).sorted().joined(separator: ", "))"
            if passes > 1 { m += " · \(passes) loop passes, kept the last" }
            if !muted.isEmpty { m += " · muted \(muted.joined(separator: ", ")) (MIDI)" }
            if !silent.isEmpty {
                m += " · no signal on \(silent.joined(separator: ", ")): check the cable, gain and channel"
                if permission != .authorized { m += ", and microphone access in System Settings › Privacy & Security" }
            }
            message = m
        }
    }

    /// After a take: mutes the MIDI tracks whose synths were just recorded (when that's on) and puts
    /// the others' mute back as it was. Returns the names of the tracks muted.
    @discardableResult
    private func restoreSources(recorded: Set<String>) -> [String] {
        guard let studio, !takeSources.isEmpty else { return [] }
        let sources = takeSources
        takeSources = [:]
        var muted: [String] = []
        let changes = sources.compactMap { id, wasMuted -> (Int, Bool)? in
            guard let i = studio.project.trackIndex(id: id) else { return nil }
            let mute = recorded.contains(id) && muteSourcesAfterTake ? true : wasMuted
            if mute && !wasMuted { muted.append(studio.project.tracks[i].name) }
            return studio.project.tracks[i].mute == mute ? nil : (i, mute)
        }
        if !changes.isEmpty { studio.mutate { p in for (i, m) in changes { p.tracks[i].mute = m } } }
        return muted.sorted()
    }

    /// Where takes are written: next to the saved project, or in ~/Music/Phase/Recordings.
    public func recordingsFolder() -> URL {
        if let url = studio?.fileURL {
            let name = url.deletingPathExtension().lastPathComponent
            return url.deletingLastPathComponent().appendingPathComponent("\(name) Recordings", isDirectory: true)
        }
        let music = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music")
        return music.appendingPathComponent("Phase/Recordings", isDirectory: true)
    }

    // MARK: Calibration

    /// Measures the real delay from the timeline to the input: plays five notes on `trackID`
    /// (through its MIDI output if it has one), listens on input `channel`, and sets `offsetMs`
    /// to the median delay. `done` gets the per-note delays in ms, or nil on failure.
    public func calibrate(channel: Int, device d: AudioInputDevice? = nil, trackID: String, done: ((Result<[Double], StudioError>) -> Void)? = nil) {
        if let d, !isRecording, !calibrating { select(d) } // the offset belongs to the device it measures
        let wasOpen = panelOpen
        func fail(_ m: String) {
            message = m
            setPanelOpen(wasOpen)
            done?(.failure(StudioError(m)))
        }
        guard let studio, let ti = studio.project.trackIndex(id: trackID) else { return fail("Pick a track to play the test notes.") }
        guard !isRecording, !calibrating else { return fail("Finish the take first.") }
        panelOpen = true // keep the input open for the duration
        updateInput()
        guard let cap = capture else { return fail(message ?? "No audio input is open.") }
        let track = studio.project.tracks[ti]
        let pitch = track.patch.engine == .drums && track.midiOut == nil ? 37 : 60
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PhaseCalibration", isDirectory: true)
        do { try cap.beginTake(channels: [channel], directory: dir, names: [channel: "calibration"]) } catch {
            return fail(error.localizedDescription)
        }
        calibrating = true
        message = "Calibrating: listening for \(track.name) on \(device?.label(channel) ?? "the input")…"
        Task { @MainActor in
            var pings: [UInt64] = []
            try? await Task.sleep(nanoseconds: 300_000_000)
            for _ in 0..<5 {
                let before = studio.core.status.pingCount
                studio.core.send(.ping(track: trackID, pitch: pitch, velocity: 1, duration: 0.15))
                try? await Task.sleep(nanoseconds: 650_000_000)
                let st = studio.core.status
                if st.pingCount > before { pings.append(st.lastPing) }
            }
            try? await Task.sleep(nanoseconds: 200_000_000)
            let take = cap.endTake().first
            calibrating = false
            if let take { try? FileManager.default.removeItem(at: take.url) }
            guard let take, !pings.isEmpty else { return fail("Calibration failed: the audio engine isn't running.") }
            let delays = Recorder.measureDelays(take.data, firstHostTime: take.firstHostTime, inputLatency: cap.inputLatency, pings: pings)
            guard delays.count >= 3 else {
                return fail("Calibration couldn't hear \(track.name) on \(self.device?.label(channel) ?? "the input"). Turn it up, or use a sharper sound.")
            }
            let sorted = delays.sorted(), median = sorted[sorted.count / 2] * 1000
            let spread = (sorted.last! - sorted.first!) * 1000
            offsetMs = (median * 10).rounded() / 10
            setPanelOpen(wasOpen)
            message = String(format: "Calibrated: %.1f ms%@", median, spread > 3 ? String(format: " (notes varied by %.1f ms)", spread) : "")
            done?(.success(delays.map { $0 * 1000 }))
        }
    }

    /// Delay (seconds) from each ping to its onset in `data`: positive when the sound came in later
    /// than the timeline says it should have. Pings with no clear onset are skipped.
    nonisolated static func measureDelays(_ data: SampleData, firstHostTime: UInt64, inputLatency: Double, pings: [UInt64]) -> [Double] {
        let sr = data.sampleRate, x = data.samples
        var out: [Double] = []
        for p in pings {
            // Where the onset would be with no error.
            let expected = (Double(p) - Double(firstHostTime)) / TimeAnchor.ticksPerSecond * sr + inputLatency * sr
            let lo = max(0, Int(expected - 0.08 * sr)), hi = min(data.count, Int(expected + 0.4 * sr))
            guard hi - lo > 64 else { continue }
            var peak: Float = 0
            for k in lo..<hi { peak = max(peak, abs(x[k])) }
            // Noise floor from the 60 ms before the window.
            let n0 = max(0, lo - Int(0.06 * sr))
            var noise: Float = 0
            for k in n0..<lo { noise = max(noise, abs(x[k])) }
            if lo - n0 < 32 { noise = 0 }
            guard peak > max(noise * 4, 0.002) else { continue }
            let threshold = max(peak * 0.2, noise * 2)
            guard let k = (lo..<hi).first(where: { abs(x[$0]) > threshold }) else { continue }
            out.append((Double(k) - expected) / sr)
        }
        return out
    }

    // MARK: MIDI input

    /// Routes a live note to the armed MIDI tracks listening on `channel` (or the selected track
    /// when none are armed), and records it during a take.
    /// The note already sounds (the router sent it to `targets` from the MIDI thread); this shows
    /// it and records it during a take.
    func midiInput(pitch: Int, velocity: Double, channel: Int, hostTime: UInt64, targets: [String]) {
        guard let studio else { return }
        if velocity > 0 { midiSeen[channel] = Date() }
        if velocity > 0 {
            for id in targets {
                studio.showHeld(track: id, pitch: pitch, on: true)
                if isRecording && armed.contains(id) {
                    if let h = midiHeld[id]?[pitch] { midiNotes[id, default: []].append((pitch, h.velocity, h.on, hostTime)) }
                    midiHeld[id, default: [:]][pitch] = (velocity, hostTime)
                }
            }
        } else {
            for id in targets {
                studio.showHeld(track: id, pitch: pitch, on: false)
                if let h = midiHeld[id]?.removeValue(forKey: pitch) {
                    midiNotes[id, default: []].append((pitch, h.velocity, h.on, hostTime))
                }
            }
        }
    }
}

extension Studio {
    /// Lays a recorded channel onto an audio track, replacing whatever audio it covers. With a loop,
    /// each pass around it is laid over the loop in turn, so the last pass ends up on top (the
    /// stretch a partial last pass didn't reach keeps the pass before). Returns the passes laid.
    @discardableResult
    func recorderPlaceAudio(_ p: inout Project, track ti: Int, take: TakeChannel, anchor: TimeAnchor, latency: Double, spb: Double,
                            loop: (start: Double, end: Double)? = nil, name: String) -> Int {
        AudioPool.insert(take.data, path: take.url.path)
        // Beats on the unwrapped timeline of the take: the first sample, and the end.
        let firstSeconds = (Double(take.firstHostTime) - Double(anchor.hostTime)) / TimeAnchor.ticksPerSecond - latency
        let first = anchor.beat + firstSeconds / spb
        let last = first + take.data.seconds / spb
        // Drop what came in before the transport reached the take's start.
        var from = max(first, anchor.beat)
        var passes = 0
        while last - from > 0.01 {
            var to = last, at = from
            if let loop, loop.end > loop.start {
                let len = loop.end - loop.start
                if from >= loop.end - 1e-9 {
                    let passStart = loop.end + ((from - loop.end) / len + 1e-9).rounded(.down) * len
                    at = loop.start + (from - passStart)
                    to = min(last, passStart + len)
                } else {
                    to = min(last, loop.end)
                }
            }
            if to - from > 0.01 {
                placeAudio(&p, track: ti, file: take.url.path, start: at, offset: (from - first) * spb, length: to - from, spb: spb, name: name)
                passes += 1
            }
            from = to
        }
        return passes
    }

    /// Puts `length` beats of `file` (from `offset` seconds in) at `start`, cutting away the audio it covers.
    private func placeAudio(_ p: inout Project, track ti: Int, file: String, start: Double, offset: Double, length: Double, spb: Double, name: String) {
        let end = start + length
        var clips: [Clip] = []
        for var c in p.tracks[ti].clips {
            guard c.audio != nil, c.end > start, c.start < end else { clips.append(c); continue }
            if c.start < start {
                var left = c
                left.length = start - c.start
                clips.append(left)
            }
            if c.end > end {
                if c.start < start { c.id = p.makeId("c") } // the left part keeps the id
                c.audio!.offset += (end - c.start) * spb
                c.length = c.end - end
                c.start = end
                clips.append(c)
            }
        }
        clips.append(Clip(id: p.makeId("c"), name: name, start: start, length: length, audio: AudioRegion(file: file, offset: offset)))
        clips.sort { $0.start < $1.start }
        p.tracks[ti].clips = clips
    }
}

/// Live MIDI routing, safe to call from CoreMIDI's thread: picks the tracks for a note and sends it
/// straight to the engine. Note-offs go wherever their note-on went.
public final class LiveMIDIRouter: @unchecked Sendable {
    private struct State {
        var armed: [(id: String, channel: Int?)] = []
        var fallback: String?
        /// Where each sounding note (channel × 128 + pitch) went.
        var sounding: [Int: [String]] = [:]
    }
    private let state = UnfairLock(initialState: State())
    private let engine = UnfairLock<EngineCore?>(initialState: nil)

    var core: EngineCore? {
        get { engine.withLock { $0 } }
        set { engine.withLock { $0 = newValue } }
    }

    func update(armed: [(id: String, channel: Int?)], fallback: String?) {
        state.withLock { $0.armed = armed; $0.fallback = fallback }
    }

    /// Velocity 0 is a note-off. Returns the tracks the note went to.
    @Sendable public func route(pitch: Int, velocity: Double, channel: Int) -> [String] {
        let key = channel * 128 + pitch
        let targets: [String] = state.withLock { s in
            if velocity > 0 {
                var t = s.armed.filter { $0.channel == nil || $0.channel == channel }.map(\.id)
                if s.armed.isEmpty, let f = s.fallback { t = [f] }
                s.sounding[key] = t
                return t
            }
            return s.sounding.removeValue(forKey: key) ?? []
        }
        guard let core else { return targets }
        for id in targets {
            core.send(velocity > 0 ? .noteOn(track: id, pitch: pitch, velocity: velocity) : .noteOff(track: id, pitch: pitch))
        }
        return targets
    }
}
