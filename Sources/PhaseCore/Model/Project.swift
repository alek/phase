import Foundation

/// A note inside a clip. `start` and `duration` are in beats relative to the clip start.
public struct Note: Codable, Equatable, Sendable {
    public var pitch: Int
    public var start: Double
    public var duration: Double
    public var velocity: Double

    public init(pitch: Int, start: Double, duration: Double, velocity: Double = 0.8) {
        self.pitch = pitch; self.start = start; self.duration = duration; self.velocity = velocity
    }
}

/// Recorded audio played by a clip: a mono file, read from `offset` seconds in at the clip start.
public struct AudioRegion: Codable, Equatable, Sendable {
    /// Absolute path of the audio file.
    public var file: String
    public var offset: Double
    /// Clip gain in dB, applied at playback (nil = 0).
    public var gainDb: Double?
    /// Fade-in and fade-out lengths in seconds, applied at playback (nil = none).
    public var fadeIn: Double?
    public var fadeOut: Double?

    public init(file: String, offset: Double = 0) {
        self.file = file; self.offset = offset
    }
}

/// A block of notes (or, on audio tracks, recorded audio) placed on a track's timeline.
/// `start` and `length` are in beats.
public struct Clip: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var start: Double
    public var length: Double
    public var notes: [Note]
    public var audio: AudioRegion?

    public init(id: String, name: String, start: Double, length: Double, notes: [Note] = [], audio: AudioRegion? = nil) {
        self.id = id; self.name = name; self.start = start; self.length = length; self.notes = notes; self.audio = audio
    }

    public var end: Double { start + length }
}

public enum EffectKind: String, Codable, CaseIterable, Sendable {
    case drive, bitcrush, chorus, phaser, delay, reverb, eq, compressor, autofilter, limiter, width
    case parametric, multiband, glue, deesser, tape, exciter, transient, gate, clipper, utility
    /// Beat-synced buffer glitcher: stutter, reverse, tape stop, scatter, freeze, chop, crush.
    case glitch
    /// Lush modulated FDN hall reverb with predelay and long tails.
    case hall
    /// String-machine ensemble chorus (three swept delays).
    case ensemble
    /// An Audio Unit effect installed on the Mac (`EffectSlot.plugin`).
    case plugin
    /// A native Phase plugin (.phaseplugin, `EffectSlot.native`); params are keyed by its param ids.
    case native
}

/// An Audio Unit effect in a chain: which component, and its saved settings.
public struct PluginRef: Codable, Equatable, Sendable {
    public var name: String
    public var manufacturer: String
    /// AudioComponentDescription type, subtype and manufacturer codes.
    public var type: UInt32
    public var subtype: UInt32
    public var maker: UInt32
    /// The plugin's full state (`AUAudioUnit.fullStateForDocument`) as a binary plist.
    public var state: Data?

    public init(name: String, manufacturer: String, type: UInt32, subtype: UInt32, maker: UInt32, state: Data? = nil) {
        self.name = name; self.manufacturer = manufacturer
        self.type = type; self.subtype = subtype; self.maker = maker; self.state = state
    }
}

public struct EffectSlot: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var kind: EffectKind
    public var enabled: Bool
    public var params: [String: Double]
    /// Set when `kind` is `.plugin`.
    public var plugin: PluginRef?
    /// Plugin id when `kind` is `.native`.
    public var native: String?

    public init(id: String, kind: EffectKind, enabled: Bool = true, params: [String: Double]? = nil, plugin: PluginRef? = nil, native: String? = nil) {
        self.id = id; self.kind = kind; self.enabled = enabled
        self.params = params ?? EffectCatalog.defaults(kind)
        self.plugin = plugin
        self.native = native
    }

    /// What the chain shows: the plugin's name, or the effect kind.
    public var title: String {
        if kind == .native, let id = native { return NativePlugins.shared.plugin(id: id)?.name ?? id }
        return plugin?.name ?? EffectCatalog.title(kind)
    }

    public func value(_ name: String) -> Double {
        params[name] ?? EffectCatalog.specs(for: self).first { $0.name == name }?.defaultValue ?? 0
    }
}

/// The audio input channel an audio track records from.
public struct AudioInput: Codable, Equatable, Sendable {
    /// 0-based channel of `device`.
    public var channel: Int
    /// The MIDI track whose external synth is wired to this input: it plays (unmuted) while the
    /// track records, and is muted after the take so the part doesn't sound twice.
    public var source: String?
    /// CoreAudio UID of the interface this track records from; nil follows the Record tab's device.
    public var device: String?
    /// The interface's name, to find it again where the UID differs (another Mac).
    public var deviceName: String?
    /// True until an input is picked for a track added without one.
    public var unassigned: Bool?

    public init(channel: Int, source: String? = nil, device: String? = nil, deviceName: String? = nil) {
        self.channel = max(0, channel)
        self.source = source
        self.device = device
        self.deviceName = deviceName
    }

    /// An audio track's input before one is chosen: it plays its clips but records nothing.
    public static var noInput: AudioInput {
        var a = AudioInput(channel: 0)
        a.unassigned = true
        return a
    }

    public var isAssigned: Bool { unassigned != true }
}

/// Sends a track's notes to an external MIDI destination.
public struct MIDIRoute: Codable, Equatable, Sendable {
    /// Destination display name (portable across machines; resolved at playback).
    public var device: String
    /// MIDI channel 1–16.
    public var channel: Int
    /// Also play the track's internal synth.
    public var playInternal: Bool

    public init(device: String, channel: Int = 1, playInternal: Bool = false) {
        self.device = device
        self.channel = min(max(channel, 1), 16)
        self.playInternal = playInternal
    }
}

public struct Track: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var colorIndex: Int
    public var patch: SynthPatch
    public var volumeDb: Double
    public var pan: Double
    public var mute: Bool
    public var solo: Bool
    public var effects: [EffectSlot]
    public var clips: [Clip]
    public var midiOut: MIDIRoute?
    /// Set on audio tracks, which play recorded audio instead of a synth.
    public var audioInput: AudioInput?
    /// MIDI channel (1–16) this track records and plays from when armed; nil takes every channel.
    public var midiInChannel: Int?
    /// Key or scale(s) the part is written in, e.g. "A minor" or "D dorian → F lydian".
    public var key: String?
    /// Why the part is in that key and what it does in the song, usually written by Claude.
    public var about: String?
    /// The chords (and scales) the part plays over, by song beat; the fretboard follows it.
    public var chart: HarmonyChart?
    /// Id of the bus this track plays into; nil plays straight into the master.
    public var output: String?
    /// How much of the section groove (swing, push, humanizing) the track takes, 0…1; nil is 1.
    public var grooveAmount: Double?
    /// Restricts entered notes to the key at that point in the song (section key, else the track's).
    public var scaleLock: Bool?
    /// Melody track this track harmonizes.
    public var harmonyOf: String?

    public var isAudio: Bool { audioInput != nil }

    public init(id: String, name: String, colorIndex: Int, patch: SynthPatch = SynthPatch()) {
        self.id = id; self.name = name; self.colorIndex = colorIndex; self.patch = patch
        volumeDb = -6; pan = 0; mute = false; solo = false; effects = []; clips = []
    }
}

/// Chords, and optionally the scale to play over each, at song beats. With `loop` the chart repeats
/// every that many beats from its first mark, for parts built from a repeated clip.
public struct HarmonyChart: Codable, Equatable, Sendable {
    public struct Mark: Codable, Equatable, Sendable {
        public var beat: Double
        public var chord: String
        public var scale: String?

        public init(beat: Double, chord: String, scale: String? = nil) {
            self.beat = beat; self.chord = chord; self.scale = scale
        }
    }

    /// Sorted by beat.
    public var marks: [Mark]
    public var loop: Double?

    public init(marks: [Mark], loop: Double? = nil) {
        self.marks = marks.sorted { $0.beat < $1.beat }
        self.loop = loop.flatMap { $0 > 0 ? $0 : nil }
    }

    /// The mark in effect at `beat`, or nil before the first one.
    public func mark(at beat: Double) -> Mark? {
        guard let first = marks.first else { return nil }
        var b = beat
        if let loop, b >= first.beat + loop { b = first.beat + (b - first.beat).truncatingRemainder(dividingBy: loop) }
        return marks.last { $0.beat <= b + 1e-6 }
    }
}

/// A submix: the tracks routed to it are summed, run through its effect chain, and then go to
/// the master. Effects here (a glitch, a shared reverb) touch only those tracks.
public struct Bus: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var colorIndex: Int
    public var effects: [EffectSlot]
    public var volumeDb: Double
    public var pan: Double
    public var mute: Bool

    public init(id: String, name: String, colorIndex: Int = 0) {
        self.id = id; self.name = name; self.colorIndex = colorIndex
        effects = []; volumeDb = 0; pan = 0; mute = false
    }
}

public struct Project: Codable, Equatable, Sendable {
    public var name: String
    public var tempo: Double
    public var beatsPerBar: Int
    public var beatUnit: Int
    public var loopEnabled: Bool
    public var loopStart: Double
    public var loopEnd: Double
    /// The loop spans the whole song and grows with it, until a loop is set by hand.
    /// (Optional so older project files, which set their loop by hand, still open.)
    public var loopFollowsSong: Bool?
    public var masterVolumeDb: Double
    public var masterEffects: [EffectSlot]
    public var tracks: [Track]
    /// Submix buses (optional so older project files open).
    public var buses: [Bus]?
    /// Song sections (Intro, Verse…), each with optional tempo, meter, groove and key.
    public var sections: [SongSection]?
    /// The key changes the song may make, as a state machine.
    public var keyGraph: KeyGraph?
    public var nextId: Int

    public init(name: String = "Untitled", tempo: Double = 120) {
        self.name = name; self.tempo = tempo
        beatsPerBar = 4; beatUnit = 4
        loopEnabled = true; loopStart = 0; loopEnd = 16; loopFollowsSong = true
        masterVolumeDb = 0; masterEffects = []; tracks = []; nextId = 1
    }

    public mutating func makeId(_ prefix: String) -> String {
        defer { nextId += 1 }
        return "\(prefix)\(nextId)"
    }

    /// Beat where the first clip starts (0 if empty).
    public var songStart: Double {
        tracks.flatMap(\.clips).map(\.start).min() ?? 0
    }

    /// Beat where the last clip ends (0 if empty).
    public var songEnd: Double {
        tracks.flatMap(\.clips).map(\.end).max() ?? 0
    }

    /// End of the song rounded up to a whole bar (4 bars when the song is empty).
    public var songLoopEnd: Double {
        let bar = Double(beatsPerBar)
        let end = songEnd
        return end > 0 ? max(bar, ceil(end / bar - 1e-9) * bar) : bar * 4
    }

    /// Sets the loop to the whole song: from where its first clip starts to its last bar.
    public mutating func fitLoopToSong() {
        loopStart = songStart
        loopEnd = songLoopEnd
    }

    public func trackIndex(id: String) -> Int? { tracks.firstIndex { $0.id == id } }

    public var busList: [Bus] { buses ?? [] }

    public func busIndex(id: String) -> Int? { buses?.firstIndex { $0.id == id } }

    /// Tracks playing into a bus.
    public func members(of busID: String) -> [Track] { tracks.filter { $0.output == busID } }

    public func clipLocation(id: String) -> (track: Int, clip: Int)? {
        for (t, track) in tracks.enumerated() {
            if let c = track.clips.firstIndex(where: { $0.id == id }) { return (t, c) }
        }
        return nil
    }
}
