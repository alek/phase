import Foundation

struct CompiledEvent {
    var beat: Double
    var pitch: Int
    var velocity: Double
    var duration: Double
}

struct CompiledAudioClip {
    var start: Double
    var end: Double
    /// Seconds into the file at `start`.
    var offset: Double
    var data: SampleData
    var gain: Float = 1
    /// Fade lengths in seconds.
    var fadeIn = 0.0
    var fadeOut = 0.0
}

struct CompiledBus {
    var id: String
    var effects: [EffectSlot]
    var gain: Double
    var pan: Double
}

struct CompiledTrack {
    var id: String
    var patch: SynthPatch
    var effects: [EffectSlot]
    var gain: Double
    var pan: Double
    var events: [CompiledEvent]
    var audioClips: [CompiledAudioClip]
    /// The sampler's file, loaded here (off the audio thread).
    var sample: SampleData?
    var audible: Bool
    var midi: MIDITarget?
    var playInternal: Bool
    /// Index into `CompiledProject.buses`, or nil for the master.
    var bus: Int?
}

/// An immutable, audio-thread-friendly snapshot of a project: clip notes flattened to
/// absolute-beat events sorted by time, mute/solo resolved to gains.
public struct CompiledProject {
    var tempo: Double
    /// Tempo over the song (section tempos and ramps).
    var tempoMap: TempoMap
    var loopEnabled: Bool
    var loopStart: Double
    var loopEnd: Double
    var songEnd: Double
    var masterGain: Double
    var masterEffects: [EffectSlot]
    var tracks: [CompiledTrack]
    var buses: [CompiledBus]
    var beatsPerBar: Int
    /// Loaded Audio Units by effect slot id.
    var plugins: [String: PluginRender]

    /// `midi` resolves track MIDI routes to live endpoints; without it (offline render) routes are ignored.
    public init(_ p: Project, midi: MIDIHub? = nil, plugins: [String: PluginRender] = [:]) {
        self.plugins = plugins
        tempo = max(p.tempo, 1)
        tempoMap = TempoMap(p)
        let grooves = GrooveMap(p)
        loopEnabled = p.loopEnabled && p.loopEnd > p.loopStart
        loopStart = p.loopStart
        loopEnd = p.loopEnd
        songEnd = p.songEnd
        masterGain = dbToGain(p.masterVolumeDb)
        masterEffects = p.masterEffects
        beatsPerBar = max(1, p.beatsPerBar)
        let busList = p.busList
        buses = busList.map { CompiledBus(id: $0.id, effects: $0.effects, gain: $0.mute ? 0 : dbToGain($0.volumeDb), pan: $0.pan) }
        let anySolo = p.tracks.contains { $0.solo }
        tracks = p.tracks.enumerated().map { ti, t in
            var events: [CompiledEvent] = []
            var audioClips: [CompiledAudioClip] = []
            for clip in t.clips {
                if let a = clip.audio {
                    if let data = AudioPool.data(a.file) {
                        audioClips.append(CompiledAudioClip(start: clip.start, end: clip.end, offset: a.offset, data: data,
                                                            gain: Float(dbToGain(a.gainDb ?? 0)), fadeIn: max(0, a.fadeIn ?? 0), fadeOut: max(0, a.fadeOut ?? 0)))
                    }
                    continue
                }
                if t.isAudio { continue }
                for (ni, n) in clip.notes.enumerated() where n.start < clip.length && n.start >= 0 {
                    let dur = min(n.duration, clip.length - n.start)
                    let start = clip.start + n.start
                    // Section grooves move notes (swing, push, humanizing) as the track allows.
                    let g = grooves.apply(start: start, end: start + max(dur, 0.01), velocity: n.velocity, amount: t.grooveAmount ?? 1,
                                          seed: UInt64(ti) << 40 ^ (clip.id.utf8.reduce(UInt64(14695981039346656037)) { ($0 ^ UInt64($1)) &* 1099511628211 } & 0xFFFFFF) << 16 ^ UInt64(ni))
                    events.append(CompiledEvent(beat: g.start, pitch: n.pitch, velocity: g.velocity, duration: max(g.end - g.start, 0.01)))
                }
            }
            events.sort { $0.beat < $1.beat }
            let audible = !t.mute && (!anySolo || t.solo)
            var target: MIDITarget?
            if let route = t.midiOut, !t.isAudio, let dest = midi?.resolve(route.device) {
                target = MIDITarget(endpoint: dest.endpoint, isVirtual: dest.isVirtual, channel: UInt8(route.channel - 1))
            }
            return CompiledTrack(id: t.id, patch: t.patch, effects: t.effects,
                                 gain: audible ? dbToGain(t.volumeDb) : 0, pan: t.pan, events: events, audioClips: audioClips,
                                 sample: t.patch.engine == .sampler ? t.patch.sampler.file.flatMap { AudioPool.data($0) } : nil,
                                 audible: audible, midi: target, playInternal: target == nil || (t.midiOut?.playInternal ?? true),
                                 bus: t.output.flatMap { id in busList.firstIndex { $0.id == id } })
        }
    }

    /// Render from `start` to `end` linearly with no looping (for export).
    func linear() -> CompiledProject {
        var c = self
        c.loopEnabled = false
        return c
    }
}
