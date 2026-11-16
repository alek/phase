import XCTest
@testable import PhaseCore

final class NotationTests: XCTestCase {
    typealias HS = HarmonicSpace
    func n(_ s: Double, _ e: Double, _ p: Int) -> Notation.Sounding { Notation.Sounding(start: s, end: e, pitch: p, clip: "c") }
    func shape(_ ev: [Notation.Event]) -> [String] {
        ev.map { e in (e.isRest ? "r" : "n") + "\(e.value)" + (e.dotted ? "." : "") + (e.tie ? "~" : "") }
    }

    func testClefs() {
        XCTAssertEqual(Notation.staves(for: [60, 64, 72]), .single(.treble))
        XCTAssertEqual(Notation.staves(for: [36, 43, 48]), .single(.bass))
        XCTAssertEqual(Notation.staves(for: [40, 48, 64, 72]), .grand)
    }

    func testStaffPositions() {
        let e4 = Notation.written(64, in: nil), c4 = Notation.written(60, in: nil), g2 = Notation.written(43, in: nil)
        XCTAssertEqual(Notation.position(e4, clef: .treble), 0)
        XCTAssertEqual(Notation.position(c4, clef: .treble), -2)
        XCTAssertEqual(Notation.position(c4, clef: .bass), 10)
        XCTAssertEqual(Notation.position(g2, clef: .bass), 0)
        // E# sits on the E space, B# below its octave's C.
        let fs = HS.scale("F# major")!
        XCTAssertEqual(Notation.written(65, in: fs), Notation.Written(letter: 2, accidental: 1, octave: 4))
        // In C# minor, C is the raised seventh: B#3.
        XCTAssertEqual(Notation.written(60, in: HS.scale("C# minor")!), Notation.Written(letter: 6, accidental: 1, octave: 3))
    }

    func testKeySignatures() {
        XCTAssertEqual(Notation.keySignature(for: HS.scale("E major")).count, 4)
        XCTAssertEqual(Notation.keySignature(for: HS.scale("F minor")).count, -4)
        XCTAssertEqual(Notation.keySignature(for: HS.scale("D dorian")).count, 0)
        XCTAssertEqual(Notation.keySignature(for: HS.scale("A harmonic minor")).count, 0)
        XCTAssertEqual(Notation.keySignature(for: HS.scale("E minor pentatonic")).count, 1)
        XCTAssertEqual(Notation.keySignature(for: HS.scale("F# major")).count, 6)
        XCTAssertEqual(Notation.keySignature(for: nil).accidentals, [0, 0, 0, 0, 0, 0, 0])
        XCTAssertEqual(Notation.KeySignature(count: -2).accidentals, [0, 0, -1, 0, 0, 0, -1])
        XCTAssertEqual(Notation.KeySignature(count: 1).positions(clef: .treble), [8])
        XCTAssertEqual(Notation.KeySignature(count: 1).positions(clef: .bass), [6])
    }

    func testRhythms() {
        // Quarter, dotted quarter + eighth, then a half: one 4/4 bar plus the next half-bar rest.
        let ev = Notation.events([n(0, 1, 60), n(1, 2.5, 62), n(2.5, 3, 64), n(4, 6, 65)], from: 0, to: 8, beatsPerBar: 4)
        XCTAssertEqual(shape(ev), ["n1.0", "n1.5.", "n0.5", "r1.0", "n2.0", "r2.0"])
        // A whole empty bar is one whole-bar rest.
        let empty = Notation.events([], from: 0, to: 4, beatsPerBar: 4)
        XCTAssertEqual(empty.count, 1)
        XCTAssertTrue(empty[0].wholeBar)
    }

    func testTiesOverBarLines() {
        // Starts on beat 4 and lasts two beats: a quarter tied to a quarter in the next bar.
        let ev = Notation.events([n(3, 5, 60)], from: 0, to: 8, beatsPerBar: 4)
        XCTAssertEqual(shape(ev), ["r2.0", "r1.0", "n1.0~", "n1.0", "r1.0", "r2.0"])
        XCTAssertTrue(ev[3].tiedIn)
        // Off-beat quarter splits into tied eighths so the beat stays visible.
        let off = Notation.events([n(0.5, 1.5, 60)], from: 0, to: 4, beatsPerBar: 4)
        XCTAssertEqual(shape(off), ["r0.5", "n0.5~", "n0.5", "r0.5", "r2.0"])
    }

    func testChordsAndQuantizing() {
        // A slightly late, slightly short chord is read as three notes on beat 1, a half note long.
        let ev = Notation.events([n(0.02, 1.98, 60), n(0, 2, 64), n(0.01, 2, 67)], from: 0, to: 4, beatsPerBar: 4)
        XCTAssertEqual(ev[0].pitches, [60, 64, 67])
        XCTAssertEqual(shape(ev), ["n2.0", "r2.0"])
        // A held note is cut where the next starts.
        let legato = Notation.events([n(0, 4, 60), n(1, 2, 62)], from: 0, to: 4, beatsPerBar: 4)
        XCTAssertEqual(shape(legato), ["n1.0", "n1.0", "r2.0"])
    }

    func testBeams() {
        let ev = Notation.events([n(0, 0.5, 60), n(0.5, 0.75, 62), n(0.75, 1, 64), n(1, 1.5, 65), n(2, 3, 67)], from: 0, to: 4, beatsPerBar: 4)
        XCTAssertEqual(Notation.beamGroups(ev), [[0, 1, 2]])
    }

    func testAccidentalsPerBar() {
        // A minor: G# is written each bar; a G natural after it in the bar gets a natural.
        let am = HS.scale("A harmonic minor")
        let ev = Notation.events([n(0, 1, 68), n(1, 2, 68), n(2, 3, 67), n(4, 5, 68)], from: 0, to: 8, beatsPerBar: 4)
        let acc = Notation.accidentals(ev, scale: am, beatsPerBar: 4)
        XCTAssertEqual(acc[0], [1])
        XCTAssertEqual(acc[1], [nil])
        XCTAssertEqual(acc[2], [0])
        XCTAssertEqual(acc[4], [1])
        // E major: the key signature covers G#; D natural needs a sign.
        let e = Notation.events([n(0, 1, 68), n(1, 2, 62)], from: 0, to: 4, beatsPerBar: 4)
        XCTAssertEqual(Notation.accidentals(e, scale: HS.scale("E major"), beatsPerBar: 4).prefix(2).map { $0 }, [[nil], [0]])
        // Tied over the bar line: no repeat.
        let tied = Notation.events([n(3, 5, 68)], from: 0, to: 8, beatsPerBar: 4)
        let ta = Notation.accidentals(tied, scale: am, beatsPerBar: 4)
        XCTAssertEqual(ta[2], [1])
        XCTAssertEqual(ta[3], [nil])
    }

    func testOnlySoundingNotes() {
        var t = Track(id: "t", name: "t", colorIndex: 0)
        t.clips = [Clip(id: "c", name: "c", start: 4, length: 2, notes: [Note(pitch: 60, start: 0, duration: 4), Note(pitch: 62, start: 3, duration: 1)])]
        let s = Notation.sounding(t)
        XCTAssertEqual(s.count, 1)
        XCTAssertEqual(s[0].start, 4)
        XCTAssertEqual(s[0].end, 6)
    }
}
