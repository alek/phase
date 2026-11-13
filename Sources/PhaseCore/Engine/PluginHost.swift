import AVFoundation
import AudioToolbox
import Foundation

/// An installed Audio Unit effect, for menus and the MCP.
public struct PluginInfo: Identifiable, Hashable, Sendable {
    public var id: String { "\(type)-\(subtype)-\(maker)" }
    public let name: String
    public let manufacturer: String
    public let type: UInt32
    public let subtype: UInt32
    public let maker: UInt32

    public var ref: PluginRef { PluginRef(name: name, manufacturer: manufacturer, type: type, subtype: subtype, maker: maker) }
}

/// One loaded Audio Unit, run in place on a track's (or the master's) stereo buffers from the
/// render thread.
public final class PluginRender {
    public let unit: AUAudioUnit
    private let block: AURenderBlock
    private let abl: UnsafeMutableAudioBufferListPointer
    private let inL: UnsafeMutablePointer<Float>, inR: UnsafeMutablePointer<Float>
    private var frames = 0
    private var sampleTime = 0.0
    private var pull: AURenderPullInputBlock!
    static let maxFrames = 4096

    init(unit: AUAudioUnit) {
        self.unit = unit
        block = unit.renderBlock
        abl = AudioBufferList.allocate(maximumBuffers: 2)
        inL = .allocate(capacity: PluginRender.maxFrames)
        inR = .allocate(capacity: PluginRender.maxFrames)
        let l = inL, r = inR
        pull = { _, _, count, _, data in
            let list = UnsafeMutableAudioBufferListPointer(data)
            let bytes = Int(count) * 4
            for c in 0..<list.count {
                let src = c == 0 ? l : r
                if let dst = list[c].mData { memcpy(dst, src, bytes) } else { list[c].mData = UnsafeMutableRawPointer(src) }
                list[c].mDataByteSize = UInt32(bytes)
            }
            return noErr
        }
    }

    deinit {
        free(abl.unsafeMutablePointer)
        inL.deallocate(); inR.deallocate()
    }

    /// Processes `n` frames of `l`/`r` in place; on an error the dry signal passes through.
    func process(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ n: Int) {
        guard n <= PluginRender.maxFrames else { return }
        memcpy(inL, l, n * 4); memcpy(inR, r, n * 4)
        abl[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(n * 4), mData: UnsafeMutableRawPointer(l))
        abl[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(n * 4), mData: UnsafeMutableRawPointer(r))
        var flags = AudioUnitRenderActionFlags()
        var ts = AudioTimeStamp()
        ts.mSampleTime = sampleTime
        ts.mFlags = .sampleTimeValid
        let status = block(&flags, &ts, AUAudioFrameCount(n), 0, abl.unsafeMutablePointer, pull)
        if status != noErr {
            memcpy(l, inL, n * 4); memcpy(r, inR, n * 4)
        } else {
            // Units may hand back their own buffers instead of filling ours.
            if let p = abl[0].mData, p != UnsafeMutableRawPointer(l) { memcpy(l, p, n * 4) }
            if let p = abl[1].mData, p != UnsafeMutableRawPointer(r) { memcpy(r, p, n * 4) }
        }
        sampleTime += Double(n)
    }

    /// Instantiates and prepares a unit for stereo float at `sampleRate`, restoring `state`.
    static func load(_ ref: PluginRef, sampleRate: Double, tempo: TempoBox, offline: Bool = false) async throws -> PluginRender {
        let desc = AudioComponentDescription(componentType: ref.type, componentSubType: ref.subtype, componentManufacturer: ref.maker,
                                             componentFlags: 0, componentFlagsMask: 0)
        let unit: AUAudioUnit = try await withCheckedThrowingContinuation { cont in
            AUAudioUnit.instantiate(with: desc, options: []) { u, error in
                if let u { cont.resume(returning: u) } else {
                    cont.resume(throwing: error ?? StudioError("\(ref.name) couldn't be loaded."))
                }
            }
        }
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else {
            throw StudioError("Unsupported sample rate.")
        }
        guard unit.inputBusses.count > 0, unit.outputBusses.count > 0 else {
            throw StudioError("\(ref.name) isn't an effect with an audio input.")
        }
        do {
            try unit.inputBusses[0].setFormat(format)
            try unit.outputBusses[0].setFormat(format)
        } catch {
            throw StudioError("\(ref.name) doesn't support stereo at \(Int(sampleRate)) Hz.")
        }
        unit.maximumFramesToRender = AUAudioFrameCount(PluginRender.maxFrames)
        unit.isRenderingOffline = offline
        unit.musicalContextBlock = { tempoOut, sigNum, sigDen, beatOut, _, _ in
            tempoOut?.pointee = tempo.value
            sigNum?.pointee = 4; sigDen?.pointee = 4
            beatOut?.pointee = 0
            return true
        }
        if let data = ref.state, let state = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            unit.fullStateForDocument = state
        }
        try unit.allocateRenderResources()
        return PluginRender(unit: unit)
    }

    /// The unit's settings for saving.
    func state() -> Data? {
        guard let s = unit.fullStateForDocument ?? unit.fullState else { return nil }
        return try? PropertyListSerialization.data(fromPropertyList: s, format: .binary, options: 0)
    }
}

/// Tempo the plugins read for tempo-synced effects.
final class TempoBox: @unchecked Sendable {
    var value = 120.0
}

/// The engine's processor for a plugin slot: passes the signal through until its unit is loaded.
final class PluginFX: EffectProcessor {
    var render: PluginRender?
    func update(_ s: EffectSlot, ctx: RenderContext) {}
    func process(_ l: Buf, _ r: Buf, _ n: Int) { render?.process(l, r, n) }
}

/// Loads the Audio Units the project's chains use, keeps one per slot, and saves their settings.
@MainActor
public final class PluginHost: ObservableObject {
    /// Loaded units by effect slot id.
    @Published public private(set) var renders: [String: PluginRender] = [:]
    /// Slots whose plugin couldn't be loaded, with why.
    @Published public private(set) var failures: [String: String] = [:]
    private var loading: Set<String> = []
    let tempo = TempoBox()
    var sampleRate = 48000.0
    /// Called when a unit finishes loading, so the engine picks it up.
    var onChange: (() -> Void)?

    /// Every Audio Unit effect installed on this Mac, by manufacturer then name.
    public static func available() -> [PluginInfo] {
        var out: [PluginInfo] = []
        for type in [kAudioUnitType_Effect, kAudioUnitType_MusicEffect] {
            let desc = AudioComponentDescription(componentType: type, componentSubType: 0, componentManufacturer: 0, componentFlags: 0, componentFlagsMask: 0)
            for c in AVAudioUnitComponentManager.shared().components(matching: desc) {
                let d = c.audioComponentDescription
                out.append(PluginInfo(name: c.name, manufacturer: c.manufacturerName, type: d.componentType,
                                      subtype: d.componentSubType, maker: d.componentManufacturer))
            }
        }
        return out.sorted { ($0.manufacturer.lowercased(), $0.name.lowercased()) < ($1.manufacturer.lowercased(), $1.name.lowercased()) }
    }

    /// Plugin slots of every chain in `p`.
    static func slots(_ p: Project) -> [EffectSlot] {
        (p.tracks.flatMap(\.effects) + p.masterEffects + p.busList.flatMap(\.effects)).filter { $0.kind == .plugin && $0.plugin != nil }
    }

    /// Loads units for new plugin slots and drops those whose slot is gone.
    func sync(_ p: Project) {
        tempo.value = p.tempo
        let slots = Self.slots(p)
        let ids = Set(slots.map(\.id))
        for id in renders.keys where !ids.contains(id) { renders[id] = nil }
        for id in failures.keys where !ids.contains(id) { failures[id] = nil }
        for slot in slots where renders[slot.id] == nil && failures[slot.id] == nil && !loading.contains(slot.id) {
            let ref = slot.plugin!, id = slot.id, sr = sampleRate, tempo = tempo
            loading.insert(id)
            Task { @MainActor in
                do {
                    let r = try await PluginRender.load(ref, sampleRate: sr, tempo: tempo)
                    self.loading.remove(id)
                    self.renders[id] = r
                } catch {
                    self.loading.remove(id)
                    self.failures[id] = error.localizedDescription
                }
                self.onChange?()
            }
        }
    }

    public func isLoading(_ slotID: String) -> Bool { loading.contains(slotID) }

    public func unit(_ slotID: String) -> AUAudioUnit? { renders[slotID]?.unit }

    /// Current settings of every loaded unit, by slot id.
    func states() -> [String: Data] {
        renders.compactMapValues { $0.state() }
    }

    /// Fresh units for an offline render (the live ones keep playing), with the current settings.
    nonisolated static func offlineRenders(_ slots: [EffectSlot], sampleRate: Double, tempo: Double) async -> [String: PluginRender] {
        let box = TempoBox()
        box.value = tempo
        var out: [String: PluginRender] = [:]
        for slot in slots {
            guard let ref = slot.plugin, let r = try? await PluginRender.load(ref, sampleRate: sampleRate, tempo: box, offline: true) else { continue }
            out[slot.id] = r
        }
        return out
    }
}
