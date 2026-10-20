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

    static let ticksPerSecond: Double = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return 1e9 * Double(tb.denom) / Double(tb.numer)
    }()

    /// Enables MIDI output from the render thread through `hub`'s port.
    public func attachMIDI(_ hub: MIDIHub) {
        core.send(.attachMIDI(MIDISender(port: hub.port), latency: engine.outputNode.presentationLatency))
    }

    public init() {
        let hwRate = engine.outputNode.outputFormat(forBus: 0).sampleRate
        let sr = hwRate > 0 ? hwRate : 48000
        core = EngineCore(sampleRate: sr)
        let format = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 2)!
        let core = self.core
        let scratch = UnsafeMutablePointer<Float>.allocate(capacity: 8192)
        source = AVAudioSourceNode(format: format) { _, ts, frameCount, abl -> OSStatus in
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
    }

    public func start() {
        do {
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
