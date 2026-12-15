import XCTest
@testable import PhaseCore

@MainActor
final class ClipSelectionTests: XCTestCase {
    /// Two tracks, a 4-beat clip on each at beat 0, and the loop following the song.
    private func studio() -> (Studio, [String]) {
        let s = Studio(audio: false, midi: false, project: Project(name: "T"))
        _ = try! s.addTrack(preset: "Init Saw")
        _ = try! s.addTrack(preset: "Init Saw")
        let a = s.addClip(track: 0, start: 0, length: 4)
        let b = s.addClip(track: 1, start: 0, length: 4)
        s.loopWholeSong()
        return (s, [a, b])
    }

    func testLoopAndReturnFollowTheSongsStart() {
        let (s, ids) = studio()
        XCTAssertEqual(s.project.loopStart, 0)
        try! s.moveClips(Set(ids), by: 8)
        XCTAssertEqual(s.project.loopStart, 8)
        XCTAssertEqual(s.project.loopEnd, 12)
        s.seek(0)
        s.returnToStart()
        XCTAssertEqual(s.live.beat, 8)
        s.returnToStart(zero: true)
        XCTAssertEqual(s.live.beat, 0)
        // Trimming the first clip's start later moves the start with it.
        try! s.trimClips(Set(ids), start: 2)
        XCTAssertEqual(s.project.loopStart, 10)
        // Play from before the song starts at the song's start.
        s.seek(0)
        s.togglePlay()
        XCTAssertEqual(s.live.beat, 10)
        s.stop()
    }

    func testSelectingSeveralClipsAndMovingThemTogether() {
        let (s, ids) = studio()
        s.selectedClipID = ids[0]
        s.toggleClipSelection(ids[1])
        XCTAssertEqual(s.selectedClips, Set(ids))
        XCTAssertTrue(s.isClipSelected(ids[0]))
        // Picking another clip on its own ends the multiple selection.
        s.selectedClipID = ids[0]
        XCTAssertEqual(s.selectedClips, Set(ids))
        s.selectedClipID = nil
        XCTAssertTrue(s.selectedClipIDs.isEmpty)

        // The group stops at beat 0 and at the last track, keeping its shape.
        try! s.moveClips(Set(ids), by: 4)
        try! s.moveClips([ids[0]], by: 2)
        try! s.moveClips(Set(ids), by: -10, tracks: 1)
        XCTAssertEqual(s.clip(ids[0])?.start, 2)
        XCTAssertEqual(s.clip(ids[1])?.start, 0)
        XCTAssertEqual(s.project.clipLocation(id: ids[0])?.track, 0)
        s.undo()
        XCTAssertEqual(s.clip(ids[0])?.start, 6, "one undo step")
        XCTAssertEqual(s.clip(ids[1])?.start, 4)

        try! s.trimClips(Set(ids), end: -1)
        XCTAssertEqual(s.clip(ids[0])?.length, 3)
        XCTAssertEqual(s.clip(ids[1])?.length, 3)

        let copies = try! s.duplicateClips(Set(ids), by: 8, tracks: 1)
        XCTAssertEqual(copies.count, 2)
        XCTAssertEqual(s.selectedClips, Set(copies))
        XCTAssertEqual(s.project.tracks.map(\.clips.count), [2, 2], "the group stops at the last track")

        s.removeClips(Set(copies))
        XCTAssertEqual(s.project.tracks.flatMap(\.clips).count, 2)
        XCTAssertTrue(s.selectedClipIDs.isEmpty)
    }
}
