import XCTest
@testable import PhaseCore

final class SpellingTests: XCTestCase {
    typealias HS = HarmonicSpace
    func s(_ name: String) -> HS.Scale { HS.scale(name)! }
    func names(_ scale: HS.Scale) -> [String] { scale.pitchClasses.map { HS.name($0, in: scale) } }

    func testScalesSpellEachLetterOnce() {
        XCTAssertEqual(names(s("E major")), ["E", "F#", "G#", "A", "B", "C#", "D#"])
        XCTAssertEqual(names(s("F minor")), ["F", "G", "Ab", "Bb", "C", "Db", "Eb"])
        XCTAssertEqual(names(s("C# minor")), ["C#", "D#", "E", "F#", "G#", "A", "B"])
        XCTAssertEqual(names(s("D dorian")), ["D", "E", "F", "G", "A", "B", "C"])
        XCTAssertEqual(names(s("F# major")), ["F#", "G#", "A#", "B", "C#", "D#", "E#"])
        XCTAssertEqual(names(s("A harmonic minor")), ["A", "B", "C", "D", "E", "F", "G#"])
        XCTAssertEqual(names(s("E minor pentatonic")), ["E", "G", "A", "B", "D"])
        XCTAssertEqual(names(s("A major pentatonic")), ["A", "B", "C#", "E", "F#"])
    }

    func testRootTakesTheSpellingWithFewerAccidentals() {
        XCTAssertEqual(s("C# major").spelledName, "Db major")
        XCTAssertEqual(s("Ab minor").spelledName, "G# minor")
        XCTAssertEqual(s("Gb major").spelledName, "F# major")
        XCTAssertEqual(s("Bb minor").spelledName, "Bb minor")
        XCTAssertEqual(s("D# minor").spelledName, "Eb minor")
    }

    func testChordsAndOutsideNotes() {
        XCTAssertEqual(HS.chord("C#m")!.symbol(in: s("A major")), "C#m")
        XCTAssertEqual(HS.chord("C#m")!.symbol(in: s("E major")), "C#m")
        XCTAssertEqual(HS.chord("Db")!.symbol(in: s("F minor")), "Db")
        XCTAssertEqual(HS.chord("E")!.noteNames(in: s("A minor")), ["E", "G#", "B"])
        // Outside the key, notes lean the key's way.
        XCTAssertEqual(HS.name(10, in: s("E major")), "A#")
        XCTAssertEqual(HS.name(6, in: s("F major")), "Gb")
        XCTAssertEqual(HS.name(1, in: s("A minor")), "C#")
        XCTAssertEqual(HS.name(8, in: s("A minor")), "G#")
        XCTAssertEqual(HS.name(10, in: s("C major")), "Bb")
        XCTAssertEqual(HS.name(6, in: s("C major")), "F#")
        XCTAssertEqual(HS.noteName(60, in: s("Db major")), "C4")
        XCTAssertEqual(HS.noteName(65, in: s("F# major")), "E#4")
        XCTAssertEqual(HS.noteName(59, in: s("Gb major")), "B3")
    }

    func testIntervalNamesFollowTheChord() {
        XCTAssertEqual(HS.intervalNames(for: HS.chord("C")!)[6], "♯4")
        XCTAssertEqual(HS.intervalNames(for: HS.chord("Bdim")!)[6], "♭5")
        XCTAssertEqual(HS.intervalNames(for: HS.chord("Caug")!)[8], "♯5")
        XCTAssertEqual(HS.intervalNames(for: HS.chord("Am")!)[8], "♭6")
    }
}

final class HarmonyReadingTests: XCTestCase {
    typealias HS = HarmonicSpace

    func track(_ id: String, _ clips: [Clip]) -> Track {
        var t = Track(id: id, name: id, colorIndex: 0)
        t.clips = clips
        return t
    }

    func testNotesPastTheClipEndAreNotRead() {
        // The engine cuts notes at the clip's end and drops ones starting outside it.
        let clip = Clip(id: "c", name: "c", start: 0, length: 4, notes: [
            Note(pitch: 60, start: 0, duration: 8), Note(pitch: 64, start: 0, duration: 8),
            Note(pitch: 67, start: 0, duration: 8), Note(pitch: 61, start: 5, duration: 2)])
        var p = Project()
        p.tracks = [track("a", [clip])]
        XCTAssertEqual(HS.pitches(in: p, at: 2).sorted(), [60, 64, 67])
        XCTAssertEqual(HS.pitches(in: p, at: 5.5), [])
        XCTAssertEqual(HS.pitchWeights(of: p.tracks[0])[0], 4, accuracy: 1e-9)
        XCTAssertEqual(HS.pitchWeights(of: p.tracks[0])[1], 0)
        XCTAssertNil(HS.chord(of: p.tracks[0], at: 5, span: 1))
    }

    func testSoloedTracksAloneSetTheKeyWeights() {
        var p = Project()
        var a = track("a", [Clip(id: "c1", name: "c", start: 0, length: 4, notes: [Note(pitch: 61, start: 0, duration: 4)])])
        a.solo = true
        p.tracks = [a, track("b", [Clip(id: "c2", name: "c", start: 0, length: 4, notes: [Note(pitch: 60, start: 0, duration: 4)])])]
        let w = HS.pitchWeights(in: p, around: 2)
        XCTAssertGreaterThan(w[1], 0)
        XCTAssertEqual(w[0], 0)
    }

    func testAChartThatNoLongerFitsTheNotesLosesToThem() {
        XCTAssertTrue(HS.agrees(HS.chord("Am")!, with: [57, 60, 64]))
        XCTAssertTrue(HS.agrees(HS.chord("C")!, with: [57, 60, 64]))
        XCTAssertFalse(HS.agrees(HS.chord("F#")!, with: [57, 60, 64]))
        XCTAssertTrue(HS.agrees(HS.chord("F#")!, with: [57]))
    }
}
