import CoreMIDI
import Foundation

public struct MIDIDestination: Identifiable, Hashable, Sendable {
    public var id: String { name }
    public let name: String
    public let isVirtual: Bool
    let endpoint: MIDIEndpointRef
}

/// Owns the CoreMIDI client, output port, and Phase's own virtual source.
/// Create on the main thread; `onChange` fires on main when devices come and go.
public final class MIDIHub {
    public static let virtualName = "Phase Virtual Out"

    private var client = MIDIClientRef()
    private(set) var port = MIDIPortRef()
    private(set) var virtualSource = MIDIEndpointRef()
    private var inPort = MIDIPortRef()
    private var connected = Set<MIDIEndpointRef>()
    public var onChange: (() -> Void)?
    /// Note on/off from any connected MIDI source, delivered on main. Velocity 0...1 (0 means note
    /// off), channel 1–16, and the mach host time the note arrived.
    public var onNoteInput: ((_ pitch: Int, _ velocity: Double, _ channel: Int, _ hostTime: UInt64, _ targets: [String]) -> Void)?
    /// Plays a note at once, on the MIDI thread, before `onNoteInput` reaches main: returns the
    /// track ids it went to. Set once, before notes arrive.
    public var route: (@Sendable (_ pitch: Int, _ velocity: Double, _ channel: Int) -> [String])?

    public init?() {
        let status = MIDIClientCreateWithBlock("Phase" as CFString, &client) { [weak self] note in
            if note.pointee.messageID == .msgSetupChanged {
                DispatchQueue.main.async {
                    self?.connectSources()
                    self?.onChange?()
                }
            }
        }
        guard status == noErr else { return nil }
        MIDIOutputPortCreate(client, "Phase Out" as CFString, &port)
        MIDISourceCreateWithProtocol(client, MIDIHub.virtualName as CFString, ._1_0, &virtualSource)
        MIDIInputPortCreateWithProtocol(client, "Phase In" as CFString, ._1_0, &inPort) { [weak self] list, _ in
            self?.receive(list)
        }
        connectSources()
    }

    /// Names of the MIDI sources (keyboards, controllers) currently feeding the input port.
    public func inputNames() -> [String] {
        connected.map { MIDIHub.displayName($0) }.sorted()
    }

    private func connectSources() {
        var live = Set<MIDIEndpointRef>()
        for i in 0..<MIDIGetNumberOfSources() {
            let src = MIDIGetSource(i)
            guard src != 0, src != virtualSource else { continue } // never listen to our own output
            live.insert(src)
            if !connected.contains(src) { MIDIPortConnectSource(inPort, src, nil) }
        }
        for gone in connected.subtracting(live) { MIDIPortDisconnectSource(inPort, gone) }
        connected = live
    }

    private func receive(_ list: UnsafePointer<MIDIEventList>) {
        var events: [(Int, Double, Int, UInt64, [String])] = []
        let route = self.route
        for packet in list.unsafeSequence() {
            let count = Int(packet.pointee.wordCount)
            let stamp = packet.pointee.timeStamp != 0 ? packet.pointee.timeStamp : mach_absolute_time()
            withUnsafeBytes(of: packet.pointee.words) { raw in
                let words = raw.bindMemory(to: UInt32.self)
                for i in 0..<min(count, words.count) {
                    let w = words[i]
                    guard w >> 28 == 0x2 else { continue } // MIDI 1.0 channel voice
                    let status = (w >> 16) & 0xF0, note = Int((w >> 8) & 0x7F), vel = Int(w & 0x7F)
                    let channel = Int((w >> 16) & 0x0F) + 1
                    // Note-on with velocity 0 is a note-off.
                    let v: Double
                    if status == 0x90 { v = Double(vel) / 127 } else if status == 0x80 { v = 0 } else { continue }
                    // Straight to the engine from here: the main thread only does the bookkeeping.
                    let targets = route?(note, v, channel) ?? []
                    events.append((note, v, channel, stamp, targets))
                }
            }
        }
        guard !events.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            for (p, v, c, t, ids) in events { self?.onNoteInput?(p, v, c, t, ids) }
        }
    }

    deinit {
        if virtualSource != 0 { MIDIEndpointDispose(virtualSource) }
        if client != 0 { MIDIClientDispose(client) }
    }

    /// Phase's virtual source first, then every system MIDI destination.
    public func destinations() -> [MIDIDestination] {
        var out = [MIDIDestination(name: MIDIHub.virtualName, isVirtual: true, endpoint: virtualSource)]
        for i in 0..<MIDIGetNumberOfDestinations() {
            let e = MIDIGetDestination(i)
            guard e != 0 else { continue }
            out.append(MIDIDestination(name: MIDIHub.displayName(e), isVirtual: false, endpoint: e))
        }
        return out
    }

    /// Exact, then case-insensitive, then substring match.
    public func resolve(_ name: String) -> MIDIDestination? {
        let all = destinations()
        let lower = name.lowercased()
        return all.first { $0.name == name }
            ?? all.first { $0.name.lowercased() == lower }
            ?? all.first { $0.name.lowercased().contains(lower) }
    }

    static func displayName(_ obj: MIDIObjectRef) -> String {
        var s: Unmanaged<CFString>?
        if MIDIObjectGetStringProperty(obj, kMIDIPropertyDisplayName, &s) == noErr, let v = s?.takeRetainedValue() {
            return v as String
        }
        return "MIDI \(obj)"
    }
}

/// Resolved route for the audio thread.
struct MIDITarget: Equatable {
    var endpoint: MIDIEndpointRef
    var isVirtual: Bool
    var channel: UInt8
}

/// Sends MIDI 1.0 messages (as UMP) from the render thread without allocating.
public final class MIDISender {
    let port: MIDIPortRef
    private let buffer: UnsafeMutableRawPointer
    private static let bufferSize = 256
    /// Host time for the block being rendered (0 = now). Set by the engine per block.
    var time: MIDITimeStamp = 0

    init(port: MIDIPortRef) {
        self.port = port
        buffer = .allocate(byteCount: MIDISender.bufferSize, alignment: 8)
    }

    deinit { buffer.deallocate() }

    func send(_ t: MIDITarget, status: UInt8, _ d1: UInt8, _ d2: UInt8) {
        // UMP type 2 (MIDI 1.0 channel voice), group 0.
        var word = (UInt32(0x2) << 28) | (UInt32(status | (t.channel & 0x0F)) << 16) | (UInt32(d1 & 0x7F) << 8) | UInt32(d2 & 0x7F)
        let list = buffer.assumingMemoryBound(to: MIDIEventList.self)
        let packet = MIDIEventListInit(list, ._1_0)
        guard MIDIEventListAdd(list, MIDISender.bufferSize, packet, time, 1, &word) != nil else { return }
        if t.isVirtual {
            MIDIReceivedEventList(t.endpoint, list)
        } else {
            MIDISendEventList(port, t.endpoint, list)
        }
    }

    func noteOn(_ t: MIDITarget, pitch: Int, velocity: Double) {
        send(t, status: 0x90, UInt8(clamping: pitch), UInt8(max(1, min(127, Int((velocity * 127).rounded())))))
    }

    func noteOff(_ t: MIDITarget, pitch: Int) {
        send(t, status: 0x80, UInt8(clamping: pitch), 0)
    }

    func allNotesOff(_ t: MIDITarget) {
        send(t, status: 0xB0, 123, 0)
    }
}
