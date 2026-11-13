import AVFoundation
import Foundation

/// Mono samples in memory, readable from the audio thread without locks or allocation.
public final class SampleData: @unchecked Sendable {
    public let sampleRate: Double
    public let count: Int
    let samples: UnsafeMutablePointer<Float>
    /// Peak of each `peakBlock` samples, for drawing waveforms.
    public let peaks: [Float]
    public static let peakBlock = 256

    public init(_ data: [Float], sampleRate: Double) {
        self.sampleRate = sampleRate
        count = data.count
        // One guard sample so interpolation can always read k + 1.
        let buf = UnsafeMutablePointer<Float>.allocate(capacity: count + 1)
        data.withUnsafeBufferPointer { if let base = $0.baseAddress { buf.initialize(from: base, count: data.count) } }
        buf[count] = 0
        samples = buf
        var p: [Float] = []
        p.reserveCapacity(count / SampleData.peakBlock + 1)
        var i = 0
        while i < count {
            let end = min(i + SampleData.peakBlock, count)
            var m: Float = 0
            for k in i..<end { m = max(m, abs(samples[k])) }
            p.append(m)
            i = end
        }
        peaks = p
    }

    deinit { samples.deallocate() }

    public var seconds: Double { Double(count) / sampleRate }
}

/// Audio files loaded for playback, keyed by path. Entries stay loaded for the session, so the
/// audio thread never frees a buffer it might still be reading.
public enum AudioPool {
    private static let cache = UnfairLock<[String: SampleData]>(initialState: [:])
    private static let missing = UnfairLock<Set<String>>(initialState: [])

    public static func insert(_ data: SampleData, path: String) {
        cache.withLock { $0[path] = data }
        missing.withLock { _ = $0.remove(path) }
    }

    /// Cached samples for `path`, loading (and mixing to mono) on first use. Nil if unreadable.
    public static func data(_ path: String) -> SampleData? {
        if let d = cache.withLock({ $0[path] }) { return d }
        if missing.withLock({ $0.contains(path) }) { return nil }
        guard let d = load(URL(fileURLWithPath: path)) else {
            missing.withLock { _ = $0.insert(path) }
            return nil
        }
        insert(d, path: path)
        return d
    }

    private static func load(_ url: URL) -> SampleData? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let format = file.processingFormat
        let frames = AVAudioFrameCount(file.length)
        guard frames > 0, let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              (try? file.read(into: buf)) != nil, let ch = buf.floatChannelData else { return nil }
        let n = Int(buf.frameLength), channels = Int(format.channelCount)
        var mono = [Float](repeating: 0, count: n)
        let scale = 1 / Float(channels)
        for c in 0..<channels {
            let src = ch[c]
            for i in 0..<n { mono[i] += src[i] * scale }
        }
        return SampleData(mono, sampleRate: format.sampleRate)
    }
}
