import AVFoundation
import Foundation

public enum OfflineRenderer {
    /// Renders `project` from `startBeat` to `endBeat` plus `tail` seconds on a private engine.
    /// Writes a WAV to `url` if given (24-bit, or 16-bit with noise-shaped dither), and returns
    /// loudness/spectral analysis.
    public static func render(_ project: Project, startBeat: Double, endBeat: Double, tail: Double,
                              sampleRate: Double = 48000, url: URL? = nil, bitDepth: Int = 24, plugins: [String: PluginRender] = [:]) throws -> MixAnalysis {
        let compiled = CompiledProject(project, plugins: plugins).linear()
        let core = EngineCore(sampleRate: sampleRate)
        core.handle(.load(compiled))
        core.handle(.seek(startBeat))
        core.handle(.play)
        core.resetAnalysis()

        let seconds = max(compiled.tempoMap.seconds(from: startBeat, to: endBeat), 0)
        let musicFrames = Int(seconds * sampleRate)
        let totalFrames = musicFrames + Int(max(tail, 0) * sampleRate)
        let block = 4096

        var file: AVAudioFile?
        if let url {
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: bitDepth == 16 ? 16 : 24, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ]
            try? FileManager.default.removeItem(at: url)
            file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        }
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(block)) else {
            throw ParamError("Could not allocate render buffer.")
        }
        var dither = bitDepth == 16 ? Dither(bits: 16) : nil
        var done = 0
        var stopped = false
        while done < totalFrames {
            var n = min(block, totalFrames - done)
            if !stopped && done + n >= musicFrames {
                n = max(musicFrames - done, 0)
                if n == 0 {
                    core.handle(.stop)
                    stopped = true
                    continue
                }
            }
            let l = buffer.floatChannelData![0], r = buffer.floatChannelData![1]
            core.render(frames: n, left: l, right: r)
            buffer.frameLength = AVAudioFrameCount(n)
            if file != nil, dither != nil { dither!.process(l, n, channel: 0); dither!.process(r, n, channel: 1) }
            try file?.write(from: buffer)
            done += n
        }
        return core.analysisResult()
    }
}
