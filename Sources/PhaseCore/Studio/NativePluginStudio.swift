import Foundation

/// Native (.phaseplugin) effects and instruments in the project.
extension Studio {
    public var nativePlugins: NativePlugins { .shared }

    /// Finds an installed native plugin by id or name, of `kind` if given.
    public func findNativePlugin(_ query: String, kind: NativePlugin.Kind? = nil) throws -> NativePlugin {
        if let p = NativePlugins.shared.find(query, kind: kind) { return p }
        let list = NativePlugins.shared.plugins.filter { kind == nil || $0.kind == kind }
        let what = kind.map { "\($0.rawValue) plugin" } ?? "plugin"
        throw StudioError(list.isEmpty
            ? "No native \(what)s are installed. Put .phaseplugin bundles in \(NativePlugins.userFolder.path) and call reload_plugins."
            : "No native \(what) '\(query)'. Installed: \(list.map { "\($0.name) (\($0.id))" }.joined(separator: ", ")).")
    }

    /// Inserts a native effect plugin on a track, bus or the master.
    @discardableResult
    public func addNativeEffect(_ target: EffectTarget, plugin: NativePlugin, params: [String: Any] = [:], position: Int? = nil) throws -> String {
        guard plugin.kind == .effect else { throw StudioError("\(plugin.name) is an instrument; set it on a track with set_synth plugin.") }
        let merged = try plugin.merge(plugin.defaults, changes: params)
        let id = withEffects(target) { fx, p in
            let slot = EffectSlot(id: p.makeId("fx"), kind: .native, params: merged, native: plugin.id)
            fx.insert(slot, at: min(max(position ?? fx.count, 0), fx.count))
            return slot.id
        }
        return id
    }

    /// Validates param changes for a native effect slot.
    func mergeNativeEffect(_ slot: EffectSlot, _ changes: [String: Any]) throws -> [String: Double] {
        guard let id = slot.native, let plugin = NativePlugins.shared.plugin(id: id) else {
            if changes.isEmpty { return slot.params }
            throw StudioError("The plugin '\(slot.native ?? "?")' isn't installed, so its parameters can't be set.")
        }
        return try plugin.merge(slot.params, changes: changes)
    }

    /// Makes a track play a native instrument plugin.
    public func setInstrument(_ index: Int, plugin: NativePlugin, params: [String: Any] = [:]) throws {
        guard plugin.kind == .instrument else { throw StudioError("\(plugin.name) is an effect; add it with add_effect.") }
        var patch = project.tracks[index].patch
        let keep = patch.external?.plugin == plugin.id ? patch.external!.params : plugin.defaults
        patch.engine = .external
        patch.external = ExternalInstrument(plugin: plugin.id, params: try plugin.merge(keep, changes: params))
        mutate { $0.tracks[index].patch = patch }
    }

    /// Sets parameters of a track's instrument plugin (param id → value).
    public func setInstrumentParams(_ index: Int, _ params: [String: Any], coalesce: String? = nil) throws {
        var patch = project.tracks[index].patch
        guard patch.engine == .external, let ext = patch.external else {
            throw StudioError("\(project.tracks[index].name) doesn't play a plugin instrument.")
        }
        guard let plugin = NativePlugins.shared.plugin(id: ext.plugin) else {
            throw StudioError("The instrument plugin '\(ext.plugin)' isn't installed.")
        }
        patch.external!.params = try plugin.merge(ext.params, changes: params)
        mutate(coalesce: coalesce) { $0.tracks[index].patch = patch }
    }

    /// Splits `plugin.<id>` entries (instrument plugin params) out of synth params.
    static func splitPluginParams(_ params: [String: Any]) -> (synth: [String: Any], plugin: [String: Any]) {
        var synth: [String: Any] = [:], plugin: [String: Any] = [:]
        for (k, v) in params {
            if k == "plugin", let d = v as? [String: Any] { plugin.merge(d) { $1 } }
            else if k.hasPrefix("plugin.") { plugin[String(k.dropFirst(7))] = v }
            else { synth[k] = v }
        }
        return (synth, plugin)
    }
}
