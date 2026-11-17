import XCTest
@testable import PhaseCore

/// Renders notes through the engine and checks the piano and poly engines by measurement.
final class InstrumentTests: XCTestCase {
    static let sr = 48000.0

    /// Plays `notes` (pitch, start beat, beats, velocity) at 120 bpm and returns the left channel.
    func render(_ patch: SynthPatch, _ notes: [(Int, Double, Double, Double)], seconds: Double) -> [Float] {
        var p = Project(tempo: 120)
        p.loopEnabled = false
        var t = Track(id: "t", name: "t", colorIndex: 0)
        t.patch = patch
        t.clips = [Clip(id: "c", name: "c", start: 0, length: 64,
                        notes: notes.map { Note(pitch: $0.0, start: $0.1, duration: $0.2, velocity: $0.3) })]
        p.tracks = [t]
        let core = EngineCore(sampleRate: InstrumentTests.sr)
        core.handle(.load(CompiledProject(p).linear()))
        core.handle(.play)
        let total = Int(seconds * InstrumentTests.sr)
        let l = UnsafeMutablePointer<Float>.allocate(capacity: total + 512), r = UnsafeMutablePointer<Float>.allocate(capacity: total + 512)
        defer { l.deallocate(); r.deallocate() }
        var off = 0
        while off < total { core.render(frames: 512, left: l + off, right: r + off); off += 512 }
        return Array(UnsafeBufferPointer(start: l, count: total))
    }

    func rms(_ x: [Float], _ from: Double, _ to: Double) -> Double {
        let a = Int(from * InstrumentTests.sr), b = min(x.count, Int(to * InstrumentTests.sr))
        guard b > a else { return 0 }
        var s = 0.0
        for i in a..<b { s += Double(x[i]) * Double(x[i]) }
        return sqrt(s / Double(b - a))
    }

    /// Magnitude of the DFT of x[from..<from+len] at `freq` (Hann window).
    func magnitude(_ x: [Float], at freq: Double, from: Double, len: Int = 8192) -> Double {
        let a = Int(from * InstrumentTests.sr)
        var re = 0.0, im = 0.0
        for i in 0..<len where a + i < x.count {
            let w = 0.5 - 0.5 * cos(2 * Double.pi * Double(i) / Double(len - 1))
            let ph = 2 * Double.pi * freq * Double(i) / InstrumentTests.sr
            re += Double(x[a + i]) * w * cos(ph); im -= Double(x[a + i]) * w * sin(ph)
        }
        return sqrt(re * re + im * im)
    }

    /// The frequency near `guess` with the strongest DFT peak (searched in 0.1 Hz-ish steps).
    func peak(_ x: [Float], near guess: Double, from: Double, cents: Double = 60) -> Double {
        var best = guess, bestM = 0.0
        var c = -cents
        while c <= cents {
            let f = guess * pow(2, c / 1200)
            let m = magnitude(x, at: f, from: from, len: 32768)
            if m > bestM { bestM = m; best = f }
            c += 1
        }
        return best
    }

    /// Spectral centroid of a 4096-sample frame.
    func centroid(_ x: [Float], from: Double) -> Double {
        var num = 0.0, den = 0.0
        var f = 100.0
        while f < 12000 {
            let m = magnitude(x, at: f, from: from, len: 4096)
            num += f * m; den += m
            f += 100
        }
        return num / max(den, 1e-12)
    }

    func piano(_ edit: (inout PianoParams) -> Void = { _ in }) -> SynthPatch {
        var p = Presets.named("Concert Grand")!.patch
        edit(&p.piano)
        return p
    }

    func testPianoIsInTuneAndStretched() {
        // A4 within a few cents of 440 (plus the stretch at A4: small).
        let a4 = render(piano(), [(69, 0, 4, 0.7)], seconds: 1.2)
        XCTAssertFalse(a4.contains { !$0.isFinite })
        let f = peak(a4, near: 440, from: 0.2)
        XCTAssertEqual(1200 * log2(f / 440), 0, accuracy: 6)
        // Partials are stretched: the 6th partial of A2 sits sharp of 6 × f1.
        let a2 = render(piano(), [(45, 0, 4, 0.7)], seconds: 1.5)
        let f1 = peak(a2, near: 110, from: 0.2)
        let f6 = peak(a2, near: 660, from: 0.2)
        XCTAssertGreaterThan(1200 * log2(f6 / (6 * f1)), 0.5)
    }

    func testPianoLouderIsBrighterAndDecays() {
        let soft = render(piano(), [(60, 0, 8, 0.25)], seconds: 1)
        let loud = render(piano(), [(60, 0, 8, 1.0)], seconds: 1)
        XCTAssertGreaterThan(rms(loud, 0, 0.5), rms(soft, 0, 0.5) * 2)
        XCTAssertGreaterThan(centroid(loud, from: 0.02), centroid(soft, from: 0.02) * 1.15)
        // Held, it still dies away: quieter after two seconds than at the start.
        let held = render(piano(), [(60, 0, 8, 0.8)], seconds: 3)
        XCTAssertLessThan(rms(held, 2.5, 3), rms(held, 0.05, 0.5) * 0.6)
        XCTAssertGreaterThan(rms(held, 2.5, 3), 1e-4)
    }

    func testDamperStopsAndPedalSustains() {
        // Note released after 0.5 s (beat 1): dampers stop it; with the pedal it rings on.
        let damped = render(piano(), [(60, 0, 1, 0.8)], seconds: 2)
        let pedal = render(piano { $0.pedal = 1 }, [(60, 0, 1, 0.8)], seconds: 2)
        XCTAssertLessThan(rms(damped, 1.5, 2), rms(pedal, 1.5, 2) * 0.05)
        XCTAssertGreaterThan(rms(pedal, 1.5, 2), rms(pedal, 0.1, 0.5) * 0.2)
        // The top of the keyboard has no dampers.
        let top = render(piano(), [(100, 0, 0.2, 0.8)], seconds: 1)
        XCTAssertGreaterThan(rms(top, 0.5, 0.7), 1e-4)
    }

    func testPianoModelsDiffer() {
        let grand = render(piano(), [(60, 0, 4, 0.8)], seconds: 0.6)
        let felt = render(piano { $0.model = .felt }, [(60, 0, 4, 0.8)], seconds: 0.6)
        XCTAssertLessThan(centroid(felt, from: 0.05), centroid(grand, from: 0.05) * 0.8)
    }

    func testFullKeyboardIsStable() {
        let chord = (21...108).filter { $0 % 5 == 0 }.map { ($0, 0.0, 2.0, 0.9) }
        let x = render(piano { $0.pedal = 1 }, chord, seconds: 1.5)
        XCTAssertFalse(x.contains { !$0.isFinite })
        XCTAssertLessThan(x.map { abs($0) }.max()!, 4)
        XCTAssertGreaterThan(rms(x, 0, 1), 0.01)
    }

    // MARK: Poly

    func poly(_ edit: (inout PolyParams) -> Void = { _ in }) -> SynthPatch {
        var p = SynthPatch()
        p.engine = .poly
        p.filter.type = .off
        p.poly.drift = 0
        p.poly.osc2.level = 0
        p.poly.filter1.cutoff = 20000; p.poly.filter2.cutoff = 20000; p.poly.filter2.envAmount = 0
        p.poly.filter2.resonance = 0
        edit(&p.poly)
        return p
    }

    func testPolyPlaysInTune() {
        let x = render(poly(), [(57, 0, 2, 0.8)], seconds: 0.8)
        XCTAssertGreaterThan(rms(x, 0.1, 0.6), 0.01)
        XCTAssertEqual(1200 * log2(peak(x, near: 220, from: 0.1) / 220), 0, accuracy: 4)
    }

    func testPolyFilterEnvelopeAndRouting() {
        // A closed 4-pole filter with no envelope is much darker than open.
        let open = render(poly(), [(48, 0, 2, 0.8)], seconds: 0.5)
        let closed = render(poly { $0.filter2.cutoff = 300 }, [(48, 0, 2, 0.8)], seconds: 0.5)
        XCTAssertLessThan(centroid(closed, from: 0.2), centroid(open, from: 0.2) * 0.6)
        // Parallel routing with the 2-pole as highpass passes highs the 4-pole cuts.
        let par = render(poly { $0.filter2.cutoff = 300; $0.routing = .parallel; $0.svfMode = .highpass; $0.filter1.cutoff = 2000 },
                         [(48, 0, 2, 0.8)], seconds: 0.5)
        XCTAssertGreaterThan(centroid(par, from: 0.2), centroid(closed, from: 0.2) * 2)
    }

    func testPolySyncFMAndUnisonAreStable() {
        let x = render(poly { p in
            p.osc2.level = 0.8; p.osc2.semitone = -5
            p.osc1.sync = .hard; p.osc1.semitone = 7; p.osc1.pulse = 0.5; p.osc1.sub = 0.5
            p.fm = 0.5; p.ring = 0.3; p.noise = 0.1; p.noiseColor = .pink
            p.unison = 8; p.drift = 1; p.env1Osc1 = 12
            p.filter2.cutoff = 800; p.filter2.resonance = 0.9; p.filter2.envAmount = 4
        }, [(36, 0, 2, 1), (48, 0, 2, 1), (60, 0, 2, 1), (72, 0, 2, 1)], seconds: 1.5)
        XCTAssertFalse(x.contains { !$0.isFinite })
        XCTAssertLessThan(x.map { abs($0) }.max()!, 4)
        XCTAssertGreaterThan(rms(x, 0.1, 0.9), 0.01)
        // Released notes end (amp envelope release).
        XCTAssertLessThan(rms(x, 1.4, 1.5), 1e-3)
    }

    func testOldPatchesWithoutNewEnginesStillLoad() throws {
        var obj = SynthPatch().jsonObject()
        obj.removeValue(forKey: "poly"); obj.removeValue(forKey: "piano")
        let data = try JSONSerialization.data(withJSONObject: obj)
        let p = try JSONDecoder().decode(SynthPatch.self, from: data)
        XCTAssertEqual(p.poly, PolyParams())
        XCTAssertEqual(try SynthPatch().applying(["poly.osc1.saw": 0.5, "piano.pedal": 1]).piano.pedal, 1)
    }

    // MARK: Electric piano

    func testEPianoInTuneAndBarksWhenPlayedHard() {
        let rhodes = Presets.named("Suitcase Rhodes")!.patch
        let x = render(rhodes, [(57, 0, 4, 0.6)], seconds: 1)
        XCTAssertFalse(x.contains { !$0.isFinite })
        XCTAssertEqual(1200 * log2(peak(x, near: 220, from: 0.1) / 220), 0, accuracy: 15)
        // Harder notes drive the pickup further into its curve: more harmonics against the fundamental.
        func h2(_ v: Double) -> Double {
            let y = render(rhodes, [(57, 0, 4, v)], seconds: 0.5)
            return magnitude(y, at: 440, from: 0.05) / magnitude(y, at: 220, from: 0.05)
        }
        XCTAssertGreaterThan(h2(1.0), h2(0.3) * 3)
        // The bell fades: brighter at the start than a second later.
        XCTAssertGreaterThan(centroid(x, from: 0.01), centroid(x, from: 0.8) * 1.5)
    }

    func testEPianoDampersAndPedal() {
        var rhodes = Presets.named("Suitcase Rhodes")!.patch
        rhodes.epiano.tremolo = 0
        let damped = render(rhodes, [(60, 0, 1, 0.7)], seconds: 1.5)
        rhodes.epiano.pedal = 1
        let held = render(rhodes, [(60, 0, 1, 0.7)], seconds: 1.5)
        XCTAssertLessThan(rms(damped, 1.0, 1.5), 1e-4)
        XCTAssertGreaterThan(rms(held, 1.0, 1.5), rms(held, 0.1, 0.4) * 0.3)
    }

    func testWurlitzerAndModelsAreStable() {
        for model in EPianoModel.allCases {
            var p = Presets.named("Suitcase Rhodes")!.patch
            p.epiano.model = model; p.epiano.bark = 1; p.epiano.drive = 1; p.epiano.tremolo = 1
            let chord = (28...103).filter { $0 % 7 == 0 }.map { ($0, 0.0, 1.0, 1.0) }
            let x = render(p, chord, seconds: 1)
            XCTAssertFalse(x.contains { !$0.isFinite }, "\(model)")
            XCTAssertLessThan(x.map { abs($0) }.max()!, 4, "\(model)")
            XCTAssertGreaterThan(rms(x, 0, 0.5), 0.01, "\(model)")
        }
    }

    // MARK: Bass

    func testBassIsDeepAndInTune() {
        let x = render(Presets.named("Taurus Bass")!.patch, [(36, 0, 2, 0.9)], seconds: 0.8)
        XCTAssertFalse(x.contains { !$0.isFinite })
        XCTAssertGreaterThan(rms(x, 0.05, 0.6), 0.05)
        XCTAssertEqual(1200 * log2(peak(x, near: 65.41, from: 0.1) / 65.41), 0, accuracy: 15)
        // The contour closes the ladder: darker after the decay than at the attack.
        XCTAssertGreaterThan(centroid(x, from: 0.005), centroid(x, from: 0.6) * 1.2)
        // Self-oscillating ladder stays bounded.
        var p = Presets.named("Taurus Bass")!.patch
        p.bass.resonance = 1; p.bass.drive = 1; p.bass.unison = 4; p.bass.envAmount = 8
        let y = render(p, [(24, 0, 2, 1), (48, 2, 2, 1)], seconds: 2.2)
        XCTAssertFalse(y.contains { !$0.isFinite })
        XCTAssertLessThan(y.map { abs($0) }.max()!, 4)
    }

    // MARK: Acoustic kit

    func testAcousticKitPiecesSound() {
        let kit = Presets.named("Break Kit")!.patch
        for note in [36, 37, 38, 39, 42, 44, 46, 45, 49, 51, 53, 54, 56, 70] {
            let x = render(kit, [(note, 0, 0.25, 0.9)], seconds: 0.4)
            XCTAssertFalse(x.contains { !$0.isFinite }, "\(note)")
            XCTAssertGreaterThan(rms(x, 0, 0.1), 0.003, "note \(note) is silent")
        }
        // Kick low, hats high.
        let kick = render(kit, [(36, 0, 0.25, 0.9)], seconds: 0.3)
        let hat = render(kit, [(42, 0, 0.25, 0.9)], seconds: 0.3)
        XCTAssertLessThan(centroid(kick, from: 0.01), 1200)
        XCTAssertGreaterThan(centroid(hat, from: 0.002), 3500)
        // Ghost notes are much quieter but keep the wires.
        let ghost = render(kit, [(38, 0, 0.25, 0.25)], seconds: 0.3)
        let hit = render(kit, [(38, 0, 0.25, 1)], seconds: 0.3)
        XCTAssertLessThan(rms(ghost, 0, 0.1), rms(hit, 0, 0.1) * 0.4)
        XCTAssertGreaterThan(centroid(ghost, from: 0.01), 1500)
        // A closed hat chokes the open one.
        let open = render(kit, [(46, 0, 1, 0.9)], seconds: 0.8)
        let choked = render(kit, [(46, 0, 1, 0.9), (42, 0.25, 0.25, 0.01)], seconds: 0.8)
        XCTAssertLessThan(rms(choked, 0.5, 0.8), rms(open, 0.5, 0.8) * 0.3)
    }

    // MARK: Effects and template

    func testHallReverbTail() {
        var p = Project(tempo: 120)
        p.loopEnabled = false
        var t = Track(id: "t", name: "t", colorIndex: 0)
        t.patch = Presets.named("Sub Bass")!.patch
        t.patch.analog.osc1.wave = .saw; t.patch.filter.type = .off
        t.effects = [EffectSlot(id: "h", kind: .hall, params: ["decay": 3, "mix": 0.5]), EffectSlot(id: "e", kind: .ensemble)]
        t.clips = [Clip(id: "c", name: "c", start: 0, length: 4, notes: [Note(pitch: 60, start: 0, duration: 0.25)])]
        p.tracks = [t]
        let core = EngineCore(sampleRate: InstrumentTests.sr)
        core.handle(.load(CompiledProject(p).linear()))
        core.handle(.play)
        let n = Int(3 * InstrumentTests.sr)
        let l = UnsafeMutablePointer<Float>.allocate(capacity: n + 512), r = UnsafeMutablePointer<Float>.allocate(capacity: n + 512)
        defer { l.deallocate(); r.deallocate() }
        var off = 0
        while off < n { core.render(frames: 512, left: l + off, right: r + off); off += 512 }
        let x = Array(UnsafeBufferPointer(start: l, count: n)), y = Array(UnsafeBufferPointer(start: r, count: n))
        XCTAssertFalse(x.contains { !$0.isFinite })
        // The note is over by 0.5 s; the hall rings on, and left and right differ.
        XCTAssertGreaterThan(rms(x, 1.0, 1.5), 1e-3)
        XCTAssertLessThan(rms(x, 2.5, 3.0), rms(x, 1.0, 1.5))
        var diff = 0.0
        for i in Int(1.0 * InstrumentTests.sr)..<Int(1.5 * InstrumentTests.sr) { diff += Double(abs(x[i] - y[i])) }
        XCTAssertGreaterThan(diff, 1)
    }

    func testTemplateBuildsAndLoads() throws {
        let t = try XCTUnwrap(Studio.template(named: "Atmospheric Drum & Bass"))
        XCTAssertNotNil(Studio.template(named: "atmospheric"))
        let p = t.build()
        XCTAssertEqual(p.tempo, 170)
        XCTAssertGreaterThanOrEqual(p.tracks.count, 6)
        XCTAssertTrue(p.tracks.contains { $0.patch.engine == .epiano })
        XCTAssertTrue(p.tracks.contains { $0.patch.engine == .bass })
        XCTAssertTrue(p.tracks.contains { $0.patch.engine == .drums && $0.patch.drums.kit == .acoustic })
        // Round-trips through JSON.
        let data = try JSONEncoder().encode(p)
        XCTAssertEqual(try JSONDecoder().decode(Project.self, from: data), p)
    }

    func testOldDrumPatchesStayElectronic() throws {
        var obj = SynthPatch().jsonObject()
        var drums = obj["drums"] as! [String: Any]
        drums.removeValue(forKey: "kit"); drums.removeValue(forKey: "crunch")
        obj["drums"] = drums
        obj.removeValue(forKey: "epiano"); obj.removeValue(forKey: "bass")
        let p = try JSONDecoder().decode(SynthPatch.self, from: JSONSerialization.data(withJSONObject: obj))
        XCTAssertEqual(p.drums.kit, .electronic)
        XCTAssertEqual(p.epiano, EPianoParams())
    }
}
