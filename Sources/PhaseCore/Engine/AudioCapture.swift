import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation

/// An audio interface (or built-in microphone) with input channels.
public struct AudioInputDevice: Identifiable, Hashable, Sendable {
    public let id: AudioDeviceID
    public let uid: String
    public let name: String
    public let channels: Int
    public let sampleRate: Double
    /// Per-channel names the driver reports ("" when it has none).
    public let channelNames: [String]

    public func label(_ channel: Int) -> String {
        let n = channel < channelNames.count ? channelNames[channel].trimmingCharacters(in: .whitespaces) : ""
        // Drivers often name channels just "1", "2"…
        return n.isEmpty || Int(n) != nil ? "In \(channel + 1)" : n
    }
}

/// CoreAudio device queries.
public enum AudioDevices {
    public static func inputs() -> [AudioInputDevice] {
        var addr = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            let ch = inputChannels(id)
            guard ch > 0 else { return nil }
            let name = string(id, kAudioObjectPropertyName) ?? "Device \(id)"
            // Private aggregates that AVAudioEngine creates for itself.
            guard !name.hasPrefix("CADefaultDeviceAggregate") else { return nil }
            let names = (0..<ch).map { string(id, kAudioObjectPropertyElementName, scope: kAudioDevicePropertyScopeInput, element: UInt32($0 + 1)) ?? "" }
            return AudioInputDevice(id: id, uid: string(id, kAudioDevicePropertyDeviceUID) ?? "\(id)",
                                    name: name,
                                    channels: ch, sampleRate: nominalRate(id), channelNames: names)
        }
    }

    public static func defaultInputID() -> AudioDeviceID? {
        var addr = address(kAudioHardwarePropertyDefaultInputDevice)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr, id != 0 else { return nil }
        return id
    }

    /// Calls `body` on main whenever devices are added or removed.
    public static func observe(_ body: @escaping () -> Void) {
        var addr = address(kAudioHardwarePropertyDevices)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, .main) { _, _ in body() }
    }

    /// Seconds between sound reaching the input and its samples' timestamps.
    static func inputLatency(_ id: AudioDeviceID, sampleRate: Double) -> Double {
        var frames = UInt32(0)
        frames += uint32(id, kAudioDevicePropertyLatency, scope: kAudioDevicePropertyScopeInput)
        frames += uint32(id, kAudioDevicePropertySafetyOffset, scope: kAudioDevicePropertyScopeInput)
        var addr = address(kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeInput)
        var size: UInt32 = 0
        if AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 {
            var streams = [AudioStreamID](repeating: 0, count: Int(size) / MemoryLayout<AudioStreamID>.size)
            if AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &streams) == noErr, let first = streams.first {
                frames += uint32(first, kAudioStreamPropertyLatency)
            }
        }
        return Double(frames) / max(sampleRate, 1)
    }

    private static func address(_ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                                element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    private static func inputChannels(_ id: AudioDeviceID) -> Int {
        var addr = address(kAudioDevicePropertyStreamConfiguration, scope: kAudioDevicePropertyScopeInput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                               scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                               element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> String? {
        var addr = address(selector, scope: scope, element: element)
        guard AudioObjectHasProperty(id, &addr) else { return nil }
        var ref: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &ref) == noErr, let s = ref?.takeRetainedValue() else { return nil }
        return s as String
    }

    private static func uint32(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                               scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32 {
        var addr = address(selector, scope: scope)
        var v = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &v) == noErr ? v : 0
    }

    private static func nominalRate(_ id: AudioDeviceID) -> Double {
        var addr = address(kAudioDevicePropertyNominalSampleRate)
        var v = Float64(0)
        var size = UInt32(MemoryLayout<Float64>.size)
        return AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &v) == noErr ? v : 0
    }
}

/// One channel of a finished take.
public struct TakeChannel {
    public let channel: Int
    public let url: URL
    public let data: SampleData
    /// Host time stamped on the take's first sample, before input latency is removed.
    public let firstHostTime: UInt64
    /// Loudest sample in the take (0 means the input delivered pure silence).
    public var peak: Float = 1

    public init(channel: Int, url: URL, data: SampleData, firstHostTime: UInt64, peak: Float = 1) {
        self.channel = channel; self.url = url; self.data = data; self.firstHostTime = firstHostTime; self.peak = peak
    }
}

/// Captures every input channel of one device through an AUHAL unit: meters all of them, and
/// during a take streams the chosen channels to mono WAV files.
public final class AudioCapture {
    public let device: AudioInputDevice
    public let sampleRate: Double
    public let inputLatency: Double
    private var unit: AudioUnit?
    private let channels: Int
    private let maxFrames = 8192
    private let scratch: UnsafeMutablePointer<Float>
    private let abl: UnsafeMutableAudioBufferListPointer
    /// Decaying peak per channel. Written by the audio thread, read by the UI (a torn read only
    /// shows a stale meter).
    private let meters: UnsafeMutablePointer<Float>
    /// The last `recentSize` samples of every channel (a ring per channel), for live visuals.
    /// Written by the audio thread; a torn read only shows a slightly mixed frame.
    public static let recentSize = 4096
    private let recent: UnsafeMutablePointer<Float>
    private var recentW = 0
    private let take = UnfairLock<Take?>(initialState: nil)
    /// Samples per point of the live waveform drawn while a take records.
    public static let peakBucket = 256
    /// The current take's channels and the peak of each `peakBucket` samples so far, for drawing
    /// the take as it records (read on the main thread).
    private let live = UnfairLock<(channels: [Int], peaks: [[Float]])>(initialState: ([], []))
    private let writerQueue = DispatchQueue(label: "phase.capture.writer", qos: .userInitiated)
    private var writer: DispatchSourceTimer?

    /// Ring buffer shared by the audio thread (writer) and the file writer (reader), under `take`'s lock.
    final class Take {
        let channels: [Int]
        let capacity: Int
        let ring: UnsafeMutablePointer<Float>
        var written = 0
        var read = 0
        var firstHostTime: UInt64 = 0
        var dropped = 0
        // Writer-side state, touched only on the writer queue.
        var files: [AVAudioFile] = []
        var urls: [URL] = []
        var memory: [[Float]] = []
        /// Running peak of the bucket being filled, per channel (writer side).
        var peakAcc: [Float] = []
        var peakCount = 0

        init(channels: [Int], seconds: Double, sampleRate: Double) {
            self.channels = channels
            capacity = Int(seconds * sampleRate)
            ring = .allocate(capacity: capacity * max(channels.count, 1))
        }

        deinit { ring.deallocate() }
    }

    public init(device: AudioInputDevice) throws {
        self.device = device
        channels = device.channels
        scratch = .allocate(capacity: maxFrames * channels)
        abl = AudioBufferList.allocate(maximumBuffers: channels)
        meters = .allocate(capacity: channels)
        meters.initialize(repeating: 0, count: channels)
        recent = .allocate(capacity: channels * AudioCapture.recentSize)
        recent.initialize(repeating: 0, count: channels * AudioCapture.recentSize)

        var desc = AudioComponentDescription(componentType: kAudioUnitType_Output, componentSubType: kAudioUnitSubType_HALOutput,
                                             componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
        guard let comp = AudioComponentFindNext(nil, &desc) else { throw StudioError("No audio input unit available.") }
        var u: AudioUnit?
        try check(AudioComponentInstanceNew(comp, &u), "open the input unit")
        guard let unit = u else { throw StudioError("Could not open the input unit.") }
        self.unit = unit

        var on: UInt32 = 1, off: UInt32 = 0
        let u32 = UInt32(MemoryLayout<UInt32>.size)
        try check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, &on, u32), "enable input")
        try check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, &off, u32), "disable output")
        var dev = device.id
        try check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &dev,
                                       UInt32(MemoryLayout<AudioDeviceID>.size)), "select \(device.name)")

        // The same small buffer as playback, so what's played in arrives promptly. Only ever
        // smaller than the device has now: growing it (when this is also the output device)
        // stalls the playback engine.
        var current: UInt32 = 0, currentSize = u32
        AudioUnitGetProperty(unit, kAudioDevicePropertyBufferFrameSize, kAudioUnitScope_Global, 0, &current, &currentSize)
        var bufferFrames = UInt32(AudioHost.preferredBufferFrames)
        if current == 0 || bufferFrames < current {
            AudioUnitSetProperty(unit, kAudioDevicePropertyBufferFrameSize, kAudioUnitScope_Global, 0, &bufferFrames, u32)
        }

        var hw = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        try check(AudioUnitGetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 1, &hw, &size), "read the input format")
        sampleRate = hw.mSampleRate > 0 ? hw.mSampleRate : (device.sampleRate > 0 ? device.sampleRate : 48000)
        inputLatency = AudioDevices.inputLatency(device.id, sampleRate: sampleRate)

        var fmt = AudioStreamBasicDescription(mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
                                              mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
                                              mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
                                              mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0)
        try check(AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, &fmt, size), "set the capture format")
        var maxSlice = UInt32(maxFrames)
        AudioUnitSetProperty(unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &maxSlice, u32)

        var cb = AURenderCallbackStruct(inputProc: captureCallback, inputProcRefCon: Unmanaged.passUnretained(self).toOpaque())
        try check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0, &cb,
                                       UInt32(MemoryLayout<AURenderCallbackStruct>.size)), "install the capture callback")
        try check(AudioUnitInitialize(unit), "initialize \(device.name)")
        try check(AudioOutputUnitStart(unit), "start \(device.name)")
    }

    deinit {
        if let unit {
            AudioOutputUnitStop(unit)
            AudioUnitUninitialize(unit)
            AudioComponentInstanceDispose(unit)
        }
        writer?.cancel()
        scratch.deallocate()
        free(abl.unsafeMutablePointer)
        meters.deallocate()
        recent.deallocate()
    }

    /// The most recent `count` samples of `channel` (up to `recentSize`), oldest first.
    public func recentSamples(channel: Int, count: Int) -> [Float] {
        guard channel >= 0, channel < channels else { return [] }
        let n = min(count, AudioCapture.recentSize), size = AudioCapture.recentSize
        let w = recentW, base = recent + channel * size
        return (0..<n).map { base[(w - n + $0 + size) % size] }
    }

    /// Peak level per channel since the last call (decaying).
    public func levels() -> [Float] {
        (0..<channels).map { meters[$0] }
    }

    public var isTaking: Bool { take.withLock { $0 != nil } }

    /// Host time of the current take's first sample (0 before any has arrived).
    public var takeFirstHostTime: UInt64 { take.withLock { $0?.firstHostTime ?? 0 } }

    /// Peaks recorded so far on `channel` in the current take (one per `peakBucket` samples).
    public func livePeaks(channel: Int) -> [Float]? {
        live.withLock { l in l.channels.firstIndex(of: channel).map { l.peaks[$0] } }
    }

    /// Starts streaming `channels` to new files in `directory`, named by `names[channel]`.
    public func beginTake(channels list: [Int], directory: URL, names: [Int: String]) throws {
        let chans = list.filter { $0 < channels }
        guard !chans.isEmpty else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let t = Take(channels: chans, seconds: 20, sampleRate: sampleRate)
        let stamp = AudioCapture.stampFormatter.string(from: Date())
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ]
        for c in chans {
            let base = (names[c] ?? device.label(c)).replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            let url = directory.appendingPathComponent("\(base) \(stamp).wav")
            t.files.append(try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false))
            t.urls.append(url)
            t.memory.append([])
        }
        t.peakAcc = Array(repeating: 0, count: chans.count)
        live.withLock { $0 = (chans, Array(repeating: [], count: chans.count)) }
        take.withLock { $0 = t }
        let timer = DispatchSource.makeTimerSource(queue: writerQueue)
        timer.schedule(deadline: .now() + 0.05, repeating: 0.05)
        timer.setEventHandler { [weak self] in self?.drain(t) }
        timer.resume()
        writer = timer
    }

    /// Stops the take, flushes everything to disk and returns each channel's audio.
    public func endTake() -> [TakeChannel] {
        guard let t = take.withLock({ cur -> Take? in defer { cur = nil }; return cur }) else { return [] }
        defer { live.withLock { $0 = ([], []) } }
        writer?.cancel()
        writer = nil
        return writerQueue.sync {
            drain(t)
            t.files.removeAll() // closes them
            guard t.firstHostTime != 0 else { return [] }
            return t.channels.indices.map { i in
                TakeChannel(channel: t.channels[i], url: t.urls[i], data: SampleData(t.memory[i], sampleRate: sampleRate), firstHostTime: t.firstHostTime,
                            peak: t.memory[i].reduce(0) { max($0, abs($1)) })
            }
        }
    }

    /// Moves captured frames out of the ring into the files (writer queue).
    private func drain(_ t: Take) {
        var chunk: [[Float]] = []
        take.withLock { _ in
            let n = t.written - t.read
            guard n > 0 else { return }
            chunk = t.channels.indices.map { ci in
                var out = [Float](repeating: 0, count: n)
                let base = t.ring + ci * t.capacity
                for i in 0..<n { out[i] = base[(t.read + i) % t.capacity] }
                return out
            }
            t.read = t.written
        }
        guard let n = chunk.first?.count, n > 0,
              let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else { return }
        // Live waveform: one peak per bucket, carrying a partly filled bucket to the next drain.
        var fresh = [[Float]](repeating: [], count: chunk.count)
        for i in 0..<n {
            for ci in chunk.indices where ci < t.peakAcc.count { t.peakAcc[ci] = max(t.peakAcc[ci], abs(chunk[ci][i])) }
            t.peakCount += 1
            if t.peakCount == AudioCapture.peakBucket {
                for ci in chunk.indices where ci < t.peakAcc.count { fresh[ci].append(t.peakAcc[ci]); t.peakAcc[ci] = 0 }
                t.peakCount = 0
            }
        }
        live.withLock { l in for ci in fresh.indices where ci < l.peaks.count { l.peaks[ci] += fresh[ci] } }
        for (ci, samples) in chunk.enumerated() where ci < t.files.count {
            t.memory[ci].append(contentsOf: samples)
            guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)) else { continue }
            samples.withUnsafeBufferPointer { buf.floatChannelData![0].update(from: $0.baseAddress!, count: n) }
            buf.frameLength = AVAudioFrameCount(n)
            try? t.files[ci].write(from: buf)
        }
    }

    /// Audio thread: pull the input, update meters, and append armed channels to the ring.
    fileprivate func capture(_ flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>, _ ts: UnsafePointer<AudioTimeStamp>, _ frames: UInt32) -> OSStatus {
        guard let unit else { return noErr }
        let n = Int(frames)
        guard n <= maxFrames else { return noErr }
        for c in 0..<channels {
            abl[c] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(n * 4), mData: UnsafeMutableRawPointer(scratch + c * maxFrames))
        }
        let status = AudioUnitRender(unit, flags, ts, 1, frames, abl.unsafeMutablePointer)
        guard status == noErr else { return status }
        let decay = Float(pow(0.5, Double(n) / (sampleRate * 0.12)))
        for c in 0..<channels {
            let p = scratch + c * maxFrames
            var pk: Float = 0
            for i in 0..<n { pk = max(pk, abs(p[i])) }
            meters[c] = max(meters[c] * decay, pk)
            let ring = recent + c * AudioCapture.recentSize
            for i in 0..<n { ring[(recentW + i) % AudioCapture.recentSize] = p[i] }
        }
        recentW = (recentW + n) % AudioCapture.recentSize
        take.withLock { cur in
            guard let t = cur else { return }
            if t.written - t.read + n > t.capacity { t.dropped += n; return }
            if t.written == 0 { t.firstHostTime = ts.pointee.mFlags.contains(.hostTimeValid) ? ts.pointee.mHostTime : mach_absolute_time() }
            for (ci, c) in t.channels.enumerated() {
                let src = scratch + c * maxFrames, dst = t.ring + ci * t.capacity
                for i in 0..<n { dst[(t.written + i) % t.capacity] = src[i] }
            }
            t.written += n
        }
        return noErr
    }

    private static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return f
    }()
}

private func check(_ status: OSStatus, _ what: String) throws {
    guard status == noErr else { throw StudioError("Could not \(what) (error \(status)).") }
}

private let captureCallback: AURenderCallback = { refCon, flags, ts, _, frames, _ in
    Unmanaged<AudioCapture>.fromOpaque(refCon).takeUnretainedValue().capture(flags, ts, frames)
}
