import PhaseCore
import SwiftUI

/// Plays the selected track from the computer keyboard, laid out like a piano:
/// A W S E D F T G Y H U J K O L P ; ' span C to F an octave up. Z/X shift octaves, C/V change velocity.
@MainActor
final class MusicalTyping: ObservableObject {
    /// Key code → semitone above the base C (ANSI positions, so it works on any layout).
    static let keyMap: [UInt16: Int] = [
        0: 0, 13: 1, 1: 2, 14: 3, 2: 4, 3: 5, 17: 6, 5: 7, 16: 8, 4: 9, 32: 10, 38: 11,
        40: 12, 31: 13, 37: 14, 35: 15, 41: 16, 39: 17,
    ]
    static let letters: [Int: String] = [
        0: "A", 1: "W", 2: "S", 3: "E", 4: "D", 5: "F", 6: "T", 7: "G", 8: "Y", 9: "H", 10: "U", 11: "J",
        12: "K", 13: "O", 14: "L", 15: "P", 16: ";", 17: "'",
    ]

    @Published var octaveShift = 0
    @Published var velocity = 0.8
    private var down: [UInt16: (track: String, pitch: Int)] = [:]

    /// Lowest pitch played by "A": C4 for instruments, C2 (kick) for drum kits.
    func base(drums: Bool) -> Int { (drums ? 36 : 60) + 12 * octaveShift }

    func letter(for pitch: Int, drums: Bool) -> String? { MusicalTyping.letters[pitch - base(drums: drums)] }

    /// Returns true if the key was consumed.
    func keyDown(_ code: UInt16, isRepeat: Bool, studio: Studio) -> Bool {
        switch code {
        case 6: if !isRepeat { octaveShift = max(-3, octaveShift - 1) }; return true      // Z
        case 7: if !isRepeat { octaveShift = min(3, octaveShift + 1) }; return true       // X
        case 8: velocity = max(0.1, (velocity * 10 - 1).rounded() / 10); return true        // C
        case 9: velocity = min(1, (velocity * 10 + 1).rounded() / 10); return true        // V
        default: break
        }
        guard let offset = MusicalTyping.keyMap[code], let track = studio.selectedTrack else { return false }
        if isRepeat || down[code] != nil { return true }
        let pitch = base(drums: track.patch.engine == .drums) + offset
        guard (0...127).contains(pitch) else { return true }
        down[code] = (track.id, pitch)
        studio.noteOn(track: track.id, pitch: pitch, velocity: velocity)
        return true
    }

    func keyUp(_ code: UInt16, studio: Studio) -> Bool {
        guard let held = down.removeValue(forKey: code) else { return MusicalTyping.keyMap[code] != nil }
        studio.noteOff(track: held.track, pitch: held.pitch)
        return true
    }

    func releaseAll(studio: Studio) {
        for (_, h) in down { studio.noteOff(track: h.track, pitch: h.pitch) }
        down.removeAll()
    }
}
