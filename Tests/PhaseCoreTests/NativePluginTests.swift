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
        XCTAssertEqual(Set(reg.plugins.map(\.id)), ["live.bleep.phase.wavefolder", "live.bleep.phase.tines", "live.bleep.phase.template"])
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
}
