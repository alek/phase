import XCTest
@testable import PhaseCore

/// Builds the SDK examples (and a few broken libraries) with clang, then loads and plays them.
final class NativePluginTests: XCTestCase {
    static var dir: URL!
    static var buildError: String?

    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    override class func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("phase-plugin-tests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let sdk = repo.appendingPathComponent("sdk")
        buildError = run("/usr/bin/make", ["-C", sdk.path, "BUILD=\(dir.appendingPathComponent("good").path)", "ARCHS="])
        // The instruments that come with Phase.
        if let e = run("/usr/bin/make", ["-C", sdk.path, "SRC=../plugins", "PLUGINS=phyllotaxis sieve gendy gas arbor",
                                         "BUILD=\(dir.appendingPathComponent("good").path)", "ARCHS="]) {
            buildError = (buildError ?? "") + e
        }
        // Broken libraries: no entry point, and a descriptor from a future API.
        let bad = dir.appendingPathComponent("bad")
        try? FileManager.default.createDirectory(at: bad, withIntermediateDirectories: true)
        let noEntry = bad.appendingPathComponent("noentry.c"), future = bad.appendingPathComponent("future.c")
        try? "int nothing_here(void) { return 0; }\n".write(to: noEntry, atomically: true, encoding: .utf8)
        try? """
            #include "phase_plugin.h"
            static const PhasePluginDescriptor d = { .api_version = 99, .struct_size = sizeof(PhasePluginDescriptor), .id = "x.future", .kind = 0 };
            PHASE_PLUGIN_EXPORT const PhasePluginDescriptor *phase_plugin_entry(uint32_t i) { return i == 0 ? &d : 0; }
            """.write(to: future, atomically: true, encoding: .utf8)
        for (src, name) in [(noEntry, "NoEntry.dylib"), (future, "Future.dylib")] {
            if let e = run("/usr/bin/clang", ["-dynamiclib", "-I", sdk.appendingPathComponent("include").path, "-o",
                                              bad.appendingPathComponent(name).path, src.path]) {
                buildError = (buildError ?? "") + e
            }
        }
        NativePlugins.shared.reload(paths: [dir.appendingPathComponent("good"), bad])
    }

    override class func tearDown() {
        NativePlugins.shared.reload(paths: [])
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    /// Runs a tool; returns its output when it fails.
    static func run(_ tool: String, _ args: [String]) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return "\(error)" }
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        p.waitUntilExit()
        return p.terminationStatus == 0 ? nil : out
    }

    override func setUpWithError() throws {
        if let e = Self.buildError { XCTFail("Building the example plugins failed: \(e)") }
    }

    func testLoadsTheExamplesAndReportsBrokenLibraries() throws {
        let reg = NativePlugins.shared
        XCTAssertEqual(Set(reg.plugins.map(\.id)), ["live.bleep.phase.wavefolder", "live.bleep.phase.tines", "live.bleep.phase.template",
                                                       "live.bleep.phase.phyllotaxis", "live.bleep.phase.sieve", "live.bleep.phase.gendy",
                                                       "live.bleep.phase.gas", "live.bleep.phase.arbor"])
        let tines = try XCTUnwrap(reg.plugin(id: "live.bleep.phase.tines"))
        XCTAssertEqual(tines.kind, .instrument)
        XCTAssertEqual(tines.param("character")?.labels, ["Tine", "Bell", "Reed"])
        XCTAssertEqual(reg.find("wavefolder", kind: .effect)?.name, "Wavefolder")
        XCTAssertNil(reg.find("wavefolder", kind: .instrument))
        XCTAssertTrue(reg.plugin(id: "live.bleep.phase.wavefolder")!.param("tone")!.log)
        let errors = reg.errors.map { "\(($0.path as NSString).lastPathComponent): \($0.message)" }.joined(separator: "\n")
        XCTAssertTrue(errors.contains("NoEntry.dylib: Not a Phase plugin"), errors)
        XCTAssertTrue(errors.contains("Future.dylib: x.future: built for plugin API 99"), errors)
    }

    func testParamsMergeClampAndTakeChoiceNames() throws {
        let tines = try XCTUnwrap(NativePlugins.shared.plugin(id: "live.bleep.phase.tines"))
        let m = try tines.merge(tines.defaults, changes: ["index": 50, "character": "bell", "sustain": 0.5])
        XCTAssertEqual(m["index"], 10)
        XCTAssertEqual(m["character"], 1)
        XCTAssertEqual(m["sustain"], 0.5)
        XCTAssertThrowsError(try tines.merge([:], changes: ["nope": 1]))
        XCTAssertEqual(try tines.merge([:], changes: ["character": 1.7])["character"], 2) // stepped
    }

    @MainActor
    func testEffectInAChainChangesTheSoundAndPassesThroughWhenMissing() throws {
        func render(_ fx: [EffectSlot]) throws -> MixAnalysis {
            var p = Project()
            var t = Track(id: "t1", name: "T", colorIndex: 0)
            t.patch.analog.osc1.wave = .sine
            t.effects = fx
            t.clips = [Clip(id: "c1", name: "c", start: 0, length: 4, notes: [Note(pitch: 48, start: 0, duration: 2)])]
            p.tracks = [t]
            return try OfflineRenderer.render(p, startBeat: 0, endBeat: 4, tail: 0.2)
        }
        let dry = try render([])
        let folder = EffectSlot(id: "fx1", kind: .native, params: ["drive": 30, "mix": 1, "output": 0, "tone": 20000],
                                native: "live.bleep.phase.wavefolder")
        let wet = try render([folder])
        // Folding a near-sine adds treble.
        XCTAssertGreaterThan(wet.highRmsDb - wet.midRmsDb, dry.highRmsDb - dry.midRmsDb + 6)
        let missing = try render([EffectSlot(id: "fx1", kind: .native, params: [:], native: "com.example.not-installed")])
        XCTAssertEqual(missing.rmsDb, dry.rmsDb, accuracy: 0.01)
        XCTAssertEqual(EffectSlot(id: "x", kind: .native, params: [:], native: "com.example.not-installed").title, "com.example.not-installed")
        XCTAssertEqual(folder.title, "Wavefolder")
        XCTAssertEqual(EffectCatalog.specs(for: folder).map(\.name), ["drive", "symmetry", "tone", "mix", "output"])
    }

    func testInstrumentPluginPlaysOfflineAndStopsAfterRelease() throws {
        var p = Project()
        var t = Track(id: "t1", name: "Tines", colorIndex: 0)
        t.patch.engine = .external
        t.patch.external = ExternalInstrument(plugin: "live.bleep.phase.tines", params: ["release": 0.05])
        t.clips = [Clip(id: "c1", name: "c", start: 0, length: 4, notes: [Note(pitch: 60, start: 0, duration: 1), Note(pitch: 64, start: 0, duration: 1)])]
        p.tracks = [t]
        let a = try OfflineRenderer.render(p, startBeat: 0, endBeat: 4, tail: 0)
        XCTAssertGreaterThan(a.rmsDb, -40)
        XCTAssertLessThan(a.peakDb, 0)
        // After the notes and the release, nothing sounds.
        let late = try OfflineRenderer.render(p, startBeat: 3, endBeat: 4, tail: 0)
        XCTAssertLessThan(late.peakDb, -80)
        // A track whose instrument isn't installed is silent, not broken.
        p.tracks[0].patch.external?.plugin = "com.example.not-installed"
        XCTAssertLessThan(try OfflineRenderer.render(p, startBeat: 0, endBeat: 4, tail: 0).peakDb, -100)
    }

    @MainActor
    func testStudioAddsAndUpdatesNativeEffectsAndInstruments() throws {
        let s = Studio(audio: false, midi: false)
        let id = try s.addTrack(name: "Keys")
        let i = try s.trackIndex(id)
        let tines = try s.findNativePlugin("tines", kind: .instrument)
        try s.setInstrument(i, plugin: tines, params: ["character": "reed"])
        XCTAssertEqual(s.project.tracks[i].patch.engine, .external)
        XCTAssertEqual(s.project.tracks[i].patch.external?.params["character"], 2)
        try s.setSynth(i, params: ["plugin.index": 7])
        XCTAssertEqual(s.project.tracks[i].patch.external?.params["index"], 7)
        XCTAssertThrowsError(try s.setSynth(i, params: ["plugin.missing": 1]))

        let folder = try s.findNativePlugin("Wavefolder")
        let fx = try s.addNativeEffect(.track(i), plugin: folder, params: ["drive": 20])
        XCTAssertEqual(s.project.tracks[i].effects.first?.id, fx)
        try s.updateEffect(.track(i), index: 0, params: ["mix": 0.5])
        XCTAssertEqual(s.project.tracks[i].effects[0].params["mix"], 0.5)
        XCTAssertEqual(s.project.tracks[i].effects[0].params["drive"], 20)
        XCTAssertThrowsError(try s.updateEffect(.track(i), index: 0, params: ["size": 1]))
        XCTAssertThrowsError(try s.addNativeEffect(.master, plugin: tines))

        // Saved and reopened, the plugin references survive.
        let data = try JSONEncoder().encode(s.project)
        let back = try JSONDecoder().decode(Project.self, from: data)
        XCTAssertEqual(back.tracks[i].effects[0].native, "live.bleep.phase.wavefolder")
        XCTAssertEqual(back.tracks[i].patch.external?.plugin, "live.bleep.phase.tines")
    }

    func testReloadPicksUpARebuiltLibrary() throws {
        let dir = Self.dir.appendingPathComponent("reload")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { NativePlugins.shared.reload(paths: [Self.dir.appendingPathComponent("good"), Self.dir.appendingPathComponent("bad")]) }
        let include = Self.repo.appendingPathComponent("sdk/include").path
        func build(_ name: String) throws {
            let src = dir.appendingPathComponent("r.c")
            try """
                #include "phase_plugin.h"
                static void *mk(double sr, uint32_t n) { static int x; return &x; }
                static void nop(void *s) {}
                static void pr(void *s, float *l, float *r, uint32_t n) {}
                static const PhasePluginDescriptor d = { .api_version = PHASE_PLUGIN_API_VERSION, .struct_size = sizeof(PhasePluginDescriptor),
                    .id = "x.reload", .name = "\(name)", .kind = PHASE_PLUGIN_EFFECT, .create = mk, .destroy = nop, .process = pr };
                PHASE_PLUGIN_EXPORT const PhasePluginDescriptor *phase_plugin_entry(uint32_t i) { return i == 0 ? &d : 0; }
                """.write(to: src, atomically: true, encoding: .utf8)
            let out = dir.appendingPathComponent("Reload.dylib")
            try? FileManager.default.removeItem(at: out)
            XCTAssertNil(Self.run("/usr/bin/clang", ["-dynamiclib", "-I", include, "-o", out.path, src.path]))
        }
        try build("First")
        NativePlugins.shared.reload(paths: [dir])
        let first = try XCTUnwrap(NativePlugins.shared.plugin(id: "x.reload"))
        XCTAssertEqual(first.name, "First")
        Thread.sleep(forTimeInterval: 1.1) // a new modification date
        try build("Second")
        NativePlugins.shared.reload(paths: [dir])
        let second = try XCTUnwrap(NativePlugins.shared.plugin(id: "x.reload"))
        XCTAssertEqual(second.name, "Second")
        XCTAssertFalse(first === second)
        // Unchanged libraries keep their plugin objects (running instances aren't rebuilt).
        NativePlugins.shared.reload(paths: [dir])
        XCTAssertTrue(NativePlugins.shared.plugin(id: "x.reload") === second)
    }

    // MARK: Phyllotaxis Moiré and pictures

    func moireProject(_ params: [String: Double] = [:], notes: [Note] = []) -> Project {
        var p = Project()
        var t = Track(id: "t1", name: "Moiré", colorIndex: 0)
        t.patch.engine = .external
        t.patch.external = ExternalInstrument(plugin: "live.bleep.phase.phyllotaxis", params: params)
        // A clip, even an empty one, keeps the song (and the transport) going.
        t.clips = [Clip(id: "c1", name: "c", start: 0, length: 16, notes: notes)]
        p.tracks = [t]
        return p
    }

    func testPhyllotaxisDescribesItselfWithGroupsAndAPicture() throws {
        let m = try XCTUnwrap(NativePlugins.shared.plugin(id: "live.bleep.phase.phyllotaxis"))
        XCTAssertEqual(m.kind, .instrument)
        XCTAssertTrue(m.draws)
        XCTAssertEqual(Set(m.params.map(\.group)), ["Spiral", "Moiré", "Sweep", "Notes", "Sound"])
        XCTAssertTrue(m.param("angle")!.main)
        XCTAssertFalse(m.param("level")!.main)
        XCTAssertEqual(m.param("cycle")?.labels.count, 6)
        let picture = m.draw(m.defaults, beat: 3.3, playing: true)
        // Three guide rings, both spirals, one arm, and glows for seeds just played.
        XCTAssertGreaterThan(picture.count, 3 + 89 * 2 + 1)
        XCTAssertTrue(picture.allSatisfy { abs($0.x) <= 1.1 && abs($0.y) <= 1.1 && $0.alpha >= 0 && $0.alpha <= 1 })
        XCTAssertEqual(picture.filter { $0.kind == .line }.count, 1)
        XCTAssertEqual(m.draw(m.defaults.merging(["arms": 3]) { $1 }, beat: 0, playing: false)
            .filter { $0.kind == .line }.count, 3)
        // Another moment, another picture: the arm and the fringes move.
        let later = m.draw(m.defaults, beat: 5.1, playing: true)
        XCTAssertNotEqual(picture.map(\.x), later.map(\.x))
    }

    func testPhyllotaxisSequencesItselfFromTheTransport() throws {
        // No clips: in auto mode it plays its scale while the song plays.
        let a = try OfflineRenderer.render(moireProject(), startBeat: 0, endBeat: 16, tail: 0)
        XCTAssertGreaterThan(a.rmsDb, -45)
        XCTAssertLessThan(a.peakDb, 0)
        // The same render twice is the same: it follows the transport, not a clock of its own.
        let b = try OfflineRenderer.render(moireProject(), startBeat: 0, endBeat: 16, tail: 0)
        XCTAssertEqual(a.rmsDb, b.rmsDb, accuracy: 1e-6)
        // Held mode with nothing held is silent; a chord in a clip brings it in.
        XCTAssertLessThan(try OfflineRenderer.render(moireProject(["mode": 1]), startBeat: 0, endBeat: 8, tail: 0).peakDb, -100)
        let chord = [57, 60, 64].map { Note(pitch: $0, start: 0, duration: 16) }
        XCTAssertGreaterThan(try OfflineRenderer.render(moireProject(["mode": 1], notes: chord), startBeat: 0, endBeat: 8, tail: 0).rmsDb, -45)
        // Density 0 plays nothing; every timbre sounds and stays finite.
        XCTAssertLessThan(try OfflineRenderer.render(moireProject(["density": 0, "echo": 0]), startBeat: 0, endBeat: 8, tail: 0).peakDb, -100)
        for timbre in 0...3 {
            let r = try OfflineRenderer.render(moireProject(["timbre": Double(timbre), "quantize": 0]), startBeat: 0, endBeat: 8, tail: 0)
            XCTAssertGreaterThan(r.rmsDb, -45, "timbre \(timbre)")
            XCTAssertLessThan(r.peakDb, 0, "timbre \(timbre)")
        }
    }

    func testPluginsBuiltAgainstTheFirstHeaderStillLoad() throws {
        let dir = Self.dir.appendingPathComponent("first")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { NativePlugins.shared.reload(paths: [Self.dir.appendingPathComponent("good"), Self.dir.appendingPathComponent("bad")]) }
        let src = dir.appendingPathComponent("old.c")
        // The descriptor ends where the first release's did; whatever follows it in memory isn't read.
        try """
            #include <stddef.h>
            #include "phase_plugin.h"
            static void *mk(double sr, uint32_t n) { static int x; return &x; }
            static void nop(void *s) {}
            static void pr(void *s, float *l, float *r, uint32_t n) {}
            static const struct { PhasePluginDescriptor d; } box = { { .api_version = PHASE_PLUGIN_API_VERSION,
                .struct_size = offsetof(PhasePluginDescriptor, param_groups), .id = "x.old", .name = "Old",
                .kind = PHASE_PLUGIN_EFFECT, .create = mk, .destroy = nop, .process = pr,
                .param_groups = (const char *const *)1, .draw = (void *)1 } };
            PHASE_PLUGIN_EXPORT const PhasePluginDescriptor *phase_plugin_entry(uint32_t i) { return i == 0 ? &box.d : 0; }
            """.write(to: src, atomically: true, encoding: .utf8)
        let include = Self.repo.appendingPathComponent("sdk/include").path
        XCTAssertNil(Self.run("/usr/bin/clang", ["-dynamiclib", "-I", include, "-o", dir.appendingPathComponent("Old.dylib").path, src.path]))
        NativePlugins.shared.reload(paths: [dir])
        let old = try XCTUnwrap(NativePlugins.shared.plugin(id: "x.old"), NativePlugins.shared.errors.map(\.message).joined())
        // The fields past its size read as absent, even though garbage sits there.
        XCTAssertFalse(old.draws)
        XCTAssertTrue(old.draw([:], beat: 0, playing: false).isEmpty)
    }

    // MARK: The stochastic instruments

    func project(_ plugin: String, _ params: [String: Double] = [:], notes: [Note] = [], length: Double = 16) -> Project {
        var p = Project()
        var t = Track(id: "t1", name: "T", colorIndex: 0)
        t.patch.engine = .external
        t.patch.external = ExternalInstrument(plugin: "live.bleep.phase.\(plugin)", params: params)
        t.clips = [Clip(id: "c1", name: "c", start: 0, length: length, notes: notes)]
        p.tracks = [t]
        return p
    }

    func render(_ p: Project, _ beats: Double = 8) throws -> MixAnalysis {
        try OfflineRenderer.render(p, startBeat: 0, endBeat: beats, tail: 0)
    }

    func testStochasticInstrumentsDescribeThemselvesAndDraw() throws {
        for (id, groups) in [("sieve", ["Time sieve", "Pitch sieve", "Sound"]), ("gendy", ["Walk", "Motion", "Sound"]),
                             ("gas", ["Cloud", "Pitch", "Motion", "Sound"]), ("arbor", ["Tree", "Pitch", "Sound"])] {
            let m = try XCTUnwrap(NativePlugins.shared.plugin(id: "live.bleep.phase.\(id)"), id)
            XCTAssertEqual(m.kind, .instrument)
            XCTAssertTrue(m.draws, id)
            XCTAssertEqual(Set(m.params.map(\.group)), Set(groups), id)
            XCTAssertGreaterThan(m.params.filter(\.main).count, 5, id)
            let a = m.draw(m.defaults, beat: 5.3, playing: true), b = m.draw(m.defaults, beat: 9.9, playing: true)
            XCTAssertGreaterThan(a.count, 10, id)
            XCTAssertTrue(a.allSatisfy { abs($0.x) <= 1.1 && abs($0.y) <= 1.1 && abs($0.x2) <= 1.1 && abs($0.y2) <= 1.1 && $0.alpha >= 0 && $0.alpha <= 1 }, id)
            XCTAssertNotEqual(a, b, "\(id): the picture moves with the song")
        }
    }

    func testSievePlaysItsSieveAndAnchorsOnHeldNotes() throws {
        let a = try render(project("sieve"))
        XCTAssertGreaterThan(a.rmsDb, -45)
        XCTAssertLessThan(a.peakDb, 0)
        XCTAssertEqual(a.rmsDb, try render(project("sieve")).rmsDb, accuracy: 1e-6)
        // An empty sieve (A and B, with A every 2 from 0 and B every 2 from 1) plays nothing.
        XCTAssertLessThan(try render(project("sieve", ["a_mod": 2, "b_mod": 2, "b_shift": 1, "op1": 1, "op2": 1])).peakDb, -100)
        // Anchored mode waits for a note; every timbre sounds.
        XCTAssertLessThan(try render(project("sieve", ["mode": 3])).peakDb, -100)
        for timbre in 0...3 {
            let r = try render(project("sieve", ["mode": 3, "timbre": Double(timbre)], notes: [Note(pitch: 48, start: 0, duration: 16)]))
            XCTAssertGreaterThan(r.rmsDb, -45, "timbre \(timbre)")
            XCTAssertLessThan(r.peakDb, 0, "timbre \(timbre)")
        }
    }

    func testGendyWalksFromToneIntoNoise() throws {
        let note = [Note(pitch: 45, start: 0, duration: 6)]
        let calm = try render(project("gendy", ["amp_step": 0.02, "dur_step": 0, "freedom": 0, "attack": 0.01], notes: note))
        let wild = try render(project("gendy", ["amp_step": 0.9, "dur_step": 0.8, "freedom": 0.8, "attack": 0.01, "tone": 18000], notes: note))
        for r in [calm, wild] {
            XCTAssertGreaterThan(r.rmsDb, -40)
            XCTAssertLessThan(r.peakDb, 0)
        }
        // Long walks tear the wave into broadband noise.
        XCTAssertGreaterThan(wild.highRmsDb - wild.lowRmsDb, calm.highRmsDb - calm.lowRmsDb + 10)
        // Silent without notes, and after the release.
        XCTAssertLessThan(try render(project("gendy")).peakDb, -100)
        XCTAssertLessThan(try OfflineRenderer.render(project("gendy", ["release": 0.05], notes: [Note(pitch: 45, start: 0, duration: 1)]),
                                                     startBeat: 4, endBeat: 6, tail: 0).peakDb, -80)
        XCTAssertEqual(calm.rmsDb, try render(project("gendy", ["amp_step": 0.02, "dur_step": 0, "freedom": 0, "attack": 0.01], notes: note)).rmsDb,
                       accuracy: 1e-6)
    }

    func testGasCloudFollowsItsStatisticsAndTheTransport() throws {
        let a = try render(project("gas"))
        XCTAssertGreaterThan(a.rmsDb, -45)
        XCTAssertLessThan(a.peakDb, 0)
        XCTAssertEqual(a.rmsDb, try render(project("gas")).rmsDb, accuracy: 1e-6)
        XCTAssertNotEqual(a.rmsDb, try render(project("gas", ["seed": 5])).rmsDb, accuracy: 1e-3)
        // Thicker is louder; held mode waits for notes.
        XCTAssertGreaterThan(try render(project("gas", ["density": 40])).rmsDb, try render(project("gas", ["density": 1])).rmsDb + 3)
        XCTAssertLessThan(try render(project("gas", ["mode": 2])).peakDb, -100)
        for timbre in 0...3 {
            let r = try render(project("gas", ["mode": 2, "timbre": Double(timbre), "gravity": 1],
                                       notes: [57, 60, 64].map { Note(pitch: $0, start: 0, duration: 16) }))
            XCTAssertGreaterThan(r.rmsDb, -45, "timbre \(timbre)")
            XCTAssertLessThan(r.peakDb, 0, "timbre \(timbre)")
        }
    }

    func testArborescenceGrowsATreeEachCycle() throws {
        let a = try render(project("arbor"), 16)
        XCTAssertGreaterThan(a.rmsDb, -40)
        XCTAssertLessThan(a.peakDb, 0)
        XCTAssertEqual(a.rmsDb, try render(project("arbor"), 16).rmsDb, accuracy: 1e-6)
        XCTAssertLessThan(try render(project("arbor", ["mode": 1])).peakDb, -100)
        for timbre in 0...3 {
            for transform in [0, 2] {
                let r = try render(project("arbor", ["mode": 1, "nodes": 1, "timbre": Double(timbre), "transform": Double(transform)],
                                           notes: [45, 52, 57].map { Note(pitch: $0, start: 0, duration: 16) }), 16)
                XCTAssertGreaterThan(r.rmsDb, -45, "timbre \(timbre) transform \(transform)")
                XCTAssertLessThan(r.peakDb, 0, "timbre \(timbre) transform \(transform)")
            }
        }
    }

    func testNephosUsesEveryInstrumentAndRendersCleanly() throws {
        let t = try XCTUnwrap(Studio.template(named: "nephos"))
        let p = t.build()
        let used = Set(p.tracks.compactMap { $0.patch.external?.plugin })
        XCTAssertEqual(used, ["live.bleep.phase.phyllotaxis", "live.bleep.phase.sieve", "live.bleep.phase.gendy",
                              "live.bleep.phase.gas", "live.bleep.phase.arbor"])
        for track in p.tracks {
            let plugin = try XCTUnwrap(NativePlugins.shared.plugin(id: track.patch.external!.plugin))
            XCTAssertNoThrow(try plugin.merge(plugin.defaults, changes: track.patch.external!.params.mapValues { $0 as Any }), track.name)
            XCTAssertFalse(track.clips.isEmpty, track.name)
        }
        // Half a bar from each section: every one sounds, none clips.
        for s in p.sections ?? [] {
            let r = try OfflineRenderer.render(p, startBeat: s.start + 16, endBeat: s.start + 18, tail: 0)
            XCTAssertGreaterThan(r.rmsDb, -40, s.name)
            XCTAssertLessThan(r.peakDb, 0, s.name)
        }
    }
}
