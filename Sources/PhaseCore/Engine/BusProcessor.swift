import Foundation

typealias EffectChain = [(id: String, kind: EffectKind, enabled: Bool, proc: EffectProcessor)]

/// Runs a chain in place, telling beat-synced effects (the glitch) where the transport is.
func runEffects(_ chain: EffectChain, _ l: Buf, _ r: Buf, _ n: Int, beat: Double?) {
    for fx in chain where fx.enabled {
        (fx.proc as? TransportAware)?.transport(beat: beat)
        fx.proc.process(l, r, n)
    }
}

/// Rebuilds a chain for new slots, reusing processors whose slot id and kind match so tails survive.
func rebuildChain(_ old: EffectChain, _ slots: [EffectSlot], ctx: RenderContext, plugins: [String: PluginRender]) -> EffectChain {
    var next: EffectChain = []
    for slot in slots {
        let proc = old.first(where: { $0.id == slot.id && $0.kind == slot.kind })?.proc ?? makeEffect(slot.kind, sr: ctx.sampleRate)
        proc.update(slot, ctx: ctx)
        if let pf = proc as? PluginFX { pf.render = plugins[slot.id] }
        next.append((slot.id, slot.kind, slot.enabled, proc))
    }
    return next
}

/// Audio-thread state for a submix bus: the sum of its tracks, run through its chain.
final class BusProcessor {
    let id: String
    var effects: EffectChain = []
    var targetGain = 1.0, gain = 1.0
    var pan = 0.0
    var peak: Float = 0
    let mixL = UnsafeMutablePointer<Float>.allocate(capacity: kBlock)
    let mixR = UnsafeMutablePointer<Float>.allocate(capacity: kBlock)

    init(id: String) {
        self.id = id
        mixL.initialize(repeating: 0, count: kBlock)
        mixR.initialize(repeating: 0, count: kBlock)
    }

    deinit { mixL.deallocate(); mixR.deallocate() }

    func load(_ b: CompiledBus, ctx: RenderContext, plugins: [String: PluginRender]) {
        targetGain = b.gain
        pan = b.pan
        effects = rebuildChain(effects, b.effects, ctx: ctx, plugins: plugins)
    }

    func clear(_ n: Int) { for i in 0..<n { mixL[i] = 0; mixR[i] = 0 } }
}
