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
        for engine in EngineKind.allCases {
            var patch = Presets.all.first { $0.patch.engine == engine }!.patch
            patch.engine = engine
            let pitch = engine == .drums ? 36 : 60
            let (peak, rms) = renderNote(patch, pitch: pitch)
            XCTAssertGreaterThan(rms, 0.001, "\(engine) is silent")
            XCTAssertLessThanOrEqual(peak, 1.0, "\(engine) exceeds full scale")
        }
    }

    func testEveryPresetIsSaneAcrossRange() {
        for preset in Presets.all {
            for pitch in [36, 60, 84] {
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
