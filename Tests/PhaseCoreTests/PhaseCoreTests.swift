import XCTest
@testable import PhaseCore

final class DSPTests: XCTestCase {
    /// Renders one note on a single-track project and returns (peak, rms).
    func renderNote(_ patch: SynthPatch, pitch: Int = 60, seconds: Double = 1.0) -> (Float, Double) {
        var p = Project()
        var t = Track(id: "t1", name: "T", colorIndex: 0, patch: patch)
        t.volumeDb = 0
        t.clips = [Clip(id: "c1", name: "c", start: 0, length: 4, notes: [Note(pitch: pitch, start: 0, duration: 1, velocity: 0.9)])]
        p.tracks = [t]
        p.loopEnabled = false
        let core = EngineCore(sampleRate: 48000)
        core.handle(.load(CompiledProject(p)))
        core.handle(.play)
        let n = Int(48000 * seconds)
        let l = UnsafeMutablePointer<Float>.allocate(capacity: n), r = UnsafeMutablePointer<Float>.allocate(capacity: n)
        defer { l.deallocate(); r.deallocate() }
        core.render(frames: n, left: l, right: r)
        var peak: Float = 0, sum = 0.0
        for i in 0..<n {
            XCTAssertTrue(l[i].isFinite && r[i].isFinite, "non-finite sample")
            peak = max(peak, abs(l[i]), abs(r[i]))
            sum += Double(l[i] * l[i])
        }
        return (peak, sqrt(sum / Double(n)))
    }

    func testEveryEngineMakesSound() {
        // Plugin instruments (.external) are covered by NativePluginTests, and the sampler (silent
        // until it has a sample) by SamplerTests.
        for engine in EngineKind.allCases where engine != .external && engine != .sampler {
            var patch = Presets.all.first { $0.patch.engine == engine }!.patch
            patch.engine = engine
            let pitch = engine == .drums ? 36 : 60
            let (peak, rms) = renderNote(patch, pitch: pitch)
            XCTAssertGreaterThan(rms, 0.001, "\(engine) is silent")
            XCTAssertLessThanOrEqual(peak, 1.0, "\(engine) exceeds full scale")
        }
    }

    func testEveryPresetIsSaneAcrossRange() {
        for preset in Presets.all where preset.patch.engine != .sampler {
            // Instruments are checked across their own written range.
            let pitches = preset.range.map { [$0.lowerBound + 3, ($0.lowerBound + $0.upperBound) / 2, $0.upperBound - 3] } ?? [36, 60, 84]
            for pitch in pitches {
                let (peak, rms) = renderNote(preset.patch, pitch: pitch, seconds: 0.6)
                XCTAssertGreaterThan(rms, 0.0005, "\(preset.name) silent at \(pitch)")
                XCTAssertLessThanOrEqual(peak, 1.0)
            }
        }
    }

    func testAllFiltersAndEffectsStable() {
        for ft in FilterType.allCases {
            var patch = SynthPatch()
            patch.filter.type = ft
            patch.filter.resonance = 0.95
            patch.filter.cutoff = 2000
            let (_, rms) = renderNote(patch)
            XCTAssertGreaterThan(rms, 0.0001, "filter \(ft) silent")
        }
        for kind in EffectKind.allCases {
            var p = Project()
            var t = Track(id: "t1", name: "T", colorIndex: 0)
            t.effects = [EffectSlot(id: "fx1", kind: kind)]
            t.clips = [Clip(id: "c1", name: "c", start: 0, length: 4, notes: [Note(pitch: 48, start: 0, duration: 1)])]
            p.tracks = [t]
            let a = try! OfflineRenderer.render(p, startBeat: 0, endBeat: 4, tail: 1)
            XCTAssertGreaterThan(a.rmsDb, -60, "effect \(kind) silenced output")
            XCTAssertLessThan(a.peakDb, 0.01)
        }
    }

    func testWavetableMipLevels() {
        XCTAssertEqual(WavetableBank.level(forIncrement: 10.0 / 48000), 0)
        XCTAssertEqual(WavetableBank.level(forIncrement: 0.4), 10)
    }
}

final class ModelTests: XCTestCase {
    func testParamPaths() throws {
        let p = try SynthPatch().applying([
            "filter.cutoff": 99999, "analog.osc1.wave": "Square", "fm.ops.2.ratio": 3.5,
            "lfo1": ["rate": 2, "sync": true], "additive.harmonics": [0.5, 0.25], "voice.polyphony": 4.6,
        ])
        XCTAssertEqual(p.filter.cutoff, 20000)
        XCTAssertEqual(p.analog.osc1.wave, .square)
        XCTAssertEqual(p.fm.ops[2].ratio, 3.5)
        XCTAssertEqual(p.lfo1.rate, 2)
        XCTAssertTrue(p.lfo1.sync)
        XCTAssertEqual(p.additive.harmonics[1], 0.25)
        XCTAssertEqual(p.voice.polyphony, 5)
        XCTAssertThrowsError(try SynthPatch().applying(["filter.cutof": 1]))
        XCTAssertThrowsError(try SynthPatch().applying(["filter.type": "moog"]))
    }

    func testMusicTheory() throws {
        XCTAssertEqual(try MusicTheory.parsePitch("C4"), 60)
        XCTAssertEqual(try MusicTheory.parsePitch("F#3"), 54)
        XCTAssertEqual(try MusicTheory.parsePitch("Bb2"), 46)
        XCTAssertEqual(try MusicTheory.parsePitch("kick"), 36)
        XCTAssertEqual(try MusicTheory.chordPitches("Am7", octave: 3), [57, 60, 64, 67])
        XCTAssertEqual(try MusicTheory.chordPitches("C/E", octave: 4), [52, 60, 64, 67])
        XCTAssertEqual(try MusicTheory.chordPitches("F#m7b5"), [66, 69, 72, 76])
        XCTAssertEqual(try MusicTheory.chordPitches("C", inversion: 1), [64, 67, 72])
        let (root, iv) = try MusicTheory.parseScale("C minor")
        XCTAssertEqual(MusicTheory.snap(64, root: root, intervals: iv), 63)
    }

    func testHarmonicSpace() throws {
        let H = HarmonicSpace.self
        let c = try XCTUnwrap(H.chord("C"))
        func d(_ s: String) -> Int { H.neighbor(of: c, H.chord(s)!).distance }
        XCTAssertEqual(d("Cm"), 1)
        XCTAssertEqual(d("Em"), 1)
        XCTAssertEqual(d("Am"), 2)
        XCTAssertEqual(d("Cmaj7"), 1)
        XCTAssertEqual(d("F"), 3)
        XCTAssertEqual(H.identify([60, 64, 67, 71])?.symbol, "Cmaj7")
        XCTAssertEqual(H.identify([60, 64, 67, 69])?.symbol, "C6")
        XCTAssertEqual(H.identify([57, 60, 64, 67])?.symbol, "Am7")

        let near = H.neighbors(of: c, reach: 1, tier: .triads).map(\.chord.symbol)
        XCTAssertEqual(Set(near), ["Cm", "Em", "Csus4", "Caug", "Dbdim"])
        XCTAssertTrue(H.neighbors(of: c, reach: 2, tier: .triads).first { $0.chord.symbol == "Am" }!.relations.contains("R relative"))
        // Every chord in a C-major lens is diatonic.
        let lens = try XCTUnwrap(H.scale("C major"))
        XCTAssertTrue(H.neighbors(of: c, reach: 6, tier: .sevenths, in: lens).allSatisfy { lens.contains($0.chord) })

        let scales = H.scales(containing: c).map(\.name)
        XCTAssertEqual(scales.first, "C major")
        XCTAssertTrue(scales.contains("F lydian") && scales.contains("G mixolydian") && !scales.contains("C minor"))

        // Voice leading moves each voice by the smallest step and stays playable.
        XCTAssertEqual(H.voice(H.chord("Am")!, from: [60, 64, 67]), [60, 64, 69])
        XCTAssertEqual(H.voice(H.chord("G7")!, from: [60, 64, 69]).count, 4)

        var p = Project()
        var t = Track(id: "t1", name: "Keys", colorIndex: 0)
        t.clips = [Clip(id: "c1", name: "", start: 4, length: 4, notes: [57, 60, 64].map { Note(pitch: $0, start: 0, duration: 4) })]
        p.tracks = [t]
        XCTAssertEqual(H.identify(H.pitches(in: p, at: 5))?.symbol, "Am")
        XCTAssertTrue(H.pitches(in: p, at: 1).isEmpty)
    }

    func testFretboardRoles() throws {
        let H = HarmonicSpace.self
        let c = try XCTUnwrap(H.chord("C")), cMajor = try XCTUnwrap(H.scale("C major"))
        XCTAssertEqual(H.role(of: 0, chord: c, scale: cMajor), .root)
        XCTAssertEqual(H.role(of: 4, chord: c, scale: cMajor), .chord)
        XCTAssertEqual(H.role(of: 2, chord: c, scale: cMajor), .scale)
        XCTAssertEqual(H.role(of: 5, chord: c, scale: cMajor), .avoid)   // F over C clashes with E
        XCTAssertEqual(H.role(of: 6, chord: c, scale: cMajor), .outside)
        XCTAssertEqual(H.role(of: 2, chord: c, scale: nil), .outside)

        // A song in C major sitting on Am reads as A minor, not A dorian.
        var w = [Double](repeating: 0, count: 12)
        for p in [0, 2, 4, 5, 7, 9, 11] { w[p] = 1 }
        XCTAssertEqual(H.bestScale(for: H.chord("Am")!, weights: w)?.name, "A minor")
        XCTAssertEqual(H.bestScale(for: c, weights: w)?.name, "C major")
        // With no B or B♭ to go on, A minor beats the rarer A phrygian.
        w = [Double](repeating: 0, count: 12)
        for p in [9, 0, 4, 7, 5] { w[p] = 1 }
        XCTAssertEqual(H.bestScale(for: H.chord("Am7")!, weights: w)?.name, "A minor")

        // The track being written for is left out of the harmony.
        var p = Project()
        var keys = Track(id: "k", name: "Keys", colorIndex: 0), bass = Track(id: "b", name: "Bass", colorIndex: 1)
        keys.clips = [Clip(id: "c1", name: "", start: 0, length: 4, notes: [60, 64, 67].map { Note(pitch: $0, start: 0, duration: 4) })]
        bass.clips = [Clip(id: "c2", name: "", start: 0, length: 4, notes: [Note(pitch: 33, start: 0, duration: 4)])]
        p.tracks = [keys, bass]
        XCTAssertEqual(H.identify(H.pitches(in: p, at: 1))?.symbol, "Am7")
        XCTAssertEqual(H.identify(H.pitches(in: p, at: 1, excluding: "b"))?.symbol, "C")
        XCTAssertEqual(Tuning.suggested(for: bass), Tuning.bass)
    }
}

@MainActor
final class MCPTests: XCTestCase {
    func call(_ d: MCPDispatcher, _ method: String, _ params: [String: Any] = [:], id: Int = 1) async throws -> [String: Any] {
        let msg: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method, "params": params]
        let out = await d.handle(try JSONSerialization.data(withJSONObject: msg))!
        return try JSONSerialization.jsonObject(with: out) as! [String: Any]
    }

    func tool(_ d: MCPDispatcher, _ name: String, _ args: [String: Any]) async throws -> (String, Bool) {
        let r = try await call(d, "tools/call", ["name": name, "arguments": args])
        let res = r["result"] as! [String: Any]
        let text = ((res["content"] as! [[String: Any]])[0]["text"] as! String)
        return (text, res["isError"] as! Bool)
    }

    func json(_ s: String) -> [String: Any] { try! JSONSerialization.jsonObject(with: Data(s.utf8)) as! [String: Any] }

    func testProtocolBasics() async throws {
        let d = MCPDispatcher(studio: Studio(audio: false))
        let i = try await call(d, "initialize", ["protocolVersion": "2025-06-18", "capabilities": [:], "clientInfo": ["name": "test", "version": "1"]])
        XCTAssertEqual((i["result"] as! [String: Any])["protocolVersion"] as? String, "2025-06-18")
        let notif = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "method": "notifications/initialized"])
        let none = await d.handle(notif)
        XCTAssertNil(none)
        let list = try await call(d, "tools/list")
        let tools = (list["result"] as! [String: Any])["tools"] as! [[String: Any]]
        XCTAssertGreaterThan(tools.count, 25)
        for t in tools { XCTAssertNotNil(t["inputSchema"]) }
        let bad = try await call(d, "nope")
        XCTAssertNotNil(bad["error"])
    }

    func testComposeSongEndToEnd() async throws {
        let studio = Studio(audio: false)
        let d = MCPDispatcher(studio: studio)
        _ = try await tool(d, "new_project", ["name": "Test Song", "tempo": 96])
        XCTAssertEqual(studio.project.tracks.count, 0)

        let (dt, e1) = try await tool(d, "add_track", ["preset": "909 Kit", "name": "Drums"])
        XCTAssertFalse(e1, dt)
        let drums = json(dt)["track_id"] as! String
        let (ct, _) = try await tool(d, "add_clip", ["track": drums, "length": 8])
        let clip = json(ct)["id"] as! String
        let (pt, e2) = try await tool(d, "add_drum_pattern", ["clip": clip, "pattern": ["kick": "x...x...x...x...", "snare": "....X.......X...", "hat": "x.x.x.x.x.x.x.x."], "swing": 0.1])
        XCTAssertFalse(e2, pt)
        XCTAssertEqual(studio.clip(clip)!.notes.count, (4 + 2 + 8) * 2)

        let (kt, _) = try await tool(d, "add_track", ["preset": "Warm Pad"])
        let keys = json(kt)["track_id"] as! String
        let (kc, _) = try await tool(d, "add_clip", ["track": keys, "start": 0, "length": 16])
        let kclip = json(kc)["id"] as! String
        let (ch, e3) = try await tool(d, "add_chords", ["clip": kclip, "progression": "Am7 Dm7 G7 Cmaj7", "style": "arp_updown", "bass": true])
        XCTAssertFalse(e3, ch)
        XCTAssertGreaterThan(studio.clip(kclip)!.notes.count, 16)

        let (st, e4) = try await tool(d, "set_synth", ["track": "Warm Pad", "params": ["filter.cutoff": 600, "mod.1.source": "lfo1", "mod.1.destination": "pan", "mod.1.amount": 0.5]])
        XCTAssertFalse(e4, st)
        XCTAssertEqual(studio.project.tracks[1].patch.filter.cutoff, 600)
        let (bad, e5) = try await tool(d, "set_synth", ["track": keys, "params": ["filter.wobble": 1]])
        XCTAssertTrue(e5)
        XCTAssertTrue(bad.contains("Unknown synth parameter"))

        _ = try await tool(d, "add_effect", ["target": "master", "kind": "reverb", "params": ["mix": 0.2]])
        _ = try await tool(d, "add_effect", ["target": keys, "kind": "delay"])
        let (ue, e6) = try await tool(d, "update_effect", ["target": keys, "effect": "delay", "params": ["feedback": 0.6], "enabled": false])
        XCTAssertFalse(e6, ue)

        let (tn, e7) = try await tool(d, "transform_notes", ["clip": kclip, "transpose": 2, "scale": "D dorian", "humanize": 0.3])
        XCTAssertFalse(e7, tn)
        let (dup, _) = try await tool(d, "duplicate_clip", ["clip": clip, "times": 3])
        XCTAssertEqual((json(dup)["clip_ids"] as! [String]).count, 3)

        _ = try await tool(d, "add_notes", ["clip": kclip, "notes": [["pitch": "E5", "start": 15, "duration": 2]]])
        XCTAssertEqual(studio.clip(kclip)!.length, 20) // grew to whole bars

        let (an, e8) = try await tool(d, "analyze_mix", [:])
        XCTAssertFalse(e8, an)
        let analysis = json(an)
        XCTAssertGreaterThan(analysis["rms_dbfs"] as! Double, -40)
        XCTAssertLessThanOrEqual(analysis["peak_dbfs"] as! Double, 0)

        let path = FileManager.default.temporaryDirectory.appendingPathComponent("phase-test.wav").path
        let (ex, e9) = try await tool(d, "export_audio", ["path": path, "end_beat": 8, "tail_seconds": 1])
        XCTAssertFalse(e9, ex)
        let size = try FileManager.default.attributesOfItem(atPath: path)[.size] as! Int
        XCTAssertGreaterThan(size, 48000 * 6 * 5) // >5 s of 24-bit stereo

        let (h, _) = try await tool(d, "history", ["action": "undo", "steps": 2])
        XCTAssertTrue(json(h)["can_redo"] as! Bool)

        let proj = FileManager.default.temporaryDirectory.appendingPathComponent("phase-test.phase.json").path
        _ = try await tool(d, "save_project", ["path": proj])
        _ = try await tool(d, "new_project", [:])
        _ = try await tool(d, "open_project", ["path": proj])
        XCTAssertEqual(studio.project.tracks.count, 2)

        let (desc, _) = try await tool(d, "describe_synth", ["engine": "fm"])
        XCTAssertTrue(desc.contains("fm.ops.3.ratio"))
        XCTAssertFalse(desc.contains("analog.osc1.wave"))
    }
}

final class PerformanceTests: XCTestCase {
    func testDemoRendersFasterThanRealtime() throws {
        let p = Studio.demoProject()
        let t0 = Date()
        let a = try OfflineRenderer.render(p, startBeat: 0, endBeat: 64, tail: 0)
        let elapsed = Date().timeIntervalSince(t0)
        print(String(format: "demo: %.1fs audio in %.2fs (%.0fx realtime) peak %.1f rms %.1f lim %.1f bands L%.1f M%.1f H%.1f",
                     a.seconds, elapsed, a.seconds / elapsed, a.peakDb, a.rmsDb, a.maxLimiterReductionDb, a.lowRmsDb, a.midRmsDb, a.highRmsDb))
        for t in a.tracks { print("  \(t.id) peak \(String(format: "%.1f", t.peakDb)) rms \(String(format: "%.1f", t.rmsDb))") }
        XCTAssertGreaterThan(a.seconds / elapsed, 5)
    }
}

import CoreMIDI

/// Collects MIDI 1.0 UMP words arriving at a virtual destination.
final class MIDISink {
    var client = MIDIClientRef()
    var dest = MIDIEndpointRef()
    private let lock = NSLock()
    private var _words: [UInt32] = []
    var words: [UInt32] { lock.lock(); defer { lock.unlock() }; return _words }

    init(name: String) {
        MIDIClientCreateWithBlock("PhaseTest" as CFString, &client, nil)
        MIDIDestinationCreateWithProtocol(client, name as CFString, ._1_0, &dest) { [weak self] list, _ in
            guard let self else { return }
            for packet in list.unsafeSequence() {
                let n = Int(packet.pointee.wordCount)
                withUnsafeBytes(of: packet.pointee.words) { raw in
                    let w = raw.bindMemory(to: UInt32.self)
                    self.lock.lock(); self._words += (0..<n).map { w[$0] }; self.lock.unlock()
                }
            }
        }
    }
    deinit { MIDIEndpointDispose(dest); MIDIClientDispose(client) }
}

@MainActor
final class MIDITests: XCTestCase {
    func testTrackRoutesNotesToMIDIDevice() async throws {
        let sink = MIDISink(name: "Phase Test Sink")
        let studio = Studio(audio: false, midi: true, project: Project())
        guard let hub = studio.midiHub else { throw XCTSkip("CoreMIDI unavailable") }
        XCTAssertNotNil(hub.resolve("Phase Test Sink"), "virtual destination not visible: \(hub.destinations().map(\.name))")

        let d = MCPDispatcher(studio: studio)
        let t = try studio.addTrack(preset: "Init Saw")
        _ = studio.addClip(track: 0, start: 0, length: 4, notes: [Note(pitch: 64, start: 0, duration: 0.5, velocity: 1)])
        let r = await d.tools.call("set_midi_output", ["track": t, "device": "test sink", "channel": 3])
        XCTAssertEqual(r["isError"] as? Bool, false, "\(r)")
        XCTAssertEqual(studio.project.tracks[0].midiOut, MIDIRoute(device: "Phase Test Sink", channel: 3, playInternal: false))

        // Drive the engine like the audio thread would: load, play 1 s.
        let core = studio.core
        core.render(frames: 32, left: UnsafeMutablePointer<Float>.allocate(capacity: 32), right: UnsafeMutablePointer<Float>.allocate(capacity: 32)) // drain queued commands (MIDI attach)
        core.handle(.load(CompiledProject(studio.project, midi: hub)))
        core.handle(.play)
        let n = 48000
        let l = UnsafeMutablePointer<Float>.allocate(capacity: n), rr = UnsafeMutablePointer<Float>.allocate(capacity: n)
        defer { l.deallocate(); rr.deallocate() }
        core.render(frames: n, left: l, right: rr)
        // Internal synth is off for this track.
        XCTAssertEqual((0..<n).map { abs(l[$0]) }.max() ?? 1, 0, accuracy: 1e-6)
        try await Task.sleep(for: .milliseconds(300))

        let msgs = sink.words.filter { $0 >> 28 == 0x2 }.map { ($0 >> 16) & 0xFF }
        XCTAssertTrue(sink.words.contains(0x2092_4000 | 0x7F), "missing note-on ch3 E4 vel127: \(sink.words.map { String($0, radix: 16) })")
        XCTAssertTrue(msgs.contains(0x82), "missing note-off on ch3")

        // Mute silences MIDI too; unmute_all restores it.
        studio.updateTrack(0) { $0.mute = true }
        XCTAssertTrue(studio.anyMutedOrSoloed)
        _ = await d.tools.call("unmute_all", [:])
        XCTAssertFalse(studio.anyMutedOrSoloed)

        let off = await d.tools.call("set_midi_output", ["track": t, "device": "none"])
        XCTAssertEqual(off["isError"] as? Bool, false)
        XCTAssertNil(studio.project.tracks[0].midiOut)
    }

    func testOldProjectFilesStillLoad() throws {
        var obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(Studio.demoProject())) as! [String: Any]
        var tracks = obj["tracks"] as! [[String: Any]]
        for i in tracks.indices { tracks[i].removeValue(forKey: "midiOut") }
        obj["tracks"] = tracks
        let p = try JSONDecoder().decode(Project.self, from: JSONSerialization.data(withJSONObject: obj))
        XCTAssertNil(p.tracks[0].midiOut)
    }
}

final class RecordingTests: XCTestCase {
    /// An impulse recorded into an audio clip at beat 1 plays exactly 0.5 s in at 120 bpm.
    func testAudioClipPlaysOnTheBeat() {
        var samples = [Float](repeating: 0, count: 48000)
        samples[100] = 1 // 100 samples into the file
        AudioPool.insert(SampleData(samples, sampleRate: 48000), path: "/test/impulse.wav")
        var p = Project()
        var t = Track(id: "t1", name: "Audio", colorIndex: 0)
        t.audioInput = AudioInput(channel: 0)
        t.volumeDb = 0
        t.clips = [Clip(id: "c1", name: "take", start: 1, length: 2, audio: AudioRegion(file: "/test/impulse.wav"))]
        t.clips[0].notes = [Note(pitch: 60, start: 0, duration: 1)] // ignored on audio tracks
        p.tracks = [t]
        p.loopEnabled = false
        let core = EngineCore(sampleRate: 48000)
        core.handle(.load(CompiledProject(p)))
        core.handle(.play)
        let n = 48000
        let l = UnsafeMutablePointer<Float>.allocate(capacity: n), r = UnsafeMutablePointer<Float>.allocate(capacity: n)
        defer { l.deallocate(); r.deallocate() }
        core.render(frames: n, left: l, right: r)
        var peakAt = -1
        var peak: Float = 0
        for i in 0..<n where abs(l[i]) > peak { peak = abs(l[i]); peakAt = i }
        XCTAssertEqual(peakAt, 24000 + 100)
        XCTAssertGreaterThan(peak, 0.5)
        var rest: Float = 0
        for i in 0..<n where i != peakAt { rest = max(rest, abs(l[i])) }
        XCTAssertLessThan(rest, 1e-6, "the synth must not play notes on an audio track")
    }

    func testAnchorMapsHostTimeToBeats() {
        let a = TimeAnchor(hostTime: 1_000_000, beat: 8, tempo: 120)
        let oneSecond = UInt64(TimeAnchor.ticksPerSecond)
        XCTAssertEqual(a.beat(at: 1_000_000 + oneSecond), 10, accuracy: 1e-6)
        XCTAssertEqual(a.beat(at: 1_000_000), 8, accuracy: 1e-9)
    }

    /// A take is placed at the beat that was sounding when its first sample came in (latency
    /// removed), trimmed to the take start, and replaces the audio it covers.
    @MainActor
    func testTakePlacementCarvesOldAudio() {
        let studio = Studio(audio: false, midi: false, project: Project())
        let id = studio.addAudioTrack(channel: 2)
        let ti = studio.project.trackIndex(id: id)!
        let old = SampleData([Float](repeating: 0.1, count: 48000 * 8), sampleRate: 48000)
        AudioPool.insert(old, path: "/test/old.wav")
        studio.mutate { p in
            p.tracks[ti].clips = [Clip(id: "c90", name: "old", start: 0, length: 16, audio: AudioRegion(file: "/test/old.wav"))]
        }
        let tps = TimeAnchor.ticksPerSecond
        let anchor = TimeAnchor(hostTime: UInt64(10 * tps), beat: 4, tempo: 120)
        // First sample stamped 0.25 s after the anchor, with 0.05 s input latency: it sounded at beat 4.4.
        let take = TakeChannel(channel: 2, url: URL(fileURLWithPath: "/test/new.wav"),
                               data: SampleData([Float](repeating: 0.5, count: 48000 * 2), sampleRate: 48000),
                               firstHostTime: UInt64(10.25 * tps))
        studio.mutate { p in
            studio.recorderPlaceAudio(&p, track: ti, take: take, anchor: anchor, latency: 0.05, spb: 0.5, name: "Take 1")
        }
        let clips = studio.project.tracks[ti].clips
        XCTAssertEqual(clips.count, 3)
        XCTAssertEqual(clips[0].name, "old")
        XCTAssertEqual(clips[0].start, 0)
        XCTAssertEqual(clips[0].length, 4.4, accuracy: 1e-6)
        XCTAssertEqual(clips[1].name, "Take 1")
        XCTAssertEqual(clips[1].start, 4.4, accuracy: 1e-6)
        XCTAssertEqual(clips[1].length, 4, accuracy: 1e-6) // 2 s at 120 bpm
        XCTAssertEqual(clips[2].start, 8.4, accuracy: 1e-6)
        XCTAssertEqual(clips[2].end, 16, accuracy: 1e-6)
        XCTAssertEqual(clips[2].audio!.offset, 4.2, accuracy: 1e-6) // 8.4 beats into the old file
        XCTAssertEqual(clips[0].id, "c90")
        XCTAssertNotEqual(clips[2].id, "c90")

        // A take whose first sample predates the transport start is trimmed to the anchor.
        let early = TakeChannel(channel: 2, url: URL(fileURLWithPath: "/test/early.wav"),
                                data: SampleData([Float](repeating: 0.5, count: 48000), sampleRate: 48000),
                                firstHostTime: UInt64(9.9 * tps))
        studio.mutate { p in
            studio.recorderPlaceAudio(&p, track: ti, take: early, anchor: anchor, latency: 0, spb: 0.5, name: "Take 2")
        }
        let t2 = studio.project.tracks[ti].clips.first { $0.name == "Take 2" }!
        XCTAssertEqual(t2.start, 4, accuracy: 1e-6)
        XCTAssertEqual(t2.audio!.offset, 0.1, accuracy: 1e-6)
        XCTAssertEqual(t2.length, 1.8, accuracy: 1e-6)
    }

    /// A take recorded while looping is folded onto the loop pass by pass: the last pass ends up
    /// on top, and where a partial last pass stopped, the pass before it shows through.
    @MainActor
    func testLoopTakeFoldsPassesOntoLoop() {
        let studio = Studio(audio: false, midi: false, project: Project())
        let id = studio.addAudioTrack(channel: 0)
        let ti = studio.project.trackIndex(id: id)!
        let tps = TimeAnchor.ticksPerSecond
        let anchor = TimeAnchor(hostTime: UInt64(10 * tps), beat: 0, tempo: 120)
        // 10 s at 120 bpm = 20 beats over an 8-beat loop: passes 0–8, 8–16 and a partial 16–20.
        let take = TakeChannel(channel: 0, url: URL(fileURLWithPath: "/test/loop.wav"),
                               data: SampleData([Float](repeating: 0.3, count: 48000 * 10), sampleRate: 48000),
                               firstHostTime: UInt64(10 * tps))
        var passes = 0
        studio.mutate { p in
            passes = studio.recorderPlaceAudio(&p, track: ti, take: take, anchor: anchor, latency: 0, spb: 0.5, loop: (0, 8), name: "Take 1")
        }
        XCTAssertEqual(passes, 3)
        let clips = studio.project.tracks[ti].clips
        XCTAssertEqual(clips.count, 2)
        XCTAssertEqual(clips[0].start, 0, accuracy: 1e-6)
        XCTAssertEqual(clips[0].length, 4, accuracy: 1e-6)
        XCTAssertEqual(clips[0].audio!.offset, 8, accuracy: 1e-6)   // third pass, from 8 s
        XCTAssertEqual(clips[1].start, 4, accuracy: 1e-6)
        XCTAssertEqual(clips[1].end, 8, accuracy: 1e-6)
        XCTAssertEqual(clips[1].audio!.offset, 6, accuracy: 1e-6)   // second pass, 2 s in
        XCTAssertTrue(clips.allSatisfy { $0.end <= 8 + 1e-6 })
    }

    /// Calibration finds each test note's onset relative to where the timeline put it.
    func testCalibrationMeasuresDelay() {
        let sr = 48000.0, tps = TimeAnchor.ticksPerSecond
        var x = [Float](repeating: 0, count: Int(sr * 3))
        var rng = SystemRandomNumberGenerator()
        for i in x.indices { x[i] = Float.random(in: -0.001...0.001, using: &rng) } // room noise
        let first = UInt64(100 * tps), latency = 0.01
        var pings: [UInt64] = []
        for k in 0..<4 {
            let ping = first + UInt64((0.5 + Double(k) * 0.6) * tps)
            pings.append(ping)
            // Sound arrives 7 ms late (beyond the reported latency), as a decaying burst.
            let onset = Int(((Double(ping) - Double(first)) / tps + latency + 0.007) * sr)
            for j in 0..<2000 { x[onset + j] += Float(sin(Double(j) * 0.3) * exp(-Double(j) / 400) * 0.5) }
        }
        let d = Recorder.measureDelays(SampleData(x, sampleRate: sr), firstHostTime: first, inputLatency: latency, pings: pings)
        XCTAssertEqual(d.count, 4)
        for v in d { XCTAssertEqual(v * 1000, 7, accuracy: 0.2) }
        // Nothing but noise: no measurements.
        let quiet = Recorder.measureDelays(SampleData([Float](repeating: 0.0005, count: Int(sr * 3)), sampleRate: sr),
                                           firstHostTime: first, inputLatency: latency, pings: pings)
        XCTAssertTrue(quiet.isEmpty)
    }
}

final class KeyTests: XCTestCase {
    private func track(_ pitches: [Int]) -> Track {
        var t = Track(id: "t1", name: "Lead", colorIndex: 0)
        let notes = pitches.enumerated().map { Note(pitch: $0.element, start: Double($0.offset), duration: 1) }
        t.clips = [Clip(id: "c1", name: "", start: 0, length: Double(pitches.count), notes: notes)]
        return t
    }

    func testRelativeMinorIsReadFromTheTonic() {
        // A natural minor line that starts, ends and sits lowest on A.
        let t = track([57, 60, 64, 62, 60, 59, 57, 64, 65, 64, 62, 60, 59, 57])
        XCTAssertEqual(HarmonicSpace.keys(of: t).first?.scale.name, "A minor")
        XCTAssertEqual(HarmonicSpace.keys(of: t).first?.fit, 1)
    }

    func testMajorAndOutsideNotes() {
        let t = track([60, 62, 64, 65, 67, 69, 71, 72, 67, 64, 60])
        XCTAssertEqual(HarmonicSpace.keys(of: t).first?.scale.name, "C major")
        // A G# in an A minor line points to harmonic minor.
        let h = track([57, 59, 60, 62, 64, 65, 68, 69, 64, 68, 57])
        XCTAssertEqual(HarmonicSpace.keys(of: h).first?.scale.name, "A harmonic minor")
    }

    func testChordOfTrackAndNumerals() {
        var t = track([])
        t.clips = [Clip(id: "c1", name: "", start: 0, length: 4, notes: [57, 60, 64].map { Note(pitch: $0, start: 0, duration: 4) })]
        let am = HarmonicSpace.chord(of: t, at: 1)
        XCTAssertEqual(am?.symbol, "Am")
        let c = HarmonicSpace.scale("C major")!
        XCTAssertEqual(HarmonicSpace.numeral(of: am!, in: c), "vi")
        XCTAssertEqual(HarmonicSpace.numeral(of: HarmonicSpace.chord("G7")!, in: c), "V7")
        XCTAssertEqual(HarmonicSpace.tonic(of: HarmonicSpace.scale("D dorian")!)?.symbol, "Dm")
    }
}

final class ChartTests: XCTestCase {
    func testChartMarksAndLoop() {
        let chart = HarmonyChart(marks: [.init(beat: 4, chord: "F"), .init(beat: 0, chord: "Am", scale: "A minor")], loop: 8)
        XCTAssertNil(HarmonyChart(marks: [.init(beat: 2, chord: "C")]).mark(at: 1))
        XCTAssertEqual(chart.mark(at: 0)?.chord, "Am")
        XCTAssertEqual(chart.mark(at: 5)?.chord, "F")
        XCTAssertEqual(chart.mark(at: 9)?.chord, "Am")   // looped
        XCTAssertEqual(chart.mark(at: 13)?.chord, "F")
    }

    func testTuningNames() {
        XCTAssertEqual(Tuning.named("guitar"), Tuning.guitar)
        XCTAssertEqual(Tuning.named("bass"), Tuning.bass)
        XCTAssertEqual(Tuning.named("Drop D")?.name, "Guitar · drop D")
        XCTAssertEqual(Tuning.named("5-string bass")?.name, "Bass · 5-string")
        XCTAssertEqual(Tuning.named("Bass · 4-string"), Tuning.bass)
        XCTAssertNil(Tuning.named("banjo"))
    }
}

final class MasteringTests: XCTestCase {
    func testSineLoudness() {
        // A 1 kHz sine at -20 dBFS in both channels is -20 LUFS (BS.1770 is calibrated on it).
        let sr = 48000.0, n = Int(sr * 5)
        let l = (0..<n).map { Float(0.1 * sin(2 * Double.pi * 1000 * Double($0) / sr)) }
        let m = LoudnessMeter(sampleRate: sr)
        l.withUnsafeBufferPointer { p in m.process(p.baseAddress!, p.baseAddress!, n) }
        XCTAssertEqual(m.integrated, -20, accuracy: 0.1)
        XCTAssertEqual(m.shortTerm, -20, accuracy: 0.1)
        XCTAssertEqual(m.truePeakDb, -20, accuracy: 0.2)
    }

    func testLimiterHoldsCeiling() {
        let sr = 48000.0
        let fx = LimiterFX(sr: sr)
        fx.update(EffectSlot(id: "l", kind: .limiter, params: ["gain": 12, "ceiling": -1, "release": 100]), ctx: RenderContext(sampleRate: sr, tempo: 120))
        let ceiling = Float(dbToGain(-1)) + 1e-5
        var maxOut: Float = 0
        let l = UnsafeMutablePointer<Float>.allocate(capacity: kBlock), r = UnsafeMutablePointer<Float>.allocate(capacity: kBlock)
        defer { l.deallocate(); r.deallocate() }
        var k = 0
        for _ in 0..<(48000 / kBlock) {
            for i in 0..<kBlock {
                // Drum-like bursts over a quiet bed.
                let burst = k % 6000 < 200 ? 0.9 : 0.05
                l[i] = Float(burst * sin(Double(k) * 0.07)); r[i] = l[i] * 0.8
                k += 1
            }
            fx.process(l, r, kBlock)
            for i in 0..<kBlock { maxOut = max(maxOut, abs(l[i]), abs(r[i])) }
        }
        XCTAssertLessThanOrEqual(maxOut, ceiling)
        XCTAssertGreaterThan(maxOut, Float(dbToGain(-2))) // it did get loud
    }

    @MainActor
    func testMatchLoudness() async throws {
        let studio = Studio(audio: false, midi: false, project: Project())
        _ = try studio.addTrack(preset: "Acid Bass")
        studio.addClip(track: 0, start: 0, length: 8, notes: (0..<16).map { Note(pitch: 36 + ($0 % 4) * 3, start: Double($0) * 0.5, duration: 0.4, velocity: 0.9) })
        studio.setLoop(enabled: false)
        studio.addMasteringChain()
        XCTAssertEqual(studio.project.masterEffects.map(\.kind), [.parametric, .glue, .multiband, .width, .limiter])
        let r = try await studio.matchLoudness(-12)
        XCTAssertEqual(r.after.integratedLufs, -12, accuracy: 0.6)
        XCTAssertLessThan(r.after.peakDb, -0.9)
        let quiet = try await studio.matchLoudness(-30) // below the mix: master volume comes down
        XCTAssertEqual(quiet.after.integratedLufs, -30, accuracy: 0.6)
        XCTAssertLessThan(studio.project.masterVolumeDb, 0)
    }
}

final class ProductionEffectTests: XCTestCase {
    let sr = 48000.0

    /// Runs `kind` with `params` over a stereo signal in engine-sized blocks.
    func run(_ kind: EffectKind, _ params: [String: Double], _ sig: (Int) -> (Float, Float), seconds: Double = 1) -> (l: [Float], r: [Float]) {
        let fx = makeEffect(kind, sr: sr)
        var p = EffectCatalog.defaults(kind)
        for (k, v) in params { p[k] = v }
        fx.update(EffectSlot(id: "x", kind: kind, params: p), ctx: RenderContext(sampleRate: sr, tempo: 120))
        let n = Int(sr * seconds)
        var l = [Float](repeating: 0, count: n), r = l
        for i in 0..<n { (l[i], r[i]) = sig(i) }
        l.withUnsafeMutableBufferPointer { lp in
            r.withUnsafeMutableBufferPointer { rp in
                var i = 0
                while i < n {
                    let m = min(kBlock, n - i)
                    fx.process(lp.baseAddress! + i, rp.baseAddress! + i, m)
                    i += m
                }
            }
        }
        return (l, r)
    }

    func rmsDb(_ x: [Float], from: Int = 4800) -> Double {
        let s = x[from...].reduce(0.0) { $0 + Double($1) * Double($1) }
        return gainToDb(sqrt(s / Double(x.count - from)))
    }

    func sine(_ hz: Double, _ amp: Double) -> (Int) -> (Float, Float) {
        { i in let v = Float(amp * sin(2 * .pi * hz * Double(i) / 48000)); return (v, v) }
    }

    func noise(_ amp: Double) -> (Int) -> (Float, Float) {
        var rng = Rand(seed: 7)
        return { _ in (Float(rng.next() * amp), Float(rng.next() * amp)) }
    }

    func testEveryNewEffectIsFiniteAndAudible() {
        for kind in [EffectKind.parametric, .multiband, .glue, .deesser, .tape, .exciter, .transient, .gate, .clipper, .utility] {
            let out = run(kind, [:], noise(0.3))
            XCTAssertTrue(out.l.allSatisfy(\.isFinite) && out.r.allSatisfy(\.isFinite), "\(kind) produced NaN/inf")
            XCTAssertGreaterThan(rmsDb(out.l), -40, "\(kind) went silent")
        }
    }

    func testNeutralSettingsLeaveLevelAlone() {
        let input = rmsDb(run(.utility, [:], noise(0.3)).l)
        let cases: [(EffectKind, [String: Double])] = [
            (.parametric, [:]), (.multiband, ["lowThresh": 0, "midThresh": 0, "highThresh": 0, "ratio": 1]),
            (.deesser, ["range": 0]), (.transient, [:]), (.exciter, ["amount": 0]), (.glue, ["threshold": 0, "ratio": 1]),
        ]
        for (kind, params) in cases {
            XCTAssertEqual(rmsDb(run(kind, params, noise(0.3)).l), input, accuracy: 0.3, "\(kind) changed the level")
        }
    }

    func testParametricCutsAndBells() {
        XCTAssertLessThan(rmsDb(run(.parametric, ["lowCut": 120], sine(30, 0.5)).l), gainToDb(0.5 / sqrt(2)) - 30)
        XCTAssertEqual(rmsDb(run(.parametric, ["bell1Freq": 1000, "bell1Gain": 6], sine(1000, 0.1)).l), gainToDb(0.1 / sqrt(2)) + 6, accuracy: 0.2)
        // Side-only EQ leaves a mono signal alone.
        XCTAssertEqual(rmsDb(run(.parametric, ["mode": 2, "highGain": 12], sine(10000, 0.1)).l), gainToDb(0.1 / sqrt(2)), accuracy: 0.05)
    }

    func testCompressorsReduceLoudSignals() {
        let dry = gainToDb(0.7 / sqrt(2))
        XCTAssertLessThan(rmsDb(run(.glue, ["threshold": -20, "ratio": 4], sine(200, 0.7)).l), dry - 6)
        XCTAssertLessThan(rmsDb(run(.multiband, ["midThresh": -30, "ratio": 4], sine(1000, 0.7)).l), dry - 6)
        // Multiband only touches the band that's over: a 1 kHz tone ignores the low band's threshold.
        XCTAssertEqual(rmsDb(run(.multiband, ["lowThresh": -40, "midThresh": 0, "ratio": 4], sine(1000, 0.3)).l), gainToDb(0.3 / sqrt(2)), accuracy: 0.5)
        XCTAssertLessThan(rmsDb(run(.deesser, ["threshold": -30, "range": 12], sine(8000, 0.5)).l), gainToDb(0.5 / sqrt(2)) - 6)
    }

    func testClipperAndGate() {
        let out = run(.clipper, ["gain": 12, "ceiling": -1, "softness": 0.3], sine(100, 0.8))
        let peak = out.l.map { abs($0) }.max()!
        XCTAssertLessThan(Double(peak), dbToGain(-1) * 1.1)
        XCTAssertGreaterThan(Double(peak), dbToGain(-1) * 0.9)
        // Quiet noise under the threshold is turned down by the range.
        let gated = run(.gate, ["threshold": -20, "range": 30], noise(0.01), seconds: 2).l
        XCTAssertEqual(rmsDb(gated, from: 48000), rmsDb(run(.utility, [:], noise(0.01)).l) - 30, accuracy: 1)
    }

    func testUtilityPolarityAndMono() {
        let flipped = run(.utility, ["invert": 1], sine(440, 0.5))
        XCTAssertEqual(flipped.l[100], -flipped.r[100], accuracy: 1e-6)
        let mono = run(.utility, ["invert": 1, "mono": 1], sine(440, 0.5))
        XCTAssertLessThan(rmsDb(mono.l), -100)
    }

    func testDitherQuantizesTo16Bit() {
        var d = Dither(bits: 16)
        var x = (0..<48000).map { Float(0.25 * sin(Double($0) * 0.01)) }
        x.withUnsafeMutableBufferPointer { d.process($0.baseAddress!, $0.count, channel: 0) }
        for v in x.prefix(2000) { XCTAssertEqual(Double(v) * 32768, (Double(v) * 32768).rounded(), accuracy: 1e-6) }
        let err = zip(x, (0..<48000).map { 0.25 * sin(Double($0) * 0.01) }).map { Double($0) - $1 }
        XCTAssertLessThan(gainToDb(sqrt(err.reduce(0) { $0 + $1 * $1 } / 48000)), -70)
    }
}

final class ScorePresetTests: XCTestCase {
    /// Every instrument preset with a range plays at a usable level across its range, without NaNs.
    @MainActor
    func testRangedPresetsSpeakAcrossTheirRange() throws {
        var report: [String] = []
        for pr in Presets.all where pr.range != nil {
            let r = pr.range!
            let studio = Studio(audio: false, midi: false, project: Project())
            _ = try studio.addTrack(preset: pr.name)
            let pitches = [r.lowerBound + 3, (r.lowerBound + r.upperBound) / 2, r.upperBound - 3]
            let notes = pitches.enumerated().map { Note(pitch: $1, start: Double($0) * 2, duration: 1.5, velocity: 0.8) }
            studio.addClip(track: 0, start: 0, length: 8, notes: notes)
            studio.setLoop(enabled: false)
            let a = try OfflineRenderer.render(studio.project, startBeat: 0, endBeat: 6, tail: 1, sampleRate: 44100)
            report.append(String(format: "%@ peak %.1f rms %.1f", pr.name, a.peakDb, a.rmsDb))
            XCTAssertTrue(a.peakDb.isFinite && a.rmsDb.isFinite, pr.name)
            XCTAssertGreaterThan(a.peakDb, -30, "\(pr.name) is too quiet")
            XCTAssertLessThan(a.peakDb, 1, "\(pr.name) clips")
        }
        print(report.joined(separator: "\n"))
    }

    func testOldModalPatchesStillDecode() throws {
        let json = #"{"material":"bell","decay":2,"damping":0.3,"hardness":0.7}"#
        let m = try JSONDecoder().decode(ModalParams.self, from: Data(json.utf8))
        XCTAssertEqual(m.material, .bell)
        XCTAssertEqual(m.excitation, .strike)
        XCTAssertEqual(m.rattle, 0)
    }
}

final class CompositionTests: XCTestCase {
    let motif = [Note(pitch: 60, start: 0, duration: 1), Note(pitch: 63, start: 1, duration: 1),
                 Note(pitch: 62, start: 2, duration: 0.5), Note(pitch: 67, start: 2.5, duration: 1.5)]

    func dev(_ ops: String, scale: String? = nil) throws -> [Note] {
        Motif.develop(motif, try Motif.Op.parse(ops), space: Motif.Space(scale: try scale.map(MusicTheory.parseScale)))
    }

    func testChromaticOperations() throws {
        XCTAssertEqual(try dev("transpose:5").map(\.pitch), [65, 68, 67, 72])
        XCTAssertEqual(try dev("invert").map(\.pitch), [60, 57, 58, 53])
        XCTAssertEqual(try dev("retrograde").map(\.pitch), [67, 62, 63, 60])
        XCTAssertEqual(try dev("retrograde").map(\.start), [0, 1.5, 2, 3])
        XCTAssertEqual(try dev("augment").map(\.start), [0, 2, 4, 5])
        XCTAssertEqual(try dev("fragment:2+sequence:3:-2").map(\.pitch), [60, 63, 58, 61, 56, 59])
        XCTAssertEqual(try dev("fragment:2+sequence:3:-2").map(\.start), [0, 1, 2, 3, 4, 5])
    }

    func testDiatonicOperationsStayInKey() throws {
        let cMinor = Set([0, 2, 3, 5, 7, 8, 10])
        for ops in ["transpose:1", "transpose:-3", "invert", "sequence:4:1", "retrograde_inversion+octave:-1"] {
            for n in try dev(ops, scale: "C minor") { XCTAssertTrue(cMinor.contains(n.pitch % 12), "\(ops) left the key: \(n.pitch)") }
        }
        // Up one step in C minor: C→D, Eb→F, D→Eb, G→Ab.
        XCTAssertEqual(try dev("transpose:1", scale: "C minor").map(\.pitch), [62, 65, 63, 68])
        XCTAssertThrowsError(try Motif.Op.parse("explode"))
    }

    func testPulseAccentsCrescendoAndProcess() {
        var s = Pulse.Spec(figure: [[48], [51]])
        s.length = 4; s.rate = 0.5; s.accents = "3+3+2"; s.velocity = (0.4, 0.8)
        let n = Pulse.generate(s)
        XCTAssertEqual(n.count, 8)
        XCTAssertEqual(n.map(\.pitch), [48, 51, 48, 51, 48, 51, 48, 51])
        XCTAssertGreaterThan(n[0].velocity, n[1].velocity) // accent on group starts
        XCTAssertGreaterThan(n[7].velocity, n[1].velocity) // crescendo
        XCTAssertEqual(n[0].duration, 0.25, accuracy: 1e-9)

        XCTAssertEqual(Pulse.stepOrder(3, .additive, repeats: 1), [0, 0, 1, 0, 1, 2])
        XCTAssertEqual(Pulse.stepOrder(3, .subtractive, repeats: 1), [0, 1, 2, 0, 1, 0])

        var acc = Pulse.Spec(figure: [[60]])
        acc.length = 8; acc.rate = 1; acc.rateEnd = 0.25
        let a = Pulse.generate(acc)
        XCTAssertGreaterThan(a.count, 8) // the pulse tightens
        XCTAssertGreaterThan(a[1].start - a[0].start, a[a.count - 1].start - a[a.count - 2].start)
    }

    @MainActor
    func testEnsembleAndPianoRollDevelopment() throws {
        let studio = Studio(audio: false, midi: false, project: Project())
        let ids = try studio.addEnsemble("industrial_chamber")
        XCTAssertEqual(ids.count, Ensembles.named("industrial_chamber")!.parts.count)
        XCTAssertTrue(studio.project.tracks.allSatisfy { $0.effects.contains { $0.kind == .reverb } })
        for e in Ensembles.all { for p in e.parts { XCTAssertNotNil(Presets.named(p.preset), "\(e.id): missing preset \(p.preset)") } }

        studio.updateTrack(0) { $0.key = "C minor" }
        let cid = studio.addClip(track: 0, start: 0, length: 4, notes: motif)
        try studio.appendVariation(clip: cid, "transpose:1")
        let c = studio.clip(cid)!
        XCTAssertEqual(c.notes.count, 8)
        XCTAssertEqual(c.notes.filter { $0.start >= 4 }.map(\.pitch).sorted(), [62, 63, 65, 68])
        try studio.pulseClip(cid, rate: 0.5)
        XCTAssertEqual(Set(studio.clip(cid)!.notes.map(\.start)).count, Int(studio.clip(cid)!.length / 0.5))
        try studio.rampDynamics(clip: cid, from: 0.3, to: 0.9)
        let v = studio.clip(cid)!.notes.sorted { $0.start < $1.start }.map(\.velocity)
        XCTAssertLessThan(v.first!, v.last!)
    }
}

final class LoopAndArmTests: XCTestCase {
    @MainActor
    func testLoopFollowsTheSongUntilSetByHand() throws {
        let studio = Studio(audio: false, midi: false, project: Project())
        XCTAssertEqual(studio.project.loopFollowsSong, true)
        _ = try studio.addTrack(preset: "Grand Piano")
        let c = studio.addClip(track: 0, start: 0, length: 22)
        XCTAssertEqual(studio.project.loopStart, 0)
        XCTAssertEqual(studio.project.loopEnd, 24) // rounded up to the bar
        try studio.updateClip(c) { $0.length = 40 }
        XCTAssertEqual(studio.project.loopEnd, 40)

        studio.setLoop(start: 8, end: 16)
        XCTAssertEqual(studio.project.loopFollowsSong, false)
        _ = studio.addClip(track: 0, start: 64, length: 8)
        XCTAssertEqual(studio.project.loopEnd, 16) // a hand-set loop stays put

        studio.loopClip(c)
        XCTAssertEqual(studio.project.loopStart, 0); XCTAssertEqual(studio.project.loopEnd, 40)
        studio.loopWholeSong()
        XCTAssertEqual(studio.project.loopEnd, 72)
        XCTAssertEqual(studio.project.loopEnabled, true)
    }

    func testOlderProjectsKeepTheirLoop() throws {
        var p = Project()
        p.loopFollowsSong = nil
        p.loopStart = 4; p.loopEnd = 12
        let data = try JSONEncoder().encode(p)
        let back = try JSONDecoder().decode(Project.self, from: data)
        XCTAssertNil(back.loopFollowsSong)
        XCTAssertEqual(back.loopEnd, 12)
    }

    @MainActor
    func testRecordArmsTheSelectedAudioTrack() throws {
        let studio = Studio(audio: false, midi: false, project: Project())
        let id = studio.addAudioTrack(channel: 1, name: "Guitar")
        studio.selectedTrackID = id
        studio.recorder.startTake()
        XCTAssertTrue(studio.recorder.isArmed(id))
        XCTAssertTrue(studio.recorder.isRecording)
        studio.recorder.finishTake()

        // An audio track without an input isn't armed by pressing record.
        let other = studio.addAudioTrack(channel: nil, name: "Empty")
        studio.recorder.setArmed(id, false)
        studio.selectedTrackID = other
        studio.recorder.startTake()
        XCTAssertFalse(studio.recorder.isArmed(other))
    }
}
