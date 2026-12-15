import AVFoundation
import Foundation

/// Hosts an `EngineCore` inside AVAudioEngine via a source node.
public final class AudioHost {
    public let core: EngineCore
    private let engine = AVAudioEngine()
    private var source: AVAudioSourceNode!
    private var configObserver: NSObjectProtocol?
    public private(set) var running = false
    public private(set) var lastError: String?
    /// Render callbacks so far, counted on the audio thread; the watchdog checks it moves.
    private let renderTicks: UnsafeMutablePointer<UInt64> = {
        let p = UnsafeMutablePointer<UInt64>.allocate(capacity: 1)
        p.initialize(to: 0)
        return p
    }()
    private var lastTicks: UInt64 = 0
    private var stalledSince: TimeInterval?
    /// Times the watchdog had to restart the engine.
    public private(set) var restarts = 0

    static let ticksPerSecond: Double = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return 1e9 * Double(tb.denom) / Double(tb.numer)
    }()

    private weak var midiHub: MIDIHub?

    /// Enables MIDI output from the render thread through `hub`'s port.
    public func attachMIDI(_ hub: MIDIHub) {
        midiHub = hub
        core.send(.attachMIDI(MIDISender(port: hub.port), latency: engine.outputNode.presentationLatency))
    }

    /// Hardware buffer sizes offered (frames). Smaller is less delay between a key and its sound,
    /// at more CPU; a busy project may crackle at 32 or 64.
    public static let bufferChoices = [32, 64, 128, 256, 512, 1024]
    public static let bufferDefaultsKey = "audioBufferFrames"
    /// The buffer size asked for (Settings), 128 frames unless changed.
    public static var preferredBufferFrames: Int {
        let v = UserDefaults.standard.integer(forKey: bufferDefaultsKey)
        return bufferChoices.contains(v) ? v : 128
    }

    /// The output device's buffer, in frames (what the hardware actually granted).
    public var bufferFrames: Int {
        guard let au = engine.outputNode.audioUnit else { return 0 }
        var v: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
        AudioUnitGetProperty(au, kAudioDevicePropertyBufferFrameSize, kAudioUnitScope_Global, 0, &v, &size)
        return Int(v)
    }

    /// Asks the output device for `frames` per buffer (clamped to what it supports) and stores the choice.
    /// The engine restarts around the change: a running AVAudioEngine whose device buffer grows
    /// stops calling its render block for good (no error, no notification, still "running").
    public func setBufferFrames(_ frames: Int) {
        UserDefaults.standard.set(frames, forKey: Self.bufferDefaultsKey)
        restart()
        if let hub = midiHub { attachMIDI(hub) } // presentation latency follows the buffer
    }

    public func restart() {
        engine.stop()
        start()
    }

    /// Called about 30 times a second (Studio's poll): when the render callback has stopped
    /// advancing for half a second, restarts the engine. Something else in the process growing
    /// the device's buffer (an input opened on the same interface, a Bluetooth headset switching
    /// modes), a failed restart after a device change, or sleep could otherwise leave the engine
    /// silently dead, with play and seek queued forever.
    public func watchdog(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        let t = renderTicks.pointee
        if t != lastTicks { lastTicks = t; stalledSince = nil; return }
        guard let since = stalledSince else { stalledSince = now; return }
        if now - since > 0.5 {
            stalledSince = now
            restarts += 1
            restart()
        }
    }

    private func applyBufferSize() {
        guard let au = engine.outputNode.audioUnit else { return }
        var frames = UInt32(Self.preferredBufferFrames)
        AudioUnitSetProperty(au, kAudioDevicePropertyBufferFrameSize, kAudioUnitScope_Global, 0, &frames, UInt32(MemoryLayout<UInt32>.size))
    }

    public init() {
        let hwRate = engine.outputNode.outputFormat(forBus: 0).sampleRate
        let sr = hwRate > 0 ? hwRate : 48000
        core = EngineCore(sampleRate: sr)
        let format = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 2)!
        let core = self.core
        let scratch = UnsafeMutablePointer<Float>.allocate(capacity: 8192)
        let ticks = renderTicks
        source = AVAudioSourceNode(format: format) { _, ts, frameCount, abl -> OSStatus in
            ticks.pointee &+= 1
            let hostTime = ts.pointee.mFlags.contains(.hostTimeValid) ? ts.pointee.mHostTime : 0
            let list = UnsafeMutableAudioBufferListPointer(abl)
            guard let l = list[0].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            let r = list.count > 1 ? (list[1].mData?.assumingMemoryBound(to: Float.self) ?? scratch) : scratch
            let total = Int(frameCount)
            var done = 0
            while done < total {
                let n = min(8192, total - done)
                let t = hostTime == 0 ? 0 : hostTime + UInt64(Double(done) / sr * AudioHost.ticksPerSecond)
                core.render(frames: n, left: l + done, right: (r == scratch ? scratch : r + done), hostTime: t)
                done += n
            }
            return noErr
        }
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = 1
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            self?.start()
        }
        start()
    }

    deinit {
        if let o = configObserver { NotificationCenter.default.removeObserver(o) }
        engine.stop()
        renderTicks.deallocate()
    }

    public func start() {
        do {
            applyBufferSize()
            // Headroom, so a device buffer that later grows past the one asked for (up to 4096)
            // keeps rendering instead of stalling the engine.
            if let au = engine.outputNode.audioUnit {
                var maxFrames: UInt32 = 4096
                AudioUnitSetProperty(au, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &maxFrames, UInt32(MemoryLayout<UInt32>.size))
            }
            engine.prepare()
            try engine.start()
            running = true
            lastError = nil
        } catch {
            running = false
            lastError = error.localizedDescription
        }
    }
}
