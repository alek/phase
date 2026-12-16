import Foundation

/// How a sample is cut into slices.
public enum SliceMethod: Equatable, Sendable {
    /// One slice: the whole stretch.
    case whole
    /// At each note start (drum hit, chord, syllable); `sensitivity` 0...1 finds more of them.
    case transients(sensitivity: Double)
    /// Into `count` equal parts.
    case equal(count: Int)
    /// Every `beats` beats at the project's tempo.
    case beats(Double)

    /// Parses "transients", "equal", "beats" or "whole" with its number (sensitivity, count or beats).
    public static func parse(_ name: String, amount: Double?) throws -> SliceMethod {
        switch name.lowercased() {
        case "whole", "none": return .whole
        case "transients", "transient", "onsets": return .transients(sensitivity: amount ?? 0.5)
        case "equal", "grid": return .equal(count: Int(amount ?? 8))
        case "beats", "beat": return .beats(amount ?? 1)
        default: throw StudioError("Slice by transients, equal, beats or whole.")
        }
    }
}

/// The sampler: loading a file into a track, cutting it into slices and editing them.
extension Studio {
    /// Most slices a sample is cut into (from C2, the keys up to the top of the MIDI range).
    nonisolated public static let maxSlices = 64

    /// Cuts `start...end` seconds of `data` into slices.
    nonisolated public static func slices(of data: SampleData, from start: Double = 0, to end: Double? = nil,
                                          by method: SliceMethod, tempo: Double = 120) -> [SampleSlice] {
        let a = max(0, min(start, data.seconds)), b = max(a, min(end ?? data.seconds, data.seconds))
        guard b - a > 0.005 else { return [] }
        var cuts: [Double]
        switch method {
        case .whole:
            cuts = []
        case .equal(let n):
            let n = max(1, min(maxSlices, n))
            cuts = (1..<n).map { a + (b - a) * Double($0) / Double(n) }
        case .beats(let beats):
            let len = max(0.01, beats) * 60 / max(tempo, 1)
            cuts = stride(from: a + len, to: b - 0.01, by: len).map { $0 }
        case .transients(let sensitivity):
            let i0 = Int(a * data.sampleRate), i1 = min(data.count, Int(b * data.sampleRate))
            let x = Array(UnsafeBufferPointer(start: data.samples + i0, count: max(0, i1 - i0)))
            let sens = max(0, min(1, sensitivity))
            // Spectral flux finds bright hits (snares, hats, chords); it rates low ones (kicks,
            // bass notes) weakly, so a jump in loudness counts too.
            let found = AudioMusic.onsets(x, sr: data.sampleRate).onsets
            let floor = 0.45 * (1 - sens)
            let flux = found.filter { $0.strength >= floor }.map { max(0, $0.time - 0.004) }
            let rises = energyRises(x, sr: data.sampleRate, minRiseDb: 18 - 12 * sens)
            // Merged: a rise in level marks an attack more exactly than flux (a frame of 20 ms),
            // so where both found a hit the rise's time stays.
            var times = rises
            for t in flux where !rises.contains(where: { abs($0 - t) < 0.04 }) { times.append(t) }
            cuts = times.sorted().map { a + $0 }
        }
        cuts = cuts.filter { $0 > a + 0.03 && $0 < b - 0.03 }.sorted()
        if cuts.count > maxSlices - 1 { cuts = Array(cuts.prefix(maxSlices - 1)) }
        let bounds = [a] + cuts + [b]
        return (0..<(bounds.count - 1)).map { SampleSlice(start: bounds[$0], end: bounds[$0 + 1]) }
    }

    /// Where the level jumps by at least `minRiseDb` within about 35 ms (and isn't near silence):
    /// the start of each such rise, in seconds.
    nonisolated static func energyRises(_ x: [Float], sr: Double, minRiseDb: Double) -> [Double] {
        let hop = 256
        let frames = x.count / hop
        guard frames > 8 else { return [] }
        var db = [Double](repeating: -100, count: frames)
        for f in 0..<frames {
            var e = 0.0
            for i in f * hop..<(f + 1) * hop { e += Double(x[i] * x[i]) }
            db[f] = 10 * log10(e / Double(hop) + 1e-10)
        }
        let loudest = db.max() ?? -100
        let back = max(2, Int(0.035 * sr) / hop), gap = max(2, Int(0.05 * sr) / hop)
        var out: [Double] = []
        var last = -gap
        for f in 1..<frames where f - last >= gap && db[f] > loudest - 45 {
            let low = db[max(0, f - back)..<f].min() ?? db[f]
            guard db[f] - low >= minRiseDb, f + 1 >= frames || db[f] >= db[f + 1] - 3 else { continue }
            // Back to where the rise began: the first frame 3 dB above the low before it.
            var start = f
            while start > max(0, f - back), db[start - 1] > low + 3 { start -= 1 }
            out.append(max(0, Double(start * hop) / sr - 0.002))
            last = f
        }
        return out
    }

    private func samplerData(_ index: Int) throws -> SampleData {
        guard project.tracks.indices.contains(index) else { throw StudioError("No track \(index).") }
        guard let file = project.tracks[index].patch.sampler.file else { throw StudioError("\(project.tracks[index].name) has no sample loaded.") }
        guard let d = AudioPool.data(file) else { throw StudioError("Can't read the sample \(file).") }
        return d
    }

    /// Loads an audio file into the track's sampler (making the track a sampler) and slices it:
    /// all of it, or `from...to` seconds of it (an audio clip's part of its file).
    public func loadSample(_ index: Int, path: String, by method: SliceMethod = .transients(sensitivity: 0.5),
                           from: Double = 0, to: Double? = nil) throws {
        guard project.tracks.indices.contains(index) else { throw StudioError("No track \(index).") }
        guard !project.tracks[index].isAudio else { throw StudioError("\(project.tracks[index].name) is an audio track; load samples into an instrument track.") }
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        guard let d = AudioPool.data(url.path) else { throw StudioError("Can't read audio from \(url.path).") }
        let slices = Self.slices(of: d, from: from, to: to, by: method, tempo: project.tempo)
        mutate { p in
            var patch = p.tracks[index].patch
            if patch.engine != .sampler { patch = Self.samplerPatch() }
            patch.sampler.file = url.path
            patch.sampler.slices = slices
            patch.sampler.slice = 0
            p.tracks[index].patch = patch
        }
    }

    /// A sampler with nothing loaded: one-shot slices, no filter, a quick release.
    nonisolated public static func samplerPatch() -> SynthPatch {
        var p = SynthPatch()
        p.engine = .sampler
        p.filter.type = .off
        p.ampEnv = EnvelopeParams(attack: 0.001, decay: 0.1, sustain: 1, release: 0.08)
        p.voice.polyphony = 16
        p.voice.velocitySens = 0.5
        p.voice.level = 0.9
        return p
    }

    /// Cuts the loaded sample again, over the stretch its slices cover (the whole file, or the
    /// part of it an audio clip played).
    public func sliceSample(_ index: Int, by method: SliceMethod) throws {
        let d = try samplerData(index)
        let old = project.tracks[index].patch.sampler.slices
        let slices = Self.slices(of: d, from: old.first?.start ?? 0, to: old.last?.end, by: method, tempo: project.tempo)
        mutate { p in
            p.tracks[index].patch.sampler.slices = slices
            p.tracks[index].patch.sampler.slice = min(p.tracks[index].patch.sampler.slice, Double(max(0, slices.count - 1)))
        }
    }

    /// The slices as played (the whole file as one when none are set).
    public func samplerSlices(_ index: Int) -> [SampleSlice] {
        guard project.tracks.indices.contains(index) else { return [] }
        let s = project.tracks[index].patch.sampler
        guard let file = s.file, let d = AudioPool.data(file) else { return s.slices }
        return s.effectiveSlices(seconds: d.seconds)
    }

    /// Changes one slice (its pitch, gain, direction).
    public func updateSlice(_ index: Int, slice i: Int, coalesce: String? = nil, _ edit: (inout SampleSlice) -> Void) throws {
        var slices = samplerSlices(index)
        guard slices.indices.contains(i) else { throw StudioError("No slice \(i); there are \(slices.count).") }
        edit(&slices[i])
        slices[i].pitch = clampD(slices[i].pitch, -48, 48)
        slices[i].gainDb = clampD(slices[i].gainDb, -48, 12)
        mutate(coalesce: coalesce) { $0.tracks[index].patch.sampler.slices = slices }
    }

    /// Cuts the slice under `seconds` in two there. Returns the new slice's index.
    @discardableResult
    public func splitSlice(_ index: Int, at seconds: Double) throws -> Int {
        var slices = samplerSlices(index)
        guard slices.count < Self.maxSlices else { throw StudioError("A sample has at most \(Self.maxSlices) slices.") }
        guard let i = slices.firstIndex(where: { seconds > $0.start + 0.01 && seconds < $0.end - 0.01 }) else {
            throw StudioError("No slice to cut at \(String(format: "%.3f", seconds)) s.")
        }
        var second = slices[i]
        second.start = seconds
        slices[i].end = seconds
        slices.insert(second, at: i + 1)
        mutate { $0.tracks[index].patch.sampler.slices = slices }
        return i + 1
    }

    /// Joins slice `i` onto the one before it (removing the cut between them).
    public func joinSlice(_ index: Int, _ i: Int) throws {
        var slices = samplerSlices(index)
        guard i > 0, slices.indices.contains(i) else { throw StudioError("No cut before slice \(i).") }
        slices[i - 1].end = slices[i].end
        slices.remove(at: i)
        mutate { $0.tracks[index].patch.sampler.slices = slices }
    }

    /// Moves the cut at the start of slice `i` (the end of the one before), or with `i` equal to
    /// the slice count, the end of the last slice. A cut can't pass its neighbors.
    public func moveCut(_ index: Int, _ i: Int, to seconds: Double, coalesce: String? = nil) throws {
        var slices = samplerSlices(index)
        guard !slices.isEmpty, i >= 0, i <= slices.count else { throw StudioError("No cut \(i).") }
        let d = try samplerData(index)
        let lo = i > 0 ? slices[i - 1].start + 0.005 : 0
        let hi = i < slices.count ? slices[i].end - 0.005 : d.seconds
        let t = clampD(seconds, lo, hi)
        if i > 0 { slices[i - 1].end = t }
        if i < slices.count { slices[i].start = t }
        mutate(coalesce: coalesce) { $0.tracks[index].patch.sampler.slices = slices }
    }

    /// Turns an audio clip into a sampler track under its own, cut at `method`, with a clip that
    /// plays the slices where they were: the same sound, now notes to rearrange, repitch or replay.
    /// Returns the new track's id and its clip's id.
    @discardableResult
    public func sliceToSampler(clip id: String, by method: SliceMethod = .transients(sensitivity: 0.5)) throws -> (track: String, clip: String) {
        let loc = try clipLocation(id)
        let clip = project.tracks[loc.track].clips[loc.clip]
        guard let a = clip.audio, let d = AudioPool.data(a.file) else { throw StudioError("\(clip.name) isn't an audio clip.") }
        let map = project.tempoMap
        let seconds = map.seconds(from: clip.start, to: clip.end)
        let slices = Self.slices(of: d, from: a.offset, to: a.offset + seconds, by: method, tempo: project.tempo(at: clip.start))
        guard !slices.isEmpty else { throw StudioError("\(clip.name) is too short to slice.") }
        var patch = Self.samplerPatch()
        patch.sampler.file = a.file
        patch.sampler.slices = slices
        let base = Int(patch.sampler.baseNote)
        let notes: [Note] = slices.enumerated().map { i, s in
            let b0 = map.beat(after: clip.start, seconds: s.start - a.offset) - clip.start
            let b1 = map.beat(after: clip.start, seconds: s.end - a.offset) - clip.start
            return Note(pitch: base + i, start: max(0, b0), duration: max(0.01, b1 - b0), velocity: 0.8)
        }
        let result = mutate { p -> (String, String) in
            let tid = p.makeId("t"), cid = p.makeId("c")
            var t = Track(id: tid, name: "\(clip.name) slices", colorIndex: p.tracks.count % 8, patch: patch)
            t.clips = [Clip(id: cid, name: clip.name, start: clip.start, length: clip.length, notes: notes)]
            p.tracks.insert(t, at: loc.track + 1)
            return (tid, cid)
        }
        selectedTrackID = result.0
        selectedClipID = result.1
        return (result.0, result.1)
    }
}
