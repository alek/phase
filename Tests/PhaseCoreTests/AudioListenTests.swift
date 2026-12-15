import XCTest
@testable import PhaseCore

/// A plucked-string tone: harmonics falling off as 1/h, decaying, with a slightly brighter attack.
private func pluck(_ pitch: Int, at start: Double, into x: inout [Float], sr: Double = 48000, amp: Float = 0.12, decay: Double = 2.5) {
    let f = 440 * pow(2, Double(pitch - 69) / 12)
    let begin = Int(start * sr)
    let length = Int(2.2 * sr)
    for i in 0..<length where begin + i < x.count {
        let t = Double(i) / sr
        var v = 0.0
        for h in 1...8 where f * Double(h) < sr / 2 {
            v += sin(2 * .pi * f * Double(h) * t) / Double(h) * exp(-t * decay * (1 + 0.3 * Double(h - 1)))
        }
        x[begin + i] += amp * Float(v)
    }
}

@MainActor
final class AudioListenTests: XCTestCase {
    /// A recorded guitar on an audio track (120 bpm, 2 s per 4/4 bar), starting at beat 0.
    private func studio(with x: [Float], beats: Double) -> (Studio, String) {
        let path = "/test/listen-\(UUID().uuidString).wav"
        AudioPool.insert(SampleData(x, sampleRate: 48000), path: path)
        var p = Project()
        p.tempo = 120
        var t = Track(id: "t1", name: "Guitar", colorIndex: 0)
        t.audioInput = AudioInput(channel: 0)
        t.clips = [Clip(id: "c1", name: "take", start: 0, length: beats, audio: AudioRegion(file: path))]
        p.tracks = [t]
        p.nextId = 10
        return (Studio(audio: false, midi: false, project: p), "c1")
    }

    /// Em, C, G, D, a bar each, strummed on 1, 2, 2&, 3 and 4 (strings 12 ms apart), 10 ms late.
    func testHearsChordsKeyAndStrumPattern() async throws {
        let shapes = [[40, 47, 52, 55, 59, 64], [48, 52, 55, 60, 64], [43, 47, 50, 55, 59, 67], [50, 57, 62, 66]]
        var x = [Float](repeating: 0, count: 48000 * 9)
        for (bar, shape) in shapes.enumerated() {
            for (k, beat) in [0.0, 1, 1.5, 2, 3].enumerated() {
                let at = (Double(bar) * 4 + beat) * 0.5 + 0.010
                for (s, p) in shape.enumerated() { pluck(p, at: at + Double(s) * 0.012, into: &x, amp: k == 0 ? 0.1 : 0.06) }
            }
        }
        let (studio, id) = studio(with: x, beats: 16)
        let t0 = Date()
        let l = try await studio.listenToAudioClip(id)
        print("listened to 8 s in", Date().timeIntervalSince(t0), "s")
        print("key", l.keys.map(\.scale.name), "chords", l.chords.map { ($0.start, $0.chord.symbol()) }, "texture", l.texture,
              "timing", l.timingMs, "tempo", l.tempoEstimate ?? 0, "common", l.commonPattern ?? "-", "bars", l.bars.map(\.pattern))
        XCTAssertEqual(l.texture, "chords")
        let key = l.keys.first?.scale.name ?? ""
        XCTAssertTrue(["E minor", "G major"].contains(key), "key \(key)")
        // One chord per bar, with the right roots and thirds.
        let at = { (b: Double) in l.chords.first { $0.start <= b + 1e-6 && $0.end > b + 1e-6 }?.chord }
        let expect: [(Double, Int, Bool)] = [(1, 4, true), (5, 0, false), (9, 7, false), (13, 2, false)] // beat, root, minor
        for (b, root, minor) in expect {
            guard let c = at(b) else { XCTFail("no chord at beat \(b)"); continue }
            XCTAssertEqual(c.root, root, "chord at beat \(b): \(c.symbol())")
            XCTAssertEqual(c.quality.hasPrefix("m") && !c.quality.hasPrefix("maj"), minor, "chord at beat \(b): \(c.symbol())")
        }
        // Named as a lead sheet would, changing on the bar lines.
        XCTAssertEqual(l.chords.map { $0.chord.symbol() }, ["Em", "C", "G", "D"])
        XCTAssertEqual(l.chords.map(\.start), [0, 4, 8, 12])
        // The strum pattern: attacks on 1, 2, 2&, 3, 4.
        XCTAssertEqual(l.commonPattern?.map { $0 == "." ? "." : "x" }.joined(), "x...x.x.x...x...")
        XCTAssertEqual(l.timingMs, 10, accuracy: 12)
        XCTAssertEqual(l.tempoEstimate ?? 0, 120, accuracy: 3)

        // Transcribed, the song's chords read the recording.
        try await studio.transcribeAudioClip(id)
        XCTAssertFalse(studio.clip(id)!.notes.isEmpty)
        let spans = studio.project.chordSpans()
        XCTAssertEqual(spans.first?.chord.root, 4)
        XCTAssertEqual(HarmonicSpace.keys(of: studio.project.tracks[0], limit: 1).first.map { ["E minor", "G major"].contains($0.scale.name) }, true)
    }

    private func strummedTake() -> [Float] {
        let shapes = [[40, 47, 52, 55, 59, 64], [48, 52, 55, 60, 64], [43, 47, 50, 55, 59, 67], [50, 57, 62, 66]]
        var x = [Float](repeating: 0, count: 48000 * 9)
        for (bar, shape) in shapes.enumerated() {
            for (k, beat) in [0.0, 1, 1.5, 2, 3].enumerated() {
                let at = (Double(bar) * 4 + beat) * 0.5 + 0.010
                for (s, p) in shape.enumerated() { pluck(p, at: at + Double(s) * 0.012, into: &x, amp: k == 0 ? 0.1 : 0.06) }
            }
        }
        return x
    }

    /// A band around the take: its chords on keys and bass, drums on its rhythm.
    func testAccompaniesARecordedTake() async throws {
        let (studio, id) = studio(with: strummedTake(), beats: 16)
        let r = try await studio.accompany(clip: id, parts: [.keys, .pad, .bass, .drums, .arp])
        XCTAssertEqual(r.chords.map(\.symbol), ["Em", "C", "G", "D"])
        XCTAssertEqual(r.tracks.map(\.part), [.keys, .pad, .bass, .drums, .arp])
        func notes(_ part: AccompanyPart) -> [Note] {
            let t = studio.project.tracks.first { $0.id == r.tracks.first { $0.part == part }!.id }!
            XCTAssertEqual(t.clips.count, 1)
            XCTAssertEqual(t.clips[0].start, 0)
            XCTAssertEqual(t.clips[0].length, 16)
            return t.clips[0].notes
        }
        // Bass: the roots, low, starting each bar.
        let bass = notes(.bass)
        XCTAssertEqual([0.0, 4, 8, 12].map { b in bass.first { abs($0.start - b) < 1e-6 }.map { $0.pitch % 12 } }, [4, 0, 7, 2])
        XCTAssertTrue(bass.allSatisfy { (28...39).contains($0.pitch) })
        // Bass and keys also hit the take's strong strums (more than one note per bar).
        XCTAssertGreaterThan(bass.count, 4)
        // Keys: the chord tones of each bar.
        let keys = notes(.keys)
        for (bar, pcs) in [[4, 7, 11], [0, 4, 7], [7, 11, 2], [2, 6, 9]].enumerated() {
            let heard = Set(keys.filter { $0.start >= Double(bar * 4) && $0.start < Double(bar * 4 + 4) }.map { $0.pitch % 12 })
            XCTAssertEqual(heard, Set(pcs), "bar \(bar + 1)")
        }
        // Drums: kick on each downbeat, snare on 2 and 4.
        let drums = notes(.drums)
        for bar in 0..<4 {
            XCTAssertTrue(drums.contains { $0.pitch == 36 && abs($0.start - Double(bar * 4)) < 1e-6 })
            XCTAssertTrue(drums.contains { $0.pitch == 38 && abs($0.start - Double(bar * 4 + 1)) < 1e-6 })
            XCTAssertTrue(drums.contains { $0.pitch == 38 && abs($0.start - Double(bar * 4 + 3)) < 1e-6 })
        }
        // The song now reads as the take's progression.
        let song = studio.project.chordSpans().map { $0.chord.symbol() }
        XCTAssertEqual(Array(song.prefix(4)), ["Em", "C", "G", "D"])
        // A different progression over the same take.
        let again = try await studio.accompany(clip: id, parts: [.bass], progression: ["Am", "F", "C", "G"])
        XCTAssertEqual(again.chords.map(\.symbol), ["Am", "F", "C", "G"])
    }

    /// A single-note riff: A3 C4 D4 E4 G4 A4, a beat each.
    func testTranscribesASingleNoteLine() async throws {
        let line = [57, 60, 62, 64, 67, 69]
        var x = [Float](repeating: 0, count: 48000 * 4)
        for (i, p) in line.enumerated() { pluck(p, at: Double(i) * 0.5, into: &x, amp: 0.2, decay: 4) }
        let (studio, id) = studio(with: x, beats: 8)
        let l = try await studio.transcribeAudioClip(id)
        print("texture", l.texture, "notes", studio.clip(id)!.notes.map { ($0.start, $0.pitch) })
        XCTAssertEqual(l.texture, "single notes")
        let notes = studio.clip(id)!.notes
        XCTAssertEqual(notes.map(\.pitch), line)
        for (i, n) in notes.enumerated() { XCTAssertEqual(n.start, Double(i), accuracy: 0.1) }
        XCTAssertTrue(["A minor", "C major"].contains(l.keys.first?.scale.name ?? ""))
    }

    /// Trimming the start of a transcribed take keeps its notes on their beats.
    func testTrimKeepsTranscriptionInPlace() async throws {
        var x = [Float](repeating: 0, count: 48000 * 4)
        for (i, p) in [57, 60, 62, 64].enumerated() { pluck(p, at: Double(i) * 0.5, into: &x, amp: 0.2, decay: 4) }
        let (studio, id) = studio(with: x, beats: 8)
        try await studio.transcribeAudioClip(id, mode: "notes")
        try studio.trimClip(id, start: 1)
        let c = studio.clip(id)!
        XCTAssertEqual(c.notes.first?.pitch, 60)
        XCTAssertEqual((c.notes.first?.start ?? -1) + c.start, 1, accuracy: 0.1)
    }
}
