import Foundation

extension Studio {
    // MARK: Sections

    /// Resolves a section by id ("s4") or name (case-insensitive).
    public func sectionID(_ ref: Any?) throws -> String {
        guard let s = ref as? String else { throw StudioError("Missing 'section'. Pass a section id or name.") }
        let list = project.sectionList
        if let x = list.first(where: { $0.id == s }) ?? list.first(where: { $0.name.lowercased() == s.lowercased() }) { return x.id }
        throw StudioError("No section '\(s)'. Sections: \(list.isEmpty ? "none (add_section makes one)" : list.map { "\($0.id) (\($0.name))" }.joined(separator: ", ")).")
    }

    /// Adds a section starting at the bar line nearest `start`. Returns its id.
    @discardableResult
    public func addSection(name: String, start: Double, edit: (inout SongSection) -> Void = { _ in }) throws -> String {
        let meter = project.meterMap
        let bar = meter.barStart(at: max(0, start))
        let at = start - bar > Double(meter.beatsPerBar(at: start)) / 2 ? meter.nextBar(atOrAfter: start) : bar
        if project.sectionList.contains(where: { abs($0.start - at) < 1e-6 }) {
            throw StudioError("A section already starts at beat \(at).")
        }
        return mutate { p in
            let id = p.makeId("s")
            var s = SongSection(id: id, name: name, start: at, colorIndex: (p.sections?.count ?? 0) % 8)
            edit(&s)
            p.sections = ((p.sections ?? []) + [s]).sorted { $0.start < $1.start }
            return id
        }
    }

    public func updateSection(_ id: String, coalesce: String? = nil, _ edit: (inout SongSection) -> Void) {
        guard let i = project.sections?.firstIndex(where: { $0.id == id }) else { return }
        mutate(coalesce: coalesce) { p in
            edit(&p.sections![i])
            p.sections!.sort { $0.start < $1.start }
        }
    }

    public func removeSection(_ id: String) {
        mutate { p in
            p.sections?.removeAll { $0.id == id }
            if p.sections?.isEmpty == true { p.sections = nil }
        }
    }

    /// Lays the song out as consecutive sections of so many bars each, replacing any there.
    @discardableResult
    public func layOutSections(_ parts: [(name: String, bars: Int)], from start: Double = 0) -> [String] {
        mutate { p in
            var out: [SongSection] = []
            var at = start
            let meter = p.meterMap
            for (i, part) in parts.enumerated() {
                let id = p.makeId("s")
                let length = Double(max(1, part.bars) * meter.beatsPerBar(at: at))
                var s = SongSection(id: id, name: part.name, start: at, colorIndex: i % 8)
                s.length = length
                out.append(s)
                at += length
            }
            p.sections = out
            return out.map(\.id)
        }
    }

    // MARK: Key graph

    public func setKeyGraph(_ g: KeyGraph?) {
        mutate { $0.keyGraph = g?.nodes.isEmpty == true ? nil : g }
    }

    /// Adds a key to the graph (or returns the node already holding it).
    @discardableResult
    public func addKeyNode(_ key: String, x: Double? = nil, y: Double? = nil) throws -> String {
        guard let scale = HarmonicSpace.scale(key) else { throw StudioError("Unknown key '\(key)'. Use a name like \"E major\" or \"F# dorian\".") }
        if let n = project.keyGraph?.node(key: key) { return n.id }
        return mutate { p in
            var g = p.keyGraph ?? KeyGraph()
            let id = p.makeId("k")
            // New keys go around the circle of fifths by default.
            let angle = Double(HarmonicSpace.fifths(scale.root)) / 12 * 2 * .pi - .pi / 2
            let r = scale.type.name.contains("minor") ? 0.28 : 0.42
            g.nodes.append(KeyGraph.Node(id: id, key: scale.spelledName, x: x ?? 0.5 + r * cos(angle), y: y ?? 0.5 + r * sin(angle)))
            if g.start == nil { g.start = id }
            p.keyGraph = g
            return id
        }
    }

    public func keyNodeID(_ ref: Any?) throws -> String {
        guard let s = ref as? String else { throw StudioError("Pass a key node id or key name.") }
        let g = project.keyGraph ?? KeyGraph()
        if let n = g.node(s) ?? g.node(key: s) { return n.id }
        throw StudioError("No key '\(s)' in the key graph. Keys: \(g.nodes.map(\.key).joined(separator: ", ")).")
    }

    /// Allows moving from one key to another (adding the keys as needed); `both` allows the way back too.
    @discardableResult
    public func addKeyEdge(from: String, to: String, weight: Double = 1, both: Bool = false, label: String? = nil) throws -> [String] {
        let a = try addKeyNode(from), b = try addKeyNode(to)
        guard a != b else { throw StudioError("A transition needs two different keys.") }
        return mutate { p in
            var ids: [String] = []
            for (x, y) in both ? [(a, b), (b, a)] : [(a, b)] {
                if let i = p.keyGraph!.edges.firstIndex(where: { $0.from == x && $0.to == y }) {
                    p.keyGraph!.edges[i].weight = weight
                    if let label { p.keyGraph!.edges[i].label = label }
                    ids.append(p.keyGraph!.edges[i].id)
                } else {
                    let id = p.makeId("e")
                    p.keyGraph!.edges.append(KeyGraph.Edge(id: id, from: x, to: y, weight: weight, label: label))
                    ids.append(id)
                }
            }
            return ids
        }
    }

    public func removeKeyNode(_ id: String) {
        mutate { p in
            p.keyGraph?.nodes.removeAll { $0.id == id }
            p.keyGraph?.edges.removeAll { $0.from == id || $0.to == id }
            if p.keyGraph?.start == id { let first = p.keyGraph?.nodes.first?.id; p.keyGraph?.start = first }
            if p.keyGraph?.nodes.isEmpty == true { p.keyGraph = nil }
        }
    }

    public func removeKeyEdge(from: String, to: String) {
        mutate { p in p.keyGraph?.edges.removeAll { $0.from == from && $0.to == to } }
    }

    /// Builds a graph around `key`: it and its common neighbors (relative, dominant, subdominant…),
    /// with moves both ways between the home key and each.
    public func suggestKeyGraph(around key: String, count: Int = 4) throws {
        guard HarmonicSpace.scale(key) != nil else { throw StudioError("Unknown key '\(key)'.") }
        let home = try addKeyNode(key)
        for n in KeyGraph.neighbors(of: key).prefix(max(1, count)) {
            try addKeyEdge(from: key, to: n.key, weight: 1, both: true)
        }
        mutate { $0.keyGraph?.start = home }
    }

    /// Gives each section a key along a walk of the graph (seeded), so the song's key changes
    /// follow only allowed transitions. Returns the keys assigned.
    @discardableResult
    public func applyKeyWalk(seed: UInt64 = 1, from start: String? = nil) throws -> [String] {
        guard let g = project.keyGraph, !g.nodes.isEmpty else { throw StudioError("The key graph is empty. Add keys and transitions first.") }
        let sections = project.sectionList
        guard !sections.isEmpty else { throw StudioError("The song has no sections. Add sections first.") }
        let startID = try start.map { try keyNodeID($0) }
        let keys = g.walk(count: sections.count, seed: seed, from: startID)
        mutate { p in
            for (s, k) in zip(sections, keys) {
                if let i = p.sections?.firstIndex(where: { $0.id == s.id }) { p.sections![i].key = k }
            }
        }
        return keys
    }

    // MARK: Groove

    /// Sets the groove of a section (nil straightens it).
    public func setGroove(section id: String, _ g: Groove?) {
        updateSection(id) { $0.groove = g }
    }

    // MARK: Harmonization

    /// Writes a harmony part for `melody` (track index) on a new track linked to it, or on
    /// `into` (replacing what it has). Notes follow the key of each section. Returns the track index.
    @discardableResult
    public func harmonize(melody: Int, style: Harmonizer.Style, into target: Int? = nil, name: String? = nil, preset: String? = nil) throws -> Int {
        let mel = project.tracks[melody]
        guard mel.patch.engine != .drums else { throw StudioError("\(mel.name) is a drum track: nothing to harmonize.") }
        let p0 = project
        let notes = Harmonizer.harmonize(mel, style: style) { p0.key(at: $0, track: mel) }
        guard !notes.isEmpty else {
            throw StudioError(mel.isAudio ? "\(mel.name) is audio: transcribe_audio_clip its clips first, then harmonize." : "\(mel.name) has no notes to harmonize.")
        }
        let index: Int
        if let target {
            index = target
        } else {
            let id = try addTrack(name: name ?? "\(mel.name) harmony", engine: preset == nil ? mel.patch.engine : nil, preset: preset)
            guard let i = project.trackIndex(id: id) else { throw StudioError("Couldn't add the harmony track.") }
            index = i
            if preset == nil { updateTrack(i) { $0.patch = mel.patch } }
        }
        let start = (notes.map(\.start).min() ?? 0)
        let bar = Double(project.meterMap.beatsPerBar(at: start))
        let clipStart = (start / bar).rounded(.down) * bar
        let end = notes.map { $0.start + $0.duration }.max() ?? clipStart + bar
        let length = max(bar, ((end - clipStart) / bar).rounded(.up) * bar)
        mutate { p in
            let melID = p.tracks[melody].id
            p.tracks[index].harmonyOf = melID
            p.tracks[index].scaleLock = true
            if p.tracks[index].key == nil { p.tracks[index].key = p.tracks[melody].key }
            p.tracks[index].clips = [Clip(id: p.makeId("c"), name: style.title, start: clipStart, length: length,
                                          notes: notes.map { Note(pitch: $0.pitch, start: $0.start - clipStart, duration: $0.duration, velocity: $0.velocity) })]
        }
        // Show the new part.
        selectedTrackID = project.tracks[index].id
        selectedClipID = project.tracks[index].clips.first?.id
        return index
    }

    /// Puts every note of a track into the key at its place in the song.
    @discardableResult
    public func snapToKey(track index: Int) -> Int {
        var moved = 0
        mutate { p in
            let t = p.tracks[index]
            for c in t.clips.indices {
                for n in p.tracks[index].clips[c].notes.indices {
                    let note = p.tracks[index].clips[c].notes[n]
                    let key = p.key(at: t.clips[c].start + note.start, track: t)
                    let q = Harmonizer.snap(note.pitch, to: key)
                    if q != note.pitch { p.tracks[index].clips[c].notes[n].pitch = q; moved += 1 }
                }
            }
        }
        return moved
    }
}
