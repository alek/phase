import Foundation

private func r3(_ x: Double) -> Double { (x * 1000).rounded() / 1000 }
private func S(_ d: String) -> JSONDict { ["type": "string", "description": d] }
private func N(_ d: String) -> JSONDict { ["type": "number", "description": d] }
private func I(_ d: String) -> JSONDict { ["type": "integer", "description": d] }
private func B(_ d: String) -> JSONDict { ["type": "boolean", "description": d] }
private func E(_ values: [String], _ d: String) -> JSONDict { ["type": "string", "enum": values, "description": d] }
private func A(_ items: JSONDict, _ d: String) -> JSONDict { ["type": "array", "items": items, "description": d] }
private func O(_ props: JSONDict, _ required: [String] = []) -> JSONDict {
    ["type": "object", "properties": props, "required": required]
}
private let trackRef: JSONDict = ["type": ["string", "integer"], "description": "Track id (e.g. \"t2\"), track name, or 0-based index"]
private let grooveSchema: JSONDict = ["type": ["string", "object"], "description": """
    A preset name (\(Groove.presets.map(\.name).joined(separator: ", "))), or {swing 0.5–0.75 (0.5 straight, 0.667 triplet shuffle), \
    grid "8th"|"16th", push beats (-0.1…0.1; negative ahead), humanize 0–1, velocity_humanize 0–1, accent 0–1}, or null for straight.
    """]
private let sectionProps: JSONDict = [
    "name": S("Section name (Intro, Verse, Chorus, Drop…)"),
    "start_beat": N("Start beat (snapped to the nearest bar line)"), "bar": I("Or the 1-based bar it starts on"),
    "tempo": N("Tempo at the section's start (BPM); omit to carry on"), "ramp_to": N("Tempo reached at the section's end (accelerando/ritardando)"),
    "meter": S("Time signature from here, e.g. \"3/4\", \"7/8\""), "groove": grooveSchema,
    "key": S("Key of the section, e.g. \"E major\", \"F# dorian\""),
]

extension MCPTools {
    func sectionJSON(_ s: SongSection) -> JSONDict {
        let p = studio.project
        let end = p.sectionEnd(s)
        let meter = p.meterMap
        var d: JSONDict = ["id": s.id, "name": s.name, "start_beat": r3(s.start), "end_beat": r3(end),
                           "bar": meter.position(at: s.start).bar + 1, "bars": r3((end - s.start) / Double(meter.beatsPerBar(at: s.start))),
                           "tempo": r3(p.tempo(at: s.start)), "meter": "\(meter.meter(at: s.start).0)/\(meter.meter(at: s.start).1)",
                           "start_seconds": r3(p.seconds(at: s.start))]
        if let r = s.rampTo { d["ramp_to"] = r }
        if s.tempo == nil { d["tempo_from"] = "carried on" }
        if let k = s.key { d["key"] = HarmonicSpace.scale(k)?.spelledName ?? k }
        if let g = s.groove { d["groove"] = grooveJSON(g) }
        return d
    }

    func grooveJSON(_ g: Groove) -> JSONDict {
        var d: JSONDict = ["swing": r3(g.swing), "grid": g.grid == 0.25 ? "16th" : g.grid == 0.5 ? "8th" : "\(g.grid) beats",
                           "push": r3(g.push), "humanize": r3(g.humanize), "velocity_humanize": r3(g.velocityHumanize), "accent": r3(g.accent)]
        if let n = g.presetName { d["preset"] = n }
        return d
    }

    func parseGroove(_ raw: Any?, base: Groove? = nil) throws -> Groove? {
        if raw == nil || raw is NSNull { return nil }
        if let name = raw as? String {
            guard let g = Groove.preset(name) else { throw StudioError("Unknown groove '\(name)'. Presets: \(Groove.presets.map(\.name).joined(separator: ", ")).") }
            return g
        }
        guard let o = raw as? JSONDict else { throw StudioError("groove is a preset name or an object.") }
        var g = (o.str("preset").flatMap(Groove.preset)) ?? base ?? Groove()
        if let v = o.num("swing") { g.swing = min(max(v > 1 ? v / 100 : v, 0.5), 0.8) }
        if let v = o.str("grid") { g.grid = v.hasPrefix("16") ? 0.25 : v.hasPrefix("8") ? 0.5 : (Double(v) ?? g.grid) } else if let v = o.num("grid") { g.grid = v }
        if let v = o.num("push") { g.push = min(max(v, -0.25), 0.25) }
        if let v = o.num("humanize") { g.humanize = min(max(v, 0), 1) }
        if let v = o.num("velocity_humanize") { g.velocityHumanize = min(max(v, 0), 1) }
        if let v = o.num("accent") { g.accent = min(max(v, 0), 1) }
        return g
    }

    func parseMeter(_ s: String) throws -> (Int, Int) {
        let parts = s.split(separator: "/").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 2, (1...32).contains(parts[0]), [2, 4, 8, 16].contains(parts[1]) else { throw StudioError("meter looks like \"3/4\" or \"7/8\".") }
        // Like the transport's meter: a bar holds the top number of beats (6/8 is six beats).
        return (parts[0], parts[1])
    }

    /// Applies section fields from tool arguments.
    func applySection(_ a: JSONDict, to s: inout SongSection) throws {
        if let v = a.str("name") { s.name = v }
        if a["tempo"] is NSNull { s.tempo = nil } else if let v = a.num("tempo") { s.tempo = min(max(v, 20), 400) }
        if a["ramp_to"] is NSNull { s.rampTo = nil } else if let v = a.num("ramp_to") { s.rampTo = min(max(v, 20), 400) }
        if a["meter"] is NSNull { s.beatsPerBar = nil; s.beatUnit = nil } else if let m = a.str("meter") {
            let (bpb, unit) = try parseMeter(m)
            s.beatsPerBar = bpb; s.beatUnit = unit
        }
        if a.keys.contains("groove") { s.groove = try parseGroove(a["groove"], base: s.groove) }
        if a["key"] is NSNull { s.key = nil } else if let k = a.str("key") {
            guard let sc = HarmonicSpace.scale(k) else { throw StudioError("Unknown key '\(k)'. Use a name like \"E major\" or \"D dorian\".") }
            s.key = sc.spelledName
        }
    }

    func startBeat(_ a: JSONDict) -> Double? {
        if let b = a.num("start_beat") { return b }
        if let bar = a.int("bar") {
            return studio.project.meterMap.bars(from: 0, to: 100_000).first { $0.index == bar - 1 }?.beat
        }
        return nil
    }

    func keyGraphJSON() -> JSONDict {
        let p = studio.project
        guard let g = p.keyGraph else { return ["nodes": [], "edges": [], "start": NSNull()] }
        let name = { (id: String) in g.node(id)?.key ?? id }
        return [
            "start": g.start.map(name) ?? NSNull(),
            "nodes": g.nodes.map { ["id": $0.id, "key": $0.key] as JSONDict },
            "edges": g.edges.map { e -> JSONDict in
                ["id": e.id, "from": name(e.from), "to": name(e.to), "weight": e.weight,
                 "move": e.label ?? KeyGraph.relation(from: name(e.from), to: name(e.to)),
                 "pivot_chords": Array(KeyGraph.pivots(from: name(e.from), to: name(e.to)).prefix(4))]
            },
            "violations": g.violations(in: p.sectionList).map { "\($0.from.name) (\($0.from.key!)) → \($0.to.name) (\($0.to.key!)) isn't a transition in the graph" },
        ]
    }

    func formJSON() -> JSONDict {
        let p = studio.project
        return ["tempo": p.tempo, "time_signature": "\(p.beatsPerBar)/\(p.beatUnit)", "sections": p.sectionList.map(sectionJSON),
                "song_seconds": r3(p.seconds(at: p.songEnd)), "key_graph": keyGraphJSON(),
                "groove_presets": Groove.presets.map(\.name),
                "tracks": p.tracks.map { t -> JSONDict in
                    var d: JSONDict = ["name": t.name, "groove_amount": t.grooveAmount ?? 1, "key_locked": t.scaleLock ?? false]
                    if let h = t.harmonyOf { d["harmonizes"] = p.tracks.first { $0.id == h }?.name ?? h }
                    return d
                }]
    }

    func formTools() -> [ToolDef] {
        var t: [ToolDef] = []
        func tool(_ name: String, _ desc: String, _ schema: JSONDict, readOnly: Bool = false, _ h: @escaping @MainActor (JSONDict) async throws -> Any) {
            t.append(ToolDef(name: name, description: desc, schema: schema, readOnly: readOnly, handler: h))
        }
        let s = studio

        tool("get_form", "The song's form: sections (start/end beats and bars, tempo and ramps, meter, groove, key, start time in seconds), the key graph (keys, allowed transitions with pivot chords, and section key changes it doesn't allow), groove presets, and each track's groove amount, key lock and harmony link.",
             O([:]), readOnly: true) { _ in self.formJSON() }

        tool("set_sections", """
            Lay the song out as consecutive sections, replacing any there: parts is a list of {name, bars} from beat 0 (or start_beat). \
            Each may also set tempo, ramp_to, meter, groove and key. Tempo and meter carry on from the section before unless set.
            """,
             O(["parts": A(O(sectionProps.merging(["bars": I("Length in bars")]) { a, _ in a }, ["name", "bars"]), "Sections in order"),
                "start_beat": N("Beat the first section starts on (default 0)")], ["parts"])) { a in
            guard let parts = a["parts"] as? [JSONDict], !parts.isEmpty else { throw StudioError("Pass parts: [{name, bars}].") }
            // Meters first, so later sections land on the right bar lines.
            let ids = s.layOutSections(parts.map { ($0.str("name") ?? "Section", max(1, $0.int("bars") ?? 4)) }, from: a.num("start_beat") ?? 0)
            for (id, part) in zip(ids, parts) {
                var err: Error?
                s.updateSection(id, coalesce: "set_sections") { sec in do { try self.applySection(part, to: &sec) } catch { err = error } }
                if let err { throw err }
            }
            // A meter change moves the bar lines after it: re-place sections by bars.
            if parts.contains(where: { $0["meter"] != nil }) {
                s.mutate(coalesce: "set_sections") { p in
                    var at = a.num("start_beat") ?? 0
                    for (i, part) in parts.enumerated() {
                        guard let k = p.sections?.firstIndex(where: { $0.id == ids[i] }) else { continue }
                        p.sections![k].start = at
                        let length = Double(max(1, part.int("bars") ?? 4) * p.meterMap.beatsPerBar(at: at))
                        p.sections![k].length = length
                        at += length
                    }
                }
            }
            return self.formJSON()
        }

        tool("add_section", "Add a section starting at a bar (start_beat or bar), with optional tempo, ramp_to, meter, groove and key.",
             O(sectionProps, ["name"])) { a in
            guard let start = self.startBeat(a) else { throw StudioError("Pass start_beat or bar.") }
            var err: Error?
            let id = try s.addSection(name: a.str("name") ?? "Section", start: start) { sec in do { try self.applySection(a, to: &sec) } catch { err = error } }
            if let err { s.removeSection(id); throw err }
            return self.sectionJSON(s.project.sectionList.first { $0.id == id }!)
        }

        tool("update_section", "Change a section: rename, move (start_beat or bar), tempo, ramp_to, meter, groove or key. Pass null for tempo, ramp_to, meter, groove or key to clear it (carry on from before).",
             O(sectionProps.merging(["section": S("Section id or name")]) { a, _ in a }, ["section"])) { a in
            let id = try s.sectionID(a["section"])
            var err: Error?
            let start = self.startBeat(a).map { s.project.meterMap.barStart(at: $0 + 0.001) }
            s.updateSection(id) { sec in
                do { try self.applySection(a, to: &sec) } catch { err = error }
                if let start { sec.start = start }
            }
            if let err { throw err }
            return self.sectionJSON(s.project.sectionList.first { $0.id == id }!)
        }

        tool("remove_section", "Delete a section (its tempo, meter, groove and key no longer apply).", O(["section": S("Section id or name")], ["section"])) { a in
            s.removeSection(try s.sectionID(a["section"]))
            return self.formJSON()
        }

        tool("set_groove", "Set the groove (swing, shuffle, MPC swing, push or lay back, humanize, accents) of a section, or of every section with section \"all\". Notes are moved at playback; the written notes stay on the grid.",
             O(["section": S("Section id or name, or \"all\""), "groove": grooveSchema], ["section"])) { a in
            let ids = a.str("section")?.lowercased() == "all" ? s.project.sectionList.map(\.id) : [try s.sectionID(a["section"])]
            guard !ids.isEmpty else { throw StudioError("The song has no sections; add_section or set_sections first.") }
            for id in ids {
                let g = try self.parseGroove(a["groove"], base: s.project.sectionList.first { $0.id == id }?.groove)
                s.setGroove(section: id, g)
            }
            return self.formJSON()
        }

        tool("track_groove", "How much of the section grooves a track takes: 0 keeps it on the grid (a straight bass under swung drums), 1 follows fully.",
             O(["track": trackRef, "amount": N("0…1")], ["track", "amount"])) { a in
            let i = try s.trackIndex(a["track"])
            s.updateTrack(i) { $0.grooveAmount = min(max(a.num("amount") ?? 1, 0), 1) }
            return self.formJSON()
        }

        tool("set_key_graph", """
            Replace the key graph: the state machine of key changes the song may make. keys lists the states; transitions lists the \
            moves allowed ({from, to, weight, both}); start is the key the song begins in. Pass keys: [] to clear.
            """,
             O(["keys": A(S("Key name"), "Keys (states)"),
                "transitions": A(O(["from": S("Key"), "to": S("Key"), "weight": N("Likelihood when walking (default 1)"),
                                    "both": B("Allow the way back too"), "label": S("What the move is called")], ["from", "to"]), "Allowed key changes"),
                "start": S("Key the song starts in")], ["keys"])) { a in
            s.setKeyGraph(nil)
            for k in a["keys"] as? [String] ?? [] { try s.addKeyNode(k) }
            for e in a["transitions"] as? [JSONDict] ?? [] {
                try s.addKeyEdge(from: e.str("from") ?? "", to: e.str("to") ?? "", weight: e.num("weight") ?? 1, both: e.bool("both") ?? false, label: e.str("label"))
            }
            if let st = a.str("start") { let id = try s.keyNodeID(st); s.mutate { $0.keyGraph?.start = id } }
            return self.keyGraphJSON()
        }

        tool("add_key_transition", "Allow a key change from one key to another (adding the keys to the graph as needed).",
             O(["from": S("Key"), "to": S("Key"), "weight": N("Likelihood when walking (default 1)"), "both": B("Allow the way back too"), "label": S("Name of the move")], ["from", "to"])) { a in
            try s.addKeyEdge(from: a.str("from") ?? "", to: a.str("to") ?? "", weight: a.num("weight") ?? 1, both: a.bool("both") ?? false, label: a.str("label"))
            return self.keyGraphJSON()
        }

        tool("remove_key_transition", "Remove a key, or a transition between two keys, from the key graph.",
             O(["key": S("Remove this key and its transitions"), "from": S("Transition start"), "to": S("Transition end")])) { a in
            if let k = a.str("key") { s.removeKeyNode(try s.keyNodeID(k)) }
            if let f = a.str("from"), let to = a.str("to") { s.removeKeyEdge(from: try s.keyNodeID(f), to: try s.keyNodeID(to)) }
            return self.keyGraphJSON()
        }

        tool("suggest_key_graph", "Build out the key graph around a key with its common modulations (relative, dominant, subdominant, parallel, mediants), both ways.",
             O(["key": S("Home key"), "count": I("How many neighbor keys (default 4)")], ["key"])) { a in
            try s.suggestKeyGraph(around: a.str("key") ?? "", count: a.int("count") ?? 4)
            return self.keyGraphJSON()
        }

        tool("walk_key_graph", "Walk the key graph (seeded: the same seed gives the same walk) and give each section the next key, so the song's key changes follow allowed transitions. apply false only previews.",
             O(["seed": I("Random seed (default 1)"), "start": S("Key to start from (default the graph's start)"), "apply": B("Write the keys to the sections (default true)")])) { a in
            let seed = UInt64(max(0, a.int("seed") ?? 1))
            if a.bool("apply") == false {
                guard let g = s.project.keyGraph else { throw StudioError("The key graph is empty.") }
                return ["keys": g.walk(count: max(1, s.project.sectionList.count), seed: seed, from: try a.str("start").map { try s.keyNodeID($0) })]
            }
            let keys = try s.applyKeyWalk(seed: seed, from: a.str("start"))
            return ["keys": keys, "form": self.formJSON()]
        }

        tool("harmonize", """
            Write a harmony part for a melody track, in the key of each section (following key changes; else the track's key). \
            style: third_above, third_below, sixth_below, sixth_above, fifth_below, octave_below, chords (diatonic triads under the melody), \
            counter (a counter-melody in contrary motion). Makes a new key-locked track linked to the melody, or rewrites into.
            """,
             O(["melody": trackRef, "style": E(Harmonizer.Style.allCases.map(\.rawValue), "Harmony style"),
                "into": trackRef, "name": S("Name of the new track"), "preset": S("Preset for the new track (default: the melody's sound)")], ["melody", "style"])) { a in
            let mel = try s.trackIndex(a["melody"])
            guard let style = Harmonizer.Style(rawValue: a.str("style") ?? "") else { throw StudioError("Unknown style.") }
            let into = try a["into"].map { try s.trackIndex($0) }
            let i = try s.harmonize(melody: mel, style: style, into: into, name: a.str("name"), preset: a.str("preset"))
            let tr = s.project.tracks[i]
            return ["track": tr.id, "name": tr.name, "notes": tr.clips.reduce(0) { $0 + $1.notes.count }, "harmonizes": s.project.tracks[mel].name]
        }

        tool("set_scale_lock", "Lock a track to the key at each point of the song (section key, else the track's key): notes entered in the piano roll or by tools snap into it. snap true also moves the notes it already has.",
             O(["track": trackRef, "on": B("Lock (default true)"), "snap": B("Move existing notes into key")], ["track"])) { a in
            let i = try s.trackIndex(a["track"])
            s.updateTrack(i) { $0.scaleLock = (a.bool("on") ?? true) ? true : nil }
            var d: JSONDict = ["track": s.project.tracks[i].name, "key_locked": s.project.tracks[i].scaleLock ?? false]
            if a.bool("snap") == true { d["moved"] = s.snapToKey(track: i) }
            return d
        }
        return t
    }
}
