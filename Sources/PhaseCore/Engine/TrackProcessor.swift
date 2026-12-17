import Foundation

/// Audio-thread state for one track: voice allocation, sequencer cursor, insert effects.
final class TrackProcessor {
    static let maxVoices = 32

    let id: String
    var patch: SynthPatch
    var events: [CompiledEvent] = []
    var audioClips: [CompiledAudioClip] = []
    /// The sampler's audio file, when the patch's engine is `.sampler`.
    var sample: SampleData?
    var cursor = 0
    var pendingOffs: [(end: Double, tag: Int)] = []
    var voices: [Voice] = (0..<TrackProcessor.maxVoices).map { _ in Voice() }
    var effects: [(id: String, kind: EffectKind, enabled: Bool, proc: EffectProcessor)] = []
    var targetGain = 0.0, gain = 0.0
    var pan = 0.0
    /// Bus this track plays into (index into the engine's buses), nil for the master.
    var bus: Int?
    var tagCounter = 0
    var order: UInt64 = 0
    /// Held notes in mono/legato mode: (tag, pitch), most recent last.
    var monoStack: [(tag: Int, pitch: Int)] = []

    // External MIDI output
    var midiSender: MIDISender?
    var midiTarget: MIDITarget?
    var playInternal = true
    var audible = true
    /// Notes currently held on the MIDI target: (tag, pitch).
    var midiHeld: [(tag: Int, pitch: Int)] = []
    /// The instrument plugin when the patch's engine is `.external`, and the notes it holds.
    var instrument: NativeInstance?
    var pluginHeld: [(tag: Int, pitch: Int)] = []
    var tempo = 120.0

    /// Sympathetic strings and soundboard, shared by a piano track's voices.
    let pianoResonance = PianoResonance()
    /// Electric piano preamp, tremolo and speaker.
    let epianoAmp = EPianoAmp()
    /// Acoustic kit room and sampler crunch (made on first use).
    var kitRoom: KitRoom?
    let mixL = UnsafeMutablePointer<Float>.allocate(capacity: kBlock)
    let mixR = UnsafeMutablePointer<Float>.allocate(capacity: kBlock)

    var peak: Float = 0
    var sumSquares = 0.0
    var sampleCount = 0
    var analysisPeak: Float = 0

    init(id: String, patch: SynthPatch) {
        self.id = id
        self.patch = patch
        pendingOffs.reserveCapacity(256)
        monoStack.reserveCapacity(32)
        midiHeld.reserveCapacity(128)
        pluginHeld.reserveCapacity(128)
    }

    deinit { mixL.deallocate(); mixR.deallocate() }

    func load(_ t: CompiledTrack, ctx: RenderContext, beat: Double, plugins: [String: PluginRender] = [:]) {
        if t.patch.engine != patch.engine || t.patch.voice.mode != patch.voice.mode {
            for v in voices { v.kill() }
            monoStack.removeAll(keepingCapacity: true)
        }
        if t.midi != midiTarget { flushMIDI() }
        midiTarget = t.midi
        playInternal = t.playInternal
        audible = t.audible
        if !playInternal { for v in voices { v.release(engine: patch.engine) } }
        patch = t.patch
        tempo = ctx.tempo
        loadInstrument(ctx: ctx)
        if patch.engine == .drums && patch.drums.kit == .acoustic && kitRoom == nil { kitRoom = KitRoom(sr: ctx.sampleRate) }
        if patch.engine == .piano { pianoResonance.prepare(model: patch.piano.model, sr: ctx.sampleRate) }
        events = t.events
        audioClips = t.audioClips
        sample = t.sample
        seek(beat)
        targetGain = t.gain
        pan = t.pan
        bus = t.bus

        // Reuse effect processors whose slot id and kind match, to keep tails alive.
        var next: [(id: String, kind: EffectKind, enabled: Bool, proc: EffectProcessor)] = []
        for slot in t.effects {
            let proc = effects.first(where: { $0.id == slot.id && $0.kind == slot.kind })?.proc
                ?? makeEffect(slot.kind, sr: ctx.sampleRate)
            proc.update(slot, ctx: ctx)
            if let pf = proc as? PluginFX { pf.render = plugins[slot.id] }
            next.append((slot.id, slot.kind, slot.enabled, proc))
        }
        effects = next
    }

    /// Makes, keeps or drops the instrument plugin for the patch, and sends it its params.
    /// A missing plugin is silent.
    private func loadInstrument(ctx: RenderContext) {
        guard patch.engine == .external, let ext = patch.external,
              let plugin = NativePlugins.shared.plugin(id: ext.plugin), plugin.kind == .instrument else {
            instrument = nil
            pluginHeld.removeAll(keepingCapacity: true)
            return
        }
        if instrument?.plugin !== plugin {
            instrument = plugin.makeInstance(sampleRate: ctx.sampleRate)
            pluginHeld.removeAll(keepingCapacity: true)
        }
        instrument?.apply(ext.params)
    }

    func seek(_ beat: Double) {
        var lo = 0, hi = events.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if events[mid].beat < beat - 1e-9 { lo = mid + 1 } else { hi = mid }
        }
        cursor = lo
    }

    /// Fires note-ons and note-offs for events in [from, to).
    func schedule(from: Double, to: Double, ctx: RenderContext) {
        var i = 0
        while i < pendingOffs.count {
            if pendingOffs[i].end < to {
                noteOff(tag: pendingOffs[i].tag)
                pendingOffs.remove(at: i)
            } else {
                i += 1
            }
        }
        while cursor < events.count && events[cursor].beat < to {
            let e = events[cursor]
            if e.beat >= from - 1e-9 {
                let tag = noteOn(pitch: e.pitch, velocity: e.velocity, ctx: ctx)
                pendingOffs.append((e.beat + e.duration, tag))
            }
            cursor += 1
        }
    }

    func releasePending() {
        for p in pendingOffs { noteOff(tag: p.tag) }
        pendingOffs.removeAll(keepingCapacity: true)
    }

    @discardableResult
    func noteOn(pitch: Int, velocity: Double, ctx: RenderContext) -> Int {
        tagCounter += 1
        order += 1
        let tag = tagCounter
        let sr = ctx.sampleRate

        if let target = midiTarget, let sender = midiSender, audible {
            sender.noteOn(target, pitch: pitch, velocity: velocity)
            midiHeld.append((tag, pitch))
        }
        if !playInternal { return tag }

        if patch.engine == .external {
            instrument?.noteOn(pitch, velocity)
            if instrument != nil { pluginHeld.append((tag, pitch)) }
            return tag
        }

        if patch.engine != .drums && patch.voice.mode != .poly {
            let v = voices[0]
            let legato = patch.voice.mode == .legato && v.active && !v.released && !monoStack.isEmpty
            monoStack.append((tag, pitch))
            if legato {
                v.glide(to: pitch, tag: tag)
            } else {
                v.trigger(pitch: pitch, velocity: velocity, tag: tag, order: order, patch: patch, sr: sr, legato: false, sample: sample)
            }
            return tag
        }

        if patch.engine == .drums, patch.drums.kit == .acoustic, KitPiece.forNote(pitch).isHat {
            for v in voices where v.active && KitPiece.forNote(v.pitch) == .openHat { v.kit.chokeNow() }
        } else if patch.engine == .drums, patch.drums.kit == .tr808 {
            let circuit = TR808Piece.forNote(pitch).circuit
            for v in voices where v.active && TR808Piece.forNote(v.pitch).circuit == circuit { v.tr808.chokeNow() }
        } else if patch.engine == .drums, patch.drums.kit == .electronic, DrumPiece.forNote(pitch).isHat {
            for v in voices where v.active && DrumPiece.forNote(v.pitch) == .openHat { v.drum.chokeNow() }
        } else if patch.engine != .drums {
            for v in voices where v.active && !v.released && v.pitch == pitch { v.release(engine: patch.engine) }
        }

        let limit = patch.engine == .drums ? TrackProcessor.maxVoices : Int(clampD(patch.voice.polyphony, 1, Double(TrackProcessor.maxVoices)))
        var chosen: Voice?
        for i in 0..<limit where !voices[i].active { chosen = voices[i]; break }
        if chosen == nil {
            var best: Voice?
            for i in 0..<limit where voices[i].released {
                if best == nil || voices[i].level < best!.level { best = voices[i] }
            }
            if best == nil {
                for i in 0..<limit where best == nil || voices[i].startOrder < best!.startOrder { best = voices[i] }
            }
            chosen = best
        }
        chosen?.trigger(pitch: pitch, velocity: velocity, tag: tag, order: order, patch: patch, sr: sr, legato: false, sample: sample)
        return tag
    }

    func noteOff(tag: Int) {
        if let i = midiHeld.firstIndex(where: { $0.tag == tag }) {
            if let target = midiTarget { midiSender?.noteOff(target, pitch: midiHeld[i].pitch) }
            midiHeld.remove(at: i)
        }
        if let i = pluginHeld.firstIndex(where: { $0.tag == tag }) {
            let pitch = pluginHeld[i].pitch
            pluginHeld.remove(at: i)
            // The plugin releases a pitch as a whole: only when no other note holds it.
            if !pluginHeld.contains(where: { $0.pitch == pitch }) { instrument?.noteOff(pitch) }
            return
        }
        if patch.engine == .external { return }
        if patch.engine != .drums && patch.voice.mode != .poly {
            guard let idx = monoStack.firstIndex(where: { $0.tag == tag }) else { return }
            let wasTop = idx == monoStack.count - 1
            monoStack.remove(at: idx)
            let v = voices[0]
            guard wasTop else { return }
            if let prev = monoStack.last {
                v.glide(to: prev.pitch, tag: prev.tag)
            } else {
                v.release(engine: patch.engine)
            }
            return
        }
        for v in voices where v.active && v.tag == tag { v.release(engine: patch.engine) }
    }

    func noteOff(pitch: Int) {
        for h in midiHeld where h.pitch == pitch { noteOff(tag: h.tag) }
        if patch.engine == .external {
            pluginHeld.removeAll { $0.pitch == pitch }
            instrument?.noteOff(pitch)
            return
        }
        if patch.engine != .drums && patch.voice.mode != .poly {
            for e in monoStack where e.pitch == pitch { noteOff(tag: e.tag) }
            return
        }
        for v in voices where v.active && v.pitch == pitch { v.release(engine: patch.engine) }
    }

    /// Mixes the audio clips under [from, from + n samples) into mixL/mixR, with short fades at
    /// the clip edges so cuts don't click.
    private func renderAudio(_ n: Int, from: Double, ctx: RenderContext) {
        let bps = ctx.tempo / 60 / ctx.sampleRate
        let end = from + Double(n) * bps
        let fade = 0.003 // seconds
        let map = ctx.tempoMap
        func secs(_ a: Double, _ b: Double) -> Double { map?.seconds(from: a, to: b) ?? (b - a) * 60 / ctx.tempo }
        for c in audioClips where c.end > from && c.start < end {
            // Audio plays in seconds: under a tempo change the clip keeps its speed, and
            // each sample moves on by 1/sr wherever the beat is.
            let length = secs(c.start, c.end)
            let t0 = secs(c.start, from)
            let d = c.data, rate = d.sampleRate, ptr = d.samples
            for i in 0..<n {
                let beat = from + Double(i) * bps
                guard beat >= c.start && beat < c.end else { continue }
                let t = t0 + Double(i) / ctx.sampleRate
                let pos = (t + c.offset) * rate
                guard pos >= 0 else { continue }
                let k = Int(pos)
                guard k < d.count else { break }
                let f = Float(pos - Double(k))
                var s = ptr[k] + (ptr[k + 1] - ptr[k]) * f
                let left = length - t
                let edge = min(t, left)
                if edge < fade { s *= Float(max(0, edge) / fade) }
                // Clip gain and fades (equal-power curves).
                s *= c.gain
                if t < c.fadeIn { s *= Float(sin(Double.pi / 2 * t / c.fadeIn)) }
                if left < c.fadeOut { s *= Float(sin(Double.pi / 2 * max(0, left) / c.fadeOut)) }
                mixL[i] += s; mixR[i] += s
            }
        }
    }

    /// Releases every note held on the current MIDI target.
    func flushMIDI(panic: Bool = false) {
        guard let target = midiTarget, let sender = midiSender else { midiHeld.removeAll(keepingCapacity: true); return }
        for h in midiHeld { sender.noteOff(target, pitch: h.pitch) }
        midiHeld.removeAll(keepingCapacity: true)
        if panic { sender.allNotesOff(target) }
    }

    func allNotesOff() {
        flushMIDI(panic: true)
        pendingOffs.removeAll(keepingCapacity: true)
        monoStack.removeAll(keepingCapacity: true)
        for v in voices { v.release(engine: patch.engine, force: true) }
        pluginHeld.removeAll(keepingCapacity: true)
        instrument?.allNotesOff()
    }

    /// Renders voices, audio clips (when `audioBeat`, the transport position at the block start,
    /// is given) and insert effects into mixL/mixR.
    func render(_ n: Int, ctx: RenderContext, audioBeat: Double? = nil) {
        for i in 0..<n { mixL[i] = 0; mixR[i] = 0 }
        for v in voices where v.active {
            v.render(n, patch: patch, ctx: ctx, outL: mixL, outR: mixR)
        }
        if patch.engine == .piano { pianoResonance.process(mixL, mixR, n, p: patch.piano, sr: ctx.sampleRate) }
        if patch.engine == .epiano { epianoAmp.process(mixL, mixR, n, p: patch.epiano, sr: ctx.sampleRate) }
        if patch.engine == .drums && patch.drums.kit == .acoustic {
            kitRoom?.process(mixL, mixR, n, p: patch.drums, sr: ctx.sampleRate)
        }
        if let inst = instrument {
            inst.transport(tempo: tempo, beat: audioBeat)
            inst.process(mixL, mixR, n)
        }
        if let b = audioBeat, !audioClips.isEmpty { renderAudio(n, from: b, ctx: ctx) }
        runEffects(effects, mixL, mixR, n, beat: audioBeat)
    }
}
