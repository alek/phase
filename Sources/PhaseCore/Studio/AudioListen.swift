import Foundation

/// What a recorded clip plays, as music: key, chords, rhythm, timing and range, on the song's
/// beats. For writing parts around a recording (a guitar take, say).
public struct ClipListening: Sendable {
    public struct Bar: Sendable {
        /// 1-based bar of the song.
        public let bar: Int
        /// Sixteenth steps: X strong attack, x attack, . none.
        public let pattern: String
        public let rmsDb: Double
    }
    public var keys: [HarmonicSpace.KeyFit] = []
    /// Chords on the song's beats (empty for single-note playing that names none).
    public var chords: [ChordSpan] = []
    /// "chords" or "single notes".
    public var texture = "single notes"
    public var polyphony = 0.0
    public var tempoEstimate: Double?
    /// Median distance of attacks from the sixteenth grid, ms (+ late, − early), and the spread.
    public var timingMs = 0.0, timingSpreadMs = 0.0
    public var attacksPerBeat = 0.0
    public var bars: [Bar] = []
    /// The most common bar pattern.
    public var commonPattern: String?
    public var lowest: Int?, highest: Int?
    /// Attacks: song beat and strength (0...1).
    public var onsets: [(beat: Double, strength: Double)] = []
    /// Transcription in the clip's own beats: chord voicings or the single-note line.
    public var notes: [Note] = []
}

extension Studio {
    /// Listens to a recorded clip (see `ClipListening`). `mode` picks the transcription kept in
    /// `notes`: "chords", "notes" (a single-note line) or "auto" (by how many notes sound at once).
    public func listenToAudioClip(_ id: String, mode: String = "auto") async throws -> ClipListening {
        let (x, sr, clip) = try audioClipSamples(id)
        let tempo = project.tempo(at: clip.start), meter = project.meterMap
        // Seconds of DSP for a long take: off the main thread.
        return try await Task.detached(priority: .userInitiated) {
            try Studio.listen(x, sr: sr, clip: clip, tempo: tempo, meter: meter, mode: mode)
        }.value
    }

    nonisolated static func listen(_ x: [Float], sr: Double, clip: Clip, tempo: Double, meter: MeterMap, mode: String) throws -> ClipListening {
        guard x.count > Int(sr * 0.1) else { throw StudioError("The clip is too short to listen to.") }
        let spb = 60 / tempo
        let fr = AudioMusic.frames(x, sr: sr)
        let (onsets, env, envHop) = AudioMusic.onsets(x, sr: sr)
        let loudest = fr.rms.max() ?? 0
        guard loudest > 1e-4 else { throw StudioError("The clip is silent.") }
        let gate = loudest * 0.03 // −30 dB under the loudest moment
        var out = ClipListening()
        out.polyphony = AudioMusic.polyphony(fr, gate: gate)
        let chordal: Bool
        switch mode.lowercased() {
        case "chords": chordal = true
        case "notes", "line", "melody": chordal = false
        default: chordal = out.polyphony >= 2.5
        }
        out.texture = out.polyphony >= 2.5 ? "chords" : "single notes"
        out.tempoEstimate = AudioMusic.tempo(envelope: env, hop: envHop, near: tempo).map { ($0 * 10).rounded() / 10 }

        // Clip seconds → song beats (the clip is short next to tempo changes; it keeps its start's tempo).
        func beat(_ t: Double) -> Double { clip.start + t / spb }
        func frame(_ b: Double) -> Int { Int(((b - clip.start) * spb / fr.hop).rounded()) }

        // Rhythm: attacks against the sixteenth grid.
        out.onsets = onsets.map { (beat($0.time), $0.strength) }
        let firm = out.onsets.filter { $0.strength >= 0.15 }
        if !firm.isEmpty {
            var dev = firm.map { o -> Double in (o.beat - nearestSixteenth(o.beat)) * spb * 1000 }
            dev.sort()
            out.timingMs = dev[dev.count / 2]
            var spread = dev.map { abs($0 - out.timingMs) }; spread.sort()
            out.timingSpreadMs = spread[spread.count / 2]
            out.attacksPerBeat = Double(firm.count) / max(clip.length, 1)
        }
        var barStart = meter.barStart(at: clip.start)
        var patterns: [String: Int] = [:]
        while barStart < clip.end - 1e-6 {
            let bpb = Double(meter.beatsPerBar(at: barStart))
            let steps = Int(bpb * 4)
            var cells = [Character](repeating: ".", count: steps)
            for o in firm where o.beat >= barStart - 0.125 && o.beat < barStart + bpb - 0.125 {
                let k = min(steps - 1, max(0, Int(((o.beat - barStart) * 4).rounded())))
                let c: Character = o.strength >= 0.5 ? "X" : "x"
                if cells[k] != "X" { cells[k] = c }
            }
            let a = frame(max(barStart, clip.start)), b = frame(min(barStart + bpb, clip.end))
            let lo = max(0, a), hi = min(fr.rms.count, b)
            let rms = hi > lo ? (fr.rms[lo..<hi].map { Double($0 * $0) }.reduce(0, +) / Double(hi - lo)).squareRoot() : 0
            let pattern = String(cells)
            out.bars.append(.init(bar: meter.position(at: barStart).bar + 1, pattern: pattern, rmsDb: rms > 0 ? 20 * log10(rms) : -120))
            if barStart >= clip.start - 1e-6 && barStart + bpb <= clip.end + 1e-6 { patterns[pattern, default: 0] += 1 }
            barStart += bpb
        }
        out.commonPattern = patterns.max { $0.value < $1.value }.map(\.key)

        // Harmony: a chord per beat, smoothed, merged into spans.
        var perBeat: [(start: Double, end: Double, chord: (name: ChordName, pitches: [Int])?)] = []
        var b = clip.start
        while b < clip.end - 1e-6 {
            let e = min(clip.end, floor(b + 1 + 1e-9))
            perBeat.append((b, e, AudioMusic.chord(fr, frame(b), frame(e), gate: gate)))
            b = e
        }
        if perBeat.count >= 3 {
            // A one-beat flicker between two beats that agree is the same chord.
            for i in 1..<(perBeat.count - 1) {
                let p = perBeat[i - 1].chord?.name, n = perBeat[i + 1].chord?.name
                if p != nil, p == n, perBeat[i].chord?.name != p { perBeat[i].chord = perBeat[i - 1].chord }
            }
        }
        // Beats with the same root and third are one chord: named again from the whole stretch,
        // which steadies extensions a single beat only hints at.
        func family(_ c: ChordName) -> String {
            let q = c.quality
            let minor = q.hasPrefix("m") && !q.hasPrefix("maj")
            return "\(c.root)" + (q.hasPrefix("dim") ? "d" : minor ? "m" : q == "5" ? "5" : "M")
        }
        // Each run keeps the bass heard where it began (later beats hear it fading).
        var runs: [(start: Double, end: Double, family: String, bass: Int?)] = []
        for s in perBeat {
            guard let c = s.chord else { continue }
            if let last = runs.last, last.family == family(c.name), abs(last.end - s.start) < 1e-6 {
                runs[runs.count - 1].end = s.end
            } else {
                runs.append((s.start, s.end, family(c.name), c.pitches.first))
            }
        }
        var spans: [(start: Double, end: Double, chord: (name: ChordName, pitches: [Int]))] = []
        for r in runs {
            guard let c = AudioMusic.chord(fr, frame(r.start), frame(r.end), gate: gate, bass: r.bass) else { continue }
            if let last = spans.last, last.chord.name == c.name, abs(last.end - r.start) < 1e-6 {
                spans[spans.count - 1].end = r.end
            } else {
                spans.append((r.start, r.end, c))
            }
        }

        // The single-note line, in song beats.
        let line = AudioMusic.line(fr, onsets: onsets, gate: gate)
        let pitches = line.map(\.pitch)
        if chordal {
            out.lowest = spans.compactMap { $0.chord.pitches.first }.min()
            out.highest = spans.compactMap { $0.chord.pitches.last }.max()
        } else if !pitches.isEmpty {
            let sorted = pitches.sorted()
            out.lowest = sorted[sorted.count / 20]
            out.highest = sorted[min(sorted.count - 1, sorted.count * 19 / 20)]
        }

        // Transcription.
        if chordal {
            for s in spans {
                for p in s.chord.pitches {
                    out.notes.append(Note(pitch: p, start: s.start - clip.start, duration: s.end - s.start, velocity: 0.7))
                }
            }
        } else {
            let top = line.map(\.level).max() ?? 1
            for n in line {
                let start = n.start / spb, dur = (n.end - n.start) / spb
                out.notes.append(Note(pitch: n.pitch, start: start, duration: max(0.05, dur),
                                      velocity: min(1, max(0.25, Double(n.level / max(top, 1e-6)).squareRoot()))))
            }
        }

        // Key and chord names from the transcription (and the line, which shows the scale).
        var probe = Track(id: "listen", name: "listen", colorIndex: 0)
        var both = Clip(id: "listen", name: "listen", start: clip.start, length: clip.length, notes: out.notes)
        if chordal {
            for n in line { both.notes.append(Note(pitch: n.pitch, start: n.start / spb, duration: (n.end - n.start) / spb)) }
        }
        probe.clips = [both]
        out.keys = HarmonicSpace.keys(of: probe, limit: 3)
        out.chords = spans.map { ChordSpan(start: $0.start, end: $0.end, chord: $0.chord.name) }
        return out
    }

    /// Writes what a recorded clip plays into it as notes (chord voicings or the single-note
    /// line), so the song's chords, keys, harmony analysis, harmonize and the score read the
    /// recording like any part. Audio tracks never play their notes. Returns the reading.
    @discardableResult
    public func transcribeAudioClip(_ id: String, mode: String = "auto") async throws -> ClipListening {
        let before = clip(id)
        let l = try await listenToAudioClip(id, mode: mode)
        // Edited while listening (trimmed, moved): the notes would land wrong.
        guard let now = clip(id), now.start == before?.start, now.length == before?.length, now.audio == before?.audio else {
            throw StudioError("The clip changed while it was being transcribed; run it again.")
        }
        try updateClip(id) { $0.notes = l.notes }
        return l
    }
}

/// Nearest sixteenth.
@inline(__always) private func nearestSixteenth(_ b: Double) -> Double { (b * 4).rounded() / 4 }
