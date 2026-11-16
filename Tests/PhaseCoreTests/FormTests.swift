import XCTest
@testable import PhaseCore

final class TempoMapTests: XCTestCase {
    func project(_ sections: [SongSection], tempo: Double = 120) -> Project {
        var p = Project(tempo: tempo)
        p.sections = sections
        return p
    }

    func testConstantTempo() {
        let m = TempoMap(project([]))
        XCTAssertTrue(m.isConstant)
        XCTAssertEqual(m.time(at: 8), 4, accuracy: 1e-9)
        XCTAssertEqual(m.beat(after: 0, seconds: 4), 8, accuracy: 1e-9)
    }

    func testSectionTempoChange() {
        let m = TempoMap(project([SongSection(id: "s1", name: "A", start: 0), SongSection(id: "s2", name: "B", start: 8, tempo: 60)]))
        XCTAssertEqual(m.tempo(at: 4), 120)
        XCTAssertEqual(m.tempo(at: 9), 60)
        // 8 beats at 120 = 4 s, then 4 beats at 60 = 4 s.
        XCTAssertEqual(m.time(at: 12), 8, accuracy: 1e-9)
        XCTAssertEqual(m.beat(after: 0, seconds: 8), 12, accuracy: 1e-9)
        XCTAssertEqual(m.beat(after: 6, seconds: 3), 10, accuracy: 1e-9)
    }

    func testRampIsLinearInBeatsAndInvertible() {
        var p = project([SongSection(id: "s1", name: "A", start: 0, tempo: 100, rampTo: 140), SongSection(id: "s2", name: "B", start: 16)])
        p.tracks = [Track(id: "t", name: "t", colorIndex: 0)]
        let m = TempoMap(p)
        XCTAssertEqual(m.tempo(at: 8), 120, accuracy: 1e-9)
        XCTAssertEqual(m.tempo(at: 20), 140, accuracy: 1e-9)
        // ∫ 60 / T(b) db over the ramp.
        let expected = 60 / 2.5 * log(140.0 / 100)
        XCTAssertEqual(m.time(at: 16), expected, accuracy: 1e-9)
        for b in [3.0, 15.0, 17.5, 30] {
            XCTAssertEqual(m.beat(after: 0, seconds: m.time(at: b)), b, accuracy: 1e-6)
        }
    }

    func testEngineFollowsSectionTempo() throws {
        // A note at beat 12 after a halving of tempo at beat 8 sounds at 4 s + 4 s.
        var p = project([SongSection(id: "s1", name: "A", start: 0), SongSection(id: "s2", name: "B", start: 8, tempo: 60)])
        p.loopEnabled = false
        var t = Track(id: "t1", name: "Lead", colorIndex: 0)
        t.patch.voice.mode = .poly
        t.clips = [Clip(id: "c1", name: "c", start: 12, length: 4, notes: [Note(pitch: 72, start: 0, duration: 1)])]
        p.tracks = [t]
        let core = EngineCore(sampleRate: 8000)
        core.handle(.load(CompiledProject(p).linear()))
        core.handle(.play)
        let l = UnsafeMutablePointer<Float>.allocate(capacity: 8000 * 9), r = UnsafeMutablePointer<Float>.allocate(capacity: 8000 * 9)
        defer { l.deallocate(); r.deallocate() }
        var off = 0
        while off < 8000 * 9 { core.render(frames: 512, left: l + off, right: r + off); off += 512 }
        let first = (0..<(8000 * 9)).first { abs(l[$0]) > 1e-4 } ?? -1
        XCTAssertEqual(Double(first) / 8000, 8, accuracy: 0.02)
    }
}

final class MeterAndGrooveTests: XCTestCase {
    func testMeterChangeRestartsBars() {
        var p = Project()
        p.sections = [SongSection(id: "a", name: "A", start: 0), SongSection(id: "b", name: "B", start: 8, beatsPerBar: 3, beatUnit: 4)]
        let m = MeterMap(p)
        XCTAssertEqual(m.bars(from: 0, to: 17).map(\.beat), [0, 4, 8, 11, 14, 17])
        XCTAssertEqual(m.bars(from: 0, to: 17).map(\.index), [0, 1, 2, 3, 4, 5])
        XCTAssertEqual(m.position(at: 12).bar, 3)
        XCTAssertEqual(m.position(at: 12).beatInBar, 1, accuracy: 1e-9)
        XCTAssertEqual(m.barStart(at: 13), 11)
    }

    func testSwingMovesOffbeats() {
        let g = Groove(swing: 2.0 / 3)
        XCTAssertEqual(g.swung(0), 0, accuracy: 1e-9)
        XCTAssertEqual(g.swung(0.5), 2.0 / 3, accuracy: 1e-9)
        XCTAssertEqual(g.swung(1), 1, accuracy: 1e-9)
        XCTAssertEqual(g.swung(1.5), 1 + 2.0 / 3, accuracy: 1e-9)
        let s16 = Groove(swing: 0.6, grid: 0.25)
        XCTAssertEqual(s16.swung(0.25), 0.3, accuracy: 1e-9)
        XCTAssertEqual(s16.swung(0.5), 0.5, accuracy: 1e-9)
    }

    func testCompiledEventsFollowSectionGroove() {
        var p = Project()
        p.sections = [SongSection(id: "a", name: "A", start: 0), SongSection(id: "b", name: "B", start: 4, groove: Groove(swing: 2.0 / 3))]
        var t = Track(id: "t1", name: "Hats", colorIndex: 0)
        t.clips = [Clip(id: "c", name: "c", start: 0, length: 8, notes: (0..<16).map { Note(pitch: 60, start: Double($0) * 0.5, duration: 0.25) })]
        var straight = t
        straight.id = "t2"
        straight.grooveAmount = 0
        p.tracks = [t, straight]
        let c = CompiledProject(p)
        let beats = c.tracks[0].events.map(\.beat)
        XCTAssertEqual(beats[1], 0.5, accuracy: 1e-9) // section A: straight
        XCTAssertEqual(beats[9], 4 + 2.0 / 3, accuracy: 1e-9) // section B: swung
        XCTAssertEqual(c.tracks[1].events[9].beat, 4.5, accuracy: 1e-9) // groove amount 0
    }

    func testHumanizeIsRepeatable() {
        var p = Project()
        p.sections = [SongSection(id: "a", name: "A", start: 0, groove: Groove(humanize: 1, velocityHumanize: 1))]
        var t = Track(id: "t1", name: "Keys", colorIndex: 0)
        t.clips = [Clip(id: "c", name: "c", start: 0, length: 4, notes: (0..<8).map { Note(pitch: 60, start: Double($0) * 0.5, duration: 0.25) })]
        p.tracks = [t]
        let a = CompiledProject(p).tracks[0].events.map(\.beat), b = CompiledProject(p).tracks[0].events.map(\.beat)
        XCTAssertEqual(a, b)
        XCTAssertNotEqual(a, (0..<8).map { Double($0) * 0.5 })
        XCTAssertTrue(zip(a, (0..<8).map { Double($0) * 0.5 }).allSatisfy { abs($0 - $1) <= 0.03 + 1e-9 })
    }
}

final class KeyGraphTests: XCTestCase {
    func graph() -> KeyGraph {
        KeyGraph(nodes: [.init(id: "a", key: "C major", x: 0, y: 0), .init(id: "b", key: "A minor", x: 0, y: 0), .init(id: "c", key: "G major", x: 0, y: 0)],
                 edges: [.init(id: "1", from: "a", to: "b"), .init(id: "2", from: "b", to: "a"), .init(id: "3", from: "a", to: "c", weight: 3), .init(id: "4", from: "c", to: "a")],
                 start: "a")
    }

    func testWalkFollowsEdgesAndIsSeeded() {
        let g = graph()
        let w = g.walk(count: 12, seed: 7)
        XCTAssertEqual(w.first, "C major")
        for (x, y) in zip(w, w.dropFirst()) { XCTAssertTrue(g.allows(from: x, to: y), "\(x) → \(y)") }
        XCTAssertEqual(w, g.walk(count: 12, seed: 7))
    }

    func testViolationsAndRelations() {
        let g = graph()
        let secs = [SongSection(id: "1", name: "V", start: 0, key: "C major"), SongSection(id: "2", name: "C", start: 8, key: "G major"),
                    SongSection(id: "3", name: "B", start: 16, key: "A minor")]
        XCTAssertEqual(g.violations(in: secs).map(\.to.name), ["B"])
        XCTAssertEqual(KeyGraph.relation(from: "C major", to: "A minor"), "relative minor")
        XCTAssertEqual(KeyGraph.relation(from: "C major", to: "G major"), "dominant")
        XCTAssertTrue(KeyGraph.pivots(from: "C major", to: "G major").contains { $0.hasPrefix("Em: iii → vi") })
        XCTAssertTrue(g.allows(from: "C major", to: "A minor"))
        XCTAssertFalse(g.allows(from: "G major", to: "A minor"))
    }
}

final class HarmonizerTests: XCTestCase {
    typealias HS = HarmonicSpace

    func testShiftAndSnapInKey() {
        let c = HS.scale("C major")!
        XCTAssertEqual(Harmonizer.shift(60, steps: 2, in: c), 64)   // C → E
        XCTAssertEqual(Harmonizer.shift(64, steps: 2, in: c), 67)   // E → G
        XCTAssertEqual(Harmonizer.shift(71, steps: 2, in: c), 74)   // B → D
        XCTAssertEqual(Harmonizer.shift(60, steps: -5, in: c), 52)  // sixth below C is E
        XCTAssertEqual(Harmonizer.snap(61, to: c), 62)
        XCTAssertEqual(Harmonizer.snap(61, to: c, down: true), 60)
        XCTAssertEqual(Harmonizer.snap(66, to: HS.scale("E major")!), 66)
    }

    func testHarmonyFollowsSectionKeys() {
        var p = Project()
        p.sections = [SongSection(id: "a", name: "A", start: 0, key: "C major"), SongSection(id: "b", name: "B", start: 4, key: "E major")]
        var mel = Track(id: "m", name: "Melody", colorIndex: 0)
        mel.clips = [Clip(id: "c", name: "c", start: 0, length: 8, notes: [Note(pitch: 64, start: 0, duration: 1), Note(pitch: 64, start: 4, duration: 1)])]
        p.tracks = [mel]
        let h = Harmonizer.harmonize(mel, style: .thirdAbove) { p.key(at: $0, track: mel) }
        XCTAssertEqual(h.map(\.pitch), [67, 68]) // G in C major, G# in E major
    }

    func testChordsSitUnderTheMelodyAndHoldIt() {
        let c = HS.scale("C major")!
        var mel = Track(id: "m", name: "Melody", colorIndex: 0)
        mel.clips = [Clip(id: "c", name: "c", start: 0, length: 4, notes: [Note(pitch: 72, start: 0, duration: 1), Note(pitch: 77, start: 1, duration: 1),
                                                                          Note(pitch: 74, start: 2, duration: 1)])]
        let h = Harmonizer.harmonize(mel, style: .chords) { _ in c }
        for n in h { XCTAssertTrue(Harmonizer.inKey(n.pitch, c)) }
        let at0 = Set(h.filter { $0.start == 0 }.map { $0.pitch % 12 })
        XCTAssertTrue(at0.contains(0) || at0.isSuperset(of: [4, 7]))
        XCTAssertTrue(h.allSatisfy { n in n.pitch < 72 + 5 })
    }

    func testScaleLockConstrainsEntry() {
        var p = Project()
        p.sections = [SongSection(id: "a", name: "A", start: 0, key: "C major"), SongSection(id: "b", name: "B", start: 4, key: "E major")]
        var t = Track(id: "h", name: "Harmony", colorIndex: 0)
        t.scaleLock = true
        XCTAssertEqual(p.constrain(61, at: 1, track: t), 62)
        XCTAssertEqual(p.constrain(61, at: 5, track: t), 61) // C# is in E major
        t.scaleLock = nil
        XCTAssertEqual(p.constrain(61, at: 1, track: t), 61)
    }
}
