import Foundation

/// Several clips selected at once (⇧- or ⌘-click), moved, trimmed, copied and deleted together.
extension Studio {
    /// The selected clips: all of them when several are, else the one.
    public var selectedClips: Set<String> {
        selectedClipIDs.isEmpty ? Set(selectedClipID.map { [$0] } ?? []) : selectedClipIDs
    }

    public func isClipSelected(_ id: String) -> Bool { id == selectedClipID || selectedClipIDs.contains(id) }

    /// Adds a clip to the selection, or takes it out if it's in already.
    public func toggleClipSelection(_ id: String) {
        var s = selectedClips
        if s.contains(id) { s.remove(id) } else { s.insert(id) }
        selectedClipIDs = s.count > 1 ? s : []
        selectedClipID = s.contains(id) ? id : s.first
    }

    /// Moves clips `beats` along the timeline and `tracks` rows down (up when negative), as one
    /// undo step. The whole group stops at beat 0 and at the first and last track.
    public func moveClips(_ ids: Set<String>, by beats: Double, tracks rows: Int = 0) throws {
        let locs = try ids.map { try clipLocation($0) }
        guard !locs.isEmpty else { return }
        let first = locs.map { project.tracks[$0.track].clips[$0.clip].start }.min() ?? 0
        let d = max(beats, -first)
        let r = max(-(locs.map(\.track).min() ?? 0), min(rows, project.tracks.count - 1 - (locs.map(\.track).max() ?? 0)))
        guard d != 0 || r != 0 else { return }
        mutate { p in
            var moving: [(Int, Clip)] = []
            // Highest index first, so removing doesn't shift the clips still to remove.
            for loc in locs.sorted(by: { ($0.track, $0.clip) > ($1.track, $1.clip) }) {
                var c = p.tracks[loc.track].clips.remove(at: loc.clip)
                c.start = max(0, c.start + d)
                moving.append((loc.track + r, c))
            }
            for (t, c) in moving { p.tracks[t].clips.append(c) }
            for t in Set(moving.map(\.0)) { p.tracks[t].clips.sort { $0.start < $1.start } }
        }
    }

    /// Copies clips `beats` along and `tracks` rows down, as one undo step, and selects the copies.
    @discardableResult
    public func duplicateClips(_ ids: Set<String>, by beats: Double, tracks rows: Int = 0) throws -> [String] {
        let locs = try ids.map { try clipLocation($0) }
        guard !locs.isEmpty else { return [] }
        let first = locs.map { project.tracks[$0.track].clips[$0.clip].start }.min() ?? 0
        let d = max(beats, -first)
        let r = max(-(locs.map(\.track).min() ?? 0), min(rows, project.tracks.count - 1 - (locs.map(\.track).max() ?? 0)))
        let copies = mutate { p -> [String] in
            var made: [String] = []
            for loc in locs {
                var c = p.tracks[loc.track].clips[loc.clip]
                c.id = p.makeId("c")
                c.start = max(0, c.start + d)
                p.tracks[loc.track + r].clips.append(c)
                made.append(c.id)
            }
            for t in Set(locs.map { $0.track + r }) { p.tracks[t].clips.sort { $0.start < $1.start } }
            return made
        }
        selectedClipIDs = copies.count > 1 ? Set(copies) : []
        selectedClipID = copies.first
        return copies
    }

    /// Moves the start (`start` beats) or end (`end` beats) of each clip by the same amount, as
    /// one undo step. Audio and notes stay put; a clip that would vanish is left as it is.
    public func trimClips(_ ids: Set<String>, start: Double? = nil, end: Double? = nil) throws {
        let clips = try ids.map { id -> Clip in
            guard let c = clip(id) else { throw StudioError("No clip '\(id)'.") }
            return c
        }
        let trimmed = Dictionary(uniqueKeysWithValues: clips.compactMap { c -> (String, Clip)? in
            guard let t = self.trimmed(c, start: start.map { c.start + $0 }, end: end.map { c.end + $0 }), t != c else { return nil }
            return (c.id, t)
        })
        guard !trimmed.isEmpty else { return }
        mutate { p in
            for (id, t) in trimmed {
                guard let loc = p.clipLocation(id: id) else { continue }
                p.tracks[loc.track].clips[loc.clip] = t
            }
            for i in p.tracks.indices { p.tracks[i].clips.sort { $0.start < $1.start } }
        }
    }

    /// Deletes clips as one undo step.
    public func removeClips(_ ids: Set<String>) {
        mutate { p in
            for i in p.tracks.indices { p.tracks[i].clips.removeAll { ids.contains($0.id) } }
        }
    }
}
