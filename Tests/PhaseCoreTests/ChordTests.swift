import XCTest
@testable import PhaseCore

final class ChordTests: XCTestCase {
    func sym(_ ps: [Int]) -> String { Chords.name(ps)?.symbol() ?? "-" }

    func testNamesTriadsAndSevenths() {
        XCTAssertEqual(sym([60, 64, 67]), "C")
        XCTAssertEqual(sym([57, 60, 64]), "Am")
        XCTAssertEqual(sym([57, 60, 64, 67]), "Am7")
        XCTAssertEqual(sym([50, 53, 57, 60]), "Dm7")
        XCTAssertEqual(sym([55, 59, 62, 65]), "G7")
        XCTAssertEqual(sym([53, 57, 60, 64]), "Fmaj7")
        XCTAssertEqual(sym([59, 62, 65, 69]), "Bm7b5")
        XCTAssertEqual(sym([60, 63, 66, 69]), "Cdim7")
        XCTAssertEqual(sym([60, 64, 68]), "Caug")
        XCTAssertEqual(sym([60, 65, 67]), "Csus4")
        XCTAssertEqual(sym([55, 60, 62, 65]), "G7sus4")
        XCTAssertEqual(sym([48, 55]), "C5")
        XCTAssertEqual(sym([60, 62]), "-")
    }

    func testExtensionsAlterationsAndSlashes() {
        XCTAssertEqual(sym([41, 56, 60, 63, 67]), "Fm9")
        XCTAssertEqual(sym([37, 53, 56, 60, 63]), "Dbmaj9")
        XCTAssertEqual(sym([48, 64, 70, 74]), "C9")
        XCTAssertEqual(sym([48, 52, 55, 57, 62]), "C6/9")
        XCTAssertEqual(sym([43, 59, 62, 65, 68]), "G7(b9)")
        XCTAssertEqual(sym([48, 64, 67, 71, 78]), "Cmaj7(#11)")
        XCTAssertEqual(sym([45, 55, 64, 69, 72, 74]), "Am11")
        XCTAssertEqual(sym([52, 60, 67, 72]), "C/E")
        XCTAssertEqual(sym([43, 60, 64, 67]), "C/G")
        // Rootless voicing alone reads as what it is.
        XCTAssertEqual(sym([56, 60, 63, 67]), "Abmaj7")
    }

    func testStackedAlterationsGiveWayToASlashChord() {
        // C# E F# G# A: F#m9 over C#, not C#m(b13,add11).
        XCTAssertEqual(sym([49, 64, 66, 68, 69]), "F#m9/Db")
    }

    func testHarmonyMapStandsInForExtendedChords() {
        func span(_ ps: [Int]) -> ChordSpan {
            ChordSpan(start: 0, end: 4, chord: Chords.name(ps)!, mask: HarmonicSpace.mask(ps))
        }
        XCTAssertEqual(HarmonicSpace.chord(of: span([47, 62, 66, 69, 73]))?.symbol, "Bm7")
        XCTAssertEqual(HarmonicSpace.chord(of: span([43, 59, 62, 66, 69]))?.symbol, "Gmaj7")
        XCTAssertEqual(HarmonicSpace.chord(of: span([49, 62, 66, 69, 76]))?.symbol, "Dmaj7")
        // Without the notes, the symbol alone.
        XCTAssertEqual(HarmonicSpace.chord(of: ChordSpan(start: 0, end: 4, chord: ChordName(root: 9, quality: "m7")))?.symbol, "Am7")
    }

    func testSpellingFollowsKey() {
        let c = Chords.name([37, 53, 56, 60, 63])!
        XCTAssertEqual(c.symbol(in: HarmonicSpace.scale("F minor")), "D♭maj9".replacingOccurrences(of: "♭", with: HarmonicSpace.name(1, in: HarmonicSpace.scale("F minor")).dropFirst()))
    }

    func testSpansOverTime() {
        var t = Track(id: "k", name: "keys", colorIndex: 0)
        var notes: [Note] = []
        for (i, chord) in [[48, 52, 55], [45, 48, 52, 55], [53, 57, 60], [55, 59, 62, 65]].enumerated() {
            for p in chord { notes.append(Note(pitch: p, start: Double(i * 4), duration: 4)) }
        }
        // A quick passing note in the melody doesn't change the chord.
        notes.append(Note(pitch: 74, start: 1, duration: 0.25))
        t.clips = [Clip(id: "c", name: "c", start: 0, length: 16, notes: notes)]
        var p = Project(tempo: 120)
        p.tracks = [t]
        let spans = p.chordSpans()
        XCTAssertEqual(spans.map { $0.chord.symbol() }, ["C", "Am7", "F", "G7"])
        XCTAssertEqual(spans.map(\.start), [0, 4, 8, 12])
        XCTAssertEqual(spans.last?.end, 16)
    }

    func testTemplateChords() {
        let p = Studio.template(named: "atmospheric")!.build()
        let spans = p.chordSpans(from: 64, to: 128)
        let names = spans.map { $0.chord.symbol() }
        XCTAssertEqual(names.first, "Fm9", "\(names)")
        XCTAssertTrue(names.contains("Dbmaj9"), "\(names)")
        XCTAssertTrue(names.contains("Bbm9"), "\(names)")
    }
}
