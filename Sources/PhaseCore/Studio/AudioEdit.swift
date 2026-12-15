import AVFoundation
import Foundation

/// Processing that rewrites a clip's audio into a new file (the original stays on disk, so undo
/// brings it back). Gain, fades, trimming and splitting don't touch the audio: see `setAudioClip`,
/// `trimClip`, `splitClip`.
public enum AudioOp: String, CaseIterable, Sendable {
    case normalize, gain, reverse, invert
    case removeDC = "remove_dc"
    case denoise, dehum, declick, highpass, lowpass
    case stripSilence = "strip_silence"
    case trimSilence = "trim_silence"
    case stretch, pitch, speed, effect, consolidate

    public var title: String {
        switch self {
        case .normalize: return "Normalize"
        case .gain: return "Gain"
        case .reverse: return "Reverse"
        case .invert: return "Invert Polarity"
        case .removeDC: return "Remove DC Offset"
        case .denoise: return "Reduce Noise"
        case .dehum: return "Remove Hum"
        case .declick: return "Remove Clicks"
        case .highpass: return "High-pass"
        case .lowpass: return "Low-pass"
        case .stripSilence: return "Strip Silence"
        case .trimSilence: return "Trim Silence"
        case .stretch: return "Time Stretch"
        case .pitch: return "Pitch Shift"
        case .speed: return "Change Speed"
        case .effect: return "Render Effect"
        case .consolidate: return "Consolidate"
        }
    }

    /// What it does and its parameters, for the agent.
    public var summary: String {
        switch self {
        case .normalize: return "scale so the peak hits peak_db (default -1)"
        case .gain: return "change the level by db (written into the audio; set_audio_clip gain_db is the non-destructive version)"
        case .reverse: return "play backwards"
        case .invert: return "flip polarity"
        case .removeDC: return "remove DC offset (5 Hz high-pass)"
        case .denoise: return "spectral noise reduction: reduction_db (12), sensitivity 0-1 (0.5); learns the noise from noise_start..noise_end seconds into the clip, or from its quietest tenth"
        case .dehum: return "notch out mains hum: freq 50 or 60 (default: whichever is louder), harmonics (6), q (30)"
        case .declick: return "find and bridge clicks and pops: sensitivity 0-1 (0.5)"
        case .highpass: return "24 dB/oct high-pass at freq (80 Hz): rumble, handling noise"
        case .lowpass: return "24 dB/oct low-pass at freq (8000 Hz): hiss, harshness"
        case .stripSilence: return "silence everything below threshold_db (-45) for longer than hold_ms (80), with short fades"
        case .trimSilence: return "move the clip's edges in to the first and last sound above threshold_db (default: 18 dB over the noise floor, at least -50); non-destructive"
        case .stretch: return "change the length by ratio (2 = twice as long) keeping the pitch; or to_beats for a target length"
        case .pitch: return "shift the pitch by semitones keeping the length"
        case .speed: return "varispeed by ratio (2 = twice as fast and an octave up; the clip gets shorter)"
        case .effect: return "render any effect into the audio: kind (e.g. reverb, glitch, tape, parametric), params, tail seconds for reverb/delay tails"
        case .consolidate: return "write clip gain and fades into the audio and reset them"
        }
    }
}

extension Studio {
    // MARK: Reading

    /// The samples a clip plays (from its offset, for its length) and the file's sample rate.
    public func audioClipSamples(_ id: String) throws -> (samples: [Float], sampleRate: Double, clip: Clip) {
        guard let clip = clip(id) else { throw StudioError("No clip '\(id)'. Call get_project to list clip ids.") }
        guard let region = clip.audio else { throw StudioError("Clip '\(clip.name)' has notes, not audio. Audio editing works on recorded clips.") }
        guard let data = AudioPool.data(region.file) else { throw StudioError("Can't read the audio file \(region.file).") }
        let from = max(0, Int(region.offset * data.sampleRate))
        let count = min(data.count - from, Int(project.seconds(from: clip.start, to: clip.end) * data.sampleRate))
        guard count > 0 else { return ([], data.sampleRate, clip) }
        let samples = Array(UnsafeBufferPointer(start: data.samples + from, count: count))
        return (samples, data.sampleRate, clip)
    }

    public func analyzeAudioClip(_ id: String) throws -> AudioAnalysis {
        let (x, sr, _) = try audioClipSamples(id)
        return AudioDSP.analyze(x, sr: sr)
    }

    // MARK: Importing

    /// Puts an audio file (wav, aiff, mp3, m4a, caf…) on an audio track as a clip, mixed to mono.
    /// Without a track, a new audio track named after the file is made. Returns the clip id.
    @discardableResult
    public func importAudio(path: String, track: Int? = nil, start: Double? = nil) throws -> String {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        guard let data = AudioPool.data(url.path) else { throw StudioError("Can't read audio from \(url.path).") }
        let name = url.deletingPathExtension().lastPathComponent
        let ti: Int
        if let track {
            ti = track
        } else {
            let id = addAudioTrack(channel: nil, name: name) // before reading `project`, which it changes
            guard let i = project.trackIndex(id: id) else { throw StudioError("Couldn't add a track.") }
            ti = i
        }
        guard project.tracks[ti].isAudio else { throw StudioError("\(project.tracks[ti].name) is an instrument track; import audio onto an audio track.") }
        let at = max(0, start ?? project.tracks[ti].clips.map(\.end).max() ?? 0)
        // Beats the file lasts from where it lands (tempo changes included).
        let length = project.tempoMap.beat(after: at, seconds: data.seconds) - at
        let id = mutate { p -> String in
            let id = p.makeId("c")
            p.tracks[ti].clips.append(Clip(id: id, name: name, start: max(0, at), length: length, audio: AudioRegion(file: url.path)))
            p.tracks[ti].clips.sort { $0.start < $1.start }
            return id
        }
        selectedClipID = id
        return id
    }

    // MARK: Non-destructive

    /// Clip gain (dB) and fades (seconds), applied at playback.
    public func setAudioClip(_ id: String, gainDb: Double? = nil, fadeIn: Double? = nil, fadeOut: Double? = nil, coalesce: String? = nil) throws {
        guard clip(id)?.audio != nil else { throw StudioError("Clip '\(id)' isn't an audio clip.") }
        try updateClip(id, coalesce: coalesce) { c in
            if let g = gainDb { c.audio!.gainDb = min(max(g, -60), 24) }
            if let f = fadeIn { c.audio!.fadeIn = max(0, f) }
            if let f = fadeOut { c.audio!.fadeOut = max(0, f) }
        }
    }

    /// `c` with its start and/or end moved (beats on the timeline) without moving what it plays:
    /// audio stays where it sounds, notes stay on their beats. An audio clip can't reach past its
    /// file. Nil when that would leave nothing. Changes nothing (for previews while dragging).
    public func trimmed(_ c: Clip, start: Double? = nil, end: Double? = nil) -> Clip? {
        let spb = 60 / project.tempo(at: c.start)
        var newStart = max(0, start ?? c.start)
        var newEnd = end ?? c.end
        if let a = c.audio, let data = AudioPool.data(a.file) {
            // Can't start before the file does, or end after it.
            newStart = max(newStart, c.start - a.offset / spb)
            newEnd = min(newEnd, c.start + (data.seconds - a.offset) / spb)
        }
        guard newEnd - newStart >= 0.05 else { return nil }
        let delta = newStart - c.start
        var clip = c
        clip.start = newStart
        clip.length = newEnd - newStart
        if clip.audio != nil {
            clip.audio!.offset = max(0, clip.audio!.offset + delta * spb)
        }
        // Notes (on audio clips, the transcription) stay on their beats.
        if delta != 0 || clip.notes.contains(where: { $0.start >= clip.length }) {
            clip.notes = clip.notes.compactMap { n in
                var m = n
                m.start -= delta
                if m.start < 0 { m.duration += m.start; m.start = 0 }
                return m.duration > 0.01 && m.start < clip.length ? m : nil
            }
        }
        return clip
    }

    /// Moves a clip's start and/or end (beats on the timeline) without moving what it plays
    /// (see `trimmed`).
    public func trimClip(_ id: String, start: Double? = nil, end: Double? = nil, coalesce: String? = nil) throws {
        guard let c = clip(id) else { throw StudioError("No clip '\(id)'.") }
        guard let t = trimmed(c, start: start, end: end) else { throw StudioError("That leaves nothing of the clip.") }
        guard t != c else { return }
        try updateClip(id, coalesce: coalesce) { $0 = t }
    }

    /// Where "Repeat to End" fills to: the end of everything else in the song (other clips,
    /// sections), rounded up to a whole bar.
    public func repeatTarget(for id: String) -> Double? {
        guard let c = clip(id) else { return nil }
        var end = 0.0
        for t in project.tracks { for k in t.clips where k.id != id { end = max(end, k.end) } }
        if let last = project.sections?.map(\.start).max() { end = max(end, last) }
        let bar = Double(project.beatsPerBar)
        end = ceil(end / bar - 1e-9) * bar
        return end > c.end + 0.01 ? end : nil
    }

    /// Lays copies of a clip end to end after it: `times` copies, or as many as fit before
    /// `until` (the last one cut short to end there). Copies replace clips of the same track
    /// that they cover completely. One undo step. Returns the new clip ids.
    @discardableResult
    public func repeatClip(_ id: String, times: Int? = nil, until: Double? = nil) throws -> [String] {
        let loc = try clipLocation(id)
        let c = project.tracks[loc.track].clips[loc.clip]
        guard c.length >= 0.05 else { throw StudioError("The clip is too short to repeat.") }
        var starts: [Double] = []
        var at = c.end
        if let times {
            for _ in 0..<max(0, min(times, 512)) { starts.append(at); at += c.length }
        } else if let until {
            while at < until - 0.01 && starts.count < 512 { starts.append(at); at += c.length }
        }
        guard !starts.isEmpty else { throw StudioError("Nothing to fill: the clip already reaches the end.") }
        let spanEnd = until.map { min($0, at) } ?? at
        let ids = mutate { p -> [String] in
            var t = p.tracks[loc.track]
            // Clips the copies cover completely go (the source stays).
            t.clips.removeAll { $0.id != c.id && $0.start >= c.end - 1e-6 && $0.end <= spanEnd + 1e-6 }
            var out: [String] = []
            for s in starts {
                var k = c
                k.id = p.makeId("c")
                k.start = s
                if let until, s + k.length > until {
                    // The last copy stops at the end.
                    let keep = until - s
                    if k.audio != nil { k.audio!.fadeOut = nil }
                    if !k.notes.isEmpty { k.notes = k.notes.filter { $0.start < keep }.map { var n = $0; n.duration = min(n.duration, keep - n.start); return n } }
                    k.length = keep
                }
                t.clips.append(k)
                out.append(k.id)
            }
            t.clips.sort { $0.start < $1.start }
            p.tracks[loc.track] = t
            return out
        }
        return ids
    }

    /// Cuts a clip in two at `beat` (on the timeline). Returns the id of the right-hand part.
    @discardableResult
    public func splitClip(_ id: String, at beat: Double) throws -> String {
        let loc = try clipLocation(id)
        let c = project.tracks[loc.track].clips[loc.clip]
        guard beat > c.start + 0.01 && beat < c.end - 0.01 else { throw StudioError("Beat \(beat) isn't inside the clip (\(c.start)–\(c.end)).") }
        let spb = 60 / project.tempo(at: c.start)
        let at = beat - c.start
        return mutate { p in
            var left = c, right = c
            right.id = p.makeId("c")
            left.length = at
            right.start = beat
            right.length = c.length - at
            if c.audio != nil {
                right.audio!.offset += at * spb
                left.audio!.fadeOut = nil
                right.audio!.fadeIn = nil
            }
            do {
                left.notes = c.notes.filter { $0.start < at }.map { var n = $0; n.duration = min(n.duration, at - n.start); return n }
                right.notes = c.notes.filter { $0.start >= at }.map { var n = $0; n.start -= at; return n }
            }
            p.tracks[loc.track].clips[loc.clip] = left
            p.tracks[loc.track].clips.append(right)
            p.tracks[loc.track].clips.sort { $0.start < $1.start }
            return right.id
        }
    }

    // MARK: Processing

    /// Runs `op` on a clip's audio and points the clip at the result. Returns what it did.
    @discardableResult
    public func processAudio(_ id: String, _ op: AudioOp, params: [String: Any] = [:]) async throws -> String {
        func num(_ k: String) -> Double? {
            if let n = params[k] as? NSNumber { return n.doubleValue }
            return (params[k] as? String).flatMap(Double.init)
        }
        let (x, sr, clip) = try audioClipSamples(id)
        guard !x.isEmpty else { throw StudioError("The clip has no audio in it.") }
        let tempo = project.tempo(at: clip.start), spb = 60 / tempo

        if op == .trimSilence {
            // By default, just above the clip's own noise floor (what's left after cleaning counts as silence).
            let thr = num("threshold_db") ?? max(-50, AudioDSP.analyze(x, sr: sr).noiseFloorDb + 18)
            guard let b = AudioDSP.soundBounds(x, thresholdDb: thr) else { throw StudioError("Nothing in the clip is louder than \(thr) dB.") }
            let pad = 0.005 * sr
            let first = max(0, Double(b.first) - pad) / sr, last = min(Double(x.count), Double(b.last) + pad) / sr
            try trimClip(id, start: clip.start + first / spb, end: clip.start + last / spb)
            return String(format: "Trimmed %.2f s from the start and %.2f s from the end (threshold %.0f dB).", first, Double(x.count) / sr - last, thr)
        }

        var slot: EffectSlot?
        if op == .effect {
            guard let k = (params["kind"] as? String).flatMap({ EffectKind(rawValue: $0.lowercased()) }), k != .plugin else {
                throw StudioError("effect needs a kind: \(EffectKind.allCases.filter { $0 != .plugin }.map(\.rawValue).joined(separator: ", ")).")
            }
            let changes = params["params"] as? [String: Any] ?? [:]
            slot = EffectSlot(id: "render", kind: k, params: try EffectCatalog.merge(k, base: EffectCatalog.defaults(k), changes: changes))
        }
        var stretchRatio = num("ratio") ?? 1
        if op == .stretch, let beats = num("to_beats"), beats > 0 { stretchRatio = beats / clip.length }
        if op == .stretch || op == .speed { guard stretchRatio >= 0.1 && stretchRatio <= 10 else { throw StudioError("ratio must be between 0.1 and 10.") } }
        let region = clip.audio!
        let clipStart = clip.start
        let nums = params.compactMapValues { ($0 as? NSNumber)?.doubleValue ?? ($0 as? String).flatMap(Double.init) }

        let result: (out: [Float], detail: String) = try await Task.detached(priority: .userInitiated) {
            let num: (String) -> Double? = { nums[$0] }
            switch op {
            case .normalize:
                let target = num("peak_db") ?? -1
                let r = AudioDSP.normalize(x, peakDb: target)
                return (r.out, String(format: "Normalized to %.1f dB peak (%+.1f dB).", target, r.gainDb))
            case .gain:
                let db = num("db") ?? 0
                return (AudioDSP.gain(x, db: db), String(format: "Gain %+.1f dB.", db))
            case .reverse: return (x.reversed(), "Reversed.")
            case .invert: return (x.map { -$0 }, "Polarity inverted.")
            case .removeDC: return (AudioDSP.removeDC(x, sr: sr), "DC offset removed.")
            case .denoise:
                let red = num("reduction_db") ?? 12, sens = min(max(num("sensitivity") ?? 0.5, 0), 1)
                var range: Range<Int>?
                if let a = num("noise_start"), let b = num("noise_end"), b > a { range = Int(a * sr)..<Int(b * sr) }
                let out = AudioDSP.denoise(x, sr: sr, reductionDb: red, sensitivity: sens, noiseRange: range)
                return (out, String(format: "Noise reduced by up to %.0f dB (sensitivity %.2f, noise learned from %@).", red, sens,
                                    range == nil ? "the quietest parts" : "the given range"))
            case .dehum:
                var f = num("freq") ?? 0
                if f != 50 && f != 60 {
                    let a = AudioDSP.analyze(x, sr: sr)
                    f = a.hum60Db > a.hum50Db ? 60 : 50
                }
                let h = Int(num("harmonics") ?? 6), q = num("q") ?? 30
                return (AudioDSP.dehum(x, freq: f, harmonics: h, q: q, sr: sr), "Hum removed at \(Int(f)) Hz and \(h - 1) harmonics.")
            case .declick:
                let r = AudioDSP.declick(x, sensitivity: min(max(num("sensitivity") ?? 0.5, 0), 1), sr: sr)
                return (r.out, "Fixed \(r.clicks) click\(r.clicks == 1 ? "" : "s").")
            case .highpass:
                let f = num("freq") ?? 80
                return (AudioDSP.filter(x, highpass: true, freq: f, sr: sr), "High-pass at \(Int(f)) Hz.")
            case .lowpass:
                let f = num("freq") ?? 8000
                return (AudioDSP.filter(x, highpass: false, freq: f, sr: sr), "Low-pass at \(Int(f)) Hz.")
            case .stripSilence:
                let r = AudioDSP.stripSilence(x, thresholdDb: num("threshold_db") ?? -45, holdMs: num("hold_ms") ?? 80, sr: sr)
                return (r.out, String(format: "Silenced %.1f s below the threshold.", r.silencedSeconds))
            case .stretch:
                return (AudioDSP.stretch(x, ratio: stretchRatio, sr: sr), String(format: "Stretched ×%.3f, pitch kept.", stretchRatio))
            case .pitch:
                let st = num("semitones") ?? 0
                return (AudioDSP.pitchShift(x, semitones: st, sr: sr), String(format: "Pitch %+.2f semitones, length kept.", st))
            case .speed:
                return (AudioDSP.resample(x, rate: stretchRatio, sr: sr), String(format: "Speed ×%.3f.", stretchRatio))
            case .effect:
                let s = slot!
                let out = AudioDSP.render(x, slot: s, sr: sr, tempo: tempo, tail: num("tail") ?? 0, beat: clipStart)
                return (out, "Rendered \(EffectCatalog.title(s.kind)) into the clip.")
            case .consolidate:
                let g = Float(dbToGain(region.gainDb ?? 0))
                let fi = (region.fadeIn ?? 0) * sr, fo = (region.fadeOut ?? 0) * sr
                var out = x
                for i in out.indices {
                    var v = out[i] * g
                    let t = Double(i), left = Double(out.count - i)
                    if t < fi { v *= Float(sin(Double.pi / 2 * t / fi)) }
                    if left < fo { v *= Float(sin(Double.pi / 2 * left / fo)) }
                    out[i] = v
                }
                return (out, "Gain and fades written into the audio.")
            case .trimSilence:
                return (x, "")
            }
        }.value

        let url = try writeEdit(result.out, sampleRate: sr, name: "\(clip.name) \(op.rawValue)")
        AudioPool.insert(SampleData(result.out, sampleRate: sr), path: url.path)
        let newLength = Double(result.out.count) / sr / spb
        guard self.clip(id) != nil else { throw StudioError("The clip was deleted while it was being processed.") }
        try updateClip(id) { c in
            var a = AudioRegion(file: url.path, offset: 0)
            if op != .consolidate { a.gainDb = c.audio?.gainDb; a.fadeIn = c.audio?.fadeIn; a.fadeOut = c.audio?.fadeOut }
            c.audio = a
            c.length = newLength
            // A transcription no longer matches audio that moved in time or pitch.
            if [.reverse, .stripSilence, .stretch, .pitch, .speed].contains(op) { c.notes = [] }
        }
        return result.detail
    }

    /// Writes processed audio next to the recordings (in "Edits"), as 32-bit float WAV.
    private func writeEdit(_ x: [Float], sampleRate: Double, name: String) throws -> URL {
        let folder = recorder.recordingsFolder().appendingPathComponent("Edits", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let safe = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let url = folder.appendingPathComponent("\(safe) \(UUID().uuidString.prefix(6)).wav")
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1,
                                       AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(max(1, x.count))) else {
            throw StudioError("Couldn't allocate the audio buffer.")
        }
        buf.frameLength = AVAudioFrameCount(x.count)
        x.withUnsafeBufferPointer { src in buf.floatChannelData![0].update(from: src.baseAddress!, count: x.count) }
        try file.write(from: buf)
        return url
    }
}
