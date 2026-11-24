import XCTest
@testable import PhaseCore

private func sine(_ freq: Double, seconds: Double, sr: Double = 48000, amp: Float = 0.5) -> [Float] {
    (0..<Int(seconds * sr)).map { amp * Float(sin(2 * Double.pi * freq * Double($0) / sr)) }
}

private func rms(_ x: ArraySlice<Float>) -> Double {
    (x.reduce(0.0) { $0 + Double($1 * $1) } / Double(max(1, x.count))).squareRoot()
}

/// Upward zero crossings per second: the frequency of a clean tone.
private func frequency(_ x: [Float], sr: Double = 48000) -> Double {
    var n = 0
    for i in 1..<x.count where x[i - 1] <= 0 && x[i] > 0 { n += 1 }
    return Double(n) / (Double(x.count) / sr)
}

final class AudioEditDSPTests: XCTestCase {
    func testStretchKeepsPitchAndChangesLength() {
        let x = sine(220, seconds: 1)
        let y = AudioDSP.stretch(x, ratio: 2, sr: 48000)
        XCTAssertEqual(y.count, 96000)
        XCTAssertEqual(frequency(Array(y[4800..<91200])), 220, accuracy: 6)
        let z = AudioDSP.stretch(x, ratio: 0.5, sr: 48000)
        XCTAssertEqual(z.count, 24000)
        XCTAssertEqual(frequency(Array(z[2400..<21600])), 220, accuracy: 6)
    }

    func testPitchShiftKeepsLength() {
        let x = sine(220, seconds: 1)
        let y = AudioDSP.pitchShift(x, semitones: 12, sr: 48000)
        XCTAssertEqual(y.count, x.count)
        XCTAssertEqual(frequency(Array(y[4800..<43200])), 440, accuracy: 10)
        let d = AudioDSP.pitchShift(x, semitones: -12, sr: 48000)
        XCTAssertEqual(frequency(Array(d[4800..<43200])), 110, accuracy: 6)
    }

    func testSpeedChangesPitchAndLength() {
        let y = AudioDSP.resample(sine(220, seconds: 1), rate: 2, sr: 48000)
        XCTAssertEqual(y.count, 24000)
        XCTAssertEqual(frequency(Array(y[1000..<23000])), 440, accuracy: 6)
    }

    func testDenoiseLowersTheNoiseAndKeepsTheTone() {
        var rng = SystemRandomNumberGenerator()
        let sr = 48000.0
        // 1 s of noise alone, then 1 s of tone plus the same noise.
        var x = (0..<96000).map { _ in Float.random(in: -0.02...0.02, using: &rng) }
        let tone = sine(440, seconds: 1, amp: 0.4)
        for i in 0..<48000 { x[48000 + i] += tone[i] }
        let y = AudioDSP.denoise(x, sr: sr, reductionDb: 20, sensitivity: 0.5, noiseRange: 0..<48000)
        XCTAssertEqual(y.count, x.count)
        let noiseBefore = rms(x[4800..<43200]), noiseAfter = rms(y[4800..<43200])
        XCTAssertLessThan(20 * log10(noiseAfter / noiseBefore), -12, "noise-only stretch should drop well over 12 dB")
        let toneBefore = rms(x[52800..<91200]), toneAfter = rms(y[52800..<91200])
        XCTAssertEqual(20 * log10(toneAfter / toneBefore), 0, accuracy: 1.5, "the tone should survive")
    }

    func testDehumRemovesMainsHum() {
        let sr = 48000.0
        let hum = sine(50, seconds: 2, amp: 0.2), tone = sine(1000, seconds: 2, amp: 0.2)
        let x = zip(hum, tone).map { $0 + $1 }
        let y = AudioDSP.dehum(x, freq: 50, harmonics: 4, q: 30, sr: sr)
        let before = AudioDSP.analyze(x, sr: sr), after = AudioDSP.analyze(y, sr: sr)
        XCTAssertLessThan(after.hum50Db, before.hum50Db - 20)
        XCTAssertEqual(rms(y[48000..<96000]), rms(tone[48000..<96000]), accuracy: 0.01, "1 kHz passes")
    }

    func testDeclickFindsSpikes() {
        var x = sine(300, seconds: 1, amp: 0.3)
        for at in [10000, 20000, 30000] { x[at] = 0.95; x[at + 1] = -0.9 }
        let r = AudioDSP.declick(x, sensitivity: 0.5, sr: 48000)
        XCTAssertEqual(r.clicks, 3)
        XCTAssertLessThan(AudioDSP.peak(r.out), 0.35)
    }

    func testNormalizeStripAndBounds() {
        let x = sine(440, seconds: 0.5, amp: 0.1)
        let n = AudioDSP.normalize(x, peakDb: -1)
        XCTAssertEqual(gainToDb(Double(AudioDSP.peak(n.out))), -1, accuracy: 0.05)
        let padded = [Float](repeating: 0, count: 24000) + x + [Float](repeating: 0.0001, count: 24000)
        let b = AudioDSP.soundBounds(padded, thresholdDb: -50)!
        XCTAssertEqual(b.first, 24000, accuracy: 30)
        XCTAssertEqual(b.last, 48000, accuracy: 30)
        let s = AudioDSP.stripSilence(padded, thresholdDb: -45, holdMs: 50, sr: 48000)
        XCTAssertLessThan(rms(s.out[60000..<72000]), 1e-5)
    }

    func testRenderEffectAddsTail() {
        let x = sine(440, seconds: 0.25)
        let slot = EffectSlot(id: "r", kind: .reverb, params: ["mix": 0.5, "size": 0.8])
        let y = AudioDSP.render(x, slot: slot, sr: 48000, tempo: 120, tail: 1, beat: 0)
        XCTAssertEqual(y.count, x.count + 48000)
        XCTAssertGreaterThan(rms(y[(x.count + 2400)..<(x.count + 24000)]), 0.001, "reverb rings on after the clip")
    }
}

final class GlitchTests: XCTestCase {
    private func run(_ params: [String: Double], input: [Float], tempo: Double = 120, beat: Double? = 0) -> [Float] {
        let fx = GlitchFX(sr: 48000)
        var p = EffectCatalog.defaults(.glitch)
        for (k, v) in params { p[k] = v }
        fx.update(EffectSlot(id: "g", kind: .glitch, params: p), ctx: RenderContext(sampleRate: 48000, tempo: tempo))
        var out = input
        let l = UnsafeMutablePointer<Float>.allocate(capacity: kBlock), r = UnsafeMutablePointer<Float>.allocate(capacity: kBlock)
        defer { l.deallocate(); r.deallocate() }
        var i = 0
        while i < input.count {
            let n = min(kBlock, input.count - i)
            for k in 0..<n { l[k] = input[i + k]; r[k] = input[i + k] }
            fx.transport(beat: beat.map { $0 + Double(i) * tempo / 60 / 48000 })
            fx.process(l, r, n)
            for k in 0..<n { out[i + k] = l[k] }
            i += n
        }
        return out
    }

    private var ramp: [Float] { (0..<96000).map { Float(sin(Double($0) * 0.031)) * 0.5 } }

    func testSameSeedRepeatsExactly() {
        let a = run(["chance": 0.8, "seed": 7], input: ramp), b = run(["chance": 0.8, "seed": 7], input: ramp)
        XCTAssertEqual(a, b)
        let c = run(["chance": 0.8, "seed": 8], input: ramp)
        XCTAssertNotEqual(a, c)
    }

    func testEveryKindChangesTheSignalAndStaysFinite() {
        let kinds = ["stutter", "reverse", "tapestop", "pitch", "scatter", "freeze", "chop", "crush", "filter", "dropout"]
        // Material that changes over time, so replaying an earlier moment is audible.
        let x = (0..<96000).map { i -> Float in Float(sin(Double(i) * (0.01 + Double(i) / 96000 * 0.05))) * 0.5 }
        for k in kinds {
            var p: [String: Double] = ["chance": 1, "steps": 4, "seed": 3, "chaos": 0]
            for other in kinds { p[other] = other == k ? 1 : 0 }
            if k == "pitch" { p["pitchRange"] = 12 }
            let y = run(p, input: x)
            XCTAssertTrue(y.allSatisfy(\.isFinite), k)
            XCTAssertLessThan(AudioDSP.peak(y), 2, k)
            let diff = zip(x, y).map { Double(abs($0 - $1)) }.reduce(0, +) / Double(x.count)
            XCTAssertGreaterThan(diff, 0.01, "\(k) should change the sound")
        }
    }

    func testOffChanceOrDryMixPassesThrough() {
        XCTAssertEqual(run(["chance": 0], input: ramp), ramp)
        XCTAssertEqual(run(["chance": 1, "mix": 0], input: ramp), ramp)
    }
}

final class BusTests: XCTestCase {
    private func project() -> Project {
        var p = Project()
        p.tempo = 120
        p.loopEnabled = false
        p.loopFollowsSong = false
        for (i, pitch) in [48, 72].enumerated() {
            var t = Track(id: "t\(i)", name: "T\(i)", colorIndex: i)
            t.clips = [Clip(id: "c\(i)", name: "c", start: 0, length: 4, notes: [Note(pitch: pitch, start: 0, duration: 4)])]
            p.tracks.append(t)
        }
        return p
    }

    func testMutedBusSilencesOnlyItsTracks() throws {
        var routed = project()
        var bus = Bus(id: "b1", name: "Sub")
        bus.mute = true
        routed.buses = [bus]
        routed.tracks[0].output = "b1"
        var muted = project()
        muted.tracks[0].mute = true
        let a = try OfflineRenderer.render(routed, startBeat: 0, endBeat: 4, tail: 0)
        let b = try OfflineRenderer.render(muted, startBeat: 0, endBeat: 4, tail: 0)
        XCTAssertEqual(a.rmsDb, b.rmsDb, accuracy: 0.1)
        XCTAssertGreaterThan(a.rmsDb, -60)
    }

    func testBusEffectsTouchOnlyRoutedTracks() throws {
        var p = project()
        var bus = Bus(id: "b1", name: "Quiet")
        bus.effects = [EffectSlot(id: "u", kind: .utility, params: ["gain": -36])]
        p.buses = [bus]
        p.tracks[1].output = "b1"
        let clean = try OfflineRenderer.render(project(), startBeat: 0, endBeat: 4, tail: 0)
        let a = try OfflineRenderer.render(p, startBeat: 0, endBeat: 4, tail: 0)
        XCTAssertEqual(a.tracks[0].rmsDb, clean.tracks[0].rmsDb, accuracy: 0.01, "unrouted track untouched")
        XCTAssertLessThan(a.rmsDb, clean.rmsDb - 1)
    }

    func testOlderProjectsHaveNoBuses() throws {
        var obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(project())) as! [String: Any]
        obj["buses"] = nil
        let p = try JSONDecoder().decode(Project.self, from: JSONSerialization.data(withJSONObject: obj))
        XCTAssertTrue(p.busList.isEmpty)
        XCTAssertNil(p.tracks[0].output)
    }

    @MainActor
    func testGlitchSubmixRoutesTracksAndRemoveBusRestores() throws {
        let studio = Studio(audio: false, midi: false, project: project())
        let r = try studio.glitchSubmix(tracks: [0], params: ["chance": 0.9])
        XCTAssertEqual(studio.project.tracks[0].output, r.bus)
        XCTAssertNil(studio.project.tracks[1].output)
        XCTAssertEqual(studio.effects(of: .bus(r.bus)).first?.value("chance"), 0.9)
        let idx = try studio.effectIndex(.bus(r.bus), ref: "glitch")
        try studio.updateEffect(.bus(r.bus), index: idx, params: ["seed": 42])
        XCTAssertEqual(studio.effects(of: .bus(r.bus))[idx].value("seed"), 42)
        studio.removeBus(r.bus)
        XCTAssertNil(studio.project.tracks[0].output)
        XCTAssertTrue(studio.project.busList.isEmpty)
    }
}

final class CountInTests: XCTestCase {
    func testCountInClicksThenStarts() {
        var p = Project()
        p.tempo = 120
        let core = EngineCore(sampleRate: 48000)
        core.handle(.load(CompiledProject(p)))
        core.handle(.countIn(beats: 4, beatsPerBar: 4)) // 2 s at 120 bpm
        let n = 48000
        let l = UnsafeMutablePointer<Float>.allocate(capacity: n), r = UnsafeMutablePointer<Float>.allocate(capacity: n)
        defer { l.deallocate(); r.deallocate() }
        core.render(frames: n, left: l, right: r)
        XCTAssertFalse(core.isPlaying)
        XCTAssertEqual(core.status.countIn, 2, accuracy: 0.01)
        // A click on beat 1 and on beat 2 (0.5 s in), silence between.
        XCTAssertGreaterThan(abs(l[100]), 0.05)
        XCTAssertGreaterThan((24000..<24200).map { abs(l[$0]) }.max()!, 0.05)
        XCTAssertLessThan(abs(l[12000]), 1e-4)
        core.render(frames: n, left: l, right: r)
        XCTAssertTrue(core.isPlaying)
        XCTAssertEqual(core.currentBeat, 0, accuracy: 0.01)
        XCTAssertEqual(core.status.countIn, 0)
        core.render(frames: n, left: l, right: r)
        XCTAssertEqual(core.currentBeat, 2, accuracy: 0.01)
    }

    func testStopCancelsTheCountIn() {
        let core = EngineCore(sampleRate: 48000)
        core.handle(.load(CompiledProject(Project())))
        core.handle(.countIn(beats: 4, beatsPerBar: 4))
        core.handle(.stop)
        let l = UnsafeMutablePointer<Float>.allocate(capacity: 96000), r = UnsafeMutablePointer<Float>.allocate(capacity: 96000)
        defer { l.deallocate(); r.deallocate() }
        core.render(frames: 96000, left: l, right: r)
        XCTAssertFalse(core.isPlaying)
    }
}

@MainActor
final class ClipEditTests: XCTestCase {
    private func studioWithAudio(seconds: Double = 2) -> (Studio, String) {
        let path = "/test/edit-\(UUID().uuidString).wav"
        AudioPool.insert(SampleData(sine(440, seconds: seconds, amp: 0.25), sampleRate: 48000), path: path)
        var p = Project()
        p.tempo = 120
        var t = Track(id: "t1", name: "Audio", colorIndex: 0)
        t.audioInput = AudioInput(channel: 0)
        t.clips = [Clip(id: "c1", name: "take", start: 2, length: 4, audio: AudioRegion(file: path))]
        p.tracks = [t]
        p.nextId = 10
        return (Studio(audio: false, midi: false, project: p), "c1")
    }

    func testClipGainAndFadesPlayBack() throws {
        let (studio, id) = studioWithAudio()
        let loud = try OfflineRenderer.render(studio.project, startBeat: 2, endBeat: 6, tail: 0)
        try studio.setAudioClip(id, gainDb: -12, fadeIn: 0.1, fadeOut: 0.1)
        let quiet = try OfflineRenderer.render(studio.project, startBeat: 2, endBeat: 6, tail: 0)
        XCTAssertEqual(quiet.rmsDb - loud.rmsDb, -12, accuracy: 0.5)
    }

    func testSplitAndTrimKeepAudioInPlace() throws {
        let (studio, id) = studioWithAudio()
        let right = try studio.splitClip(id, at: 3)
        XCTAssertEqual(studio.clip(id)!.length, 1)
        XCTAssertEqual(studio.clip(right)!.start, 3)
        XCTAssertEqual(studio.clip(right)!.audio!.offset, 0.5, accuracy: 1e-9) // 1 beat at 120 bpm
        try studio.trimClip(right, start: 4)
        XCTAssertEqual(studio.clip(right)!.audio!.offset, 1.0, accuracy: 1e-9)
        // Can't extend past the end of the 2 s file (beat 2 + 4 beats).
        try studio.trimClip(right, end: 20)
        XCTAssertEqual(studio.clip(right)!.end, 6, accuracy: 1e-9)
        studio.undo(); studio.undo(); studio.undo()
        XCTAssertEqual(studio.project.tracks[0].clips.count, 1)
    }

    func testRecordTrimAndRepeatToEndOfSong() throws {
        let (studio, id) = studioWithAudio()
        // Something else in the song reaches bar 5 (beat 16).
        studio.mutate { p in
            var t = Track(id: "t2", name: "Keys", colorIndex: 1)
            t.clips = [Clip(id: "c2", name: "keys", start: 0, length: 15, notes: [])]
            p.tracks.append(t)
        }
        // Cut the first beat off the take: it now plays beats 3–6 from 0.5 s into the file.
        try studio.trimClip(id, start: 3)
        XCTAssertEqual(studio.clip(id)!.audio!.offset, 0.5, accuracy: 1e-9)
        XCTAssertEqual(studio.repeatTarget(for: id)!, 16, accuracy: 1e-9)
        let ids = try studio.repeatClip(id, until: 16)
        let copies = ids.map { studio.clip($0)! }
        XCTAssertEqual(copies.map(\.start), [6, 9, 12, 15])
        XCTAssertEqual(copies.last!.end, 16, accuracy: 1e-9) // the last copy is cut to fit
        XCTAssertTrue(copies.allSatisfy { abs($0.audio!.offset - 0.5) < 1e-9 })
        // One undo step takes all the copies away.
        studio.undo()
        XCTAssertEqual(studio.project.tracks[0].clips.count, 1)
        // A number of times; copies replace clips they cover.
        _ = try studio.repeatClip(id, times: 2)
        XCTAssertEqual(studio.project.tracks[0].clips.map(\.start), [3, 6, 9])
        _ = try studio.repeatClip(id, times: 3)
        XCTAssertEqual(studio.project.tracks[0].clips.map(\.start), [3, 6, 9, 12])
    }

    func testSplitMIDIClip() throws {
        var p = Project()
        var t = Track(id: "t1", name: "Keys", colorIndex: 0)
        t.clips = [Clip(id: "c1", name: "c", start: 0, length: 4, notes: [Note(pitch: 60, start: 0, duration: 3), Note(pitch: 62, start: 2.5, duration: 1)])]
        p.tracks = [t]
        p.nextId = 10
        let studio = Studio(audio: false, midi: false, project: p)
        let right = try studio.splitClip("c1", at: 2)
        XCTAssertEqual(studio.clip("c1")!.notes.map(\.duration), [2])
        XCTAssertEqual(studio.clip(right)!.notes.map(\.start), [0.5])
    }

    func testProcessAudioWritesANewFileAndUndoRestores() async throws {
        let (studio, id) = studioWithAudio()
        let original = studio.clip(id)!.audio!.file
        _ = try await studio.processAudio(id, .normalize, params: ["peak_db": -3])
        let edited = studio.clip(id)!.audio!
        XCTAssertNotEqual(edited.file, original)
        XCTAssertTrue(FileManager.default.fileExists(atPath: edited.file))
        let (x, _, _) = try studio.audioClipSamples(id)
        XCTAssertEqual(gainToDb(Double(AudioDSP.peak(x))), -3, accuracy: 0.1)

        _ = try await studio.processAudio(id, .stretch, params: ["ratio": 1.5])
        XCTAssertEqual(studio.clip(id)!.length, 6, accuracy: 0.01)

        _ = try await studio.processAudio(id, .effect, params: ["kind": "glitch", "params": ["chance": 1], "tail": 0])
        studio.undo(); studio.undo(); studio.undo()
        XCTAssertEqual(studio.clip(id)!.audio!.file, original)
        try? FileManager.default.removeItem(atPath: edited.file)
    }

    func testTrimSilenceMovesTheEdges() async throws {
        let path = "/test/pad-\(UUID().uuidString).wav"
        let x = [Float](repeating: 0, count: 24000) + sine(440, seconds: 1) + [Float](repeating: 0, count: 24000)
        AudioPool.insert(SampleData(x, sampleRate: 48000), path: path)
        var p = Project()
        p.tempo = 120
        var t = Track(id: "t1", name: "Audio", colorIndex: 0)
        t.audioInput = AudioInput(channel: 0)
        t.clips = [Clip(id: "c1", name: "take", start: 0, length: 4, audio: AudioRegion(file: path))]
        p.tracks = [t]
        let studio = Studio(audio: false, midi: false, project: p)
        _ = try await studio.processAudio("c1", .trimSilence)
        XCTAssertEqual(studio.clip("c1")!.start, 1, accuracy: 0.02) // 0.5 s = 1 beat
        XCTAssertEqual(studio.clip("c1")!.length, 2, accuracy: 0.03)
    }
}
