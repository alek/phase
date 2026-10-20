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

/// A block of notes placed on a track's timeline. `start` and `length` are in beats.
public struct Clip: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var start: Double
    public var length: Double
    public var notes: [Note]

    public init(id: String, name: String, start: Double, length: Double, notes: [Note] = []) {
        self.id = id; self.name = name; self.start = start; self.length = length; self.notes = notes
    }

    public var end: Double { start + length }
}

public enum EffectKind: String, Codable, CaseIterable, Sendable {
    case drive, bitcrush, chorus, phaser, delay, reverb, eq, compressor, autofilter
}

public struct EffectSlot: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var kind: EffectKind
    public var enabled: Bool
    public var params: [String: Double]

    public init(id: String, kind: EffectKind, enabled: Bool = true, params: [String: Double]? = nil) {
        self.id = id; self.kind = kind; self.enabled = enabled
        self.params = params ?? EffectCatalog.defaults(kind)
    }

    public func value(_ name: String) -> Double {
        params[name] ?? EffectCatalog.spec(kind, name)?.defaultValue ?? 0
    }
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

    public init(id: String, name: String, colorIndex: Int, patch: SynthPatch = SynthPatch()) {
        self.id = id; self.name = name; self.colorIndex = colorIndex; self.patch = patch
        volumeDb = -6; pan = 0; mute = false; solo = false; effects = []; clips = []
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
    public var masterVolumeDb: Double
    public var masterEffects: [EffectSlot]
    public var tracks: [Track]
    public var nextId: Int

    public init(name: String = "Untitled", tempo: Double = 120) {
        self.name = name; self.tempo = tempo
        beatsPerBar = 4; beatUnit = 4
        loopEnabled = true; loopStart = 0; loopEnd = 16
        masterVolumeDb = 0; masterEffects = []; tracks = []; nextId = 1
    }

    public mutating func makeId(_ prefix: String) -> String {
        defer { nextId += 1 }
        return "\(prefix)\(nextId)"
    }

    /// Beat where the last clip ends (0 if empty).
    public var songEnd: Double {
        tracks.flatMap(\.clips).map(\.end).max() ?? 0
    }

    public func trackIndex(id: String) -> Int? { tracks.firstIndex { $0.id == id } }

    public func clipLocation(id: String) -> (track: Int, clip: Int)? {
        for (t, track) in tracks.enumerated() {
            if let c = track.clips.firstIndex(where: { $0.id == id }) { return (t, c) }
        }
        return nil
    }
}
