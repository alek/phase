import Foundation

/// Where an effect chain lives: a track, a submix bus, or the master.
public enum EffectTarget: Equatable, Hashable, Sendable {
    case track(Int)
    case master
    case bus(String)

    /// nil track index = master (the older API's convention).
    public init(_ track: Int?) { self = track.map { .track($0) } ?? .master }
}

extension Studio {
    // MARK: Buses

    /// Resolves a bus by id ("b7") or name (case-insensitive).
    public func busID(_ ref: Any?) throws -> String {
        guard let s = ref as? String else { throw StudioError("Missing 'bus'. Pass a bus id or name.") }
        let buses = project.busList
        if let b = buses.first(where: { $0.id == s }) ?? buses.first(where: { $0.name.lowercased() == s.lowercased() }) { return b.id }
        throw StudioError("No bus '\(s)'. Buses: \(buses.isEmpty ? "none (add_bus makes one)" : buses.map { "\($0.id) (\($0.name))" }.joined(separator: ", ")).")
    }

    /// Adds a submix bus and routes `tracks` (indices) into it. Returns its id.
    @discardableResult
    public func addBus(name: String? = nil, tracks: [Int] = []) -> String {
        mutate { p in
            let id = p.makeId("b")
            let n = p.busList.count
            var bus = Bus(id: id, name: name ?? "Bus \(n + 1)", colorIndex: (n + 5) % 8)
            bus.volumeDb = 0
            p.buses = p.busList + [bus]
            for i in tracks where p.tracks.indices.contains(i) { p.tracks[i].output = id }
            return id
        }
    }

    public func updateBus(_ id: String, coalesce: String? = nil, _ edit: (inout Bus) -> Void) {
        guard let i = project.busIndex(id: id) else { return }
        mutate(coalesce: coalesce) { p in edit(&p.buses![i]) }
    }

    /// Removes a bus; its tracks play straight into the master again.
    public func removeBus(_ id: String) {
        mutate { p in
            p.buses?.removeAll { $0.id == id }
            if p.buses?.isEmpty == true { p.buses = nil }
            for i in p.tracks.indices where p.tracks[i].output == id { p.tracks[i].output = nil }
        }
    }

    /// Sends a track into a bus, or back to the master (nil).
    public func route(track index: Int, to busID: String?) {
        updateTrack(index) { $0.output = busID }
    }

    /// Puts `tracks` on a new bus with a glitch on it: those tracks glitch together, the rest stay clean.
    @discardableResult
    public func glitchSubmix(tracks: [Int], name: String? = nil, params: [String: Any] = [:]) throws -> (bus: String, effect: String) {
        guard !tracks.isEmpty else { throw StudioError("Pass the tracks to glitch together.") }
        let merged = try EffectCatalog.merge(.glitch, base: EffectCatalog.defaults(.glitch), changes: params)
        return mutate { p in
            let id = p.makeId("b")
            let n = p.busList.count
            var bus = Bus(id: id, name: name ?? "Glitch", colorIndex: (n + 5) % 8)
            let fx = EffectSlot(id: p.makeId("fx"), kind: .glitch, params: merged)
            bus.effects = [fx]
            p.buses = p.busList + [bus]
            for i in tracks where p.tracks.indices.contains(i) { p.tracks[i].output = id }
            return (id, fx.id)
        }
    }

    // MARK: Count-in

    /// Clicks `bars` bars of metronome, then starts the transport.
    public func countIn(bars: Int) {
        core.send(.countIn(beats: Double(max(1, bars) * project.beatsPerBar), beatsPerBar: project.beatsPerBar))
        live.countIn = Double(max(1, bars) * project.beatsPerBar)
    }
}
