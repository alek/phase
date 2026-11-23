import Foundation
import PhasePluginABI

/// A parameter of a native plugin, read from its descriptor.
public struct NativeParam: Sendable, Identifiable {
    public let id: String
    public let name: String
    public let unit: String
    public let min: Double
    public let max: Double
    public let defaultValue: Double
    /// 0 = continuous.
    public let step: Double
    public let log: Bool
    /// One per step from min to max, for choice parameters.
    public let labels: [String]
    public let help: String
    /// Section in the plugin's full view ("" when the plugin doesn't group its parameters).
    public let group: String
    /// Shown in the compact view too.
    public let main: Bool

    public func clamp(_ v: Double) -> Double {
        var x = Swift.min(Swift.max(v, min), max)
        if step > 0 { x = min + ((x - min) / step).rounded() * step }
        return x
    }

    /// As an effect parameter, so effect chains show and validate it like a built-in one.
    var effectSpec: EffectParamSpec {
        let choices = labels.isEmpty ? "" : labels.enumerated().map { "\(fmtNum(min + Double($0.offset) * Swift.max(step, 1))) \($0.element)" }.joined(separator: ", ")
        return EffectParamSpec(name: id, label: name, min: min, max: max, defaultValue: defaultValue, unit: unit, log: log && min > 0,
                               help: [help, choices].filter { !$0.isEmpty }.joined(separator: ". "))
    }
}

private func fmtNum(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(v) }

/// One plugin from a loaded library: what it is, and how to make instances of it.
public final class NativePlugin: @unchecked Sendable, Identifiable {
    public enum Kind: String, Sendable { case effect, instrument }

    public let id: String
    public let name: String
    public let vendor: String
    public let version: String
    public let summary: String
    public let kind: Kind
    public let params: [NativeParam]
    /// The library it came from.
    public let path: String
    /// The descriptor, with fields past its struct_size zeroed.
    let d: PhasePluginDescriptor

    init(desc d: PhasePluginDescriptor, kind: Kind, path: String) {
        self.d = d
        self.kind = kind
        self.path = path
        id = String(cString: d.id)
        name = d.name.map { String(cString: $0) } ?? id
        vendor = d.vendor.map { String(cString: $0) } ?? ""
        version = d.version.map { String(cString: $0) } ?? ""
        summary = d.description.map { String(cString: $0) } ?? ""
        let groups = d.param_groups
        params = (0..<Int(d.param_count)).map { i in
            let p = d.params[i]
            let step = Double(p.step)
            let lo = Double(p.min), hi = Double(p.max)
            var labels: [String] = []
            if let ls = p.labels, step > 0 {
                let n = Int(((hi - lo) / step).rounded()) + 1
                labels = (0..<n).map { ls[$0].map { String(cString: $0) } ?? "" }
            }
            return NativeParam(id: String(cString: p.id), name: p.name.map { String(cString: $0) } ?? String(cString: p.id),
                               unit: p.unit.map { String(cString: $0) } ?? "", min: lo, max: hi,
                               defaultValue: Double(p.def), step: step, log: p.flags & UInt32(PHASE_PARAM_LOG) != 0,
                               labels: labels, help: p.help.map { String(cString: $0) } ?? "",
                               group: groups.flatMap { $0[i] }.map { String(cString: $0) } ?? "",
                               main: p.flags & UInt32(PHASE_PARAM_MAIN) != 0)
        }
    }

    /// Whether the plugin draws a picture of itself.
    public var draws: Bool { d.draw != nil }

    /// The plugin's picture at `beat` with the given parameter values (id → value; missing ids
    /// take their default). Empty when it doesn't draw.
    public func draw(_ values: [String: Double], beat: Double, playing: Bool, max: Int = 4096) -> [PluginMark] {
        guard let draw = d.draw else { return [] }
        let vals = params.map { Float($0.clamp(values[$0.id] ?? $0.defaultValue)) }
        var items = [PhaseDrawItem](repeating: PhaseDrawItem(), count: max)
        let n = vals.withUnsafeBufferPointer { v in
            items.withUnsafeMutableBufferPointer { draw(v.baseAddress, beat, playing ? 1 : 0, $0.baseAddress, UInt32(max)) }
        }
        return items.prefix(Swift.min(Int(n), max)).compactMap(PluginMark.init)
    }

    public func param(_ id: String) -> NativeParam? { params.first { $0.id == id } }

    public var defaults: [String: Double] { Dictionary(uniqueKeysWithValues: params.map { ($0.id, $0.defaultValue) }) }

    /// Clamps `changes` (param id → number) and merges them over `base`; unknown ids throw.
    public func merge(_ base: [String: Double], changes: [String: Any]) throws -> [String: Double] {
        var out = base
        for (k, v) in changes {
            guard let p = param(k) else {
                throw ParamError("\(name) has no parameter '\(k)'. Valid: \(params.map(\.id).joined(separator: ", ")).")
            }
            if let s = v as? String, let i = p.labels.firstIndex(where: { $0.caseInsensitiveCompare(s) == .orderedSame }) {
                out[k] = p.min + Double(i) * Swift.max(p.step, 1)
                continue
            }
            guard let n = (v as? NSNumber)?.doubleValue ?? (v as? String).flatMap(Double.init), n.isFinite else {
                throw ParamError("\(name) parameter '\(k)' expects a number\(p.labels.isEmpty ? "" : " or one of: \(p.labels.joined(separator: ", "))").")
            }
            out[k] = p.clamp(n)
        }
        return out
    }

    func makeInstance(sampleRate: Double) -> NativeInstance? {
        guard let create = d.create, let raw = create(sampleRate, UInt32(kBlock)) else { return nil }
        return NativeInstance(plugin: self, raw: raw)
    }
}

/// One mark of a plugin's picture (PhaseDrawItem): in a square from -1 to 1, y up.
public struct PluginMark: Equatable, Sendable {
    public enum Kind: Sendable { case dot, line, ring }
    public let kind: Kind
    public let x, y, x2, y2: Double
    /// Dot radius or line width.
    public let size: Double
    /// 0...1 around the colour wheel, or nil for the track's colour.
    public let hue: Double?
    public let alpha: Double

    init?(_ i: PhaseDrawItem) {
        switch i.kind {
        case UInt32(PHASE_DRAW_DOT.rawValue): kind = .dot
        case UInt32(PHASE_DRAW_LINE.rawValue): kind = .line
        case UInt32(PHASE_DRAW_RING.rawValue): kind = .ring
        default: return nil
        }
        let all = [i.x, i.y, i.x2, i.y2, i.size, i.hue, i.alpha]
        guard all.allSatisfy(\.isFinite) else { return nil }
        x = Double(i.x); y = Double(i.y); x2 = Double(i.x2); y2 = Double(i.y2)
        size = Double(max(0, i.size))
        hue = i.hue < 0 ? nil : Double(i.hue.truncatingRemainder(dividingBy: 1))
        alpha = Double(min(1, max(0, i.alpha)))
    }
}

/// A running instance. Created and destroyed on whatever thread loads the project (the audio
/// thread, for playback); everything else runs on the audio thread.
final class NativeInstance {
    let plugin: NativePlugin
    private let raw: UnsafeMutableRawPointer
    private let d: PhasePluginDescriptor
    /// Last value sent per parameter index (NaN = never).
    private var sent: [Float]

    init(plugin: NativePlugin, raw: UnsafeMutableRawPointer) {
        self.plugin = plugin
        self.raw = raw
        d = plugin.d
        sent = Array(repeating: .nan, count: plugin.params.count)
    }

    deinit { d.destroy?(raw) }

    /// Sends values that changed (param id → value; missing ids take their default).
    func apply(_ values: [String: Double]) {
        for (i, p) in plugin.params.enumerated() {
            let v = Float(p.clamp(values[p.id] ?? p.defaultValue))
            if v != sent[i] { sent[i] = v; d.set_param?(raw, UInt32(i), v) }
        }
    }

    func transport(tempo: Double, beat: Double?) {
        d.set_transport?(raw, tempo, beat ?? 0, beat == nil ? 0 : 1)
    }

    func process(_ l: Buf, _ r: Buf, _ n: Int) { d.process?(raw, l, r, UInt32(n)) }
    func noteOn(_ pitch: Int, _ velocity: Double) { d.note_on?(raw, Int32(pitch), Float(velocity)) }
    func noteOff(_ pitch: Int) { d.note_off?(raw, Int32(pitch)) }
    func allNotesOff() { d.all_notes_off?(raw) }
    func reset() { d.reset?(raw) }
}

/// Native (.phaseplugin) plugins installed for Phase: found in ~/Library/Application Support/
/// Phase/Plugins and in the folders listed in PHASE_PLUGIN_PATH (colon-separated). A library
/// that fails to load or describes itself wrongly is skipped and reported, never trusted.
///
/// Reloading picks up new and rebuilt libraries. A rebuilt library is loaded from a fresh copy
/// (macOS hands back the old code for a path it has already loaded), and effects and instruments
/// switch to the new code the next time the project reaches the engine. Libraries are never
/// unloaded, since instances of the old code may still be running.
public final class NativePlugins: @unchecked Sendable {
    public static let shared = NativePlugins()

    public struct LoadError: Sendable {
        public let path: String
        public let message: String
    }

    private struct State {
        var plugins: [NativePlugin] = []
        var errors: [LoadError] = []
        /// Loaded libraries by original path, with the modification date they were loaded at.
        var libraries: [String: (date: Date, plugins: [NativePlugin], error: String?)] = [:]
        var scanned = false
    }
    private let state = UnfairLock(initialState: State())

    /// Where plugins are looked for: the ones that come with Phase (Phase.app/Contents/PlugIns),
    /// the user folder, then PHASE_PLUGIN_PATH. The first library to claim an id wins.
    public static var searchPaths: [URL] {
        var out = [userFolder]
        if let builtIn = Bundle.main.builtInPlugInsURL, Bundle.main.bundleURL.pathExtension == "app" { out.insert(builtIn, at: 0) }
        if let extra = ProcessInfo.processInfo.environment["PHASE_PLUGIN_PATH"] {
            out += extra.split(separator: ":").map { URL(fileURLWithPath: (String($0) as NSString).expandingTildeInPath) }
        }
        return out
    }

    public static var userFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Phase/Plugins")
    }

    public var plugins: [NativePlugin] { scanIfNeeded(); return state.withLock { $0.plugins } }
    public var errors: [LoadError] { scanIfNeeded(); return state.withLock { $0.errors } }
    public var effects: [NativePlugin] { plugins.filter { $0.kind == .effect } }
    public var instruments: [NativePlugin] { plugins.filter { $0.kind == .instrument } }

    /// By exact id. Safe on the audio thread (does not scan).
    public func plugin(id: String) -> NativePlugin? {
        state.withLock { s in s.plugins.first { $0.id == id } }
    }

    /// By id, then name (case-insensitive), then a partial name or id.
    public func find(_ query: String, kind: NativePlugin.Kind? = nil) -> NativePlugin? {
        let all = plugins.filter { kind == nil || $0.kind == kind }
        let q = query.lowercased()
        return all.first { $0.id.lowercased() == q } ?? all.first { $0.name.lowercased() == q }
            ?? all.first { $0.name.lowercased().contains(q) || $0.id.lowercased().contains(q) }
    }

    private func scanIfNeeded() {
        if !state.withLock({ $0.scanned }) { reload() }
    }

    /// Scans the search paths again. Returns how many plugins are available.
    @discardableResult
    public func reload(paths: [URL]? = nil) -> Int {
        let fm = FileManager.default
        var libraries: [String] = []
        for dir in paths ?? Self.searchPaths {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: dir.path, isDirectory: &isDir) else { continue }
            if !isDir.boolValue || dir.pathExtension == "phaseplugin" { libraries.append(dir.path); continue }
            for name in ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
            where name.hasSuffix(".phaseplugin") || name.hasSuffix(".dylib") {
                libraries.append(dir.appendingPathComponent(name).path)
            }
        }
        let previous = state.withLock { $0.libraries }
        var next: [String: (date: Date, plugins: [NativePlugin], error: String?)] = [:]
        var plugins: [NativePlugin] = [], errors: [LoadError] = []
        var seen: Set<String> = []
        for path in libraries {
            guard let binary = Self.binary(of: path) else {
                errors.append(LoadError(path: path, message: "No library inside the bundle (expected Contents/MacOS/<name>)."))
                continue
            }
            let date = (try? fm.attributesOfItem(atPath: binary)[.modificationDate] as? Date) ?? .distantPast
            let entry: (date: Date, plugins: [NativePlugin], error: String?)
            if let old = previous[path], old.date == date {
                entry = old
            } else {
                // A library loaded before has to be copied for its new code to load.
                let load = previous[path] == nil ? binary : Self.freshCopy(of: binary) ?? binary
                switch Self.load(load, reportedAs: path) {
                case .success(let ps): entry = (date, ps, nil)
                case .failure(let e): entry = (date, [], e.message)
                }
            }
            next[path] = entry
            if let e = entry.error { errors.append(LoadError(path: path, message: e)) }
            for p in entry.plugins {
                if seen.insert(p.id).inserted { plugins.append(p) }
                else { errors.append(LoadError(path: path, message: "Plugin id '\(p.id)' is already used by another library; skipped.")) }
            }
        }
        state.withLock { s in
            s.libraries = next
            s.plugins = plugins
            s.errors = errors
            s.scanned = true
        }
        return plugins.count
    }

    private struct Failure: Error { let message: String }

    /// The binary for a path: the library itself, or Contents/MacOS/<name> (or a lone file in
    /// Contents/MacOS) of a bundle.
    static func binary(of path: String) -> String? {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else { return nil }
        if !isDir.boolValue { return path }
        let macos = (path as NSString).appendingPathComponent("Contents/MacOS")
        if let exec = Bundle(path: path)?.executablePath, FileManager.default.fileExists(atPath: exec) { return exec }
        let named = (macos as NSString).appendingPathComponent(((path as NSString).lastPathComponent as NSString).deletingPathExtension)
        if FileManager.default.fileExists(atPath: named) { return named }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: macos)) ?? []
        return files.count == 1 ? (macos as NSString).appendingPathComponent(files[0]) : nil
    }

    private static func freshCopy(of binary: String) -> String? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("phase-plugins", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent("\(UUID().uuidString)-\((binary as NSString).lastPathComponent)").path
        return (try? FileManager.default.copyItem(atPath: binary, toPath: dest)) != nil ? dest : nil
    }

    private static func load(_ binary: String, reportedAs path: String) -> Result<[NativePlugin], Failure> {
        guard let handle = dlopen(binary, RTLD_NOW | RTLD_LOCAL) else {
            return .failure(Failure(message: "Couldn't load: \(dlerror().map { String(cString: $0) } ?? "unknown error")"))
        }
        guard let sym = dlsym(handle, "phase_plugin_entry") else {
            return .failure(Failure(message: "Not a Phase plugin: it doesn't export phase_plugin_entry."))
        }
        let entry = unsafeBitCast(sym, to: PhasePluginEntryFn.self)
        var out: [NativePlugin] = []
        var problems: [String] = []
        // Descriptors from before param_groups and draw end there.
        let firstSize = MemoryLayout<PhasePluginDescriptor>.offset(of: \PhasePluginDescriptor.param_groups)!
        for index in 0..<64 {
            guard let desc = entry(UInt32(index)) else { break }
            let raw = UnsafeRawPointer(desc)
            let version = raw.load(as: UInt32.self), size = Int(raw.load(fromByteOffset: 4, as: UInt32.self))
            let idOffset = MemoryLayout<PhasePluginDescriptor>.offset(of: \PhasePluginDescriptor.id)!
            let label = raw.load(fromByteOffset: idOffset, as: UnsafePointer<CChar>?.self).map { String(cString: $0) } ?? "#\(index)"
            if version != UInt32(PHASE_PLUGIN_API_VERSION) {
                problems.append("\(label): built for plugin API \(version), Phase uses \(PHASE_PLUGIN_API_VERSION).")
                continue
            }
            if size < firstSize {
                problems.append("\(label): descriptor is \(size) bytes, expected at least \(firstSize).")
                continue
            }
            // Copy only what the plugin declared; later fields stay zero (absent).
            var d = PhasePluginDescriptor()
            withUnsafeMutableBytes(of: &d) { _ = memcpy($0.baseAddress!, raw, Swift.min(size, $0.count)) }
            guard d.id != nil, let kind = d.kind == UInt32(PHASE_PLUGIN_EFFECT.rawValue) ? NativePlugin.Kind.effect
                    : d.kind == UInt32(PHASE_PLUGIN_INSTRUMENT.rawValue) ? .instrument : nil else {
                problems.append("\(label): missing id or unknown kind \(d.kind).")
                continue
            }
            var missing = [("create", d.create == nil), ("destroy", d.destroy == nil), ("process", d.process == nil),
                           ("set_param", d.set_param == nil && d.param_count > 0)].filter(\.1).map(\.0)
            if kind == .instrument {
                missing += [("note_on", d.note_on == nil), ("note_off", d.note_off == nil)].filter(\.1).map(\.0)
            }
            if d.param_count > 0 && d.params == nil { missing.append("params") }
            if !missing.isEmpty {
                problems.append("\(label): missing \(missing.joined(separator: ", ")).")
                continue
            }
            if let bad = (0..<Int(d.param_count)).first(where: { d.params[$0].id == nil || !(d.params[$0].min <= d.params[$0].max) }) {
                problems.append("\(label): parameter \(bad) has no id or an empty range.")
                continue
            }
            out.append(NativePlugin(desc: d, kind: kind, path: path))
        }
        if out.isEmpty {
            return .failure(Failure(message: problems.isEmpty ? "The library describes no plugins." : problems.joined(separator: " ")))
        }
        return .success(out)
    }
}

/// An effect slot running a native plugin. A missing plugin passes audio through untouched.
final class NativeFX: EffectProcessor, TransportAware {
    private var instance: NativeInstance?
    private var tempo = 120.0
    private var sampleRate = 48000.0

    func update(_ slot: EffectSlot, ctx: RenderContext) {
        tempo = ctx.tempo
        sampleRate = ctx.sampleRate
        let plugin = slot.native.flatMap { NativePlugins.shared.plugin(id: $0) }
        // A reload hands out a new plugin object: switch to its code.
        if instance?.plugin !== plugin {
            instance = plugin.flatMap { $0.kind == .effect ? $0.makeInstance(sampleRate: sampleRate) : nil }
        }
        instance?.apply(slot.params)
    }

    func transport(beat: Double?) { instance?.transport(tempo: tempo, beat: beat) }

    func process(_ l: Buf, _ r: Buf, _ n: Int) { instance?.process(l, r, n) }
}

extension SynthPatch {
    /// What plays the track, for labels: the engine, or the instrument plugin's name.
    public var instrumentName: String {
        guard engine == .external else { return engine.rawValue }
        return external.map { NativePlugins.shared.plugin(id: $0.plugin)?.name ?? $0.plugin } ?? "plugin"
    }
}
