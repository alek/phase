import Foundation

typealias JSONDict = [String: Any]

extension Dictionary where Key == String, Value == Any {
    func num(_ k: String) -> Double? {
        if let n = self[k] as? NSNumber { return n.doubleValue }
        if let s = self[k] as? String { return Double(s) }
        return nil
    }
    func int(_ k: String) -> Int? { num(k).map { Int($0.rounded()) } }
    func str(_ k: String) -> String? { self[k] as? String }
    func bool(_ k: String) -> Bool? {
        if let b = self[k] as? Bool { return b }
        if let s = self[k] as? String { return ["true", "yes", "on", "1"].contains(s.lowercased()) }
        return nil
    }
}

private func r4(_ x: Double) -> Double { (x * 10000).rounded() / 10000 }
private func r1(_ x: Double) -> Double { (x * 10).rounded() / 10 }

/// Schema helpers
private func S(_ d: String) -> JSONDict { ["type": "string", "description": d] }
private func N(_ d: String) -> JSONDict { ["type": "number", "description": d] }
private func I(_ d: String) -> JSONDict { ["type": "integer", "description": d] }
private func B(_ d: String) -> JSONDict { ["type": "boolean", "description": d] }
private func E(_ values: [String], _ d: String) -> JSONDict { ["type": "string", "enum": values, "description": d] }
private func A(_ items: JSONDict, _ d: String) -> JSONDict { ["type": "array", "items": items, "description": d] }
private func O(_ props: JSONDict, _ required: [String] = []) -> JSONDict {
    ["type": "object", "properties": props, "required": required, "additionalProperties": false]
}
private let trackRef: JSONDict = ["type": ["string", "integer"], "description": "Track id (e.g. \"t2\"), track name, or 0-based index"]
private let targetRef: JSONDict = ["type": ["string", "integer"], "description": "\"master\" for the master bus, or a track id / name / index"]
private let pitchRef: JSONDict = ["type": ["integer", "string"], "description": "MIDI number (60 = C4) or note name like \"C4\", \"F#3\", \"Bb2\". Drum names (kick, snare, clap, hat, open_hat, ...) also work."]
private let noteSchema: JSONDict = O([
    "pitch": pitchRef,
    "start": N("Start in beats from the clip start (0 = clip downbeat; 0.5 = eighth note later in 4/4)"),
    "duration": N("Length in beats (default 0.5)"),
    "velocity": N("0..1 (default 0.8)"),
], ["pitch", "start"])

struct ToolDef {
    let name: String
    let description: String
    let schema: JSONDict
    let readOnly: Bool
    let handler: @MainActor (JSONDict) async throws -> Any
}

@MainActor
public final class MCPTools {
    let studio: Studio
    private(set) var tools: [ToolDef] = []

    public static let instructions = """
    Phase is a native macOS synthesizer studio. You control it completely through these tools; the user hears the result live.

    Model: a project has a tempo and tracks. Each track has one synth (engine: analog, wavetable, fm, additive, pluck, modal, drums), \
    insert effects, and clips placed on a beat timeline. Clips hold notes. All times are in BEATS (quarter notes in 4/4); \
    a 4/4 bar is 4 beats. Note starts are relative to their clip. Pitches are MIDI numbers (60 = C4) or names ("C4", "F#3").

    Typical workflow:
    1. get_project to see the current state (ids like t1 for tracks, c4 for clips, fx7 for effects).
    2. add_track with a preset (list_presets) or engine, then shape the sound with set_synth (describe_synth lists every parameter).
    3. add_clip, then fill it with add_notes, add_chords (chord symbols, arpeggios, strums) or add_drum_pattern (step strings like "x...x...").
    4. Refine with transform_notes (transpose, quantize, scale snap, humanize), duplicate_clip to arrange, add_effect for space and color.
    5. transport play to let the user listen; analyze_mix to check levels/clipping/spectral balance objectively since you cannot hear; export_audio to write a WAV.
    Drum tracks use General MIDI notes: 36 kick, 37 rim, 38 snare, 39 clap, 42 closed hat, 44 pedal hat, 46 open hat, 41/45/48 toms, 49 crash, 51 ride, 56 cowbell.
    Tracks can drive external MIDI gear (list_midi_devices, set_midi_output).
    Every edit is undoable (history tool).
    """

    init(studio: Studio) {
        self.studio = studio
        tools = buildTools()
    }

    var definitions: [JSONDict] {
        tools.map { t in
            ["name": t.name, "description": t.description, "inputSchema": t.schema,
             "annotations": ["readOnlyHint": t.readOnly, "destructiveHint": false, "openWorldHint": false]]
        }
    }

    public var toolNames: [String] { tools.map(\.name) }

    public func call(_ name: String, _ args: [String: Any]) async -> [String: Any] {
        guard let tool = tools.first(where: { $0.name == name }) else {
            return ["content": [["type": "text", "text": "Unknown tool '\(name)'."]], "isError": true]
        }
        do {
            let result = try await tool.handler(args)
            let text: String
            if let s = result as? String {
                text = s
            } else {
                let data = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
                text = MCPTools.tidyNumbers(String(data: data, encoding: .utf8) ?? "{}")
            }
            studio.log(name, summarize(args))
            return ["content": [["type": "text", "text": text]], "isError": false]
        } catch {
            let msg = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            studio.log(name, msg, ok: false)
            return ["content": [["type": "text", "text": "Error: \(msg)"]], "isError": true]
        }
    }

    /// Foundation writes doubles with 17 significant digits (0.29999999999999999); use the shortest round-trip form.
    static func tidyNumbers(_ s: String) -> String {
        guard let re = try? NSRegularExpression(pattern: "-?\\d+\\.\\d{12,}") else { return s }
        let ns = s as NSString
        var out = s
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)).reversed() {
            let token = ns.substring(with: m.range)
            if let d = Double(token), let r = Range(m.range, in: out) { out.replaceSubrange(r, with: "\(d)") }
        }
        return out
    }

    private func summarize(_ args: [String: Any]) -> String {
        let parts = args.sorted { $0.key < $1.key }.prefix(4).map { k, v -> String in
            if let a = v as? [Any] { return "\(k): [\(a.count)]" }
            if let d = v as? [String: Any] { return "\(k): {\(d.keys.sorted().prefix(3).joined(separator: ", "))\(d.count > 3 ? ", …" : "")}" }
            let s = "\(v)"
            return "\(k): \(s.count > 40 ? String(s.prefix(40)) + "…" : s)"
        }
        return parts.joined(separator: "  ")
    }

    // MARK: Serialization

    func effectJSON(_ e: EffectSlot) -> JSONDict {
        ["id": e.id, "kind": e.kind.rawValue, "enabled": e.enabled, "params": e.params.mapValues(r4)]
    }

    func noteJSON(_ n: Note) -> JSONDict {
        ["pitch": n.pitch, "name": MusicTheory.noteName(n.pitch), "start": r4(n.start), "duration": r4(n.duration), "velocity": r4(n.velocity)]
    }

    func clipJSON(_ c: Clip, notes: Bool) -> JSONDict {
        var d: JSONDict = ["id": c.id, "name": c.name, "start": r4(c.start), "length": r4(c.length), "end": r4(c.end), "note_count": c.notes.count]
        if notes { d["notes"] = c.notes.map(noteJSON) }
        if !c.notes.isEmpty {
            d["pitch_range"] = "\(MusicTheory.noteName(c.notes.map(\.pitch).min()!))–\(MusicTheory.noteName(c.notes.map(\.pitch).max()!))"
        }
        return d
    }

    func trackJSON(_ t: Track, index: Int, notes: Bool) -> JSONDict {
        ["id": t.id, "index": index, "name": t.name, "engine": t.patch.engine.rawValue, "volume_db": r1(t.volumeDb), "pan": r4(t.pan),
         "mute": t.mute, "solo": t.solo, "effects": t.effects.map(effectJSON), "clips": t.clips.map { clipJSON($0, notes: notes) },
         "midi_out": t.midiOut.map(routeJSON) ?? NSNull()]
    }

    func routeJSON(_ r: MIDIRoute) -> JSONDict {
        let connected = studio.midiHub?.resolve(r.device) != nil
        return ["device": r.device, "channel": r.channel, "play_internal": r.playInternal, "connected": connected]
    }

    func patchJSON(_ p: SynthPatch) -> JSONDict {
        let all = p.jsonObject()
        var out: JSONDict = ["engine": p.engine.rawValue]
        out[p.engine.rawValue] = all[p.engine.rawValue]
        for k in ["filter", "ampEnv", "modEnv", "lfo1", "lfo2", "voice"] { out[k] = all[k] }
        out["mod"] = p.mod.enumerated().filter { $0.element.source != .none && $0.element.destination != .none }.map {
            ["slot": $0.offset, "source": $0.element.source.rawValue, "destination": $0.element.destination.rawValue, "amount": $0.element.amount] as JSONDict
        }
        return out
    }

    func projectJSON(notes: Bool) -> JSONDict {
        let p = studio.project
        return [
            "name": p.name, "tempo": p.tempo, "time_signature": "\(p.beatsPerBar)/\(p.beatUnit)",
            "loop": ["enabled": p.loopEnabled, "start": p.loopStart, "end": p.loopEnd],
            "song_end_beat": r4(p.songEnd),
            "master": ["volume_db": r1(p.masterVolumeDb), "effects": p.masterEffects.map(effectJSON)],
            "transport": ["playing": studio.live.isPlaying, "beat": r4(studio.live.beat)],
            "file": studio.fileURL?.path ?? NSNull(),
            "tracks": p.tracks.enumerated().map { trackJSON($0.element, index: $0.offset, notes: notes) },
        ]
    }

    // MARK: Parsing helpers

    func parseNotes(_ raw: Any?, defaultDuration: Double = 0.5) throws -> [Note] {
        guard let arr = raw as? [Any] else { throw StudioError("'notes' must be an array of {pitch, start, duration?, velocity?}.") }
        return try arr.enumerated().map { i, item in
            guard let n = item as? JSONDict else { throw StudioError("notes[\(i)] must be an object.") }
            guard let pitchRaw = n["pitch"] else { throw StudioError("notes[\(i)] is missing 'pitch'.") }
            let pitch = try MusicTheory.parsePitch(pitchRaw)
            guard let start = n.num("start"), start >= 0 else { throw StudioError("notes[\(i)] needs a non-negative 'start' (beats).") }
            let dur = n.num("duration") ?? defaultDuration
            guard dur > 0 else { throw StudioError("notes[\(i)] duration must be > 0.") }
            return Note(pitch: pitch, start: start, duration: dur, velocity: clampD(n.num("velocity") ?? 0.8, 0, 1))
        }
    }

    func effectTarget(_ raw: Any?) throws -> Int? {
        if let s = raw as? String, s.lowercased() == "master" { return nil }
        return try studio.trackIndex(raw)
    }

    /// Inserts notes into a clip, growing the clip (to whole bars) if they extend past its end.
    func insert(_ notes: [Note], into clipID: String, replace: Bool) throws -> JSONDict {
        let bar = Double(studio.project.beatsPerBar)
        let loc = try studio.clipLocation(clipID)
        // Small overhangs (e.g. a swung last step) are trimmed at playback; only grow for real overruns.
        let needed = notes.map { $0.start + $0.duration }.max() ?? 0
        if needed > studio.project.tracks[loc.track].clips[loc.clip].length + 0.25 {
            try studio.updateClip(clipID) { $0.length = ceil(needed / bar) * bar }
        }
        try studio.editNotes(clip: clipID) { list, _ in
            if replace { list.removeAll() }
            list += notes
        }
        let c = studio.clip(clipID)!
        return ["clip": clipID, "added": notes.count, "note_count": c.notes.count, "clip_length": c.length]
    }

    // MARK: Tool definitions

    private func buildTools() -> [ToolDef] {
        var t: [ToolDef] = []
        func tool(_ name: String, _ desc: String, _ schema: JSONDict, readOnly: Bool = false, _ h: @escaping @MainActor (JSONDict) async throws -> Any) {
            t.append(ToolDef(name: name, description: desc, schema: schema, readOnly: readOnly, handler: h))
        }
        let s = studio

        // ---- Inspection
        tool("get_project", "Get the full project state: tempo, loop, transport, master bus, and every track with its engine, mix settings, effects and clips (ids, positions, note counts). Set include_notes to also list every note.",
             O(["include_notes": B("Include all notes of every clip (can be large). Default false.")]), readOnly: true) { a in
            self.projectJSON(notes: a.bool("include_notes") ?? false)
        }

        tool("get_clip", "Get one clip with all of its notes.", O(["clip": S("Clip id, e.g. \"c4\"")], ["clip"]), readOnly: true) { a in
            let loc = try s.clipLocation(a["clip"])
            var d = self.clipJSON(s.project.tracks[loc.track].clips[loc.clip], notes: true)
            d["track"] = s.project.tracks[loc.track].id
            return d
        }

        tool("get_track", "Get a track's full details including the current synth patch (active engine section, filter, envelopes, LFOs, modulation, voice).",
             O(["track": trackRef], ["track"]), readOnly: true) { a in
            let i = try s.trackIndex(a["track"])
            var d = self.trackJSON(s.project.tracks[i], index: i, notes: false)
            d["patch"] = self.patchJSON(s.project.tracks[i].patch)
            return d
        }

        tool("describe_synth", "Reference for sound design: every synth parameter path with type, range and meaning (for set_synth), modulation sources/destinations, all effect types and parameters (for add_effect), presets, and the drum map. Pass engine to limit engine-specific params to one engine.",
             O(["engine": E(EngineKind.allCases.map(\.rawValue), "Only show params for this engine (plus shared voice params)")]), readOnly: true) { a in
            self.describe(engine: a.str("engine").flatMap(EngineKind.init(rawValue:)))
        }

        tool("list_presets", "List factory synth presets with their engine and category.", O([:]), readOnly: true) { _ in
            Presets.all.map { ["name": $0.name, "engine": $0.patch.engine.rawValue, "category": $0.category] as JSONDict }
        }

        // ---- Project
        tool("new_project", "Start a new, empty project (no tracks). The previous project is discarded unless saved.",
             O(["name": S("Project name"), "tempo": N("BPM, default 120"), "beats_per_bar": I("Time signature numerator, default 4")])) { a in
            s.newProject(name: a.str("name") ?? "Untitled", tempo: a.num("tempo") ?? 120)
            if let b = a.int("beats_per_bar") { s.mutate { $0.beatsPerBar = max(1, min(b, 16)); $0.loopEnd = Double($0.beatsPerBar * 4) } }
            return self.projectJSON(notes: false)
        }

        tool("set_song", "Change song-level settings: name, tempo, time signature, master volume, and loop region (in beats).",
             O(["name": S("Project name"), "tempo": N("BPM 20–300"), "beats_per_bar": I("1–16"), "beat_unit": I("2, 4, 8 or 16"),
                "master_volume_db": N("-60 to +6"), "loop_enabled": B("Loop playback between loop_start and loop_end"),
                "loop_start": N("Loop start beat"), "loop_end": N("Loop end beat")])) { a in
            s.mutate { p in
                if let v = a.str("name") { p.name = v }
                if let v = a.num("tempo") { p.tempo = clampD(v, 20, 300) }
                if let v = a.int("beats_per_bar") { p.beatsPerBar = max(1, min(v, 16)) }
                if let v = a.int("beat_unit"), [2, 4, 8, 16].contains(v) { p.beatUnit = v }
                if let v = a.num("master_volume_db") { p.masterVolumeDb = clampD(v, -60, 6) }
                if let v = a.bool("loop_enabled") { p.loopEnabled = v }
                if let v = a.num("loop_start") { p.loopStart = max(0, v) }
                if let v = a.num("loop_end") { p.loopEnd = max(p.loopStart + 0.25, v) }
            }
            let p = s.project
            return ["name": p.name, "tempo": p.tempo, "time_signature": "\(p.beatsPerBar)/\(p.beatUnit)", "master_volume_db": p.masterVolumeDb,
                    "loop": ["enabled": p.loopEnabled, "start": p.loopStart, "end": p.loopEnd]] as JSONDict
        }

        tool("transport", "Control playback so the user can listen: play (optionally from a beat), stop, toggle, seek, or rewind to the loop/song start.",
             O(["action": E(["play", "stop", "toggle", "seek", "rewind"], "Transport action"), "beat": N("Beat position for play/seek")], ["action"])) { a in
            switch a.str("action") ?? "" {
            case "play": s.play(from: a.num("beat"))
            case "stop": s.stop()
            case "toggle": s.togglePlay()
            case "seek": s.seek(a.num("beat") ?? 0)
            case "rewind": s.returnToStart()
            default: throw StudioError("action must be play, stop, toggle, seek or rewind.")
            }
            let p = s.project
            return ["playing": s.live.isPlaying, "beat": a.num("beat") ?? s.live.beat, "tempo": p.tempo,
                    "loop": p.loopEnabled ? "\(p.loopStart)–\(p.loopEnd)" : "off"] as JSONDict
        }

        tool("history", "Undo or redo edits.", O(["action": E(["undo", "redo"], "Direction"), "steps": I("How many steps (default 1)")], ["action"])) { a in
            let steps = max(1, min(a.int("steps") ?? 1, 100))
            for _ in 0..<steps { a.str("action") == "redo" ? s.redo() : s.undo() }
            return ["can_undo": s.canUndo, "can_redo": s.canRedo, "tracks": s.project.tracks.count] as JSONDict
        }

        tool("save_project", "Save the project as JSON. Defaults to the current file, or ~/Music/Phase/<name>.phase.json.",
             O(["path": S("File path (~ allowed). Optional.")])) { a in
            let url = try self.resolvePath(a.str("path"), fallback: s.fileURL, ext: "phase.json")
            try s.save(to: url)
            return ["saved": url.path] as JSONDict
        }

        tool("open_project", "Open a previously saved project JSON file.", O(["path": S("File path (~ allowed)")], ["path"])) { a in
            let url = try self.resolvePath(a.str("path"), fallback: nil, ext: "phase.json")
            try s.open(url: url)
            return self.projectJSON(notes: false)
        }

        // ---- Tracks
        tool("add_track", "Create a new synth track. Choose a preset (see list_presets) and/or an engine. Returns the new track id.",
             O(["name": S("Track name (defaults to preset or engine name)"), "preset": S("Factory preset name, e.g. \"Acid Bass\", \"808 Kit\", \"FM E-Piano\""),
                "engine": E(EngineKind.allCases.map(\.rawValue), "Synth engine (ignored if it matches the preset's)"),
                "volume_db": N("Fader level, -60..+6 (default -6)"), "pan": N("-1 left .. 1 right")])) { a in
            let engine = try a.str("engine").map { e -> EngineKind in
                guard let k = EngineKind(rawValue: e.lowercased()) else { throw StudioError("Unknown engine '\(e)'.") }
                return k
            }
            let id = try s.addTrack(name: a.str("name"), engine: engine, preset: a.str("preset"))
            let i = try s.trackIndex(id)
            if a["volume_db"] != nil || a["pan"] != nil {
                s.updateTrack(i) { t in
                    if let v = a.num("volume_db") { t.volumeDb = clampD(v, -60, 6) }
                    if let v = a.num("pan") { t.pan = clampD(v, -1, 1) }
                }
            }
            let tr = s.project.tracks[i]
            return ["track_id": id, "name": tr.name, "engine": tr.patch.engine.rawValue, "index": i] as JSONDict
        }

        tool("update_track", "Change a track's name, fader, pan, mute/solo, color, or position in the track list.",
             O(["track": trackRef, "name": S("New name"), "volume_db": N("-60..+6"), "pan": N("-1..1"), "mute": B("Mute"), "solo": B("Solo"),
                "color": I("Color index 0–7"), "index": I("Move the track to this position")], ["track"])) { a in
            var i = try s.trackIndex(a["track"])
            s.updateTrack(i) { t in
                if let v = a.str("name") { t.name = v }
                if let v = a.num("volume_db") { t.volumeDb = clampD(v, -60, 6) }
                if let v = a.num("pan") { t.pan = clampD(v, -1, 1) }
                if let v = a.bool("mute") { t.mute = v }
                if let v = a.bool("solo") { t.solo = v }
                if let v = a.int("color") { t.colorIndex = ((v % 8) + 8) % 8 }
            }
            if let to = a.int("index") {
                s.moveTrack(from: i, to: to)
                i = max(0, min(to, s.project.tracks.count - 1))
            }
            return self.trackJSON(s.project.tracks[i], index: i, notes: false)
        }

        tool("remove_track", "Delete a track and all its clips.", O(["track": trackRef], ["track"])) { a in
            let i = try s.trackIndex(a["track"])
            let name = s.project.tracks[i].name
            s.removeTrack(i)
            return ["removed": name, "tracks_left": s.project.tracks.count] as JSONDict
        }

        tool("unmute_all", "Clear mute and solo on every track so everything is audible.", O([:])) { _ in
            s.unmuteAll()
            return ["tracks": s.project.tracks.map { ["id": $0.id, "name": $0.name, "mute": $0.mute, "solo": $0.solo] as JSONDict }] as JSONDict
        }

        tool("list_midi_devices", "List MIDI output destinations (hardware synths, interfaces, IAC buses, other apps, and Phase's own \"\(MIDIHub.virtualName)\" port that DAWs can record), connected MIDI inputs, and each track's current MIDI routing.",
             O([:]), readOnly: true) { _ in
            guard let hub = s.midiHub else { throw StudioError("MIDI is not available in this session.") }
            return [
                "outputs": hub.destinations().map { ["name": $0.name, "virtual": $0.isVirtual] as JSONDict },
                "inputs": hub.inputNames(),
                "routes": s.project.tracks.compactMap { t in t.midiOut.map { ["track": t.id, "name": t.name].merging(self.routeJSON($0)) { a, _ in a } } },
            ] as JSONDict
        }

        tool("set_midi_output", "Send a track's notes (sequenced and live) to an external MIDI device on a channel. By default the internal synth goes silent for that track so the hardware is heard instead; set play_internal to layer both. Pass device \"none\" to return to the internal synth only. Mute/solo apply to MIDI too. Offline exports render the internal synth.",
             O(["track": trackRef, "device": S("Output name from list_midi_devices (case-insensitive, partial match ok), or \"none\""),
                "channel": I("MIDI channel 1–16 (default 1)"), "play_internal": B("Also play the internal synth (default false)")], ["track", "device"])) { a in
            let i = try s.trackIndex(a["track"])
            guard let dev = a.str("device") else { throw StudioError("Missing device.") }
            if ["none", "off", "internal", ""].contains(dev.lowercased()) {
                s.setMIDIOut(i, nil)
                return ["track": s.project.tracks[i].id, "midi_out": NSNull()] as JSONDict
            }
            guard let hub = s.midiHub else { throw StudioError("MIDI is not available in this session.") }
            guard let match = hub.resolve(dev) else {
                throw StudioError("No MIDI output matching '\(dev)'. Available: \(hub.destinations().map(\.name).joined(separator: ", ")).")
            }
            let current = s.project.tracks[i].midiOut
            let route = MIDIRoute(device: match.name, channel: a.int("channel") ?? current?.channel ?? 1,
                                  playInternal: a.bool("play_internal") ?? current?.playInternal ?? false)
            s.setMIDIOut(i, route)
            return ["track": s.project.tracks[i].id, "midi_out": self.routeJSON(route)] as JSONDict
        }

        tool("duplicate_track", "Copy a track (synth, effects and clips) to a new track right below it.", O(["track": trackRef], ["track"])) { a in
            let i = try s.trackIndex(a["track"])
            return ["track_id": s.duplicateTrack(i)] as JSONDict
        }

        tool("set_synth", """
            Design a track's sound. Applied in order: preset (replaces the whole patch), engine (switch synthesis engine), then params. \
            params maps dotted parameter paths to values, e.g. {"filter.cutoff": 900, "filter.resonance": 0.6, "ampEnv.attack": 0.4, \
            "analog.osc1.wave": "square", "fm.ops.1.ratio": 3.5, "mod.0.source": "lfo1", "mod.0.destination": "cutoff", "mod.0.amount": 0.3}. \
            Nested objects ({"filter": {"cutoff": 900}}) and arrays ("additive.harmonics": [1, 0.5, ...]) also work. Numbers are clamped to range. \
            Call describe_synth for every path and range.
            """,
             O(["track": trackRef, "preset": S("Load a factory preset first"), "engine": E(EngineKind.allCases.map(\.rawValue), "Switch engine"),
                "params": ["type": "object", "description": "Parameter path → value", "additionalProperties": true]], ["track"])) { a in
            let i = try s.trackIndex(a["track"])
            let engine = try a.str("engine").map { e -> EngineKind in
                guard let k = EngineKind(rawValue: e.lowercased()) else { throw StudioError("Unknown engine '\(e)'.") }
                return k
            }
            let params = a["params"] as? JSONDict ?? [:]
            try s.setSynth(i, engine: engine, preset: a.str("preset"), params: params)
            let patch = s.project.tracks[i].patch
            var applied: JSONDict = [:]
            for (path, _) in SynthPatch.flatten(params) { applied[path] = patch.value(at: path) ?? NSNull() }
            return ["track": s.project.tracks[i].id, "engine": patch.engine.rawValue, "applied": applied] as JSONDict
        }

        // ---- Effects
        tool("add_effect", "Insert an effect on a track or the master bus. Kinds: \(EffectKind.allCases.map(\.rawValue).joined(separator: ", ")). See describe_synth for each kind's params.",
             O(["target": targetRef, "kind": E(EffectKind.allCases.map(\.rawValue), "Effect type"),
                "params": ["type": "object", "description": "Effect params, e.g. {\"mix\": 0.3, \"size\": 0.8}", "additionalProperties": true],
                "position": I("Insert position in the chain (default: end)")], ["target", "kind"])) { a in
            let target = try self.effectTarget(a["target"])
            guard let kindStr = a.str("kind"), let kind = EffectKind(rawValue: kindStr.lowercased()) else {
                throw StudioError("kind must be one of: \(EffectKind.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            let id = try s.addEffect(track: target, kind: kind, params: a["params"] as? JSONDict ?? [:], position: a.int("position"))
            let fx = target.map { s.project.tracks[$0].effects } ?? s.project.masterEffects
            return ["effect_id": id, "chain": fx.map(self.effectJSON)] as JSONDict
        }

        tool("update_effect", "Change an effect's parameters or bypass it.",
             O(["target": targetRef, "effect": ["type": ["string", "integer"], "description": "Effect id (\"fx7\"), kind name, or chain index"],
                "params": ["type": "object", "description": "Params to change", "additionalProperties": true], "enabled": B("false = bypass")], ["target", "effect"])) { a in
            let target = try self.effectTarget(a["target"])
            let idx = try s.effectIndex(track: target, ref: a["effect"])
            try s.updateEffect(track: target, index: idx, params: a["params"] as? JSONDict ?? [:], enabled: a.bool("enabled"))
            let fx = target.map { s.project.tracks[$0].effects } ?? s.project.masterEffects
            return self.effectJSON(fx[idx])
        }

        tool("remove_effect", "Remove an effect from a track or the master bus.",
             O(["target": targetRef, "effect": ["type": ["string", "integer"], "description": "Effect id, kind name, or chain index"]], ["target", "effect"])) { a in
            let target = try self.effectTarget(a["target"])
            let idx = try s.effectIndex(track: target, ref: a["effect"])
            s.removeEffect(track: target, index: idx)
            let fx = target.map { s.project.tracks[$0].effects } ?? s.project.masterEffects
            return ["chain": fx.map(self.effectJSON)] as JSONDict
        }

        // ---- Clips
        tool("add_clip", "Create a clip on a track's timeline, optionally with notes. Returns the clip id. Defaults: starts after the track's last clip, 4 bars long.",
             O(["track": trackRef, "start": N("Start beat on the timeline"), "length": N("Length in beats (4/4 bar = 4)"), "name": S("Clip name"),
                "notes": A(noteSchema, "Initial notes")], ["track"])) { a in
            let i = try s.trackIndex(a["track"])
            let notes = a["notes"] == nil ? [] : try self.parseNotes(a["notes"])
            var length = a.num("length")
            if length == nil, let maxEnd = notes.map({ $0.start + $0.duration }).max() {
                let bar = Double(s.project.beatsPerBar)
                length = max(bar * 4, ceil(maxEnd / bar) * bar)
            }
            let id = s.addClip(track: i, start: a.num("start"), length: length, name: a.str("name"), notes: notes)
            return self.clipJSON(s.clip(id)!, notes: false)
        }

        tool("update_clip", "Move, resize, rename a clip, or move it to another track.",
             O(["clip": S("Clip id"), "start": N("New start beat"), "length": N("New length in beats"), "name": S("New name"), "track": trackRef], ["clip"])) { a in
            guard let id = a.str("clip") else { throw StudioError("Missing clip.") }
            if a["track"] != nil || a["start"] != nil {
                let dest = try a["track"].map { try s.trackIndex($0) }
                try s.moveClip(id, start: a.num("start") ?? s.clip(id)?.start ?? 0, toTrack: dest)
            }
            try s.updateClip(id) { c in
                if let v = a.num("length") { c.length = v }
                if let v = a.str("name") { c.name = v }
            }
            return self.clipJSON(s.clip(id)!, notes: false)
        }

        tool("duplicate_clip", "Copy a clip. By default the copy is placed right after the original; use times to make several back-to-back copies (e.g. to repeat a 4-bar loop).",
             O(["clip": S("Clip id"), "start": N("Start beat for the (first) copy"), "track": trackRef, "times": I("Number of copies (default 1, max 64)")], ["clip"])) { a in
            guard let id = a.str("clip"), let orig = s.clip(id) else { throw StudioError("No clip '\(a.str("clip") ?? "")'.") }
            let dest = try a["track"].map { try s.trackIndex($0) }
            var ids: [String] = []
            var start = a.num("start") ?? orig.end
            for _ in 0..<max(1, min(a.int("times") ?? 1, 64)) {
                ids.append(try s.duplicateClip(id, start: start, toTrack: dest))
                start += orig.length
            }
            return ["clip_ids": ids, "ends_at_beat": start] as JSONDict
        }

        tool("remove_clip", "Delete a clip.", O(["clip": S("Clip id")], ["clip"])) { a in
            try s.removeClip(a.str("clip") ?? "")
            return ["removed": a.str("clip") ?? ""] as JSONDict
        }

        // ---- Notes
        tool("add_notes", "Add notes to a clip (times in beats relative to the clip start). The clip grows to fit if needed. Set replace to clear existing notes first.",
             O(["clip": S("Clip id"), "notes": A(noteSchema, "Notes to add"), "replace": B("Remove existing notes first (default false)")], ["clip", "notes"])) { a in
            let notes = try self.parseNotes(a["notes"])
            return try self.insert(notes, into: a.str("clip") ?? "", replace: a.bool("replace") ?? false)
        }

        tool("remove_notes", "Remove notes from a clip. With no filters, clears the clip. Filters combine: pitch (exact), pitch_min/pitch_max, and a start-time window [from, to).",
             O(["clip": S("Clip id"), "pitch": pitchRef, "pitch_min": pitchRef, "pitch_max": pitchRef, "from": N("Start of time window (beats)"), "to": N("End of time window (beats, exclusive)")], ["clip"])) { a in
            let pitch = try a["pitch"].map(MusicTheory.parsePitch)
            let lo = try a["pitch_min"].map(MusicTheory.parsePitch) ?? 0
            let hi = try a["pitch_max"].map(MusicTheory.parsePitch) ?? 127
            let from = a.num("from") ?? -1, to = a.num("to") ?? .infinity
            var removed = 0
            try s.editNotes(clip: a.str("clip") ?? "") { list, _ in
                let before = list.count
                list.removeAll { n in
                    (pitch == nil || n.pitch == pitch) && n.pitch >= lo && n.pitch <= hi && n.start >= from && n.start < to
                }
                removed = before - list.count
            }
            return ["removed": removed, "note_count": s.clip(a.str("clip") ?? "")?.notes.count ?? 0] as JSONDict
        }

        tool("add_chords", """
            Write a chord progression into a clip from chord symbols. Supports major/minor/7/maj7/m7/dim/dim7/m7b5/aug/sus2/sus4/6/9/maj9/m9/add9/11/13/7b9/7#9 and slash chords (C/E). \
            progression is a string like "Am7 D7 Gmaj7 Cmaj7" (optionally "Am7:2" for 2 beats) or an array of {symbol, start?, duration?, octave?, inversion?, velocity?}. \
            style: block (default), strum, arp_up, arp_down, arp_updown, or arp_random. Chords are voiced around the given octave.
            """,
             O(["clip": S("Clip id"),
                "progression": ["type": ["string", "array"], "description": "Chord symbols string or array of chord objects", "items": ["type": ["string", "object"]]],
                "beats_per_chord": N("Default chord length in beats (default: one bar)"), "start": N("Beat in the clip where the progression starts (default 0)"),
                "octave": I("Root octave (default 4, i.e. around middle C)"), "velocity": N("0..1 (default 0.7)"),
                "style": E(["block", "strum", "arp_up", "arp_down", "arp_updown", "arp_random"], "Rhythm style"),
                "rate": N("Arpeggio step in beats (default 0.25 = 16ths); strum spread in beats (default 0.03)"),
                "voice_lead": B("Choose inversions that minimize movement between chords (default true)"),
                "bass": B("Add the root an octave below (default false)"), "replace": B("Clear the clip first (default false)")],
              ["clip", "progression"])) { a in
            try self.addChords(a)
        }

        tool("add_drum_pattern", """
            Write a step-sequenced drum pattern into a clip. pattern maps a drum (kick, snare, clap, rim, hat, open_hat, pedal_hat, tom_low, tom_mid, tom_hi, crash, ride, cowbell, \
            or a MIDI note) to a step string: 'x' hit, 'X' accent, 'o' ghost, '.' or '-' rest; spaces and '|' are ignored. \
            Example (16ths): {"kick": "x...x...x...x...", "snare": "....X.......X...", "hat": "x.x.x.x.x.x.x.x."}. Patterns repeat to fill the clip unless repeat=false.
            """,
             O(["clip": S("Clip id"), "pattern": ["type": "object", "description": "drum → step string", "additionalProperties": ["type": "string"]],
                "steps_per_beat": I("Step resolution: 4 = 16th notes (default), 2 = 8ths, 3 = 8th triplets, 6 = 16th triplets"),
                "start": N("Beat in the clip where the pattern starts (default 0)"), "repeat": B("Tile to the end of the clip (default true)"),
                "swing": N("0..0.5 delays every second step (0.15 = light shuffle)"), "velocity": N("Base velocity for 'x' (default 0.8)"),
                "replace": B("Clear the clip first (default false)")], ["clip", "pattern"])) { a in
            try self.addDrumPattern(a)
        }

        tool("transform_notes", """
            Edit notes in a clip in bulk. Operations apply in this order: transpose/octave, scale snap, stretch, shift, quantize, legato, reverse, velocity, humanize. \
            Limit to a subset with pitch_min/pitch_max/from/to.
            """,
             O(["clip": S("Clip id"), "transpose": I("Semitones"), "octave": I("Octaves"), "scale": S("Snap pitches to a scale, e.g. \"C minor\", \"F# dorian\", \"A minor_pentatonic\""),
                "stretch": N("Multiply start times and durations (2 = half speed)"), "shift": N("Move notes by beats"),
                "quantize": N("Grid in beats (0.25 = 16ths)"), "quantize_strength": N("0..1 (default 1)"),
                "legato": B("Extend each note to the next note start"), "reverse": B("Reverse note order in time"),
                "velocity_scale": N("Multiply velocities"), "velocity_add": N("Add to velocities"), "velocity_set": N("Set all velocities"),
                "humanize": N("0..1 random timing (±20 ms-ish at 1) and velocity variation"),
                "pitch_min": pitchRef, "pitch_max": pitchRef, "from": N("Window start beat"), "to": N("Window end beat")], ["clip"])) { a in
            try self.transform(a)
        }

        tool("play_notes", "Audition notes on a track immediately (works while stopped). Times are in beats from now at the current tempo. Useful to let the user hear a sound or idea without writing it to a clip.",
             O(["track": trackRef, "notes": A(noteSchema, "Notes to play")], ["track", "notes"])) { a in
            let i = try s.trackIndex(a["track"])
            let notes = try self.parseNotes(a["notes"])
            let spb = 60 / s.project.tempo
            s.audition(track: s.project.tracks[i].id, notes: notes.map { ($0.start * spb, $0.pitch, $0.velocity, $0.duration * spb) })
            let end = notes.map { ($0.start + $0.duration) * spb }.max() ?? 0
            return ["playing": notes.count, "seconds": r4(end)] as JSONDict
        }

        // ---- Rendering
        tool("analyze_mix", "Render the song offline and measure it, since you cannot hear: master peak/RMS, clipping before the limiter, limiter gain reduction, low/mid/high band energy, and per-track peak/RMS. Use it to balance levels.",
             O(["start_beat": N("Default 0"), "end_beat": N("Default: song end or loop end")]), readOnly: true) { a in
            let r = try await s.analyze(startBeat: a.num("start_beat") ?? 0, endBeat: a.num("end_beat"))
            return self.analysisJSON(r)
        }

        tool("export_audio", "Render the song to a 24-bit 48 kHz stereo WAV file. Defaults to ~/Music/Phase/<project name>.wav, from beat 0 to the song end.",
             O(["path": S("Output .wav path (~ allowed)"), "start_beat": N("Default 0"), "end_beat": N("Default: song end or loop end"),
                "tail_seconds": N("Extra seconds for reverb/delay tails (default 3)")])) { a in
            let url = try self.resolvePath(a.str("path"), fallback: nil, ext: "wav")
            let r = try await s.export(to: url, startBeat: a.num("start_beat") ?? 0, endBeat: a.num("end_beat"), tail: a.num("tail_seconds") ?? 3)
            var d = self.analysisJSON(r)
            d["file"] = url.path
            return d
        }

        return t
    }

    // MARK: Tool implementations

    func resolvePath(_ raw: String?, fallback: URL?, ext: String) throws -> URL {
        if let raw, !raw.isEmpty {
            let expanded = (raw as NSString).expandingTildeInPath
            var url = URL(fileURLWithPath: expanded)
            if url.pathExtension.isEmpty { url = url.appendingPathExtension(ext) }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            return url
        }
        if let fallback { return fallback }
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/Phase")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safe = studio.project.name.replacingOccurrences(of: "/", with: "-")
        return dir.appendingPathComponent("\(safe).\(ext)")
    }

    func analysisJSON(_ r: MixAnalysis) -> JSONDict {
        let names = Dictionary(uniqueKeysWithValues: studio.project.tracks.map { ($0.id, $0.name) })
        var notes: [String] = []
        if r.clippedSamples > 0 || r.maxLimiterReductionDb > 1 {
            notes.append("Master is hitting the safety limiter (\(r1(r.maxLimiterReductionDb)) dB reduction, \(r.clippedSamples) samples over 0 dBFS before limiting). Lower track volumes or master_volume_db.")
        } else if r.peakDb < -12 {
            notes.append("Mix is quiet (peak \(r1(r.peakDb)) dBFS); there is headroom to raise levels.")
        }
        if r.lowRmsDb > r.midRmsDb + 6 { notes.append("Low end dominates the mids by \(r1(r.lowRmsDb - r.midRmsDb)) dB; consider lowering bass/kick or EQ.") }
        if r.highRmsDb < r.midRmsDb - 24 { notes.append("Very little high-frequency energy; mix may sound dull.") }
        if r.highRmsDb > r.midRmsDb { notes.append("High band is louder than mids; mix may sound harsh.") }
        let silent = r.tracks.filter { $0.rmsDb < -90 }.map { names[$0.id] ?? $0.id }
        if !silent.isEmpty { notes.append("Silent tracks in this range: \(silent.joined(separator: ", ")).") }
        return [
            "seconds": r4(r.seconds), "peak_dbfs": r1(r.peakDb), "rms_dbfs": r1(r.rmsDb),
            "clipped_samples_before_limiter": r.clippedSamples, "limiter_max_reduction_db": r1(r.maxLimiterReductionDb),
            "bands_rms_db": ["low_below_250Hz": r1(r.lowRmsDb), "mid_250Hz_4kHz": r1(r.midRmsDb), "high_above_4kHz": r1(r.highRmsDb)],
            "tracks": r.tracks.map { ["id": $0.id, "name": names[$0.id] ?? "", "peak_dbfs": r1($0.peakDb), "rms_dbfs": r1($0.rmsDb)] as JSONDict },
            "notes": notes,
        ]
    }

    func describe(engine: EngineKind?) -> String {
        var out = "# Phase synth reference\n\n## Engines\n"
        for e in EngineKind.allCases { out += "- \(e.rawValue): \(e.summary)\n" }
        out += "\n## Synth parameters (set_synth params paths)\n"
        var section = ""
        for p in SynthCatalog.params where engine == nil || p.engine == nil || p.engine == engine {
            let head = p.engine.map { "\($0.rawValue) / " } ?? "shared / "
            if head + p.section != section {
                section = head + p.section
                out += "\n### \(section)\n"
            }
            var line = "- \(p.path): "
            switch p.kind {
            case let .number(min, max, unit, log, integer):
                line += "\(integer ? "integer" : "number") \(fmt(min))..\(fmt(max))\(unit.isEmpty ? "" : " \(unit)")\(log ? " (log)" : "")"
            case let .choice(opts): line += "one of \(opts.joined(separator: "|"))"
            case .toggle: line += "boolean"
            }
            if !p.help.isEmpty, !p.path.hasPrefix("mod.") || p.path.hasPrefix("mod.0.amount") { line += " — \(p.help)" }
            out += line + "\n"
        }
        out += "\nMod sources: \(ModSource.allCases.map(\.rawValue).joined(separator: ", "))\n"
        out += "Mod destinations: \(ModDestination.allCases.map(\.rawValue).joined(separator: ", ")). wavetablePosition also drives additive brightness.\n"
        out += "\n## Effects (add_effect / update_effect params)\n"
        for k in EffectKind.allCases {
            out += "- \(k.rawValue): \(EffectCatalog.summary(k)). Params: "
            out += EffectCatalog.specs(k).map { "\($0.name) \(fmt($0.min))..\(fmt($0.max))\($0.unit.isEmpty ? "" : " \($0.unit)") (default \(fmt($0.defaultValue)))\($0.help.isEmpty ? "" : " [\($0.help)]")" }.joined(separator: "; ")
            out += "\n"
        }
        out += "\n## Presets\n"
        for (cat, list) in Dictionary(grouping: Presets.all, by: \.category).sorted(by: { $0.key < $1.key }) {
            out += "- \(cat): \(list.map { "\($0.name) (\($0.patch.engine.rawValue))" }.joined(separator: ", "))\n"
        }
        out += "\n## Drum map (drums engine)\n"
        out += MusicTheory.drumDisplayNames.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ") + "\n"
        return out
    }

    private func fmt(_ x: Double) -> String {
        x == x.rounded() && abs(x) < 1e6 ? String(Int(x)) : String(format: "%g", x)
    }

    func addChords(_ a: JSONDict) throws -> JSONDict {
        guard let clipID = a.str("clip"), studio.clip(clipID) != nil else { throw StudioError("No clip '\(a.str("clip") ?? "")'.") }
        let bar = Double(studio.project.beatsPerBar)
        let defaultDur = a.num("beats_per_chord") ?? bar
        let baseOctave = a.int("octave") ?? 4
        let vel = clampD(a.num("velocity") ?? 0.7, 0, 1)
        let style = a.str("style") ?? "block"
        let voiceLead = a.bool("voice_lead") ?? true
        let addBass = a.bool("bass") ?? false
        var cursor = a.num("start") ?? 0

        struct ChordSpec { var symbol: String; var start: Double; var duration: Double; var octave: Int; var inversion: Int?; var velocity: Double }
        var specs: [ChordSpec] = []
        if let str = a["progression"] as? String {
            for token in str.split(whereSeparator: { $0 == " " || $0 == "," || $0 == "|" }) {
                let parts = token.split(separator: ":")
                let dur = parts.count > 1 ? Double(parts[1]) ?? defaultDur : defaultDur
                specs.append(ChordSpec(symbol: String(parts[0]), start: cursor, duration: dur, octave: baseOctave, inversion: nil, velocity: vel))
                cursor += dur
            }
        } else if let arr = a["progression"] as? [Any] {
            for item in arr {
                if let sym = item as? String {
                    let parts = sym.split(separator: ":")
                    let dur = parts.count > 1 ? Double(parts[1]) ?? defaultDur : defaultDur
                    specs.append(ChordSpec(symbol: String(parts[0]), start: cursor, duration: dur, octave: baseOctave, inversion: nil, velocity: vel))
                    cursor += dur
                } else if let d = item as? JSONDict, let sym = d.str("symbol") {
                    let start = d.num("start") ?? cursor
                    let dur = d.num("duration") ?? defaultDur
                    specs.append(ChordSpec(symbol: sym, start: start, duration: dur, octave: d.int("octave") ?? baseOctave,
                                           inversion: d.int("inversion"), velocity: clampD(d.num("velocity") ?? vel, 0, 1)))
                    cursor = start + dur
                } else {
                    throw StudioError("Each progression item must be a chord symbol string or {symbol, ...}.")
                }
            }
        } else {
            throw StudioError("'progression' must be a string like \"Am F C G\" or an array.")
        }
        guard !specs.isEmpty else { throw StudioError("Empty progression.") }

        let rate = a.num("rate") ?? (style == "strum" ? 0.03 : 0.25)
        var rng = Rand(seed: freshSeed())
        var notes: [Note] = []
        var prev: [Int]?
        var voicings: [String] = []
        for c in specs {
            var pitches: [Int]
            if let inv = c.inversion {
                pitches = try MusicTheory.chordPitches(c.symbol, octave: c.octave, inversion: inv)
            } else if voiceLead, let prev {
                // Pick the inversion/octave shift whose center is closest to the previous voicing.
                let base = try MusicTheory.chordPitches(c.symbol, octave: c.octave)
                let hasSlash = c.symbol.contains("/") && !c.symbol.hasSuffix("6/9")
                let upper = hasSlash ? Array(base.dropFirst()) : base
                var best = base, bestCost = Double.infinity
                let target = Double(prev.reduce(0, +)) / Double(prev.count)
                for inv in 0..<max(upper.count, 1) {
                    for shift in [-12, 0] {
                        var v = upper
                        for _ in 0..<inv { v.append(v.removeFirst() + 12) }
                        v = v.map { $0 + shift }
                        let center = Double(v.reduce(0, +)) / Double(v.count)
                        let cost = abs(center - target) + Double(abs((v.min() ?? 0) - (prev.min() ?? 0))) * 0.25
                        if cost < bestCost { bestCost = cost; best = hasSlash ? [base[0]] + v.sorted() : v.sorted() }
                    }
                }
                pitches = best
            } else {
                pitches = try MusicTheory.chordPitches(c.symbol, octave: c.octave)
            }
            prev = pitches
            voicings.append("\(c.symbol): \(pitches.map(MusicTheory.noteName).joined(separator: " "))")
            if addBass, let low = pitches.min() {
                let root = try MusicTheory.chordPitches(c.symbol.split(separator: "/").first.map(String.init) ?? c.symbol, octave: c.octave)[0]
                var b = root - 12
                while b >= low { b -= 12 }
                notes.append(Note(pitch: max(0, b), start: c.start, duration: c.duration, velocity: c.velocity))
            }
            switch style {
            case "block":
                for p in pitches { notes.append(Note(pitch: p, start: c.start, duration: c.duration, velocity: c.velocity)) }
            case "strum":
                for (k, p) in pitches.enumerated() {
                    let off = Double(k) * rate
                    notes.append(Note(pitch: p, start: c.start + off, duration: max(c.duration - off, 0.05), velocity: c.velocity * (1 - Double(k) * 0.04)))
                }
            default:
                let sorted = pitches.sorted()
                var order: [Int]
                switch style {
                case "arp_down": order = sorted.reversed()
                case "arp_updown": order = sorted + sorted.dropFirst().dropLast().reversed()
                default: order = sorted
                }
                let steps = max(1, Int((c.duration / rate).rounded(.down)))
                for k in 0..<steps {
                    let p = style == "arp_random" ? sorted[Int(rng.unit() * Double(sorted.count)) % sorted.count] : order[k % order.count]
                    notes.append(Note(pitch: p, start: c.start + Double(k) * rate, duration: rate * 0.9, velocity: c.velocity * (k % 2 == 0 ? 1 : 0.85)))
                }
            }
        }
        var result = try insert(notes, into: clipID, replace: a.bool("replace") ?? false)
        result["voicings"] = voicings
        return result
    }

    func addDrumPattern(_ a: JSONDict) throws -> JSONDict {
        guard let clipID = a.str("clip"), let clip = studio.clip(clipID) else { throw StudioError("No clip '\(a.str("clip") ?? "")'.") }
        guard let pattern = a["pattern"] as? JSONDict, !pattern.isEmpty else { throw StudioError("'pattern' must map drum names to step strings.") }
        let spb = Double(max(1, min(a.int("steps_per_beat") ?? 4, 16)))
        let step = 1 / spb
        let start = a.num("start") ?? 0
        let repeatFill = a.bool("repeat") ?? true
        let swing = clampD(a.num("swing") ?? 0, 0, 0.5)
        let base = clampD(a.num("velocity") ?? 0.8, 0, 1)
        var notes: [Note] = []
        var lanes: [String] = []
        for (drum, value) in pattern.sorted(by: { $0.key < $1.key }) {
            guard let str = value as? String else { throw StudioError("Pattern for '\(drum)' must be a string.") }
            let pitch = try MusicTheory.parsePitch(Int(drum).map { $0 as Any } ?? drum)
            let steps = Array(str.filter { !" |\n\t".contains($0) })
            guard !steps.isEmpty else { continue }
            let patternBeats = Double(steps.count) * step
            let span = repeatFill ? max(clip.length - start, patternBeats) : patternBeats
            let total = Int((span / step).rounded(.down))
            var hits = 0
            for k in 0..<total {
                let ch = steps[k % steps.count]
                let v: Double
                switch ch {
                case "X", "A", "!": v = min(1, base + 0.2)
                case "x", "1", "*": v = base
                case "o", "g": v = base * 0.5
                default: continue
                }
                let swingOffset = (k % 2 == 1) ? swing * step : 0
                notes.append(Note(pitch: pitch, start: start + Double(k) * step + swingOffset, duration: step * 0.9, velocity: v))
                hits += 1
            }
            lanes.append("\(drum)→\(pitch) (\(hits) hits)")
        }
        var result = try insert(notes, into: clipID, replace: a.bool("replace") ?? false)
        result["lanes"] = lanes
        return result
    }

    func transform(_ a: JSONDict) throws -> JSONDict {
        guard let clipID = a.str("clip"), studio.clip(clipID) != nil else { throw StudioError("No clip '\(a.str("clip") ?? "")'.") }
        let lo = try a["pitch_min"].map(MusicTheory.parsePitch) ?? 0
        let hi = try a["pitch_max"].map(MusicTheory.parsePitch) ?? 127
        let from = a.num("from") ?? -.infinity, to = a.num("to") ?? .infinity
        let scale = try a.str("scale").map(MusicTheory.parseScale)
        var rng = Rand(seed: freshSeed())
        var changed = 0
        try studio.editNotes(clip: clipID) { list, length in
            let sel = list.indices.filter { list[$0].pitch >= lo && list[$0].pitch <= hi && list[$0].start >= from && list[$0].start < to }
            changed = sel.count
            guard !sel.isEmpty else { return }
            let semis = (a.int("transpose") ?? 0) + 12 * (a.int("octave") ?? 0)
            for i in sel {
                var n = list[i]
                n.pitch = max(0, min(127, n.pitch + semis))
                if let (root, iv) = scale { n.pitch = max(0, min(127, MusicTheory.snap(n.pitch, root: root, intervals: iv))) }
                if let st = a.num("stretch"), st > 0 { n.start *= st; n.duration *= st }
                if let sh = a.num("shift") { n.start = max(0, n.start + sh) }
                if let q = a.num("quantize"), q > 0 {
                    let strength = clampD(a.num("quantize_strength") ?? 1, 0, 1)
                    let target = (n.start / q).rounded() * q
                    n.start += (target - n.start) * strength
                }
                list[i] = n
            }
            if a.bool("legato") == true {
                let starts = Set(sel.map { list[$0].start }).sorted()
                for i in sel {
                    if let next = starts.first(where: { $0 > list[i].start + 1e-6 }) { list[i].duration = next - list[i].start }
                    else { list[i].duration = max(list[i].duration, length - list[i].start) }
                }
            }
            if a.bool("reverse") == true {
                let first = sel.map { list[$0].start }.min() ?? 0
                let last = sel.map { list[$0].start + list[$0].duration }.max() ?? 0
                for i in sel { list[i].start = first + (last - (list[i].start + list[i].duration)) }
            }
            let tempo = studio.project.tempo
            for i in sel {
                var n = list[i]
                if let vs = a.num("velocity_scale") { n.velocity *= vs }
                if let va = a.num("velocity_add") { n.velocity += va }
                if let v = a.num("velocity_set") { n.velocity = v }
                if let h = a.num("humanize"), h > 0 {
                    let jitterBeats = 0.02 * tempo / 60 * h
                    n.start = max(0, n.start + rng.next() * jitterBeats)
                    n.velocity += rng.next() * 0.12 * h
                }
                n.velocity = clampD(n.velocity, 0.01, 1)
                n.duration = max(0.01, n.duration)
                list[i] = n
            }
        }
        if let c = studio.clip(clipID), let maxEnd = c.notes.map({ $0.start + $0.duration }).max(), maxEnd > c.length + 1e-9 {
            let bar = Double(studio.project.beatsPerBar)
            try studio.updateClip(clipID) { $0.length = ceil(maxEnd / bar) * bar }
        }
        let c = studio.clip(clipID)!
        return ["clip": clipID, "notes_changed": changed, "note_count": c.notes.count, "clip_length": c.length]
    }
}
