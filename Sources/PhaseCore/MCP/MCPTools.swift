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
private let targetRef: JSONDict = ["type": ["string", "integer"], "description": "\"master\" for the master bus, a submix bus id or name (\"bus:Glitch\"), or a track id / name / index"]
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

    Model: a project has a tempo and tracks. Each track has one synth (engine: analog, wavetable, fm, additive, pluck, modal, drums, poly, piano, epiano, bass), \
    for a realistic acoustic piano use engine piano (presets Concert Grand, Upright Piano…; piano.pedal holds the sustain pedal), \
    for Rhodes or Wurlitzer use engine epiano (presets Suitcase Rhodes, Lush Rhodes, Stage Rhodes, Dyno Rhodes, Wurlitzer; epiano.pedal, epiano.tremolo; \
    play it with velocity, the bark comes with harder notes), for a fat Moog Taurus-style bass use engine bass (presets Taurus Bass, Taurus Pedal, \
    Rolling Sub, Reese Bass, Deep Sub, Moog Pluck Bass; voice.mode mono/legato), for breakbeats use drums with drums.kit acoustic \
    (presets Break Kit, Amen Kit, Think Kit, Jazz Kit: ghost snares at low velocity, ride 51, ride bell 53, tambourine 54, shaker 70; \
    drums.pitch, drums.crunch for the sampled-break sound), for 808s use drums.kit tr808 (presets 808 Kit, 808 Boom, 808 Electro: \
    accents by velocity, congas 62-64, maracas 70, claves 75). Lush spaces: the hall effect (long modulated reverb) and ensemble (string-machine chorus). \
    get_chords reads the song's chords as a lead sheet would show them. \
    new_project with template 'Atmospheric Drum & Bass' starts an LTJ Bukem-style sketch to build on. \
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
    Plugin chains: every track and the master bus also take the Audio Unit effects installed on the Mac (list_plugins, add_plugin, \
    plugin_params, then update_effect params by parameter name). Mastering: master add_chain, then master match_loudness with a \
    target (-14 LUFS for streaming); analyze_mix reports integrated LUFS and true peak. Production effects for any chain: parametric \
    (6-band EQ, stereo/mid/side), multiband, glue (bus compressor), deesser, tape, exciter, transient, gate, clipper (before the \
    limiter), utility (gain, polarity, mono, DC). export_audio bit_depth 16 dithers for CD/distribution.
    Instrumental and score writing (chamber, orchestral, film-score cues): start with add_ensemble (industrial_chamber for \
    brass pulse, prepared piano and steel; brass_choir; string_orchestra; minimalist) or presets from the Piano, Brass, Strings, Winds, \
    Metal and Orchestral Perc categories (list_presets gives each instrument's range; keep parts inside it). Build the piece from one short \
    motif: state it, then develop_motif (transpose, invert, retrograde, augment, fragment, sequence) across sections and instruments. \
    Drive it with add_pulse (steady repeated notes or chords with accents like "3+3+2", a velocity ramp for crescendo, rate_end to \
    tighten, process additive for Glass-like growth). Give the form an arc: sparse opening, pulse entering, layers added, a climax with \
    brass and steel, then release; transform_notes dynamics ramps shape each phrase. Metal and prepared piano work as rhythm and colour, \
    bowed and scraped presets as long tension; hold notes for bow/scrape presets (they sound while held).
    Recording: audio tracks capture one input channel each, MIDI tracks capture incoming notes (optionally one MIDI channel each); \
    arm_track, then record start/stop. Takes are placed in sync with the sequence and the MIDI sent out (list_audio_inputs). \
    To print external synths: give each MIDI track a set_midi_output, add an audio track per synth input with source = that MIDI track, \
    calibrate_recording once with a percussive sound, turn the loop on over the part, then record start with arm_synths and stop after two passes.
    Every track has an About page. Whenever you create a track or write its part, set key and about (add_track or update_track): \
    the key or scale(s) the part is in, why that key (how it sits against the other tracks' chords, borrowed or outside notes, \
    modulations), and what the part does in the song. Keep it to a few short lines, and update it when you change the part. \
    get_track's detected_keys shows what the notes actually fit.
    Base harmony on the song as written: analyze_harmony reads every track's notes step by step (the chord sounding, \
    the notes each part plays, the song key), and get_project with include_notes or get_clip gives exact notes. \
    After writing a pitched part, give it a fretboard chart with set_fretboard (the chords it plays over, at song beats, \
    each with a scale) so the user can see what to play over it on the Harmony tab's fretboard; get_fretboard shows what is on screen.
    Recorded audio: analyze_audio_clip measures a take and suggests fixes, and listens to it as music (key, chords on the song's \
    beats, each bar's rhythm as sixteenth steps, timing feel, range): record a guitar, analyze it, then \
    accompany_audio_clip adds keys, pad, bass, drums or arp on its chords and rhythm in one call (progression overrides the \
    chords), or write parts by hand (add_chords on its chords, add_drum_pattern from its patterns, bass on its roots). transcribe_audio_clip writes the take \
    into its clip as notes so get_chords, analyze_harmony and harmonize read it like any part. process_audio cleans and transforms it (highpass, dehum, \
    declick, denoise, normalize, strip_silence, trim_silence, stretch, pitch, speed, reverse, render any effect into it, consolidate); \
    edit_audio_clip sets clip gain and fades; trim_clip and split_clip edit any clip. record count_in_bars clicks a metronome before a take.
    Buses: add_bus / route_track send tracks into a submix with its own chain (add_effect target = the bus name). glitch_submix glitches \
    a group of tracks together (stutter, reverse, tape stop, scatter, freeze, chop, crush, filter sweeps; beat-synced and seeded) while \
    the rest stays clean.
    Song form: add_section / set_sections mark Intro, Verse, Drop… on the timeline; each section can set its tempo (ramp_to for \
    accelerando or ritardando), meter, groove (set_groove: swing, shuffle, MPC, push, humanize, accents; track_groove sets how much a \
    track follows) and key. The key graph (set_key_graph, add_key_transition, suggest_key_graph) is a state machine of the key changes \
    the song may make; walk_key_graph assigns section keys along it, and get_form flags section key changes the graph doesn't allow. \
    harmonize writes a harmony track for a melody (thirds, sixths, chords, counter-melody) in each section's key; key-locked tracks \
    (set_scale_lock) keep entered notes in key.
    Native Phase plugins (.phaseplugin, built with the SDK in sdk/): list_plugins shows them with their params under native. \
    Effects go in with add_effect kind native + plugin; instruments with add_track or set_synth plugin, their params as \
    set_synth params plugin.<id>. reload_plugins picks up new or rebuilt ones.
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
            // Another app polls the clock many times a second: keep that out of the activity log.
            if name != "sync_clock" || (args["action"] as? String ?? "status") != "status" { studio.log(name, summarize(args)) }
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
        var d: JSONDict = ["id": e.id, "kind": e.kind.rawValue, "enabled": e.enabled, "params": e.params.mapValues(r4)]
        if let p = e.plugin {
            d["plugin"] = p.name
            d["manufacturer"] = p.manufacturer
            d["status"] = studio.plugins.failures[e.id].map { "failed: \($0)" } ?? (studio.plugins.renders[e.id] != nil ? "loaded" : "loading")
        }
        if e.kind == .native, let id = e.native {
            let p = NativePlugins.shared.plugin(id: id)
            d["plugin"] = id
            d["name"] = p?.name ?? id
            d["status"] = p == nil ? "missing: not installed, audio passes through" : "loaded"
        }
        return d
    }

    /// A native plugin: what it is and its parameters.
    func nativeJSON(_ p: NativePlugin) -> JSONDict {
        ["id": p.id, "name": p.name, "kind": p.kind.rawValue, "vendor": p.vendor, "version": p.version, "description": p.summary,
         "path": p.path,
         "params": p.params.map { q -> JSONDict in
             var d: JSONDict = ["id": q.id, "name": q.name, "min": q.min, "max": q.max, "default": q.defaultValue]
             if !q.unit.isEmpty { d["unit"] = q.unit }
             if q.step > 0 { d["step"] = q.step }
             if q.log { d["log"] = true }
             if !q.labels.isEmpty { d["choices"] = q.labels }
             if !q.help.isEmpty { d["help"] = q.help }
             return d
         }]
    }

    func noteJSON(_ n: Note) -> JSONDict {
        ["pitch": n.pitch, "name": MusicTheory.noteName(n.pitch), "start": r4(n.start), "duration": r4(n.duration), "velocity": r4(n.velocity)]
    }

    /// The musical reading of a recorded clip (analyze_audio_clip, transcribe_audio_clip).
    func listeningJSON(_ l: ClipListening, attacks: Bool) -> JSONDict {
        let key = l.keys.first?.scale
        let meter = studio.project.meterMap
        func bar(_ b: Double) -> Int { meter.position(at: b + 1e-6).bar + 1 }
        var d: JSONDict = [
            "key": key?.spelledName ?? NSNull(),
            "key_alternatives": l.keys.dropFirst().map(\.scale.spelledName),
            "texture": l.texture,
            "notes_at_once": l.polyphony,
            "chords": l.chords.map { sp -> JSONDict in
                ["from_beat": r4(sp.start), "to_beat": r4(sp.end), "bar": bar(sp.start), "chord": sp.chord.symbol(in: key)]
            },
            "range": l.lowest.map { lo in ["low": MusicTheory.noteName(lo), "high": MusicTheory.noteName(l.highest ?? lo)] as JSONDict } ?? NSNull(),
            "tempo_estimate": l.tempoEstimate ?? NSNull(),
            "song_tempo": studio.project.tempo,
            "timing": ["median_ms": r1(l.timingMs), "spread_ms": r1(l.timingSpreadMs),
                       "feel": abs(l.timingMs) < 8 ? "on the grid" : (l.timingMs > 0 ? "behind the beat" : "ahead of the beat")] as JSONDict,
            "attacks_per_beat": r1(l.attacksPerBeat * 10) / 10,
            "common_bar_pattern": l.commonPattern ?? NSNull(),
            "bars": l.bars.prefix(64).map { ["bar": $0.bar, "pattern": $0.pattern, "rms_db": r1($0.rmsDb)] as JSONDict },
        ]
        if attacks { d["attacks"] = l.onsets.prefix(512).map { ["beat": r4($0.beat), "strength": r1($0.strength * 10) / 10] as JSONDict } }
        return d
    }

    func clipJSON(_ c: Clip, notes: Bool) -> JSONDict {
        var d: JSONDict = ["id": c.id, "name": c.name, "start": r4(c.start), "length": r4(c.length), "end": r4(c.end), "note_count": c.notes.count]
        if notes { d["notes"] = c.notes.map(noteJSON) }
        if let a = c.audio {
            d["audio_file"] = a.file; d["audio_offset_seconds"] = r4(a.offset)
            d["gain_db"] = r1(a.gainDb ?? 0); d["fade_in"] = r4(a.fadeIn ?? 0); d["fade_out"] = r4(a.fadeOut ?? 0)
            d["seconds"] = r4(c.length * 60 / studio.project.tempo)
        }
        if !c.notes.isEmpty {
            d["pitch_range"] = "\(MusicTheory.noteName(c.notes.map(\.pitch).min()!))–\(MusicTheory.noteName(c.notes.map(\.pitch).max()!))"
        }
        return d
    }

    /// An audio input device by name (case-insensitive, exact or partial).
    func inputDevice(_ query: String) throws -> AudioInputDevice {
        let r = studio.recorder
        r.refreshDevices()
        let q = query.lowercased()
        guard let d = r.devices.first(where: { $0.name.lowercased() == q }) ?? r.devices.first(where: { $0.name.lowercased().contains(q) }) else {
            throw StudioError("No input device matching '\(query)'. Devices: \(r.devices.map(\.name).joined(separator: ", ")).")
        }
        return d
    }

    func trackJSON(_ t: Track, index: Int, notes: Bool) -> JSONDict {
        ["id": t.id, "index": index, "name": t.name, "engine": t.patch.engine.rawValue, "volume_db": r1(t.volumeDb), "pan": r4(t.pan),
         "mute": t.mute, "solo": t.solo, "effects": t.effects.map(effectJSON), "clips": t.clips.map { clipJSON($0, notes: notes) },
         "midi_out": t.midiOut.map(routeJSON) ?? NSNull(), "kind": t.isAudio ? "audio" : "instrument",
         "audio_input_channel": t.audioInput.flatMap { $0.isAssigned ? $0.channel + 1 : nil } ?? NSNull(),
         "audio_input_device": t.isAudio ? (studio.recorder.inputDevice(of: t)?.name ?? NSNull()) as Any : NSNull(), "midi_in_channel": t.midiInChannel ?? NSNull(),
         "armed": studio.recorder.isArmed(t.id), "key": t.key ?? NSNull(), "about": t.about ?? NSNull(), "chart": t.chart.map(chartJSON) ?? NSNull(),
         "detected_keys": HarmonicSpace.keys(of: t).map { "\($0.scale.spelledName) (\(Int(($0.fit * 100).rounded()))% of notes)" },
         "output": t.output.flatMap { id in studio.project.busList.first { $0.id == id }.map { "bus \($0.name) (\($0.id))" } } ?? "master",
         "instrument_plugin": t.patch.engine == .external ? t.patch.external.map { e -> JSONDict in
             ["plugin": e.plugin, "installed": NativePlugins.shared.plugin(id: e.plugin) != nil, "params": e.params.mapValues(r4)]
         } ?? NSNull() : NSNull()]
    }

    func busJSON(_ b: Bus) -> JSONDict {
        ["id": b.id, "name": b.name, "volume_db": r1(b.volumeDb), "pan": r4(b.pan), "mute": b.mute,
         "effects": b.effects.map(effectJSON), "tracks": studio.project.members(of: b.id).map(\.name)]
    }

    func chartJSON(_ c: HarmonyChart) -> JSONDict {
        ["marks": c.marks.map { m -> JSONDict in
            var d: JSONDict = ["beat": m.beat, "chord": m.chord]
            if let sc = m.scale { d["scale"] = sc }
            return d
        }, "loop": c.loop ?? NSNull()]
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
            "buses": p.busList.map(busJSON),
            "sections": p.sectionList.map(sectionJSON),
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

    func effectTarget(_ raw: Any?) throws -> EffectTarget {
        if let s = raw as? String {
            if s.lowercased() == "master" { return .master }
            // A bus by id or name (bus:Name also works), unless a track has that name.
            let name = s.lowercased().hasPrefix("bus:") ? String(s.dropFirst(4)) : s
            if s.lowercased().hasPrefix("bus:") || (try? studio.trackIndex(s)) == nil, let id = try? studio.busID(name) { return .bus(id) }
        }
        return .track(try studio.trackIndex(raw))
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
        // A key-locked track (harmony parts) keeps its notes in the key at each point of the song.
        let p = studio.project, track = p.tracks[loc.track], at = track.clips[loc.clip].start
        var snapped = 0
        let notes = notes.map { n -> Note in
            var n = n
            let q = p.constrain(n.pitch, at: at + n.start, track: track)
            if q != n.pitch { n.pitch = q; snapped += 1 }
            return n
        }
        try studio.editNotes(clip: clipID) { list, _ in
            if replace { list.removeAll() }
            list += notes
        }
        let c = studio.clip(clipID)!
        var out: JSONDict = ["clip": clipID, "added": notes.count, "note_count": c.notes.count, "clip_length": c.length]
        if snapped > 0 { out["snapped_to_key"] = snapped }
        return out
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

        tool("list_presets", "List factory synth presets with their engine, category, and for instruments the comfortable written range (keep parts inside it).", O([:]), readOnly: true) { _ in
            Presets.all.map { pr -> JSONDict in
                var d: JSONDict = ["name": pr.name, "engine": pr.patch.engine.rawValue, "category": pr.category]
                if let r = pr.range { d["range"] = "\(MusicTheory.noteName(r.lowerBound))–\(MusicTheory.noteName(r.upperBound))" }
                return d
            }
        }

        // ---- Project
        tool("new_project", "Start a new, empty project (no tracks), or one from a template. The previous project is discarded unless saved.",
             O(["name": S("Project name"), "tempo": N("BPM, default 120"), "beats_per_bar": I("Time signature numerator, default 4"),
                "template": S("Start from a template instead of empty: " + Studio.templates.map { "'\($0.name)' (\($0.summary))" }.joined(separator: "; "))])) { a in
            if let name = a.str("template") {
                guard let t = Studio.template(named: name) else {
                    throw ParamError("Unknown template '\(name)'. Templates: " + Studio.templates.map(\.name).joined(separator: ", "))
                }
                s.newProject(template: t)
                if let v = a.str("name") { s.mutate { $0.name = v } }
                return self.projectJSON(notes: false)
            }
            s.newProject(name: a.str("name") ?? "Untitled", tempo: a.num("tempo") ?? 120)
            if let b = a.int("beats_per_bar") { s.mutate { $0.beatsPerBar = max(1, min(b, 16)); $0.loopEnd = Double($0.beatsPerBar * 4) } }
            return self.projectJSON(notes: false)
        }

        tool("set_song", "Change song-level settings: name, tempo, time signature, master volume, and loop region (in beats).",
             O(["name": S("Project name"), "tempo": N("BPM 20–300"), "beats_per_bar": I("1–16"), "beat_unit": I("2, 4, 8 or 16"),
                "master_volume_db": N("-60 to +6"), "loop_enabled": B("Loop playback between loop_start and loop_end"),
                "loop_start": N("Loop start beat"), "loop_end": N("Loop end beat"),
                "loop_whole_song": B("Loop every bar of the song and keep following it as it grows (the default for new projects)")])) { a in
            if a.bool("loop_whole_song") == true { s.loopWholeSong() }
            s.mutate { p in
                if let v = a.str("name") { p.name = v }
                if let v = a.num("tempo") { p.tempo = clampD(v, 20, 300) }
                if let v = a.int("beats_per_bar") { p.beatsPerBar = max(1, min(v, 16)) }
                if let v = a.int("beat_unit"), [2, 4, 8, 16].contains(v) { p.beatUnit = v }
                if let v = a.num("master_volume_db") { p.masterVolumeDb = clampD(v, -60, 6) }
                if let v = a.bool("loop_enabled") { p.loopEnabled = v }
                if let v = a.num("loop_start") { p.loopStart = max(0, v); p.loopFollowsSong = false }
                if let v = a.num("loop_end") { p.loopEnd = max(p.loopStart + 0.25, v); p.loopFollowsSong = false }
            }
            let p = s.project
            return ["name": p.name, "tempo": p.tempo, "time_signature": "\(p.beatsPerBar)/\(p.beatUnit)", "master_volume_db": p.masterVolumeDb,
                    "loop": ["enabled": p.loopEnabled, "start": p.loopStart, "end": p.loopEnd, "follows_song": p.loopFollowsSong == true]] as JSONDict
        }

        tool("transport", "Control playback so the user can listen: play (optionally from a beat), stop, toggle, seek, or rewind to the start of the song.",
             O(["action": E(["play", "stop", "toggle", "seek", "rewind"], "Transport action"), "beat": N("Beat position for play/seek")], ["action"])) { a in
            switch a.str("action") ?? "" {
            case "play":
                s.play(from: a.num("beat"))
                if let b = a.num("beat") { s.revealBeat(b) }
            case "stop": s.stop()
            case "toggle": s.togglePlay()
            case "seek":
                s.seek(a.num("beat") ?? 0)
                s.revealBeat(a.num("beat") ?? 0)
            case "rewind": s.returnToStart()
            default: throw StudioError("action must be play, stop, toggle, seek or rewind.")
            }
            let p = s.project
            return ["playing": s.live.isPlaying, "beat": a.num("beat") ?? s.live.beat, "tempo": p.tempo,
                    "loop": p.loopEnabled ? "\(p.loopStart)–\(p.loopEnd)" : "off"] as JSONDict
        }

        tool("sync_clock", "Play in sync with another app on this Mac (Basel uses it). Times are seconds of the shared host clock (mach_absolute_time, as AVAudioTime.seconds(forHostTime:) reports them). status (default) returns where the transport is: `anchor` is the beat sounding at `anchor.host_time`, moving at `tempo`. play starts from `beat` when host time `host_time` reaches the speakers (omit host_time for now). stop stops; seek moves the playhead.",
             O(["action": E(["status", "play", "stop", "seek"], "Default status"), "beat": N("Beat to play or seek from"),
                "host_time": N("Host time in seconds when the beat should sound (play)")])) { a in
            let ticks = TimeAnchor.ticksPerSecond
            switch a.str("action") ?? "status" {
            case "status": break
            case "play":
                let beat = a.num("beat") ?? s.live.beat
                if let t = a.num("host_time"), t > 0 { s.play(from: beat, atHostTime: UInt64(t * ticks)) } else { s.play(from: beat) }
            case "stop": s.stop()
            case "seek": s.seek(a.num("beat") ?? 0)
            default: throw StudioError("action must be status, play, stop or seek.")
            }
            let p = s.project
            var out: JSONDict = [
                "playing": s.clock != nil, "beat": s.core.status.beat, "tempo": p.tempo, "beats_per_bar": p.beatsPerBar,
                "loop": ["enabled": p.loopEnabled, "start": p.loopStart, "end": p.loopEnd],
                "song_end_beat": p.songEnd, "now": Double(mach_absolute_time()) / ticks,
            ]
            if let c = s.clock { out["anchor"] = ["host_time": Double(c.hostTime) / ticks, "beat": c.beat] }
            return out
        }

        tool("history", "Undo or redo edits.", O(["action": E(["undo", "redo"], "Direction"), "steps": I("How many steps (default 1)")], ["action"])) { a in
            guard let action = a.str("action"), ["undo", "redo"].contains(action) else { throw StudioError("Pass action undo or redo.") }
            let steps = max(1, min(a.int("steps") ?? 1, 100))
            for _ in 0..<steps { action == "redo" ? s.redo() : s.undo() }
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
                "volume_db": N("Fader level, -60..+6 (default -6)"), "pan": N("-1 left .. 1 right"),
                "plugin": S("Play a native instrument plugin (id or name, from list_plugins) instead of a built-in engine"),
                "key": S("Key or scale(s) the part will be in, e.g. \"A minor\" or \"D dorian → F lydian\""),
                "about": S("A few short lines for the track's About page: why this key, how it relates to the other tracks' harmony, and the part's role. Plain text; lines starting with \"- \" become bullets.")])) { a in
            let engine = try a.str("engine").map { e -> EngineKind in
                guard let k = EngineKind(rawValue: e.lowercased()) else { throw StudioError("Unknown engine '\(e)'.") }
                return k
            }
            let instrument = try a.str("plugin").map { try s.findNativePlugin($0, kind: .instrument) }
            let id = try s.addTrack(name: a.str("name") ?? instrument?.name, engine: instrument == nil ? engine : nil, preset: a.str("preset"))
            let i = try s.trackIndex(id)
            if let instrument { try s.setInstrument(i, plugin: instrument) }
            if a["volume_db"] != nil || a["pan"] != nil || a["key"] != nil || a["about"] != nil {
                s.updateTrack(i) { t in
                    if let v = a.num("volume_db") { t.volumeDb = clampD(v, -60, 6) }
                    if let v = a.num("pan") { t.pan = clampD(v, -1, 1) }
                    if let v = a.str("key") { t.key = v.isEmpty ? nil : v }
                    if let v = a.str("about") { t.about = v.isEmpty ? nil : v }
                }
            }
            let tr = s.project.tracks[i]
            return ["track_id": id, "name": tr.name, "engine": tr.patch.engine.rawValue, "index": i] as JSONDict
        }

        tool("update_track", "Change a track's name, fader, pan, mute/solo, color, position in the track list, or its key and About text.",
             O(["track": trackRef, "name": S("New name"), "volume_db": N("-60..+6"), "pan": N("-1..1"), "mute": B("Mute"), "solo": B("Solo"),
                "key": S("Key or scale(s) of the part (\"\" clears)"), "about": S("About text: why this key, harmonic relation to other tracks, role (\"\" clears)"),
                "color": I("Color index 0–7"), "index": I("Move the track to this position")], ["track"])) { a in
            var i = try s.trackIndex(a["track"])
            s.updateTrack(i) { t in
                if let v = a.str("name") { t.name = v }
                if let v = a.num("volume_db") { t.volumeDb = clampD(v, -60, 6) }
                if let v = a.num("pan") { t.pan = clampD(v, -1, 1) }
                if let v = a.bool("mute") { t.mute = v }
                if let v = a.bool("solo") { t.solo = v }
                if let v = a.int("color") { t.colorIndex = ((v % 8) + 8) % 8 }
                if let v = a.str("key") { t.key = v.isEmpty ? nil : v }
                if let v = a.str("about") { t.about = v.isEmpty ? nil : v }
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

        // ---- Recording
        tool("list_audio_inputs", "List audio input devices (USB interfaces, the built-in mic…), the audio tracks with the device and channel each records, the selected device's channels (with current peak level and the audio tracks recording each), which tracks are armed, the recording offset, and where takes are saved.",
             O([:]), readOnly: true) { _ in
            let r = s.recorder
            r.refreshDevices()
            let levels = r.levels
            let audioTracks = s.project.tracks.filter(\.isAudio).map { t -> JSONDict in
                var d: JSONDict = ["id": t.id, "name": t.name]
                d["input_channel"] = t.audioInput.flatMap { $0.isAssigned ? $0.channel + 1 : nil } ?? NSNull()
                d["device"] = r.inputDevice(of: t)?.name ?? NSNull()
                // The interface it was set to, when that one isn't connected (it records from `device` meanwhile).
                d["device_missing"] = r.inputMissing(t) ? (t.audioInput?.deviceName ?? "unknown") : NSNull()
                return d
            }
            return [
                "devices": r.devices.map { ["name": $0.name, "channels": $0.channels, "sample_rate": $0.sampleRate] as JSONDict },
                "selected": r.device.map { d in
                    ["name": d.name, "channels": (0..<d.channels).map { c in
                        ["channel": c + 1, "label": d.label(c),
                         "peak_db": c < levels.count ? r1(gainToDb(Double(levels[c]))) : NSNull(),
                         "tracks": r.tracks(for: c).map(\.id),
                         "synth_from": r.tracks(for: c).first?.audioInput?.source ?? NSNull()] as JSONDict }] as JSONDict } ?? NSNull(),
                "armed": s.project.tracks.filter { r.isArmed($0.id) }.map { ["id": $0.id, "name": $0.name, "kind": $0.isAudio ? "audio" : "midi"] as JSONDict },
                "audio_tracks": audioTracks,
                "recording": r.isRecording,
                "synth_tracks": r.synthTracks.map { t -> JSONDict in
                    ["id": t.id, "name": t.name, "input_channel": (t.audioInput?.channel ?? 0) + 1, "records_synth_of": t.audioInput?.source ?? NSNull()]
                },
                "mute_midi_after_take": r.muteSourcesAfterTake,
                "loop": s.project.loopEnabled ? ["start": s.project.loopStart, "end": s.project.loopEnd] as JSONDict : NSNull(),
                "offset_ms": r.offsetMs,
                "input_latency_ms": r.inputLatency.map { r1($0 * 1000) } ?? NSNull(),
                "output_latency_ms": r1(s.core.outputLatency * 1000),
                "folder": r.recordingsFolder().path,
                "note": r.message ?? NSNull(),
            ] as JSONDict
        }

        tool("set_audio_input", "Choose the audio input device the Record tab shows, and that new audio tracks record from (case-insensitive, partial match). Each audio track keeps its own device, so tracks on different interfaces record together.",
             O(["device": S("Device name from list_audio_inputs")], ["device"])) { a in
            let d = try self.inputDevice(a.str("device") ?? "")
            s.recorder.select(d)
            return ["device": d.name, "channels": d.channels] as JSONDict
        }

        tool("add_audio_track", "Add an audio track that records one input channel of an audio interface (default: the selected device); without channel it has no input until arm_track sets input_channel/device. Arm it with arm_track, then record. For an external synth driven by a MIDI track (set_midi_output) and wired back into this input, pass source: that MIDI track then plays during takes and is muted after (no doubling).",
             O(["channel": I("Input channel, 1-based (omit for a track with no input yet)"), "name": S("Track name (defaults to the channel's name, or '<source> audio')"),
                "device": S("Input device name from list_audio_inputs (partial match; default the selected one)"),
                "source": S("MIDI track (id or name) whose external synth is plugged into this input")])) { a in
            let ch = a.int("channel")
            if let ch, ch < 1 { throw StudioError("channel must be 1 or more.") }
            let src = try a["source"].map { s.project.tracks[try s.trackIndex($0)] }
            if let src, src.isAudio { throw StudioError("\(src.name) is an audio track; source must be a MIDI track.") }
            let dev = try a.str("device").map { try self.inputDevice($0) } ?? s.recorder.device
            if let dev, let ch, ch > dev.channels { throw StudioError("\(dev.name) has \(dev.channels) input channel\(dev.channels == 1 ? "" : "s").") }
            let id = s.addAudioTrack(channel: ch.map { $0 - 1 }, name: a.str("name") ?? src.map { "\($0.name) audio" } ?? ch.flatMap { dev?.label($0 - 1) }, device: dev)
            if let src { s.updateTrack(try s.trackIndex(id)) { $0.audioInput?.source = src.id } }
            return ["track_id": id, "source": src?.id ?? NSNull()] as JSONDict
        }

        tool("arm_track", "Arm or disarm a track for recording. Audio tracks record their input channel; other tracks record MIDI input and play it live. midi_channel limits a MIDI track to one incoming channel (0 = any), so several devices or channels record onto separate tracks at once.",
             O(["track": trackRef, "armed": B("Default true"), "midi_channel": I("MIDI tracks: 1–16, or 0 for any channel"),
                "input_channel": I("Audio tracks: input channel, 1-based"),
                "device": S("Audio tracks: input device name from list_audio_inputs (partial match)"),
                "source": S("Audio tracks: MIDI track whose external synth feeds this input (\"\" = none, e.g. a guitar)")], ["track"])) { a in
            let i = try s.trackIndex(a["track"])
            let t = s.project.tracks[i]
            if let ch = a.int("midi_channel") {
                guard !t.isAudio else { throw StudioError("\(t.name) is an audio track; use input_channel.") }
                s.updateTrack(i) { $0.midiInChannel = (1...16).contains(ch) ? ch : nil }
            }
            if a.int("input_channel") != nil || a.str("device") != nil {
                guard t.isAudio else { throw StudioError("\(t.name) is not an audio track; use midi_channel.") }
                let dev = try a.str("device").map { try self.inputDevice($0) } ?? s.recorder.inputDevice(of: t) ?? s.recorder.device
                let ch = max(a.int("input_channel") ?? (t.audioInput?.channel ?? 0) + 1, 1) - 1
                if let dev {
                    if ch >= dev.channels { throw StudioError("\(dev.name) has \(dev.channels) input channel\(dev.channels == 1 ? "" : "s").") }
                    s.recorder.setInput(t.id, device: dev, channel: ch)
                } else {
                    s.updateTrack(i) { $0.audioInput?.channel = ch }
                }
            }
            if let ref = a.str("source") {
                guard t.isAudio else { throw StudioError("\(t.name) is not an audio track; source is for audio tracks.") }
                let src = ref.isEmpty ? nil : s.project.tracks[try s.trackIndex(ref)]
                if let src, src.isAudio { throw StudioError("\(src.name) is an audio track; source must be a MIDI track.") }
                s.updateTrack(i) { $0.audioInput?.source = src?.id }
            }
            let arm = a.bool("armed") ?? true
            if arm, let input = s.project.tracks[i].audioInput, !input.isAssigned {
                throw StudioError("\(t.name) has no input yet: pass input_channel (and device).")
            }
            s.recorder.setArmed(t.id, arm)
            return self.trackJSON(s.project.tracks[i], index: i, notes: false)
        }

        tool("calibrate_recording", "Measure the real delay between the timeline and an audio input, and set the recording offset to cancel it. Plays five short notes on a track (through its MIDI output, so an external synth's own delay is included) and listens on the input channel. Use a percussive sound and a healthy level.",
             O(["track": trackRef, "input_channel": I("Input channel, 1-based (default 1)")], ["track"])) { a in
            let i = try s.trackIndex(a["track"])
            let ch = max(1, a.int("input_channel") ?? 1) - 1
            let r = s.recorder
            let result: Result<[Double], StudioError> = await withCheckedContinuation { cont in
                r.calibrate(channel: ch, trackID: s.project.tracks[i].id) { cont.resume(returning: $0) }
            }
            switch result {
            case .success(let ms): return ["offset_ms": r.offsetMs, "delays_ms": ms.map(r1)] as JSONDict
            case .failure(let e): throw e
            }
        }

        tool("record", """
            Start or stop recording on the armed tracks, in sync with playback and MIDI output. start begins a take from the playhead (and starts playback); \
            punch_out ends the take but keeps playing; stop ends the take and stops. Takes land as clips: audio on audio tracks, notes on MIDI tracks. \
            With the loop on (set_song loop_enabled), the take wraps with the loop and every pass is laid onto the loop region, keeping the last, \
            so the audio loops exactly like the MIDI; record two passes for a seamless loop (the second starts with the first's release tail). \
            Audio tracks with a synth source unmute that MIDI track for the take and mute it afterwards (mute_midi_after).
            """,
             O(["action": E(["start", "punch_out", "stop"], "What to do"), "from_beat": N("start: move the playhead here first"),
                "count_in_bars": I("Bars of metronome before the take starts from a stopped transport (0 = off; remembered)"),
                "arm_synths": B("start: first arm every audio track that records a synth (source set)"),
                "mute_midi_after": B("Mute the MIDI tracks whose synths were recorded once the take ends (default on; remembered)")], ["action"])) { a in
            let r = s.recorder
            if let v = a.bool("mute_midi_after") { r.muteSourcesAfterTake = v }
            if let v = a.int("count_in_bars") { r.countInBars = min(max(v, 0), 8) }
            switch a.str("action") {
            case "start":
                if a.bool("arm_synths") == true { r.armSynths(true) }
                if let b = a.num("from_beat"), !r.isRecording { s.seek(b) }
                r.startTake()
                if !r.isRecording { throw StudioError(r.message ?? "Could not start recording.") }
                return ["recording": true, "armed": s.project.tracks.filter { r.isArmed($0.id) }.map(\.name),
                        "count_in_bars": s.live.isPlaying ? 0 : r.countInBars] as JSONDict
            case "punch_out":
                r.finishTake()
            default:
                s.stop()
            }
            return ["recording": false, "result": r.message ?? NSNull()] as JSONDict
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
                "plugin": S("Play a native instrument plugin (id or name, from list_plugins); its params are then plugin.<param id>"),
                "params": ["type": "object", "description": "Parameter path → value", "additionalProperties": true]], ["track"])) { a in
            let i = try s.trackIndex(a["track"])
            if let q = a.str("plugin") { try s.setInstrument(i, plugin: try s.findNativePlugin(q, kind: .instrument)) }
            let engine = try a.str("engine").map { e -> EngineKind in
                guard let k = EngineKind(rawValue: e.lowercased()) else { throw StudioError("Unknown engine '\(e)'.") }
                return k
            }
            let params = a["params"] as? JSONDict ?? [:]
            try s.setSynth(i, engine: engine, preset: a.str("preset"), params: params)
            let patch = s.project.tracks[i].patch
            var applied: JSONDict = [:]
            for (path, _) in SynthPatch.flatten(params) {
                applied[path] = path.hasPrefix("plugin.") ? patch.external?.params[String(path.dropFirst(7))].map(r4) ?? NSNull() : patch.value(at: path) ?? NSNull()
            }
            return ["track": s.project.tracks[i].id, "engine": patch.engine.rawValue, "applied": applied] as JSONDict
        }

        // ---- Sampler
        tool("sampler", """
            The sampler: load an audio file into an instrument track (it becomes a sampler) and cut it into slices, edit the slices, \
            or turn an audio clip into a sampler track (slice_clip) with a clip playing the slices where they were. \
            In slices mode key baseNote (36 = C2) plays slice 0, the next key slice 1, and so on; in keys mode one slice (sampler.slice) \
            plays across the keyboard at its own pitch on sampler.rootNote. Mode, play (oneshot/gate/loop), pitch, fine and the rest are \
            set_synth params (sampler.*); the shared filter, envelopes and modulation apply too.
            Actions: load (track, path, slice_by), slice (track, slice_by), set_slice (track, slice, pitch/gain_db/reverse/start/end), \
            split (track, at), join (track, slice), slice_clip (clip, slice_by), get (track).
            Words: speak (text, voice, rate, speech_pitch, cut, seed, beat; track optional, else a new track) says text into a sampler, \
            a slice per word labelled with it; with beat it also writes a clip there playing the speech as spoken. \
            Voices: system voices (names from voices), or open neural voices that run on this Mac and install themselves on first use \
            (no account; the first use of each downloads it, so it can take minutes): "piper:<voice>" (natural speech in ~40 languages, \
            e.g. piper:en_US-lessac-medium, piper:en_GB-alan-medium, piper:en_US-libritts_r-medium#12 for speaker 12; [[ phonemes ]] say raw sounds, \
            e.g. [[ aːːːː ]]), and "bark:v2/<lang>_speaker_<0-9>" (slow but expressive: words plus non-word sounds written as \
            [laughs], [laughter], [sighs], [gasps], [clears throat], [music], "hmm…", "uh", and ♪ sung lines ♪; each take differs, seed repeats one). \
            cut: words (a slice per word; the default, except Bark), sounds (a slice per sound between pauses, labelled after the prompt's [tag] \
            or first word, numbered: "laughs", "laughs 2"…; Bark's default), whole (one slice played across the keys at its own pitch on sampler.rootNote: \
            for sung or hummed tones to play as a melody). \
            For a vocal piece, give each track its own voice and lines: speak into each track (a new track per call without track), then place them \
            with beat, say or add_notes. \
            transcribe (track, language) cuts the loaded sample at the words it hears and labels them; \
            set_slice label names a slice by hand; say (track, text, beat, step) writes a clip speaking text with the labelled slices \
            (punctuation rests; step = beats per word, else each word's own length); place (track, beat) writes a clip playing the sample as spoken; \
            voices (engine: system/piper/bark, language) lists voices; install (engine) installs a neural engine ahead of time. \
            Labels are saved with the project.
            slice_by: transients (amount = sensitivity 0–1, default 0.5), equal (amount = count), beats (amount = beats per slice) or whole.
            """,
             O(["action": E(["load", "slice", "set_slice", "split", "join", "slice_clip", "get", "speak", "transcribe", "say", "place", "voices", "install"], "What to do"), "track": trackRef,
                "path": S("Audio file to load (~ allowed)"), "clip": S("slice_clip: the audio clip"),
                "slice_by": E(["transients", "equal", "beats", "whole"], "How to cut"), "amount": N("Sensitivity, count or beats, by slice_by"),
                "slice": I("Slice index (from 0)"), "pitch": N("Slice pitch in semitones"), "gain_db": N("Slice gain in dB"),
                "reverse": B("Play the slice backwards"), "start": N("Slice start, seconds into the file"), "end": N("Slice end, seconds into the file"),
                "at": N("split: seconds into the file"), "text": S("speak/say: the words"), "voice": S("speak: a system voice's name or identifier, piper:<voice>[#speaker] or bark:v2/<lang>_speaker_<n>"),
                "cut": E(["words", "sounds", "whole"], "speak: a slice per word, per sound, or one for it all"),
                "seed": I("speak (Bark): which take; the same seed says it the same way"),
                "engine": E(["system", "piper", "bark"], "voices/install: which voices"),
                "rate": N("speak: speed, 1 = the voice's own"), "speech_pitch": N("speak: voice pitch multiplier, 0.5–2"),
                "language": S("transcribe: language, e.g. en-US; voices: only this language (en, en_US, de…)"), "label": S("set_slice: the slice's word"),
                "beat": N("say/place/speak: where the clip starts (say/place: after the last clip if omitted; speak: no clip if omitted)"), "step": N("say: beats per word")], ["action"])) { a in
            let method = try a.str("slice_by").map { try SliceMethod.parse($0, amount: a.num("amount")) } ?? .transients(sensitivity: a.num("amount") ?? 0.5)
            @MainActor func describe(_ i: Int) -> JSONDict {
                let t = s.project.tracks[i]
                let sp = t.patch.sampler
                let base = Int(sp.baseNote)
                let slices: [JSONDict] = s.samplerSlices(i).enumerated().map { k, sl in
                    var d: JSONDict = ["slice": k, "start": r4(sl.start), "end": r4(sl.end)]
                    if sp.mode == .slices { d["key"] = MusicTheory.noteName(base + k) }
                    if sl.pitch != 0 { d["pitch"] = sl.pitch }
                    if sl.gainDb != 0 { d["gain_db"] = r4(sl.gainDb) }
                    if sl.reverse { d["reverse"] = true }
                    if let l = sl.label { d["label"] = l }
                    return d
                }
                return ["track": t.id, "file": sp.file ?? NSNull(), "mode": sp.mode.rawValue, "play": sp.play.rawValue, "slices": slices] as JSONDict
            }
            switch a.str("action") {
            case "voices":
                let engine = a.str("engine")
                let lang = a.str("language")?.lowercased().replacingOccurrences(of: "-", with: "_")
                func keep(_ l: String) -> Bool { lang.map { l.lowercased().replacingOccurrences(of: "-", with: "_").hasPrefix($0) } ?? true }
                var d: JSONDict = [:]
                if engine == nil || engine == "system" {
                    d["system"] = SampleSpeech.voices.filter { keep($0.language) }.map { ["name": $0.name, "id": $0.id, "language": $0.language] }
                }
                for m in NeuralVoices.Model.allCases where engine == nil || engine == m.rawValue {
                    let vs = try await NeuralVoices.voices(m).filter { keep($0.language) }
                    d[m.rawValue] = ["about": m.summary, "installed": NeuralVoices.installed(m),
                                     "voices": vs.map { ["id": $0.id, "name": $0.name, "language": $0.language, "downloaded": $0.installed] }] as JSONDict
                }
                return d
            case "install":
                guard let m = a.str("engine").flatMap(NeuralVoices.Model.init(rawValue:)) else { throw StudioError("install needs engine: piper or bark.") }
                try await NeuralVoices.install(m)
                return ["installed": m.rawValue]
            case "speak":
                guard let text = a.str("text") else { throw StudioError("speak needs text.") }
                let index = try a["track"].map { _ in try s.trackIndex(a["track"]) }
                let cut = try a.str("cut").map { c -> SampleSpeech.Cut in
                    guard let v = SampleSpeech.Cut(rawValue: c) else { throw StudioError("cut is words, sounds or whole.") }
                    return v
                }
                let i = try await s.speakToSampler(index, text: text, voice: a.str("voice"), rate: a.num("rate") ?? 1, pitch: a.num("speech_pitch") ?? 1,
                                                   cut: cut, seed: a.int("seed"))
                var d = describe(i)
                if let beat = a.num("beat") { d["clip"] = try s.writeSpoken(i, at: beat) }
                return d
            case "place":
                let i = try s.trackIndex(a["track"])
                return ["clip": try s.writeSpoken(i, at: a.num("beat")), "track": s.project.tracks[i].id]
            case "transcribe":
                let i = try s.trackIndex(a["track"])
                try await s.transcribeSample(i, language: a.str("language"))
                return describe(i)
            case "say":
                let i = try s.trackIndex(a["track"])
                guard let text = a.str("text") else { throw StudioError("say needs text.") }
                let made = try s.sayPhrase(i, text: text, at: a.num("beat"), step: a.num("step"))
                var d: JSONDict = ["clip": made.clip, "track": s.project.tracks[i].id]
                if !made.missing.isEmpty { d["missing"] = made.missing }
                return d
            case "slice_clip":
                guard let clip = a.str("clip") else { throw StudioError("slice_clip needs clip.") }
                let made = try s.sliceToSampler(clip: clip, by: method)
                guard let i = s.project.trackIndex(id: made.track) else { throw StudioError("The sampler track went missing.") }
                var d = describe(i)
                d["clip"] = made.clip
                return d
            case "load":
                let i = try s.trackIndex(a["track"])
                guard let path = a.str("path") else { throw StudioError("load needs path.") }
                try s.loadSample(i, path: path, by: method)
                return describe(i)
            case "slice":
                let i = try s.trackIndex(a["track"])
                try s.sliceSample(i, by: method)
                return describe(i)
            case "set_slice":
                let i = try s.trackIndex(a["track"])
                guard let k = a.int("slice") else { throw StudioError("set_slice needs slice.") }
                try s.updateSlice(i, slice: k) { sl in
                    if let v = a.num("pitch") { sl.pitch = v }
                    if let v = a.num("gain_db") { sl.gainDb = v }
                    if let v = a.bool("reverse") { sl.reverse = v }
                    if let v = a.str("label") { sl.label = v.isEmpty ? nil : v }
                }
                if let v = a.num("start") { try s.moveCut(i, k, to: v) }
                if let v = a.num("end") { try s.moveCut(i, k + 1, to: v) }
                return describe(i)
            case "split":
                let i = try s.trackIndex(a["track"])
                guard let t = a.num("at") else { throw StudioError("split needs at (seconds).") }
                try s.splitSlice(i, at: t)
                return describe(i)
            case "join":
                let i = try s.trackIndex(a["track"])
                guard let k = a.int("slice") else { throw StudioError("join needs slice.") }
                try s.joinSlice(i, k)
                return describe(i)
            default:
                return describe(try s.trackIndex(a["track"]))
            }
        }

        // ---- Effects
        tool("add_effect", "Insert an effect on a track or the master bus. Kinds: \(EffectKind.allCases.map(\.rawValue).joined(separator: ", ")). See describe_synth for each kind's params. For a native Phase plugin, kind \"native\" and plugin (from list_plugins); its params are its own param ids.",
             O(["target": targetRef, "kind": E(EffectKind.allCases.map(\.rawValue), "Effect type"),
                "plugin": S("With kind native: the plugin's id or name"),
                "params": ["type": "object", "description": "Effect params, e.g. {\"mix\": 0.3, \"size\": 0.8}", "additionalProperties": true],
                "position": I("Insert position in the chain (default: end)")], ["target", "kind"])) { a in
            let target = try self.effectTarget(a["target"])
            guard let kindStr = a.str("kind"), let kind = EffectKind(rawValue: kindStr.lowercased()) else {
                throw StudioError("kind must be one of: \(EffectKind.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            if kind == .plugin { throw StudioError("Audio Units go in with add_plugin.") }
            let id: String
            if kind == .native {
                guard let q = a.str("plugin") else { throw StudioError("Say which plugin (its id or name, from list_plugins).") }
                id = try s.addNativeEffect(target, plugin: try s.findNativePlugin(q, kind: .effect),
                                           params: a["params"] as? JSONDict ?? [:], position: a.int("position"))
            } else {
                id = try s.addEffect(target, kind: kind, params: a["params"] as? JSONDict ?? [:], position: a.int("position"))
            }
            let fx = s.effects(of: target)
            return ["effect_id": id, "chain": fx.map(self.effectJSON)] as JSONDict
        }

        tool("list_plugins", """
            List plugins: Audio Unit effects installed on this Mac (name and manufacturer, for add_plugin), and native Phase plugins \
            (.phaseplugin: effects for add_effect kind native, instruments for add_track/set_synth plugin) with their parameters, \
            plus native libraries that failed to load and why.
            """,
             O(["filter": S("Only names or manufacturers containing this")]), readOnly: true) { a in
            let q = a.str("filter")?.lowercased()
            let all = PluginHost.available().filter { q == nil || "\($0.manufacturer) \($0.name)".lowercased().contains(q!) }
            let native = NativePlugins.shared.plugins.filter { q == nil || "\($0.vendor) \($0.name) \($0.id)".lowercased().contains(q!) }
            return ["plugins": all.map { ["name": $0.name, "manufacturer": $0.manufacturer] as JSONDict }, "count": all.count,
                    "native": native.map(self.nativeJSON),
                    "native_errors": NativePlugins.shared.errors.map { ["path": $0.path, "error": $0.message] as JSONDict },
                    "native_folders": NativePlugins.searchPaths.map(\.path)] as JSONDict
        }

        tool("reload_plugins", """
            Rescan the native plugin folders for new, removed and rebuilt .phaseplugin libraries. Rebuilt ones load from a fresh copy, and \
            effects and instruments using them switch to the new code. Returns what is installed and any load errors.
            """, O([:])) { _ in
            NativePlugins.shared.reload()
            await MainActor.run { s.refreshEngine() }
            return ["native": NativePlugins.shared.plugins.map(self.nativeJSON),
                    "native_errors": NativePlugins.shared.errors.map { ["path": $0.path, "error": $0.message] as JSONDict }] as JSONDict
        }

        tool("add_plugin", "Insert an Audio Unit effect (from list_plugins) on a track or the master bus. It loads in the background; plugin_params lists its parameters once loaded, and update_effect params set them by name or identifier. Its settings are saved with the project.",
             O(["target": targetRef, "plugin": S("Plugin name, optionally with manufacturer (partial match)"),
                "position": I("Insert position in the chain (default: end)")], ["target", "plugin"])) { a in
            let target = try self.effectTarget(a["target"])
            let info = try s.findPlugin(a.str("plugin") ?? "")
            let id = s.addPlugin(target, info, position: a.int("position"))
            // Give it a moment to load so the reply can say whether it did.
            for _ in 0..<30 where s.plugins.renders[id] == nil && s.plugins.failures[id] == nil {
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            let fx = s.effects(of: target)
            return ["effect_id": id, "chain": fx.map(self.effectJSON)] as JSONDict
        }

        tool("plugin_params", "List a loaded plugin's parameters: identifier, name, current value (and as text), range and unit. Set them with update_effect params.",
             O(["target": targetRef, "effect": ["type": ["string", "integer"], "description": "Effect id, plugin name, or chain index"],
                "filter": S("Only parameters whose name contains this")], ["target", "effect"]), readOnly: true) { a in
            let target = try self.effectTarget(a["target"])
            let idx = try s.effectIndex(target, ref: a["effect"])
            let slot = s.effects(of: target)[idx]
            let q = a.str("filter")?.lowercased()
            let params = try s.pluginParameters(slot: slot.id).filter { q == nil || $0.displayName.lowercased().contains(q!) }
            return ["plugin": slot.title, "parameters": params.prefix(200).map { p -> JSONDict in
                var d: JSONDict = ["identifier": p.identifier, "name": p.displayName, "value": r4(Double(p.value)),
                                   "min": r4(Double(p.minValue)), "max": r4(Double(p.maxValue)), "unit": p.unitName ?? ""]
                let text = p.string(fromValue: nil)
                if !text.isEmpty { d["text"] = text }
                if let names = p.valueStrings, !names.isEmpty { d["choices"] = names }
                return d
            }, "count": params.count] as JSONDict
        }

        tool("update_effect", "Change an effect's parameters or bypass it. For a plugin, params are its parameters by name or identifier (see plugin_params).",
             O(["target": targetRef, "effect": ["type": ["string", "integer"], "description": "Effect id (\"fx7\"), kind name, or chain index"],
                "params": ["type": "object", "description": "Params to change", "additionalProperties": true], "enabled": B("false = bypass")], ["target", "effect"])) { a in
            let target = try self.effectTarget(a["target"])
            let idx = try s.effectIndex(target, ref: a["effect"])
            try s.updateEffect(target, index: idx, params: a["params"] as? JSONDict ?? [:], enabled: a.bool("enabled"))
            let fx = s.effects(of: target)
            return self.effectJSON(fx[idx])
        }

        tool("remove_effect", "Remove an effect from a track or the master bus.",
             O(["target": targetRef, "effect": ["type": ["string", "integer"], "description": "Effect id, kind name, or chain index"]], ["target", "effect"])) { a in
            let target = try self.effectTarget(a["target"])
            let idx = try s.effectIndex(target, ref: a["effect"])
            s.removeEffect(target, index: idx)
            let fx = s.effects(of: target)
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

        tool("duplicate_clip", "Copy a clip. By default the copy is placed right after the original; use times to make several back-to-back copies (e.g. to repeat a 4-bar loop), or fill to repeat it to the end of the song, the loop, or a beat (copies replace clips they cover on the track; the last copy is cut to fit).",
             O(["clip": S("Clip id"), "start": N("Start beat for the (first) copy"), "track": trackRef, "times": I("Number of copies (default 1, max 64)"),
                "fill": S("Repeat the clip right after itself until: 'song' (end of the rest of the song), 'loop' (loop end), or a beat number")], ["clip"])) { a in
            guard let id = a.str("clip"), let orig = s.clip(id) else { throw StudioError("No clip '\(a.str("clip") ?? "")'.") }
            if let fill = a["fill"] {
                let until: Double
                if let n = (fill as? NSNumber)?.doubleValue ?? (fill as? String).flatMap(Double.init) { until = n }
                else if (fill as? String)?.lowercased() == "loop" { until = s.project.loopEnd }
                else if let e = s.repeatTarget(for: id) { until = e }
                else { throw StudioError("Nothing after the clip to fill to.") }
                let ids = try s.repeatClip(id, until: until)
                return ["clip_ids": ids, "ends_at_beat": until] as JSONDict
            }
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

        tool("split_clip", "Cut a clip (audio or notes) in two at a beat on the timeline. Returns both ids.",
             O(["clip": S("Clip id"), "at": N("Beat on the timeline, inside the clip")], ["clip", "at"])) { a in
            guard let id = a.str("clip"), let at = a.num("at") else { throw StudioError("Pass clip and at.") }
            let right = try s.splitClip(id, at: at)
            return ["left": self.clipJSON(s.clip(id)!, notes: false), "right": self.clipJSON(s.clip(right)!, notes: false)] as JSONDict
        }

        tool("trim_clip", "Move a clip's start and/or end edge (beats on the timeline) without moving what it plays: audio stays where it sounds, notes stay on their beats. Audio clips can be extended back out as far as their recording goes.",
             O(["clip": S("Clip id"), "start": N("New start beat"), "end": N("New end beat")], ["clip"])) { a in
            guard let id = a.str("clip") else { throw StudioError("Missing clip.") }
            try s.trimClip(id, start: a.num("start"), end: a.num("end"))
            return self.clipJSON(s.clip(id)!, notes: false)
        }

        // ---- Audio editing
        tool("import_audio", "Put an audio file (wav, aiff, mp3, m4a, caf) on the timeline as an audio clip, to edit and process it like a recording. Without a track, a new audio track is made.",
             O(["path": S("Absolute path of the file (~ works)"), "track": trackRef, "start": N("Start beat (default: after the track's last clip)")], ["path"])) { a in
            guard let path = a.str("path") else { throw StudioError("Missing path.") }
            let ti = try a["track"].map { try s.trackIndex($0) }
            let id = try s.importAudio(path: path, track: ti, start: a.num("start"))
            return self.clipJSON(s.clip(id)!, notes: false)
        }

        tool("edit_audio_clip", "Non-destructive settings of a recorded (audio) clip: clip gain and fades, applied at playback. Use process_audio for processing, trim_clip and split_clip for edits.",
             O(["clip": S("Clip id"), "gain_db": N("Clip gain in dB (-60..24)"), "fade_in": N("Fade-in length in seconds"),
                "fade_out": N("Fade-out length in seconds"), "name": S("Rename the clip")], ["clip"])) { a in
            guard let id = a.str("clip") else { throw StudioError("Missing clip.") }
            try s.setAudioClip(id, gainDb: a.num("gain_db"), fadeIn: a.num("fade_in"), fadeOut: a.num("fade_out"))
            if let n = a.str("name") { try s.updateClip(id) { $0.name = n } }
            return self.clipJSON(s.clip(id)!, notes: false)
        }

        tool("analyze_audio_clip", """
            Measure a recorded clip and listen to what it plays. Sound: length, peak, RMS, noise floor, DC offset, clipped samples, \
            mains hum (50/60 Hz), silence at the edges, with suggested process_audio steps. Music (on the song's beats, so parts can \
            be written to fit): key (with alternatives), texture (chords or single notes), chords as a lead sheet would show them \
            with start/end beats and bars, range, a tempo estimate from the playing, timing against the sixteenth grid (median ms \
            late/early and spread), attacks per beat, and each bar's attack pattern as sixteenth steps (X strong, x soft, . none: \
            use it for drums or a bass that locks with the recording) with its level. Pass notes: true for the attacks themselves. \
            To build MIDI parts around a recorded guitar: analyze_audio_clip, then add tracks (add_chords on the chords, \
            add_drum_pattern on the patterns, add_notes in the key); transcribe_audio_clip makes the recording readable by \
            get_chords, analyze_harmony and harmonize.
            """,
             O(["clip": S("Clip id"), "music": B("Listen for key, chords and rhythm (default true)"),
                "notes": B("Also list every attack (beat, strength) (default false)")], ["clip"]), readOnly: true) { a in
            guard let id = a.str("clip") else { throw StudioError("Missing clip.") }
            let x = try s.analyzeAudioClip(id)
            var tips: [String] = []
            if abs(x.dcOffset) > 0.002 { tips.append("remove_dc") }
            if max(x.hum50Db, x.hum60Db) > -30 { tips.append("dehum freq \(x.hum60Db > x.hum50Db ? 60 : 50)") }
            if x.noiseFloorDb > -60 && x.rmsDb - x.noiseFloorDb < 40 { tips.append("denoise (noise floor \(Int(x.noiseFloorDb)) dB)") }
            if x.clippedSamples > 0 { tips.append("declick, then lower gain (\(x.clippedSamples) clipped samples; clipping can't be fully undone)") }
            if x.silenceStart > 0.3 || x.silenceEnd > 0.3 { tips.append("trim_silence") }
            if x.peakDb < -12 { tips.append("normalize") }
            var out: JSONDict = ["seconds": r4(x.seconds), "peak_db": r1(x.peakDb), "rms_db": r1(x.rmsDb), "noise_floor_db": r1(x.noiseFloorDb),
                    "dc_offset": r4(x.dcOffset), "clipped_samples": x.clippedSamples, "hum_50hz_db": r1(x.hum50Db), "hum_60hz_db": r1(x.hum60Db),
                    "silence_start_seconds": r4(x.silenceStart), "silence_end_seconds": r4(x.silenceEnd), "suggested": tips]
            if a.bool("music") ?? true {
                let l = try await s.listenToAudioClip(id)
                out["music"] = self.listeningJSON(l, attacks: a.bool("notes") ?? false)
            }
            return out
        }

        tool("accompany_audio_clip", """
            Build a band around a recording in one step: listens to an audio clip (a guitar take), then adds new tracks over the \
            same stretch of the song that play its chords on its rhythm: keys (comping on the take's strong strums), pad \
            (sustained), bass (roots and slash basses on the strong strums), drums (kick on the downbeat and the take's strong \
            off-backbeat attacks, snare on the backbeat, hats in eighths or sixteenths for busy playing, a crash at the start) and \
            arp (eighth-note arpeggios). progression (chord symbols, one per bar from the clip's first bar, repeating) replaces \
            the chords heard: use it when analyze_audio_clip misreads a chord or to reharmonize. Returns the key, the chords used \
            and the new track ids; refine them like any track (set_synth, transform_notes, add_effect), and duplicate_clip fill \
            "song" to carry the parts on.
            """,
             O(["clip": S("Clip id of a recorded (audio) clip"),
                "parts": ["type": "array", "items": ["type": "string", "enum": AccompanyPart.allCases.map(\.rawValue)],
                          "description": "Parts to add (default keys, bass, drums)"],
                "rhythm": E(["follow", "sustain", "pulse"], "Keys and bass: follow the take's strong strums (default), sustain one chord per change, or pulse every beat"),
                "progression": ["type": ["string", "array"], "items": ["type": "string"], "description": "Chords to play instead of the ones heard, one per bar: \"Em C G D\" or [\"Em\", \"C\"]"],
                "presets": ["type": "object", "description": "Sound per part, e.g. {\"keys\": \"Lush Rhodes\", \"bass\": \"Taurus Bass\"} (list_presets)"]], ["clip"])) { a in
            guard let id = a.str("clip") else { throw StudioError("Missing clip.") }
            let parts = try (a["parts"] as? [Any])?.map { v -> AccompanyPart in
                guard let s = v as? String, let p = AccompanyPart(rawValue: s.lowercased()) else {
                    throw StudioError("Unknown part '\(v)'. Parts: \(AccompanyPart.allCases.map(\.rawValue).joined(separator: ", ")).")
                }
                return p
            } ?? [.keys, .bass, .drums]
            let rhythm = try a.str("rhythm").map { r -> AccompanyRhythm in
                guard let x = AccompanyRhythm(rawValue: r.lowercased()) else { throw StudioError("rhythm is follow, sustain or pulse.") }
                return x
            } ?? .follow
            var progression: [String]?
            if let str = a["progression"] as? String { progression = str.split(whereSeparator: { $0 == " " || $0 == "," || $0 == "|" }).map(String.init) }
            else if let arr = a["progression"] as? [Any] { progression = arr.compactMap { $0 as? String } }
            var presets: [AccompanyPart: String] = [:]
            for (k, v) in (a["presets"] as? [String: Any]) ?? [:] {
                guard let part = AccompanyPart(rawValue: k.lowercased()), let name = v as? String else { continue }
                guard Presets.named(name) != nil else { throw StudioError("No preset '\(name)'. Call list_presets.") }
                presets[part] = name
            }
            let r = try await s.accompany(clip: id, parts: parts, rhythm: rhythm, progression: progression, presets: presets)
            return ["key": r.listening.keys.first?.scale.spelledName ?? NSNull(),
                    "chords": r.chords.map { ["from_beat": r4($0.start), "to_beat": r4($0.end), "chord": $0.symbol] as JSONDict },
                    "tracks": r.tracks.map { made in ["part": made.part.rawValue, "track": made.id, "name": s.project.tracks.first { $0.id == made.id }?.name ?? ""] as JSONDict },
                    "rhythm_pattern": r.listening.commonPattern ?? NSNull()] as JSONDict
        }

        tool("transcribe_audio_clip", """
            Write what a recorded clip plays into it as notes: chord voicings (bass + the pitch classes heard) for strummed or \
            picked chords, or the single-note line for riffs and melodies. The audio still plays as recorded (audio tracks never \
            play notes); the notes let get_chords, analyze_harmony, the chord lane, harmonize and get_clip read the recording like \
            any part. Re-run after trimming or processing it. Returns the same musical reading as analyze_audio_clip.
            """,
             O(["clip": S("Clip id of a recorded (audio) clip"),
                "mode": E(["auto", "chords", "notes"], "auto (default): by how many notes sound at once; chords; notes: a single-note line")], ["clip"])) { a in
            guard let id = a.str("clip") else { throw StudioError("Missing clip.") }
            let l = try await s.transcribeAudioClip(id, mode: a.str("mode") ?? "auto")
            var out = self.listeningJSON(l, attacks: false)
            out["notes_written"] = l.notes.count
            return out
        }

        tool("process_audio", """
            Process a recorded clip's audio. Each op writes a new file and points the clip at it (undo brings the original back); \
            chain several calls for a full clean-up (e.g. highpass → dehum → declick → denoise → normalize). Ops: \
            \(AudioOp.allCases.map { "\($0.rawValue): \($0.summary)" }.joined(separator: "; ")).
            """,
             O(["clip": S("Clip id"), "op": E(AudioOp.allCases.map(\.rawValue), "What to do"),
                "peak_db": N("normalize"), "db": N("gain"), "reduction_db": N("denoise: most it turns noise down (default 12)"),
                "sensitivity": N("denoise/declick 0..1 (default 0.5)"), "noise_start": N("denoise: seconds into the clip where only noise plays"),
                "noise_end": N("denoise: end of that noise-only stretch"), "freq": N("dehum (50/60), highpass, lowpass (Hz)"),
                "harmonics": I("dehum (default 6)"), "q": N("dehum notch Q (default 30)"),
                "threshold_db": N("strip_silence (-45), trim_silence (-50)"), "hold_ms": N("strip_silence (80)"),
                "ratio": N("stretch (length factor) or speed (rate factor)"), "to_beats": N("stretch: target length in beats instead of ratio"),
                "semitones": N("pitch"), "kind": S("effect: effect kind (\(EffectKind.allCases.filter { $0 != .plugin }.map(\.rawValue).joined(separator: ", ")))"),
                "params": ["type": "object", "description": "effect: that effect's parameters (describe_synth lists them)"],
                "tail": N("effect: seconds of tail to keep after the clip (reverb, delay)")], ["clip", "op"])) { a in
            guard let id = a.str("clip"), let op = a.str("op").flatMap(AudioOp.init(rawValue:)) else { throw StudioError("Pass clip and a valid op.") }
            var params = a
            params["clip"] = nil; params["op"] = nil
            let detail = try await s.processAudio(id, op, params: params)
            return ["done": detail, "clip": self.clipJSON(s.clip(id)!, notes: false)] as JSONDict
        }

        // ---- Buses
        tool("add_bus", "Add a submix bus and route tracks into it. The bus sums those tracks, runs them through its own effect chain (add_effect target = the bus), then feeds the master, so its effects touch only those tracks.",
             O(["name": S("Bus name"), "tracks": A(trackRef, "Tracks to route into it"),
                "volume_db": N("Bus level (default 0)")])) { a in
            let tracks = try (a["tracks"] as? [Any] ?? []).map { try s.trackIndex($0) }
            let id = s.addBus(name: a.str("name"), tracks: tracks)
            if let v = a.num("volume_db") { s.updateBus(id) { $0.volumeDb = min(max(v, -60), 12) } }
            return self.busJSON(s.project.busList.first { $0.id == id }!)
        }

        tool("update_bus", "Rename a bus, set its level, pan or mute, or change which tracks play into it.",
             O(["bus": S("Bus id or name"), "name": S("New name"), "volume_db": N("Level"), "pan": N("-1..1"), "mute": B("Mute"),
                "add_tracks": A(trackRef, "Route these tracks into the bus"), "remove_tracks": A(trackRef, "Send these back to the master")], ["bus"])) { a in
            let id = try s.busID(a["bus"])
            s.updateBus(id) { b in
                if let v = a.str("name") { b.name = v }
                if let v = a.num("volume_db") { b.volumeDb = min(max(v, -60), 12) }
                if let v = a.num("pan") { b.pan = min(max(v, -1), 1) }
                if let v = a.bool("mute") { b.mute = v }
            }
            for t in try (a["add_tracks"] as? [Any] ?? []).map({ try s.trackIndex($0) }) { s.route(track: t, to: id) }
            for t in try (a["remove_tracks"] as? [Any] ?? []).map({ try s.trackIndex($0) }) where s.project.tracks[t].output == id { s.route(track: t, to: nil) }
            return self.busJSON(s.project.busList.first { $0.id == id }!)
        }

        tool("remove_bus", "Delete a bus; its tracks play straight into the master again.", O(["bus": S("Bus id or name")], ["bus"])) { a in
            let id = try s.busID(a["bus"])
            s.removeBus(id)
            return ["removed": id, "buses": s.project.busList.map(self.busJSON)] as JSONDict
        }

        tool("route_track", "Send a track's output into a bus, or back to the master.",
             O(["track": trackRef, "to": S("Bus id or name, or \"master\"")], ["track", "to"])) { a in
            let i = try s.trackIndex(a["track"])
            let to = a.str("to") ?? "master"
            s.route(track: i, to: to.lowercased() == "master" ? nil : try s.busID(to))
            return self.trackJSON(s.project.tracks[i], index: i, notes: false)
        }

        tool("glitch_submix", """
            Glitch several tracks together while the rest of the song stays clean: makes a bus, routes the tracks into it and puts a glitch \
            effect on it. The glitch is locked to the song's grid and seeded (the same seed repeats exactly). Tune it with update_effect \
            (target = the bus). Params: \(EffectCatalog.specs(.glitch).map { "\($0.name) (\($0.help.isEmpty ? $0.label : $0.help))" }.joined(separator: "; ")).
            """,
             O(["tracks": A(trackRef, "Tracks to glitch together"), "name": S("Bus name (default Glitch)"),
                "params": ["type": "object", "description": "Glitch parameters (see the description)"]], ["tracks"])) { a in
            let tracks = try (a["tracks"] as? [Any] ?? []).map { try s.trackIndex($0) }
            let r = try s.glitchSubmix(tracks: tracks, name: a.str("name"), params: a["params"] as? JSONDict ?? [:])
            return ["bus": self.busJSON(s.project.busList.first { $0.id == r.bus }!), "effect_id": r.effect] as JSONDict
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
            Edit notes in a clip in bulk. Operations apply in this order: transpose/octave, invert, scale snap, stretch, shift, quantize, legato, reverse, \
            duration_scale, velocity, dynamics ramp, humanize. \
            Limit to a subset with pitch_min/pitch_max/from/to.
            """,
             O(["clip": S("Clip id"), "transpose": I("Semitones"), "octave": I("Octaves"), "scale": S("Snap pitches to a scale, e.g. \"C minor\", \"F# dorian\", \"A minor_pentatonic\""),
                "stretch": N("Multiply start times and durations (2 = half speed)"), "shift": N("Move notes by beats"),
                "quantize": N("Grid in beats (0.25 = 16ths)"), "quantize_strength": N("0..1 (default 1)"),
                "legato": B("Extend each note to the next note start"), "reverse": B("Reverse note order in time"),
                "velocity_scale": N("Multiply velocities"), "velocity_add": N("Add to velocities"), "velocity_set": N("Set all velocities"),
                "humanize": N("0..1 random timing (±20 ms-ish at 1) and velocity variation"),
                "invert": pitchRef, "duration_scale": N("Multiply durations (0.5 shortens to staccato, keeps starts)"),
                "dynamics": ["type": "array", "items": ["type": "number"], "description": "[from, to] velocities ramped across the selection in time: a crescendo or diminuendo"],
                "pitch_min": pitchRef, "pitch_max": pitchRef, "from": N("Window start beat"), "to": N("Window end beat")], ["clip"])) { a in
            try self.transform(a)
        }

        tool("develop_motif", """
            Develop a motif through a chain of variations and write them one after another into a clip, the way a score keeps \
            reshaping one idea. The motif comes from notes (starts relative to the motif) or from source_clip (optionally from/to). \
            Each variation is a string of operations joined by "+", applied in order: \(Motif.Op.help). \
            With scale set, transpose/sequence steps and inversion are diatonic. A variation may be an object {ops, velocity_scale, gap, at}: \
            at places it at a clip beat (for overlapping or canonic entries); gap adds rest after it.
            """,
             O(["clip": S("Clip id to write into"), "motif": A(noteSchema, "Motif notes (start in beats from the motif's start)"),
                "source_clip": S("Take the motif from this clip instead"), "from": N("source_clip window start beat"), "to": N("source_clip window end beat"),
                "variations": ["type": "array", "description": "e.g. [\"original\", \"transpose:2\", \"invert\", \"augment+octave:-1\", \"fragment:2+sequence:3:-1\"]",
                               "items": ["type": ["string", "object"]]],
                "scale": S("Scale for diatonic steps, e.g. \"C minor\""), "start": N("Clip beat of the first variation (default 0)"),
                "gap": N("Beats of rest between variations (default 0)"), "replace": B("Clear the clip first (default false)")],
              ["clip", "variations"])) { a in
            try self.developMotif(a)
        }

        tool("add_pulse", """
            Write a metronomic pulse or ostinato: a figure of pitches or chords repeated at a steady rate, with accents, articulation, \
            a dynamic ramp and an optional minimalist process. figure is an array whose items are a pitch ("C3", 48) or a chord (an array of pitches, \
            or a chord symbol like "Cm7" voiced at octave). accents cycle per pulse: X accent, x normal, o ghost, . rest, or groups like "3+3+2". \
            rate_end changes the pulse rate gradually (e.g. 1 → 0.25 tightens the pulse). process: static, additive (1, 1 2, 1 2 3 …) or subtractive.
            """,
             O(["clip": S("Clip id"), "figure": ["type": "array", "description": "Pitches or chords, cycled", "items": ["type": ["string", "number", "array"]]],
                "octave": I("Octave for chord symbols (default 3)"), "start": N("Clip beat to start (default 0)"),
                "length": N("Beats to fill (default: to the clip end)"), "rate": N("Beats per pulse (default 0.5 = 8ths)"),
                "rate_end": N("Pulse rate at the end, for gradual acceleration or broadening"),
                "accents": S("Accent pattern or groups (default \"x\")"), "articulation": N("Fraction of each pulse the note lasts: 0.3 staccato, 0.5 detached (default), 0.95 sustained"),
                "velocity": N("Velocity 0..1 (default 0.7)"), "velocity_end": N("Velocity at the end: crescendo or diminuendo"),
                "process": E(Pulse.Process.allCases.map(\.rawValue), "Minimalist process (default static)"),
                "repeats": I("Times each process stage repeats (default 2)"), "replace": B("Clear the clip first (default false)")],
              ["clip", "figure"])) { a in
            try self.addPulse(a)
        }

        tool("add_ensemble", """
            Add a ready-made instrumental ensemble: one track per part with a suitable preset, orchestral seating (pan), balanced levels and hall reverb. \
            Ensembles: \(Ensembles.all.map { "\($0.id) (\($0.summary))" }.joined(separator: "; ")). Returns each part's track id, role and written range.
            """,
             O(["ensemble": E(Ensembles.all.map(\.id), "Which ensemble")], ["ensemble"])) { a in
            let ids = try s.addEnsemble(a.str("ensemble") ?? "")
            let e = Ensembles.named(a.str("ensemble") ?? "")!
            return ["ensemble": e.name, "tracks": zip(ids, e.parts).map { id, part -> JSONDict in
                var d: JSONDict = ["track_id": id, "name": part.name, "preset": part.preset, "role": part.role]
                if let r = Presets.named(part.preset)?.range {
                    d["range"] = "\(MusicTheory.noteName(r.lowerBound))–\(MusicTheory.noteName(r.upperBound))"
                }
                return d
            }] as JSONDict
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

        tool("analyze_harmony", """
            Read the song's actual harmony from the notes on every pitched track, so harmony decisions rest on what is written, not guesses. \
            Returns the song's key, each pitched track's written and detected key, range and most-used notes, then the song step by step \
            (default one bar): the chord all tracks sound together, its numeral in the song key, and the notes each track plays there. \
            Pass track to also get the chord under that part (the other tracks only), which is what a part should fit. \
            Consecutive steps with the same harmony are merged. Use before writing a part or a fretboard chart; get_clip has exact notes.
            """,
             O(["from": N("First song beat (default 0)"), "to": N("Last song beat (default: end of the last clip)"),
                "step": N("Beats per step (default one bar)"), "track": S("Track id or name: also report the harmony under this part")]), readOnly: true) { a in
            try self.analyzeHarmony(a)
        }

        tool("get_chords", """
            The chords of the song as a musician would write them on a lead sheet (Fm9, Dbmaj9, G7(b9), C/E), read from the notes: \
            every audible pitched track together, or one track's own. Each span has its start and end beat, bars and the symbol spelled \
            in the song's key. The same chords show in the arrangement's chord lane and on the Sheet tab.
            """,
             O(["track": S("Track id or name: only that track's chords (default: the whole song)"),
                "from": N("First beat (default 0)"), "to": N("Last beat (default: end of the song)")]), readOnly: true) { a in
            let p = s.project
            let id = try a["track"].map { p.tracks[try s.trackIndex($0)].id }
            let spans = p.chordSpans(track: id, from: max(0, a.num("from") ?? 0), to: a.num("to"))
            var all = Track(id: "song", name: "song", colorIndex: 0)
            all.clips = p.tracks.filter { $0.patch.engine != .drums && !$0.mute }.flatMap(\.clips)
            let key = HarmonicSpace.keys(of: all, limit: 1).first?.scale
            let meter = p.meterMap
            func bar(_ b: Double) -> Int { (meter.bars(from: 0, to: b + 1e-6).last?.index ?? 0) + 1 }
            return ["song_key": key?.spelledName ?? NSNull(),
                    "chords": spans.map { sp -> JSONDict in
                        var d: JSONDict = ["from_beat": r4(sp.start), "to_beat": r4(sp.end), "bar": bar(sp.start), "chord": sp.chord.symbol(in: key)]
                        if let k = key { d["numeral"] = HarmonicSpace.numeral(of: HarmonicSpace.Chord(root: sp.chord.root, quality: HarmonicSpace.qualities[sp.chord.quality.hasPrefix("m") && !sp.chord.quality.hasPrefix("maj") ? 1 : 0]), in: k) }
                        return d
                    }] as JSONDict
        }

        tool("get_fretboard", "What the Harmony tab's fretboard shows now: the track, instrument and tuning, the chord, the scale and where it came from, chord tones, scale tones and avoid notes, labels, whether it follows playback, and the track's harmony chart.",
             O([:]), readOnly: true) { _ in
            guard let control = s.fretboard else { throw StudioError("The fretboard needs the Phase window open.") }
            return try control(nil)
        }

        tool("set_fretboard", """
            Set what the Harmony tab's fretboard shows the user, and bring it to the front. Typically, after writing a part: analyze_harmony, then \
            write the part's chart (the chords it plays over, at song beats, each with the scale to play) so the fretboard follows the song as it plays. \
            Or show one chord and scale now. The fretboard shows the selected track's instrument; pass track to select one.
            """,
             O(["track": trackRef,
                "chart": A(O(["beat": N("Song beat where this chord starts"), "chord": S("Chord symbol, e.g. \"Am7\""),
                              "scale": S("Scale to play over it, e.g. \"A dorian\" (optional)")], ["beat", "chord"]),
                           "The part's harmony over time, saved on the track (undoable). The fretboard follows it at the playhead. [] clears."),
                "chart_loop": N("Repeat the chart every this many beats from its first mark (e.g. a looped 16-beat clip); 0 = no repeat"),
                "chord": S("Show this chord now (turns Follow off unless follow is true)"),
                "scale": S("Scale lens, e.g. \"E phrygian\"; \"\" goes back to the chart, track key or song"),
                "beat": N("Show the harmony at this song beat (when chord is omitted)"),
                "instrument": E(Tuning.all.map(\.name), "Instrument and tuning; loose names like \"guitar\", \"bass\", \"drop d\" also work"),
                "labels": E(["intervals", "notes"], "Label frets with intervals over the chord or note names"),
                "scale_tones": B("Show the scale around the chord (false: chord tones only)"),
                "follow": B("Follow the song (and chart) as it plays"),
                "show": B("Switch the editor to the fretboard (default true)")])) { a in
            guard let control = s.fretboard else { throw StudioError("The fretboard needs the Phase window open.") }
            if a["track"] != nil { s.selectedTrackID = s.project.tracks[try s.trackIndex(a["track"])].id }
            if a["chart"] != nil || a["chart_loop"] != nil {
                guard let id = s.selectedTrackID, let i = s.project.trackIndex(id: id) else { throw StudioError("Pass track to write a chart.") }
                var chart = s.project.tracks[i].chart ?? HarmonyChart(marks: [])
                if let raw = a["chart"] {
                    guard let items = raw as? [Any] else { throw StudioError("chart must be an array of {beat, chord, scale}.") }
                    chart.marks = try items.map { item in
                        guard let d = item as? JSONDict, let beat = d.num("beat"), let sym = d.str("chord") else {
                            throw StudioError("Each chart mark needs beat and chord.")
                        }
                        guard let chord = HarmonicSpace.chord(sym) else { throw StudioError("Cannot parse chord '\(sym)'.") }
                        var scale: String?
                        if let name = d.str("scale"), !name.isEmpty {
                            guard let sc = HarmonicSpace.scale(name) else { throw StudioError("Unknown scale '\(name)'.") }
                            scale = sc.name
                        }
                        return HarmonyChart.Mark(beat: max(0, beat), chord: chord.symbol, scale: scale)
                    }.sorted { $0.beat < $1.beat }
                }
                if let loop = a.num("chart_loop") { chart.loop = loop > 0 ? loop : nil }
                s.updateTrack(i) { $0.chart = chart.marks.isEmpty ? nil : chart }
            }
            var r = FretboardRequest()
            if let v = a.str("chord") {
                guard HarmonicSpace.chord(v) != nil else { throw StudioError("Cannot parse chord '\(v)'.") }
                r.chord = v
            }
            if let v = a.str("scale") {
                guard v.isEmpty || HarmonicSpace.scale(v) != nil else {
                    throw StudioError("Unknown scale '\(v)'. Known types: \(HarmonicSpace.scaleTypes.map(\.name).joined(separator: ", ")).")
                }
                r.scale = v
            }
            if let v = a.str("instrument") {
                guard Tuning.named(v) != nil else { throw StudioError("Unknown instrument '\(v)'. Options: \(Tuning.all.map(\.name).joined(separator: ", ")).") }
                r.tuning = v
            }
            r.labels = a.str("labels")
            r.scaleTones = a.bool("scale_tones")
            r.follow = a.bool("follow")
            r.beat = a.num("beat")
            r.show = a.bool("show") ?? true
            return try control(r)
        }

        tool("explore_harmony", """
            Map the harmonic neighborhood of a chord: every chord within `reach` semitones of total voice movement, nearest first, with the voices that move, \
            named relations (neo-Riemannian P/L/R, fifths, secondary dominants, tritone subs, chromatic mediants), and the scales that contain the chord. \
            Give a chord symbol, or omit it to read the harmony sounding at `beat` (default: the playhead). Use it to find progressions that move smoothly.
            """,
             O(["chord": S("Chord symbol, e.g. \"Am7\""), "beat": N("Song beat to read the harmony from when chord is omitted"),
                "reach": I("Maximum total voice movement in semitones (default 2, max 6)"),
                "qualities": E(["triads", "sevenths", "all"], "Chord types to include (default sevenths)"),
                "scale": S("Only include chords inside this scale, e.g. \"C major\", \"D dorian\", \"A harmonic minor\"")]), readOnly: true) { a in
            let center: HarmonicSpace.Chord
            if let sym = a.str("chord") {
                guard let c = HarmonicSpace.chord(sym) else { throw StudioError("Cannot parse chord '\(sym)'.") }
                center = c
            } else {
                let beat = a.num("beat") ?? s.live.beat
                guard let c = HarmonicSpace.identify(HarmonicSpace.pitches(in: s.project, at: beat)) else {
                    throw StudioError("No harmony sounding at beat \(r4(beat)). Pass a chord symbol instead.")
                }
                center = c
            }
            var lens: HarmonicSpace.Scale?
            if let name = a.str("scale") {
                guard let sc = HarmonicSpace.scale(name) else {
                    throw StudioError("Unknown scale '\(name)'. Known types: \(HarmonicSpace.scaleTypes.map(\.name).joined(separator: ", ")).")
                }
                lens = sc
            }
            let tier = HarmonicSpace.Tier(rawValue: a.str("qualities") ?? "sevenths") ?? .sevenths
            let reach = min(max(a.int("reach") ?? 2, 1), 6)
            let names = HarmonicSpace.rootNames
            let neighbors = HarmonicSpace.neighbors(of: center, reach: reach, tier: tier, in: lens).map { n -> JSONDict in
                ["chord": n.chord.symbol, "distance": n.distance, "common_tones": n.commonTones, "relations": n.relations,
                 "motion": n.motions.map { "\(names[$0.from])→\(names[HarmonicSpace.pc($0.to)]) \($0.delta > 0 ? "+" : "")\($0.delta)" }]
            }
            return ["chord": center.symbol, "notes": center.pitchClasses.map { names[$0] }, "neighbors": neighbors,
                    "scales": HarmonicSpace.scales(containing: center).map(\.name)] as JSONDict
        }

        // ---- Rendering
        tool("analyze_mix", "Render the song offline and measure it, since you cannot hear: integrated loudness (LUFS) and true peak, master peak/RMS, clipping before the limiter, limiter gain reduction, low/mid/high band energy, and per-track peak/RMS. Use it to balance levels.",
             O(["start_beat": N("Default 0"), "end_beat": N("Default: song end or loop end")]), readOnly: true) { a in
            let r = try await s.analyze(startBeat: a.num("start_beat") ?? 0, endBeat: a.num("end_beat"))
            return self.analysisJSON(r)
        }

        tool("master", """
            Master the song. add_chain puts a mastering chain on the master bus (parametric EQ with a sub cut, glue compressor, gentle \
            multiband, stereo width with mono bass, limiter last; kinds already there are kept). match_loudness renders the song, measures its integrated loudness and sets the \
            master limiter gain (or lowers master volume) to hit target_lufs: -14 Spotify/YouTube, -16 Apple Music, -10 loud pop/EDM, -8 club, \
            -23 broadcast. Tune the chain afterwards with update_effect on target "master". meters returns live loudness while playing.
            """,
             O(["action": E(["add_chain", "match_loudness", "meters"], "What to do"), "target_lufs": N("match_loudness target (default -14)")], ["action"])) { a in
            switch a.str("action") {
            case "add_chain":
                s.addMasteringChain()
                return ["master_effects": s.project.masterEffects.map(self.effectJSON)] as JSONDict
            case "match_loudness":
                let target = a.num("target_lufs") ?? -14
                guard (-40 ... -4).contains(target) else { throw StudioError("target_lufs must be between -40 and -4.") }
                let r = try await s.matchLoudness(target)
                var d = self.analysisJSON(r.after)
                d["before_lufs"] = r1(r.before.integratedLufs)
                d["target_lufs"] = target
                d["limiter_gain_db"] = r1(r.gainDb)
                d["master_volume_db"] = r1(s.project.masterVolumeDb)
                return d
            default:
                let l = s.live.loudness
                return ["playing": s.live.isPlaying, "momentary_lufs": r1(l.momentary), "short_term_lufs": r1(l.shortTerm),
                        "integrated_lufs": r1(l.integrated), "true_peak_dbtp": r1(l.truePeakDb), "limiter_reduction_db": r1(l.limiterDb)] as JSONDict
            }
        }

        tool("export_audio", "Render the song to a stereo WAV file: 24-bit 48 kHz by default, or 16-bit with noise-shaped dither (and 44.1 kHz for CD). Defaults to ~/Music/Phase/<project name>.wav, from beat 0 to the song end.",
             O(["path": S("Output .wav path (~ allowed)"), "start_beat": N("Default 0"), "end_beat": N("Default: song end or loop end"),
                "tail_seconds": N("Extra seconds for reverb/delay tails (default 3)"),
                "bit_depth": N("24 (default) or 16 (dithered)"), "sample_rate": N("48000 (default) or 44100")])) { a in
            let url = try self.resolvePath(a.str("path"), fallback: nil, ext: "wav")
            let bits = Int(a.num("bit_depth") ?? 24), rate = a.num("sample_rate") ?? 48000
            guard bits == 16 || bits == 24 else { throw StudioError("bit_depth must be 16 or 24.") }
            guard rate == 44100 || rate == 48000 else { throw StudioError("sample_rate must be 44100 or 48000.") }
            let r = try await s.export(to: url, startBeat: a.num("start_beat") ?? 0, endBeat: a.num("end_beat"), tail: a.num("tail_seconds") ?? 3,
                                       sampleRate: rate, bitDepth: bits)
            var d = self.analysisJSON(r)
            d["file"] = url.path
            return d
        }

        t += formTools()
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
        if r.truePeakDb > -1 { notes.append("True peak is \(r1(r.truePeakDb)) dBTP; keep it under -1 (limiter ceiling -1) so lossy encoding doesn't clip.") }
        return [
            "integrated_lufs": r1(r.integratedLufs), "max_short_term_lufs": r1(r.maxShortTermLufs), "true_peak_dbtp": r1(r.truePeakDb),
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
        let natives = NativePlugins.shared.plugins
        if !natives.isEmpty {
            out += "\n## Native Phase plugins (effects: add_effect kind native; instruments: set_synth plugin, params plugin.<id>)\n"
            for p in natives {
                out += "- \(p.name) (\(p.id), \(p.kind.rawValue))\(p.summary.isEmpty ? "" : ": \(p.summary)"). Params: "
                out += p.params.map(\.effectSpec).map { "\($0.name) \(fmt($0.min))..\(fmt($0.max))\($0.unit.isEmpty ? "" : " \($0.unit)") (default \(fmt($0.defaultValue)))\($0.help.isEmpty ? "" : " [\($0.help)]")" }.joined(separator: "; ")
                out += "\n"
            }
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

    func analyzeHarmony(_ a: JSONDict) throws -> JSONDict {
        typealias HS = HarmonicSpace
        let p = studio.project
        let bar = Double(p.beatsPerBar)
        let pitched = p.tracks.filter { $0.patch.engine != .drums && (!$0.isAudio || $0.clips.contains { !$0.notes.isEmpty }) }
        let end = pitched.flatMap(\.clips).map(\.end).max() ?? 0
        guard end > 0 else { throw StudioError("No pitched notes in the song yet.") }
        let from = max(0, a.num("from") ?? 0)
        let to = min(a.num("to") ?? end, end)
        let step = max(0.25, a.num("step") ?? bar)
        guard to > from else { throw StudioError("Nothing between beats \(r4(from)) and \(r4(to)).") }
        let focus = try a["track"].map { p.tracks[try studio.trackIndex($0)] }
        // Song key: every audible pitched track together. Notes are spelled in it.
        var all = Track(id: "song", name: "song", colorIndex: 0)
        all.clips = pitched.filter { !$0.mute }.flatMap(\.clips)
        let songKey = HS.keys(of: all, limit: 1).first?.scale
        let names = HS.spelling(for: songKey)
        func noteName(_ n: Int) -> String { HS.noteName(n, in: songKey) }
        func pcNames(_ ps: [Int]) -> [String] { Array(Set(ps.map(HS.pc))).sorted().map { names[$0] } }

        let tracks: [JSONDict] = pitched.map { t in
            let ps = t.clips.flatMap { $0.notes.map(\.pitch) }
            let w = HS.pitchWeights(of: t)
            let total = max(w.reduce(0, +), 1e-9)
            let top = (0..<12).filter { w[$0] > 0 }.sorted { w[$0] > w[$1] }.prefix(7)
            var d: JSONDict = ["id": t.id, "name": t.name, "mute": t.mute, "note_count": ps.count,
                               "key": t.key ?? NSNull(), "chart": t.chart.map(chartJSON) ?? NSNull(),
                               "detected_keys": HS.keys(of: t).map { "\($0.scale.spelledName) (\(Int(($0.fit * 100).rounded()))%)" },
                               "most_used": top.map { "\(names[$0]) \(Int((w[$0] / total * 100).rounded()))%" }]
            if let lo = ps.min(), let hi = ps.max() { d["range"] = "\(noteName(lo))–\(noteName(hi))" }
            return d
        }

        // Step through the song; merge steps that sound the same.
        func sounding(_ t: Track, _ a: Double, _ b: Double) -> [Int] {
            t.clips.filter { $0.start < b && $0.end > a }.flatMap { c in
                HS.sounding(c).filter { $0.start < b && $0.end > a }.map(\.pitch)
            }
        }
        var steps: [JSONDict] = []
        var lastKey = ""
        var beat = from
        while beat < to - 1e-6, steps.count < 400 {
            let b = min(beat + step, to)
            var parts: JSONDict = [:]
            var everything: [Int] = [], others: [Int] = []
            for t in pitched where !t.mute {
                let ps = sounding(t, beat, b)
                guard !ps.isEmpty else { continue }
                parts[t.name] = pcNames(ps)
                everything += ps
                if t.id != focus?.id { others += ps }
            }
            let chord = HS.identify(everything)
            let under = focus.flatMap { _ in HS.identify(others) }
            let key = "\(chord?.symbol ?? "-")|\(under?.symbol ?? "-")|\(parts.keys.sorted().map { "\($0):\(parts[$0]!)" }.joined())"
            if key == lastKey, var last = steps.popLast() {
                last["to_beat"] = r4(b)
                last["bars"] = "\(Int(((last["from_beat"] as! Double) / bar).rounded(.down)) + 1)–\(Int(((b - 1e-6) / bar).rounded(.down)) + 1)"
                steps.append(last)
            } else {
                var d: JSONDict = ["from_beat": r4(beat), "to_beat": r4(b), "bars": "\(Int((beat / bar).rounded(.down)) + 1)",
                                   "notes": pcNames(everything), "parts": parts]
                if let chord {
                    d["chord"] = chord.symbol(in: songKey)
                    if let songKey { d["numeral"] = HS.numeral(of: chord, in: songKey) }
                } else { d["chord"] = everything.isEmpty ? "rest" : NSNull() }
                if focus != nil { d["under_track"] = under.map { $0.symbol(in: songKey) } ?? NSNull() }
                steps.append(d)
            }
            lastKey = key
            beat = b
        }
        var out: JSONDict = ["tempo": p.tempo, "time_signature": "\(p.beatsPerBar)/\(p.beatUnit)", "song_end_beat": r4(end),
                             "song_key": songKey?.spelledName ?? NSNull(), "tracks": tracks, "steps": steps]
        if let focus { out["track"] = focus.name }
        return out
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

    func developMotif(_ a: JSONDict) throws -> JSONDict {
        guard let clipID = a.str("clip"), studio.clip(clipID) != nil else { throw StudioError("No clip '\(a.str("clip") ?? "")'.") }
        var motif: [Note]
        if let src = a.str("source_clip") {
            guard let c = studio.clip(src) else { throw StudioError("No clip '\(src)'.") }
            let from = a.num("from") ?? 0, to = a.num("to") ?? .infinity
            motif = c.notes.filter { $0.start >= from && $0.start < to }
        } else {
            motif = try parseNotes(a["motif"])
        }
        guard !motif.isEmpty else { throw StudioError("The motif has no notes: pass motif or source_clip.") }
        guard let vars = a["variations"] as? [Any], !vars.isEmpty else { throw StudioError("variations must be a non-empty array.") }
        let space = Motif.Space(scale: try a.str("scale").map(MusicTheory.parseScale))
        var t = a.num("start") ?? 0
        let gap = a.num("gap") ?? 0
        var out: [Note] = [], placed: [JSONDict] = []
        for v in vars {
            let obj = v as? JSONDict
            let text = obj?.str("ops") ?? (v as? String) ?? "original"
            let notes = Motif.develop(motif, try Motif.Op.parse(text), space: space)
            let at = obj?.num("at") ?? t
            let vs = obj?.num("velocity_scale") ?? 1
            out += notes.map { var n = $0; n.start += at; n.velocity = clampD(n.velocity * vs, 0.01, 1); return n }
            let len = Motif.span(notes)
            placed.append(["variation": text, "start": r4(at), "end": r4(at + len),
                           "pitches": notes.map { MusicTheory.noteName($0.pitch) }.joined(separator: " ")])
            if obj?.num("at") == nil { t = at + len + (obj?.num("gap") ?? gap) }
        }
        var d = try insert(out, into: clipID, replace: a.bool("replace") ?? false)
        d["variations"] = placed
        return d
    }

    func addPulse(_ a: JSONDict) throws -> JSONDict {
        guard let clipID = a.str("clip"), let clip = studio.clip(clipID) else { throw StudioError("No clip '\(a.str("clip") ?? "")'.") }
        guard let raw = a["figure"] as? [Any], !raw.isEmpty else { throw StudioError("figure must be a non-empty array of pitches or chords.") }
        let octave = a.int("octave") ?? 3
        let figure: [[Int]] = try raw.map { item in
            if let arr = item as? [Any] { return try arr.map(MusicTheory.parsePitch) }
            if let str = item as? String, (try? MusicTheory.parsePitch(str)) == nil {
                return try MusicTheory.chordPitches(str, octave: octave)
            }
            return [try MusicTheory.parsePitch(item)]
        }
        var spec = Pulse.Spec(figure: figure)
        spec.start = a.num("start") ?? 0
        spec.length = a.num("length") ?? max(clip.length - spec.start, 1)
        spec.rate = max(0.03125, a.num("rate") ?? 0.5)
        spec.rateEnd = a.num("rate_end")
        spec.accents = a.str("accents") ?? "x"
        spec.articulation = clampD(a.num("articulation") ?? 0.5, 0.05, 1)
        let v0 = clampD(a.num("velocity") ?? 0.7, 0.01, 1)
        spec.velocity = (v0, clampD(a.num("velocity_end") ?? v0, 0.01, 1))
        if let p = a.str("process") {
            guard let proc = Pulse.Process(rawValue: p.lowercased()) else { throw StudioError("process must be static, additive or subtractive.") }
            spec.process = proc
        }
        spec.repeats = max(1, a.int("repeats") ?? 2)
        let notes = Pulse.generate(spec)
        var d = try insert(notes, into: clipID, replace: a.bool("replace") ?? false)
        d["pulses_written"] = Set(notes.map(\.start)).count
        return d
    }

    func transform(_ a: JSONDict) throws -> JSONDict {
        guard let clipID = a.str("clip"), studio.clip(clipID) != nil else { throw StudioError("No clip '\(a.str("clip") ?? "")'.") }
        let lo = try a["pitch_min"].map(MusicTheory.parsePitch) ?? 0
        let hi = try a["pitch_max"].map(MusicTheory.parsePitch) ?? 127
        let from = a.num("from") ?? -.infinity, to = a.num("to") ?? .infinity
        let scale = try a.str("scale").map(MusicTheory.parseScale)
        let invertAxis = try a["invert"].map(MusicTheory.parsePitch)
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
                if let axis = invertAxis { n.pitch = max(0, min(127, 2 * axis - n.pitch)) }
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
            let ramp = (a["dynamics"] as? [Any])?.compactMap { ($0 as? NSNumber)?.doubleValue }
            let t0 = sel.map { list[$0].start }.min() ?? 0, t1 = sel.map { list[$0].start }.max() ?? 0
            for i in sel {
                var n = list[i]
                if let ds = a.num("duration_scale"), ds > 0 { n.duration *= ds }
                if let vs = a.num("velocity_scale") { n.velocity *= vs }
                if let va = a.num("velocity_add") { n.velocity += va }
                if let v = a.num("velocity_set") { n.velocity = v }
                if let r = ramp, r.count == 2 { n.velocity = r[0] + (r[1] - r[0]) * (t1 > t0 ? (n.start - t0) / (t1 - t0) : 0) }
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
