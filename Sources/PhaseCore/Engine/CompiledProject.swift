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
}

struct CompiledTrack {
    var id: String
    var patch: SynthPatch
    var effects: [EffectSlot]
    var gain: Double
    var pan: Double
    var events: [CompiledEvent]
    var audioClips: [CompiledAudioClip]
    var audible: Bool
    var midi: MIDITarget?
    var playInternal: Bool
}

/// An immutable, audio-thread-friendly snapshot of a project: clip notes flattened to
/// absolute-beat events sorted by time, mute/solo resolved to gains.
public struct CompiledProject {
    var tempo: Double
    var loopEnabled: Bool
    var loopStart: Double
    var loopEnd: Double
    var songEnd: Double
    var masterGain: Double
    var masterEffects: [EffectSlot]
    var tracks: [CompiledTrack]
    /// Loaded Audio Units by effect slot id.
    var plugins: [String: PluginRender]

    /// `midi` resolves track MIDI routes to live endpoints; without it (offline render) routes are ignored.
    public init(_ p: Project, midi: MIDIHub? = nil, plugins: [String: PluginRender] = [:]) {
        self.plugins = plugins
        tempo = max(p.tempo, 1)
        loopEnabled = p.loopEnabled && p.loopEnd > p.loopStart
        loopStart = p.loopStart
        loopEnd = p.loopEnd
        songEnd = p.songEnd
        masterGain = dbToGain(p.masterVolumeDb)
        masterEffects = p.masterEffects
        let anySolo = p.tracks.contains { $0.solo }
        tracks = p.tracks.map { t in
            var events: [CompiledEvent] = []
            var audioClips: [CompiledAudioClip] = []
            for clip in t.clips {
                if let a = clip.audio {
                    if let data = AudioPool.data(a.file) {
                        audioClips.append(CompiledAudioClip(start: clip.start, end: clip.end, offset: a.offset, data: data))
                    }
                    continue
                }
                if t.isAudio { continue }
                for n in clip.notes where n.start < clip.length && n.start >= 0 {
                    let dur = min(n.duration, clip.length - n.start)
                    events.append(CompiledEvent(beat: clip.start + n.start, pitch: n.pitch, velocity: n.velocity, duration: max(dur, 0.01)))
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
                                 audible: audible, midi: target, playInternal: target == nil || (t.midiOut?.playInternal ?? true))
        }
    }

    /// Render from `start` to `end` linearly with no looping (for export).
    func linear() -> CompiledProject {
        var c = self
        c.loopEnabled = false
        return c
    }
}
