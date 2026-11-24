import Foundation
import os

public enum EngineCommand {
    case load(CompiledProject)
    case play
    case stop
    case seek(Double)
    case noteOn(track: String, pitch: Int, velocity: Double)
    case noteOff(track: String, pitch: Int)
    /// Schedules notes relative to now (seconds), independent of the transport.
    case audition(track: String, notes: [(offset: Double, pitch: Int, velocity: Double, duration: Double)])
    case panic
    case attachMIDI(MIDISender, latency: Double)
    /// While recording the transport doesn't stop at the song end (it still loops when the loop is on).
    /// Turning it on also captures a new `recordAnchor`.
    case setRecording(Bool)
    /// Plays a note right away and reports when it sounds (`EngineStatus.lastPing`), for latency calibration.
    case ping(track: String, pitch: Int, velocity: Double, duration: Double)
    /// Clicks a metronome for `beats` (accenting each bar's first beat), then starts playing.
    case countIn(beats: Double, beatsPerBar: Int)
    /// Starts playing from `beat` when mach host time `hostTime` reaches the speakers (to play in sync
    /// with another app). A start already in the past begins at once, as far into the song as it would be.
    case playAt(beat: Double, hostTime: UInt64)
}

/// Ties the transport to the clock: `beat` sounds at mach host time `hostTime` (output latency
/// included, the same time base as MIDI timestamps) and the song moves at `tempo`.
public struct TimeAnchor: Sendable, Equatable {
    public var hostTime: UInt64
    public var beat: Double
    public var tempo: Double

    static let ticksPerSecond: Double = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return 1e9 * Double(tb.denom) / Double(tb.numer)
    }()

    /// The beat sounding at `host` (mach host time).
    public func beat(at host: UInt64) -> Double {
        let dt = (Double(host) - Double(hostTime)) / TimeAnchor.ticksPerSecond
        return beat + dt * tempo / 60
    }
}

public struct EngineStatus {
    public var playing = false
    public var beat = 0.0
    public var masterPeak: Float = 0
    public var trackIDs: [String] = []
    public var trackPeaks: [Float] = []
    /// Set on the first played block after recording starts.
    public var recordAnchor: TimeAnchor?
    /// Host time (output latency included) the latest ping started sounding, and how many there have been.
    public var lastPing: UInt64 = 0
    public var pingCount = 0
    /// Most recent master output samples (mono), oldest first, for an oscilloscope.
    public var scope: [Float] = Array(repeating: 0, count: EngineCore.scopeSize)
    /// Loudness of the master output (LUFS); integrated and true peak since playback started.
    public var lufsMomentary = -120.0
    public var lufsShortTerm = -120.0
    public var lufsIntegrated = -120.0
    public var truePeakDb = -120.0
    /// Deepest gain reduction of the master bus limiters since the last status (dB).
    public var masterLimiterDb = 0.0
    /// Beats of count-in left before the transport starts (0 when not counting in).
    public var countIn = 0.0
    public var busIDs: [String] = []
    public var busPeaks: [Float] = []
    /// While playing: the beat sounding at a recent host time (output latency included), for syncing other apps.
    public var clock: TimeAnchor?
}

public struct MixAnalysis: Sendable {
    public struct TrackStats: Sendable { public let id: String; public let peakDb: Double; public let rmsDb: Double }
    public var seconds = 0.0
    public var peakDb = -180.0
    public var rmsDb = -180.0
    public var clippedSamples = 0
    public var maxLimiterReductionDb = 0.0
    public var lowRmsDb = -180.0
    public var midRmsDb = -180.0
    public var highRmsDb = -180.0
    /// Gated integrated loudness and true peak of the master (EBU R128).
    public var integratedLufs = -120.0
    public var maxShortTermLufs = -120.0
    public var truePeakDb = -120.0
    public var tracks: [TrackStats] = []
}

/// The real-time engine. All methods except `send` and `status` must be called from the
/// render thread (or a single offline thread).
public final class EngineCore {
    public let sampleRate: Double
    private var project: CompiledProject?
    private var tracks: [TrackProcessor] = []
    private var trackMap: [String: TrackProcessor] = [:]
    private var masterFX: EffectChain = []
    private var buses: [BusProcessor] = []
    private var countInLeft = 0
    private var countInTotal = 0
    private var countInBar = 4
    private var playing = false
    private var beat = 0.0
    private var tempo = 120.0
    /// Tempo over the song when sections change it; nil when constant.
    private var tempoMap: TempoMap?
    /// Tempo the effects were last set up for (tempo-synced delays, LFOs).
    private var effectTempo = 120.0
    private var masterGain = 1.0
    private var limiterGain = 1.0
    private var limiterRelease: Double
    private var recording = false
    private var needAnchor = false
    private var recordAnchor: TimeAnchor?
    private var renderHost: UInt64 = 0
    private var pendingStart: UInt64 = 0
    private var clock: TimeAnchor?
    private var lastPing: UInt64 = 0
    private var pingCount = 0
    private var auditions: [(track: String, startIn: Int, pitch: Int, velocity: Double, durSamples: Int, tag: Int)] = []

    private let commands: UnfairLock<[EngineCommand]> = {
        var q: [EngineCommand] = []
        q.reserveCapacity(1024)
        return UnfairLock(initialState: q)
    }()
    /// The audio thread's side of the command queue, swapped with `commands` so draining never allocates.
    private var drained: [EngineCommand] = []
    /// What the audio thread let go of (old projects, removed tracks and buses), freed on the main
    /// thread by `collectGarbage` so freeing memory never stalls the audio.
    private let retired: UnfairLock<(projects: [CompiledProject], objects: [AnyObject])> = {
        var p: [CompiledProject] = [], o: [AnyObject] = []
        p.reserveCapacity(64); o.reserveCapacity(256)
        return UnfairLock(initialState: (p, o))
    }()
    private let statusLock = UnfairLock<EngineStatus>(initialState: EngineStatus())

    private let busL = UnsafeMutablePointer<Float>.allocate(capacity: kBlock)
    private let busR = UnsafeMutablePointer<Float>.allocate(capacity: kBlock)
    private var masterPeak: Float = 0
    public static let scopeSize = 512
    private let scopeRing = UnsafeMutablePointer<Float>.allocate(capacity: EngineCore.scopeSize)
    private var scopeW = 0
    private let loudness: LoudnessMeter
    private var maxShortTerm = -120.0
    private var loudnessTick = 0
    private var statusTick = 0

    // Analysis (offline)
    var analyzing = false
    private var anSumSq = 0.0, anPeak = 0.0, anCount = 0, anClipped = 0, anMaxGR = 0.0
    private var anBands = [Biquad](repeating: Biquad(), count: 3)
    private var anBandSq = [0.0, 0.0, 0.0]

    /// Set before rendering starts when MIDI output is available (never for offline renders).
    var midiSender: MIDISender?
    /// Seconds between render time and the sound leaving the speakers; added to MIDI timestamps.
    var outputLatency = 0.0
    private let hostTicksPerSecond: Double = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return 1e9 * Double(tb.denom) / Double(tb.numer)
    }()

    public init(sampleRate: Double) {
        self.sampleRate = sampleRate
        loudness = LoudnessMeter(sampleRate: sampleRate)
        limiterRelease = exp(-1 / (0.08 * sampleRate))
        auditions.reserveCapacity(256)
        drained.reserveCapacity(1024)
        anBands[0].set(.lowpass, freq: 250, q: 0.7, sr: sampleRate)
        anBands[1].set(.bandpass, freq: 1000, q: 0.5, sr: sampleRate)
        anBands[2].set(.highpass, freq: 4000, q: 0.7, sr: sampleRate)
        scopeRing.initialize(repeating: 0, count: EngineCore.scopeSize)
    }

    deinit { busL.deallocate(); busR.deallocate(); scopeRing.deallocate() }

    // MARK: Thread-safe interface

    public func send(_ c: EngineCommand) {
        commands.withLock { $0.append(c) }
    }

    public var status: EngineStatus { statusLock.withLock { $0 } }

    // MARK: Command handling

    private func drain() {
        // Trade buffers with the queue: the commands come over without copying or allocating.
        guard commands.withLockIfAvailable({ q -> Bool in
            guard !q.isEmpty else { return false }
            swap(&q, &drained)
            return true
        }) == true else { return }
        for c in drained { handle(c) }
        drained.removeAll(keepingCapacity: true)
    }

    /// Frees what the audio thread retired. Call from the main thread now and then.
    public func collectGarbage() {
        var dead: (projects: [CompiledProject], objects: [AnyObject]) = ([], [])
        dead.projects.reserveCapacity(64); dead.objects.reserveCapacity(256)
        retired.withLock { swap(&$0, &dead) }
        // `dead` is released here, off the audio thread.
    }

    /// Hands `old` to the main thread to free, when there's room (otherwise it's freed here).
    private func retire(_ old: CompiledProject?) {
        guard let old else { return }
        _ = retired.withLockIfAvailable { r -> Void in
            if r.projects.count < r.projects.capacity { r.projects.append(old) }
        }
    }

    private func retire(_ object: AnyObject) {
        _ = retired.withLockIfAvailable { r -> Void in
            if r.objects.count < r.objects.capacity { r.objects.append(object) }
        }
    }

    func handle(_ c: EngineCommand) {
        let ctx = RenderContext(sampleRate: sampleRate, tempo: tempo, tempoMap: tempoMap)
        switch c {
        case .load(let p):
            apply(p)
        case .play:
            pendingStart = 0
            if !playing {
                playing = true
                if !analyzing { loudness.reset() }
                for t in tracks { t.seek(beat) }
            }
        case .stop:
            playing = false
            pendingStart = 0
            countInLeft = 0
            for t in tracks { t.allNotesOff() }
        case .seek(let b):
            beat = max(0, b)
            for t in tracks { t.releasePending(); t.seek(beat) }
        case let .noteOn(id, pitch, vel):
            trackMap[id]?.noteOn(pitch: pitch, velocity: vel, ctx: ctx)
        case let .noteOff(id, pitch):
            trackMap[id]?.noteOff(pitch: pitch)
        case let .audition(id, notes):
            for n in notes {
                auditions.append((id, Int(n.offset * sampleRate), n.pitch, n.velocity, Int(n.duration * sampleRate), 0))
            }
        case let .attachMIDI(sender, latency):
            midiSender = sender
            outputLatency = latency
            for t in tracks { t.midiSender = sender }
        case .setRecording(let on):
            recording = on
            needAnchor = on
            if on { recordAnchor = nil }
        case let .ping(id, pitch, vel, dur):
            auditions.append((id, 0, pitch, vel, Int(dur * sampleRate), 0))
            if renderHost != 0 {
                lastPing = renderHost + UInt64(outputLatency * hostTicksPerSecond)
                pingCount += 1
            }
        case let .countIn(beats, bpb):
            guard !playing else { break }
            if let m = tempoMap { tempo = m.tempo(at: beat) }
            countInTotal = max(1, Int(beats * 60 / tempo * sampleRate))
            countInLeft = countInTotal
            countInBar = max(1, bpb)
        case let .playAt(b, host):
            if playing {
                playing = false
                for t in tracks { t.allNotesOff() }
            }
            countInLeft = 0
            beat = max(0, b)
            for t in tracks { t.releasePending(); t.seek(beat) }
            pendingStart = max(1, host)
        case .panic:
            auditions.removeAll()
            for t in tracks { t.allNotesOff(); for v in t.voices { v.kill() } }
        }
    }

    private func apply(_ p: CompiledProject) {
        retire(project)
        project = p
        tempoMap = p.tempoMap.isConstant ? nil : p.tempoMap
        tempo = tempoMap?.tempo(at: beat) ?? p.tempo
        effectTempo = tempo
        masterGain = p.masterGain
        let ctx = RenderContext(sampleRate: sampleRate, tempo: tempo, tempoMap: tempoMap)
        var next: [TrackProcessor] = []
        var map: [String: TrackProcessor] = [:]
        for t in p.tracks {
            let proc = trackMap[t.id] ?? TrackProcessor(id: t.id, patch: t.patch)
            proc.midiSender = midiSender
            proc.load(t, ctx: ctx, beat: beat, plugins: p.plugins)
            next.append(proc)
            map[t.id] = proc
        }
        for (id, old) in trackMap where map[id] == nil { old.flushMIDI(); retire(old) }
        tracks = next
        trackMap = map
        masterFX = rebuildChain(masterFX, p.masterEffects, ctx: ctx, plugins: p.plugins)
        for old in buses where !p.buses.contains(where: { $0.id == old.id }) { retire(old) }
        buses = p.buses.map { b in
            let proc = buses.first { $0.id == b.id } ?? BusProcessor(id: b.id)
            proc.load(b, ctx: ctx, plugins: p.plugins)
            return proc
        }
        let ids = tracks.map(\.id), busIDs = buses.map(\.id)
        statusLock.withLock {
            $0.trackIDs = ids
            $0.trackPeaks = Array(repeating: 0, count: ids.count)
            $0.busIDs = busIDs
            $0.busPeaks = Array(repeating: 0, count: busIDs.count)
        }
    }

    // MARK: Rendering

    /// `hostTime` is the mach host time of the buffer's first frame (0 if unknown); it timestamps MIDI output.
    public func render(frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, hostTime: UInt64 = 0) {
        if let m = midiSender { m.time = hostTime == 0 ? 0 : hostTime + UInt64(outputLatency * hostTicksPerSecond) }
        renderHost = hostTime
        drain()
        var offset = 0
        while offset < frames {
            let n = min(kBlock, frames - offset)
            // Section tempos and ramps: the tempo is read again every block.
            if let m = tempoMap {
                tempo = m.tempo(at: beat)
                if abs(tempo - effectTempo) > effectTempo * 0.005 { retempo() }
            }
            let ctx = RenderContext(sampleRate: sampleRate, tempo: tempo, tempoMap: tempoMap)
            let beatsPerSample = tempo / 60 / sampleRate
            if let m = midiSender, hostTime != 0 {
                m.time = hostTime + UInt64((outputLatency + Double(offset) / sampleRate) * hostTicksPerSecond)
            }
            var audioBeat: Double?
            if pendingStart != 0 && !playing && hostTime != 0 {
                let blockStart = hostTime + UInt64((outputLatency + Double(offset) / sampleRate) * hostTicksPerSecond)
                let blockEnd = blockStart + UInt64(Double(n) / sampleRate * hostTicksPerSecond)
                if blockEnd > pendingStart {
                    // Late (the command arrived after its start time): begin where the song would be by now.
                    let late = blockStart > pendingStart ? Double(blockStart - pendingStart) / hostTicksPerSecond : 0
                    if late > 0 { beat += late * tempo / 60; for t in tracks { t.seek(beat) } }
                    handle(.play)
                }
            }
            if playing {
                if hostTime != 0 {
                    clock = TimeAnchor(hostTime: hostTime + UInt64((outputLatency + Double(offset) / sampleRate) * hostTicksPerSecond),
                                       beat: beat, tempo: tempo)
                }
                if needAnchor && hostTime != 0 {
                    let t = hostTime + UInt64((outputLatency + Double(offset) / sampleRate) * hostTicksPerSecond)
                    recordAnchor = TimeAnchor(hostTime: t, beat: beat, tempo: tempo)
                    needAnchor = false
                }
                let b0 = beat
                advanceSequencer(n, beatsPerSample: beatsPerSample, ctx: ctx)
                // After a loop wrap, play audio from the loop start.
                audioBeat = beat >= b0 ? b0 : beat - Double(n) * beatsPerSample
            }
            processAuditions(n, ctx: ctx)

            for i in 0..<n { busL[i] = 0; busR[i] = 0 }
            for b in buses { b.clear(n) }
            for t in tracks {
                t.render(n, ctx: ctx, audioBeat: audioBeat)
                // Into its bus, or straight into the master.
                let routed = t.bus.flatMap { $0 < buses.count ? buses[$0] : nil }
                let outL = routed?.mixL ?? busL, outR = routed?.mixR ?? busR
                let g0 = t.gain, g1 = t.targetGain
                t.gain = g1
                let panL = min(1, 1 - t.pan), panR = min(1, 1 + t.pan)
                var pk: Float = 0
                for i in 0..<n {
                    let g = g0 + (g1 - g0) * Double(i + 1) / Double(n)
                    let l = t.mixL[i] * Float(g * panL), r = t.mixR[i] * Float(g * panR)
                    outL[i] += l; outR[i] += r
                    pk = max(pk, max(abs(l), abs(r)))
                    if analyzing { t.sumSquares += Double(l * l + r * r) * 0.5 }
                }
                t.peak = max(t.peak * 0.995, pk)
                if analyzing { t.sampleCount += n; t.analysisPeak = max(t.analysisPeak, pk) }
            }
            for b in buses {
                runEffects(b.effects, b.mixL, b.mixR, n, beat: audioBeat)
                let g0 = b.gain, g1 = b.targetGain
                b.gain = g1
                let panL = min(1, 1 - b.pan), panR = min(1, 1 + b.pan)
                var pk: Float = 0
                for i in 0..<n {
                    let g = g0 + (g1 - g0) * Double(i + 1) / Double(n)
                    let l = b.mixL[i] * Float(g * panL), r = b.mixR[i] * Float(g * panR)
                    busL[i] += l; busR[i] += r
                    pk = max(pk, max(abs(l), abs(r)))
                }
                b.peak = max(b.peak * 0.995, pk)
            }
            runEffects(masterFX, busL, busR, n, beat: audioBeat)

            let mg = Float(masterGain)
            var pk: Float = 0
            for i in 0..<n {
                var l = busL[i] * mg, r = busR[i] * mg
                if analyzing {
                    let mono = Double(l + r) * 0.5
                    for b in 0..<3 { let y = anBands[b].process(mono); anBandSq[b] += y * y }
                    if abs(l) > 1 || abs(r) > 1 { anClipped += 1 }
                }
                // Safety limiter: instant attack, smooth release, ceiling -0.3 dBFS.
                let a = Double(max(abs(l), abs(r)))
                let ceiling = 0.966
                let want = a > ceiling ? ceiling / a : 1
                limiterGain = want < limiterGain ? want : want + (limiterGain - want) * limiterRelease
                l = max(-1, min(1, l * Float(limiterGain)))
                r = max(-1, min(1, r * Float(limiterGain)))
                if countInLeft > 0 && !playing {
                    let c = click(countInTotal - countInLeft + i)
                    l = max(-1, min(1, l + c)); r = max(-1, min(1, r + c))
                }
                left[offset + i] = l
                right[offset + i] = r
                pk = max(pk, max(abs(l), abs(r)))
                scopeRing[scopeW] = (l + r) * 0.5
                scopeW = (scopeW + 1) % EngineCore.scopeSize
                if analyzing {
                    anSumSq += Double(l * l + r * r) * 0.5
                    anPeak = max(anPeak, Double(max(abs(l), abs(r))))
                    anMaxGR = max(anMaxGR, -gainToDb(limiterGain))
                }
            }
            if analyzing { anCount += n }
            if playing || analyzing {
                loudness.process(left + offset, right + offset, n)
                if analyzing {
                    loudnessTick += n
                    if loudnessTick >= Int(sampleRate * 0.1) { loudnessTick = 0; maxShortTerm = max(maxShortTerm, loudness.shortTerm) }
                }
            }
            masterPeak = max(masterPeak * 0.995, pk)
            if countInLeft > 0 && !playing {
                countInLeft -= n
                if countInLeft <= 0 {
                    countInLeft = 0
                    playing = true
                    if !analyzing { loudness.reset() }
                    for t in tracks { t.seek(beat) }
                }
            }
            offset += n
        }
        publishStatus()
    }

    /// Sets tempo-synced effects (delays, LFOs) to the current tempo.
    private func retempo() {
        guard let p = project else { return }
        effectTempo = tempo
        let ctx = RenderContext(sampleRate: sampleRate, tempo: tempo, tempoMap: tempoMap)
        for (t, ct) in zip(tracks, p.tracks) {
            for (fx, slot) in zip(t.effects, ct.effects) { fx.proc.update(slot, ctx: ctx) }
        }
        for (b, cb) in zip(buses, p.buses) {
            for (fx, slot) in zip(b.effects, cb.effects) { fx.proc.update(slot, ctx: ctx) }
        }
        for (fx, slot) in zip(masterFX, p.masterEffects) { fx.proc.update(slot, ctx: ctx) }
    }

    /// The count-in metronome at `k` samples in: a short sine blip on every beat, higher on the bar.
    private func click(_ k: Int) -> Float {
        let spb = 60 / tempo * sampleRate
        let index = Int(Double(k) / spb)
        let within = Double(k) - Double(index) * spb
        guard within < 0.06 * sampleRate else { return 0 }
        let f = index % countInBar == 0 ? 1600.0 : 1000.0
        return Float(sin(2 * Double.pi * f * within / sampleRate) * exp(-within / (0.012 * sampleRate)) * 0.4)
    }

    private func advanceSequencer(_ n: Int, beatsPerSample: Double, ctx: RenderContext) {
        guard let p = project else { return }
        let span = Double(n) * beatsPerSample
        var end = beat + span
        // Loops while recording too: the recorder folds each pass of a take back onto the loop.
        if p.loopEnabled && beat < p.loopEnd && end >= p.loopEnd {
            for t in tracks { t.schedule(from: beat, to: p.loopEnd, ctx: ctx) }
            for t in tracks { t.releasePending() }
            end = p.loopStart + (end - p.loopEnd)
            for t in tracks { t.seek(p.loopStart); t.schedule(from: p.loopStart, to: end, ctx: ctx) }
        } else {
            for t in tracks { t.schedule(from: beat, to: end, ctx: ctx) }
        }
        beat = end
        if !p.loopEnabled && !recording && beat > max(p.songEnd, 1) + 0.001 && tracks.allSatisfy({ $0.pendingOffs.isEmpty }) {
            playing = false
        }
    }

    private func processAuditions(_ n: Int, ctx: RenderContext) {
        guard !auditions.isEmpty else { return }
        var i = 0
        while i < auditions.count {
            var a = auditions[i]
            if a.tag == 0 && a.startIn < n {
                a.tag = trackMap[a.track]?.noteOn(pitch: a.pitch, velocity: a.velocity, ctx: ctx) ?? -1
                a.durSamples += a.startIn
            }
            if a.tag != 0 {
                a.durSamples -= n
                if a.durSamples <= 0 {
                    if a.tag > 0 { trackMap[a.track]?.noteOff(tag: a.tag) }
                    auditions.remove(at: i)
                    continue
                }
            } else {
                a.startIn -= n
            }
            auditions[i] = a
            i += 1
        }
    }

    private func publishStatus() {
        let playing = self.playing, beat = self.beat, mp = masterPeak, anchor = recordAnchor
        let clock = playing ? self.clock : nil
        let ping = lastPing, pings = pingCount
        let countIn = countInLeft > 0 ? Double(countInLeft) / (60 / tempo * sampleRate) : 0
        let m = loudness.momentary, st = loudness.shortTerm, tpk = loudness.truePeakDb
        var gr = 0.0
        for fx in masterFX { if let lim = fx.proc as? LimiterFX { gr = max(gr, lim.reduction) } }
        // Integrated is gated over every block so far: refresh it a few times a second.
        statusTick += 1
        let integrated: Double? = statusTick % 16 == 0 ? loudness.integrated : nil
        statusLock.withLockIfAvailable { s in
            for fx in masterFX { (fx.proc as? LimiterFX)?.reduction = 0 }
            s.lufsMomentary = m
            s.lufsShortTerm = st
            if let integrated { s.lufsIntegrated = integrated }
            s.truePeakDb = tpk
            s.masterLimiterDb = gr
            s.lastPing = ping
            s.pingCount = pings
            s.playing = playing
            s.countIn = countIn
            s.recordAnchor = anchor
            s.clock = clock
            if s.busPeaks.count == buses.count {
                for i in 0..<buses.count { s.busPeaks[i] = buses[i].peak }
            }
            s.beat = beat
            s.masterPeak = mp
            let size = EngineCore.scopeSize
            for i in 0..<size { s.scope[i] = scopeRing[(scopeW + i) % size] }
            if s.trackPeaks.count == tracks.count {
                for i in 0..<tracks.count { s.trackPeaks[i] = tracks[i].peak }
            }
        }
    }

    // MARK: Offline helpers

    func resetAnalysis() {
        analyzing = true
        anSumSq = 0; anPeak = 0; anCount = 0; anClipped = 0; anMaxGR = 0
        anBandSq = [0, 0, 0]
        loudness.reset()
        maxShortTerm = -120
        loudnessTick = 0
        for t in tracks { t.sumSquares = 0; t.sampleCount = 0; t.analysisPeak = 0 }
    }

    func analysisResult() -> MixAnalysis {
        var a = MixAnalysis()
        let c = Double(max(anCount, 1))
        a.seconds = Double(anCount) / sampleRate
        a.peakDb = gainToDb(anPeak)
        a.rmsDb = gainToDb(sqrt(anSumSq / c))
        a.clippedSamples = anClipped
        a.maxLimiterReductionDb = anMaxGR
        a.lowRmsDb = gainToDb(sqrt(anBandSq[0] / c))
        a.midRmsDb = gainToDb(sqrt(anBandSq[1] / c))
        a.highRmsDb = gainToDb(sqrt(anBandSq[2] / c))
        a.integratedLufs = loudness.integrated
        a.maxShortTermLufs = maxShortTerm
        a.truePeakDb = loudness.truePeakDb
        a.tracks = tracks.map {
            MixAnalysis.TrackStats(id: $0.id, peakDb: gainToDb(Double($0.analysisPeak)),
                                   rmsDb: gainToDb(sqrt($0.sumSquares / Double(max($0.sampleCount, 1)))))
        }
        return a
    }

    var isPlaying: Bool { playing }
    var currentBeat: Double { beat }
}
