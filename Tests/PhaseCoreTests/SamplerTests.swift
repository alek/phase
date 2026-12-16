import XCTest
@testable import PhaseCore

@MainActor
final class SamplerTests: XCTestCase {
    private let sr = 48000.0

    /// Four decaying 220 Hz hits, half a second apart (in memory, under a made-up path).
    private func hits(_ path: String = "/phase-tests/hits.wav") -> (String, SampleData) {
        var x = [Float](repeating: 0, count: Int(sr * 2))
        for h in 0..<4 {
            let at = Int(Double(h) * 0.5 * sr)
            for i in 0..<Int(0.4 * sr) {
                let t = Double(i) / sr
                x[at + i] = Float(0.8 * exp(-t * 8) * sin(2 * .pi * 220 * t))
            }
        }
        let d = SampleData(x, sampleRate: sr)
        AudioPool.insert(d, path: path)
        return (path, d)
    }

    /// Upward zero crossings per second.
    private func frequency(_ x: [Float]) -> Double {
        var n = 0
        for i in 1..<x.count where x[i - 1] <= 0 && x[i] > 0 { n += 1 }
        return Double(n) / (Double(x.count) / sr)
    }

    func testSlicingFindsTheHitsOrCutsEvenly() {
        let (_, d) = hits()
        let found = Studio.slices(of: d, by: .transients(sensitivity: 0.5))
        XCTAssertEqual(found.count, 4)
        for (i, s) in found.enumerated().dropFirst() { XCTAssertEqual(s.start, Double(i) * 0.5, accuracy: 0.03) }
        XCTAssertEqual(found.last?.end ?? 0, 2, accuracy: 1e-9)
        XCTAssertEqual(Studio.slices(of: d, by: .equal(count: 8)).count, 8)
        XCTAssertEqual(Studio.slices(of: d, by: .beats(1), tempo: 120).count, 4, "a beat at 120 BPM is half a second")
        XCTAssertEqual(Studio.slices(of: d, by: .whole).count, 1)
        // Part of the file only.
        let part = Studio.slices(of: d, from: 0.5, to: 1.5, by: .transients(sensitivity: 0.5))
        XCTAssertEqual(part.count, 2)
        XCTAssertEqual(part.first?.start ?? 0, 0.5, accuracy: 1e-9)
    }

    func testSlicesPlayAtTheirPitchForwardsAndBackwards() {
        let (_, d) = hits()
        var p = SamplerParams()
        p.slices = [SampleSlice(start: 0, end: 0.4)]
        p.fade = 0
        let gen = SamplerGen()
        let out = UnsafeMutablePointer<Float>.allocate(capacity: kBlock), r = UnsafeMutablePointer<Float>.allocate(capacity: kBlock)
        defer { out.deallocate(); r.deallocate() }
        func play(semitones: Double, seconds: Double) -> [Float] {
            var y: [Float] = []
            while Double(y.count) < seconds * sr, gen.render(kBlock, semitones: semitones, loop: false, sr: sr, out, r) {
                y += Array(UnsafeBufferPointer(start: out, count: kBlock))
            }
            return y
        }
        XCTAssertTrue(gen.start(note: 36, velocity: 1, p: p, data: d))
        XCTAssertEqual(frequency(play(semitones: 0, seconds: 0.1)), 220, accuracy: 15)
        XCTAssertTrue(gen.start(note: 36, velocity: 1, p: p, data: d))
        XCTAssertEqual(frequency(play(semitones: 12, seconds: 0.1)), 440, accuracy: 25)
        // An octave up, the slice is over in half the time.
        XCTAssertTrue(gen.start(note: 36, velocity: 1, p: p, data: d))
        XCTAssertEqual(Double(play(semitones: 12, seconds: 5).count) / sr, 0.2, accuracy: 0.01)
        // Backwards it ends loud: the decay runs in reverse.
        p.slices[0].reverse = true
        XCTAssertTrue(gen.start(note: 36, velocity: 1, p: p, data: d))
        let rev = play(semitones: 0, seconds: 5)
        XCTAssertGreaterThan(rev.suffix(2000).map(abs).max() ?? 0, (rev.prefix(2000).map(abs).max() ?? 0) * 5)
        // Keys outside the slices stay silent.
        XCTAssertFalse(gen.start(note: 35, velocity: 1, p: p, data: d))
        XCTAssertFalse(gen.start(note: 37, velocity: 1, p: p, data: d))
    }

    func testOneShotPlaysOnGateStopsAndKeysModeCoversTheKeyboard() throws {
        let (path, _) = hits("/phase-tests/hits2.wav")
        let s = Studio(audio: false, midi: false, project: Project(name: "T", tempo: 120))
        _ = try s.addTrack(preset: "Sampler")
        try s.loadSample(0, path: path, by: .transients(sensitivity: 0.5))
        XCTAssertEqual(s.project.tracks[0].patch.engine, .sampler)
        XCTAssertEqual(s.samplerSlices(0).count, 4)
        // A sixteenth-note tap on slice 0, at beat 0.
        _ = s.addClip(track: 0, start: 0, length: 4, notes: [Note(pitch: 36, start: 0, duration: 0.05)])
        func level(_ a: Double, _ b: Double) throws -> Double { try OfflineRenderer.render(s.project, startBeat: a, endBeat: b, tail: 0).rmsDb }
        // One-shot: the hit rings out past the short note (0.05 beats is 25 ms of a 400 ms hit);
        // gate stops with the key, after the amp release.
        let oneShot = try level(0, 0.5)
        XCTAssertGreaterThan(oneShot, -40)
        try s.setSynth(0, params: ["sampler.play": "gate"])
        XCTAssertLessThan(try level(0, 0.5), oneShot - 4)

        // Keys mode: slice 2 on every key, its own pitch on the root.
        try s.setSynth(0, params: ["sampler.mode": "keys", "sampler.slice": 2, "sampler.play": "oneshot"])
        try s.updateClip(s.project.tracks[0].clips[0].id) { $0.notes = [Note(pitch: 72, start: 0, duration: 1)] }
        XCTAssertGreaterThan(try level(0, 0.5), -40)

        // Cuts: split, move, join.
        let k = try s.splitSlice(0, at: 0.25)
        XCTAssertEqual(k, 1)
        XCTAssertEqual(s.samplerSlices(0).count, 5)
        try s.moveCut(0, 1, to: 0.3)
        XCTAssertEqual(s.samplerSlices(0)[0].end, 0.3, accuracy: 1e-9)
        XCTAssertEqual(s.samplerSlices(0)[1].start, 0.3, accuracy: 1e-9)
        try s.joinSlice(0, 1)
        XCTAssertEqual(s.samplerSlices(0).count, 4)
        try s.updateSlice(0, slice: 3) { $0.pitch = 7; $0.reverse = true }
        XCTAssertEqual(s.samplerSlices(0)[3].pitch, 7)
        XCTAssertTrue(s.samplerSlices(0)[3].reverse)

        // It all survives a save.
        let data = try JSONEncoder().encode(s.project)
        let back = try JSONDecoder().decode(Project.self, from: data)
        XCTAssertEqual(back.tracks[0].patch.sampler, s.project.tracks[0].patch.sampler)
    }

    func testSliceToSamplerPlaysTheClipBackAsNotes() throws {
        let (path, _) = hits("/phase-tests/hits3.wav")
        let s = Studio(audio: false, midi: false, project: Project(name: "T", tempo: 120))
        let tid = s.addAudioTrack(channel: nil, name: "Break")
        let ti = s.project.trackIndex(id: tid)!
        let clip = try s.importAudio(path: path, track: ti, start: 4)
        let made = try s.sliceToSampler(clip: clip)
        let t = s.project.tracks[ti + 1]
        XCTAssertEqual(t.id, made.track)
        XCTAssertEqual(t.patch.engine, .sampler)
        let c = t.clips[0]
        XCTAssertEqual(c.start, 4)
        XCTAssertEqual(c.notes.map(\.pitch), [36, 37, 38, 39])
        // Hits every half second at 120 BPM: a beat apart.
        for (i, n) in c.notes.enumerated().dropFirst() { XCTAssertEqual(n.start, Double(i), accuracy: 0.06) }
        // With the audio muted, the sampler alone sounds like the clip.
        s.updateTrack(ti) { $0.mute = true }
        let r = try OfflineRenderer.render(s.project, startBeat: 4, endBeat: 8, tail: 0)
        XCTAssertGreaterThan(r.rmsDb, -40)
    }
}
