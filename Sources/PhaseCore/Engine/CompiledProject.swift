import Foundation

struct CompiledEvent {
    var beat: Double
    var pitch: Int
    var velocity: Double
    var duration: Double
}

struct CompiledTrack {
    var id: String
    var patch: SynthPatch
    var effects: [EffectSlot]
    var gain: Double
    var pan: Double
    var events: [CompiledEvent]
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

    public init(_ p: Project) {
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
            for clip in t.clips {
                for n in clip.notes where n.start < clip.length && n.start >= 0 {
                    let dur = min(n.duration, clip.length - n.start)
                    events.append(CompiledEvent(beat: clip.start + n.start, pitch: n.pitch, velocity: n.velocity, duration: max(dur, 0.01)))
                }
            }
            events.sort { $0.beat < $1.beat }
            let audible = !t.mute && (!anySolo || t.solo)
            return CompiledTrack(id: t.id, patch: t.patch, effects: t.effects,
                                 gain: audible ? dbToGain(t.volumeDb) : 0, pan: t.pan, events: events)
        }
    }

    /// Render from `start` to `end` linearly with no looping (for export).
    func linear() -> CompiledProject {
        var c = self
        c.loopEnabled = false
        return c
    }
}
