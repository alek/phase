import AppKit
import PhaseCore
import SwiftUI

/// The sampler's sample: loading a file (or an audio clip's part of one), cutting it into slices
/// and shaping each slice. Click a slice to hear it, double-click to cut there, drag a cut to
/// move it, right-click a cut to remove it.
struct SamplerPanel: View {
    @EnvironmentObject var studio: Studio
    let index: Int
    let track: Track
    let color: Color
    /// The slice picked in slices mode (keys mode picks with the patch's own slice).
    @State private var picked = 0
    @State private var speaking = false
    @State private var busy: String?
    @State private var phrase = ""
    @State private var phraseStep = 0.0
    @State private var phraseNote: String?

    private var params: SamplerParams { track.patch.sampler }
    private var data: SampleData? { params.file.flatMap { AudioPool.data($0) } }
    private var selected: Int { params.mode == .keys ? Int(params.slice.rounded()) : picked }

    var body: some View {
        PanelSection(title: "Sample", accent: color) {
            VStack(alignment: .leading, spacing: 12) {
                header
                if let data {
                    let slices = params.effectiveSlices(seconds: data.seconds)
                    SampleWaveform(data: data, slices: slices, selected: selected, color: color,
                                   keyName: { params.mode == .slices ? MusicTheory.noteName(Int(params.baseNote) + $0) : nil },
                                   select: { pick($0, play: true) },
                                   split: { t in if let k = try? studio.splitSlice(index, at: t) { pick(k, play: false) } },
                                   move: { cut, t in try? studio.moveCut(index, cut, to: t, coalesce: "sampler-cut-\(track.id)-\(cut)") },
                                   join: { cut in try? studio.joinSlice(index, cut); pick(max(0, cut - 1), play: false) })
                        .frame(width: 640, height: 150)
                    if slices.indices.contains(selected) { sliceControls(slices[selected], at: selected, count: slices.count) }
                    if slices.contains(where: { $0.label != nil }) { phraseRow(slices) }
                    Text("Click a slice to hear it · double-click to cut there · drag a cut to move it · right-click a cut to remove it")
                        .font(Theme.label(11)).foregroundStyle(Theme.ink3)
                } else {
                    Text(params.file.map { "Can't read \(($0 as NSString).lastPathComponent)." } ?? "Choose an audio file, or take one from an audio clip in the song.")
                        .font(Theme.label(12)).foregroundStyle(Theme.ink2)
                        .frame(width: 640, height: 80, alignment: .center)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.inset))
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "waveform").font(.system(size: 12)).foregroundStyle(Theme.ink2)
            Text(params.file.map { ($0 as NSString).lastPathComponent } ?? "No sample")
                .font(Theme.title(12)).foregroundStyle(Theme.ink).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: 220, alignment: .leading)
            if let data {
                Text(String(format: "%.2f s · %d slices", data.seconds, params.effectiveSlices(seconds: data.seconds).count))
                    .font(Theme.value(11)).foregroundStyle(Theme.ink3)
            }
            Spacer(minLength: 8)
            if let busy {
                ProgressView().controlSize(.small)
                Text(busy).font(Theme.label(11)).foregroundStyle(Theme.ink3)
            }
            capsule("Speak…") { speaking = true }
                .popover(isPresented: $speaking, arrowEdge: .bottom) {
                    SpeakPopover { text, voice, rate, cut in
                        speaking = false
                        let neural = NeuralVoices.Model.allCases.contains { m in voice?.hasPrefix(m.rawValue + ":") == true }
                        let note = neural
                            ? "Speaking (the first time downloads the voice)…" : "Speaking…"
                        run(note) { try await studio.speakToSampler(index, text: text, voice: voice, rate: rate, cut: cut) }
                    }
                }
                .help("Say words with a system voice into the sampler, a slice per word")
            capsule("Transcribe") { run("Listening…") { try await studio.transcribeSample(index) } }
                .disabled(data == nil || busy != nil)
                .help("Cut the sample at the words it says, and label each slice with its word")
            capsule("Choose File…") { chooseFile() }
            clipMenu
            sliceMenu.disabled(data == nil)
        }
        .frame(width: 640)
    }

    private func capsule(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(Theme.label(12)).foregroundStyle(Theme.ink)
                .padding(.horizontal, 12).frame(height: 26)
                .background(Capsule().fill(Theme.inset))
        }
        .buttonStyle(.plain).fixedSize()
    }

    private func menuLabel(_ title: String) -> some View {
        HStack(spacing: 5) {
            Text(title).font(Theme.label(12))
            Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
        }
        .foregroundStyle(Theme.ink)
        .padding(.horizontal, 12).frame(height: 26)
        .background(Capsule().fill(Theme.inset))
    }

    /// The audio clips in the song: load the part of its file a clip plays.
    private var clipMenu: some View {
        let clips = studio.project.tracks.flatMap { t in t.clips.compactMap { c in c.audio.map { (t, c, $0) } } }
        return Menu {
            if clips.isEmpty { Text("No audio clips in the song") }
            ForEach(clips, id: \.1.id) { t, c, a in
                Button("\(c.name) (\(t.name))") {
                    let secs = studio.project.tempoMap.seconds(from: c.start, to: c.end)
                    try? studio.loadSample(index, path: a.file, from: a.offset, to: a.offset + secs)
                    picked = 0
                }
            }
        } label: { menuLabel("From Clip") }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("Load the part of an audio file one of the song's clips plays")
    }

    private var sliceMenu: some View {
        Menu {
            Section("At transients") {
                Button("Fewer") { slice(.transients(sensitivity: 0.25)) }
                Button("Normal") { slice(.transients(sensitivity: 0.5)) }
                Button("More") { slice(.transients(sensitivity: 0.8)) }
            }
            Section("Equal parts") {
                ForEach([2, 4, 8, 16, 32], id: \.self) { n in Button("\(n)") { slice(.equal(count: n)) } }
            }
            Section("By beats, at \(Int(studio.project.tempo)) BPM") {
                Button("Every 1/16") { slice(.beats(0.25)) }
                Button("Every 1/8") { slice(.beats(0.5)) }
                Button("Every beat") { slice(.beats(1)) }
                Button("Every 2 beats") { slice(.beats(2)) }
                Button("Every bar") { slice(.beats(Double(studio.project.beatsPerBar))) }
            }
            Divider()
            Button("One slice (no cuts)") { slice(.whole) }
        } label: { menuLabel("Slice") }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("Cut the sample again: at its note starts, into equal parts, or by beats")
    }

    private func sliceControls(_ s: SampleSlice, at i: Int, count: Int) -> some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text("slice \(i + 1) of \(count)").font(Theme.title(12)).foregroundStyle(Theme.ink)
                Text(params.mode == .slices ? "key \(MusicTheory.noteName(Int(params.baseNote) + i))" : "every key, \(MusicTheory.noteName(Int(params.rootNote))) as recorded")
                    .font(Theme.label(11)).foregroundStyle(Theme.ink2)
                Text(String(format: "%.3f – %.3f s", s.start, s.end)).font(Theme.value(11)).foregroundStyle(Theme.ink3)
                TextField("word", text: Binding(get: { s.label ?? "" }, set: { v in
                    try? studio.updateSlice(index, slice: i, coalesce: "slice-label-\(track.id)-\(i)") { $0.label = v.isEmpty ? nil : v }
                }))
                .textFieldStyle(.roundedBorder).font(Theme.label(11)).frame(width: 130)
                .help("What this slice says: compose with it by typing a phrase below")
            }
            .frame(width: 150, alignment: .leading)
            Knob(label: "Pitch", value: s.pitch, mapping: ValueMapping(min: -24, max: 24, log: false), unit: "st", integer: true,
                 defaultValue: 0, color: color) { v in
                try? studio.updateSlice(index, slice: i, coalesce: "slice-pitch-\(track.id)-\(i)") { $0.pitch = v.rounded() }
            }
            .help("This slice up or down, in semitones")
            Knob(label: "Gain", value: s.gainDb, mapping: ValueMapping(min: -24, max: 12, log: false), unit: "dB",
                 defaultValue: 0, color: color) { v in
                try? studio.updateSlice(index, slice: i, coalesce: "slice-gain-\(track.id)-\(i)") { $0.gainDb = v }
            }
            VStack(spacing: 5) {
                PillToggle(title: s.reverse ? "on" : "off", on: s.reverse, onColor: color, onText: .white) {
                    try? studio.updateSlice(index, slice: i) { $0.reverse.toggle() }
                    audition(i)
                }
                .frame(height: 32)
                Text("reverse").font(Theme.label(10)).foregroundStyle(Theme.ink2)
            }
            Spacer(minLength: 0)
            capsule("Play") { audition(i) }
            if i > 0 { capsule("Join with previous") { try? studio.joinSlice(index, i); pick(i - 1, play: false) } }
        }
        .frame(width: 640)
    }

    /// Type a phrase in the slices' words and get a clip that says it.
    private func phraseRow(_ slices: [SampleSlice]) -> some View {
        let words = Array(Set(slices.compactMap(\.label))).sorted { $0.lowercased() < $1.lowercased() }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: "text.bubble").font(.system(size: 12)).foregroundStyle(Theme.ink2)
                TextField("Type a phrase in these words…", text: $phrase, onCommit: writePhrase)
                    .textFieldStyle(.roundedBorder).font(Theme.label(12))
                Picker("", selection: $phraseStep) {
                    Text("Natural").tag(0.0)
                    Text("1/16").tag(0.25)
                    Text("1/8").tag(0.5)
                    Text("1/4").tag(1.0)
                }
                .labelsHidden().frame(width: 90)
                .help("Each word's own length (to the next 1/16), or one word per step")
                capsule("Write Clip") { writePhrase() }.disabled(phrase.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Text(phraseNote ?? "Words: " + words.joined(separator: ", ") + " · punctuation rests")
                .font(Theme.label(11)).foregroundStyle(Theme.ink3).lineLimit(2)
        }
        .frame(width: 640)
    }

    private func writePhrase() {
        do {
            let made = try studio.sayPhrase(index, text: phrase, step: phraseStep > 0 ? phraseStep : nil)
            phraseNote = made.missing.isEmpty ? "Wrote a clip after the track's last one." : "Wrote a clip; no slice says " + made.missing.joined(separator: ", ") + " (rested)."
        } catch {
            phraseNote = error.localizedDescription
        }
    }

    /// Runs a slow job (speech) with a note in the header, and says if it fails.
    private func run(_ note: String, _ job: @escaping @MainActor () async throws -> Void) {
        busy = note
        Task { @MainActor in
            defer { busy = nil }
            do {
                try await job()
                picked = 0
            } catch {
                let a = NSAlert()
                a.messageText = "Couldn't do that"
                a.informativeText = error.localizedDescription
                a.runModal()
            }
        }
    }

    private func slice(_ method: SliceMethod) {
        try? studio.sliceSample(index, by: method)
        picked = 0
    }

    private func pick(_ i: Int, play: Bool) {
        if params.mode == .keys {
            if Int(params.slice.rounded()) != i { try? studio.setSynth(index, params: ["sampler.slice": i]) }
        } else {
            picked = i
        }
        if play { audition(i) }
    }

    /// Plays slice `i` on its key (in keys mode, the root key, once it's the slice that plays).
    private func audition(_ i: Int) {
        let key = params.mode == .keys ? Int(params.rootNote) : Int(params.baseNote) + i
        let len = data.map { d -> Double in
            let s = params.effectiveSlices(seconds: d.seconds)
            return s.indices.contains(i) ? s[i].length : 0.5
        } ?? 0.5
        // Seconds to beats at the song's tempo, so a gated slice plays through too.
        studio.audition(track: track.id, notes: [(0, key, 0.8, max(0.1, len * studio.project.tempo / 60))])
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.message = "Choose a sample to slice"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try studio.loadSample(index, path: url.path)
            picked = 0
        } catch {
            let a = NSAlert()
            a.messageText = "Couldn't load the sample"
            a.informativeText = error.localizedDescription
            a.runModal()
        }
    }
}

/// The sample's waveform with its slices: tinted in turn, the picked one brighter, the cuts
/// as handles to drag.
private struct SampleWaveform: View {
    let data: SampleData
    let slices: [SampleSlice]
    let selected: Int
    let color: Color
    let keyName: (Int) -> String?
    let select: (Int) -> Void
    let split: (Double) -> Void
    let move: (Int, Double) -> Void
    let join: (Int) -> Void
    /// Where the cut being dragged was when the drag began (seconds).
    @State private var dragOrigin: Double?

    /// The stretch shown: the slices' (a clip's part of a file), or the whole file.
    private var span: (Double, Double) {
        let a = slices.first?.start ?? 0, b = slices.last?.end ?? data.seconds
        return b > a ? (a, b) : (0, data.seconds)
    }

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            let (a, b) = span
            let x = { (t: Double) -> CGFloat in CGFloat((t - a) / (b - a)) * w }
            let time = { (px: CGFloat) -> Double in a + Double(max(0, min(w, px)) / w) * (b - a) }
            ZStack(alignment: .topLeading) {
                Canvas { ctx, size in
                    ctx.fill(Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 8), with: .color(Theme.inset))
                    for (i, s) in slices.enumerated() {
                        let r = CGRect(x: x(s.start), y: 0, width: max(1, x(s.end) - x(s.start)), height: size.height)
                        ctx.fill(Path(r), with: .color(color.opacity(i == selected ? 0.28 : (i % 2 == 0 ? 0.08 : 0.14))))
                    }
                    // Peaks: each column the loudest of its stretch.
                    let block = Double(SampleData.peakBlock)
                    let mid = size.height / 2
                    var path = Path()
                    for col in 0..<Int(size.width) {
                        let t0 = time(CGFloat(col)), t1 = time(CGFloat(col + 1))
                        let p0 = Int(t0 * data.sampleRate / block), p1 = max(p0 + 1, Int(t1 * data.sampleRate / block))
                        var m: Float = 0
                        for k in p0..<min(p1, data.peaks.count) { m = max(m, data.peaks[k]) }
                        let hgt = CGFloat(min(1, m)) * (mid - 4)
                        path.addRect(CGRect(x: CGFloat(col), y: mid - hgt, width: 1, height: max(0.5, hgt * 2)))
                    }
                    ctx.fill(path, with: .color(Theme.ink.opacity(0.7)))
                    for (i, s) in slices.enumerated() {
                        let left = x(s.start), width = x(s.end) - left
                        guard width > 22 else { continue }
                        // A word stands in for the slice's number; each label stays inside its slice.
                        let label = [s.label.map { "“\($0)”" } ?? String(i + 1), keyName(i)].compactMap { $0 }.joined(separator: " · ")
                        var c = ctx
                        c.clip(to: Path(CGRect(x: left, y: 0, width: width - 3, height: 22)))
                        c.draw(Text(label).font(Theme.label(10)).foregroundColor(i == selected ? Theme.ink : Theme.ink2),
                               at: CGPoint(x: left + 5, y: 5), anchor: .topLeading)
                        if s.reverse || s.pitch != 0 {
                            let tag = (s.reverse ? "◀︎ " : "") + (s.pitch != 0 ? String(format: "%+.0f st", s.pitch) : "")
                            ctx.draw(Text(tag).font(Theme.value(10)).foregroundColor(color), at: CGPoint(x: left + 5, y: size.height - 5), anchor: .bottomLeading)
                        }
                    }
                }
                .onClicks(single: { p in
                    let t = time(p.x)
                    if let i = slices.firstIndex(where: { t >= $0.start && t < $0.end }) { select(i) }
                }, double: { p in split(time(p.x)) })
                // A handle on every cut between slices.
                ForEach(1..<max(1, slices.count), id: \.self) { i in
                    CutHandle(height: h, color: color, drag: { dx in
                        let origin = dragOrigin ?? slices[i].start
                        if dragOrigin == nil { dragOrigin = origin }
                        move(i, origin + Double(dx / w) * (b - a))
                    }, end: { dragOrigin = nil })
                        .offset(x: x(slices[i].start) - 5)
                        .contextMenu { Button("Remove Cut") { join(i) } }
                }
            }
        }
    }
}

/// A cut between two slices, dragged sideways.
private struct CutHandle: View {
    let height: CGFloat
    let color: Color
    /// Called with how far the cut has been dragged since the drag began, and when it ends.
    let drag: (CGFloat) -> Void
    let end: () -> Void
    @State private var hovering = false
    @State private var dragging = false

    var body: some View {
        ZStack {
            Rectangle().fill(Color.white.opacity(0.001)).frame(width: 10)
            Rectangle().fill(color).frame(width: hovering || dragging ? 2 : 1)
        }
        .frame(width: 10, height: height)
        .onHover { inside in
            hovering = inside
            if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
        }
        .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { g in
                dragging = true
                drag(g.translation.width)
            }
            .onEnded { _ in
                dragging = false
                end()
            })
        .help("Drag to move this cut; right-click to remove it")
    }
}


/// Text to speak, a voice (a system one, or an open neural one: Piper or Bark), a speed and how
/// to cut it.
private struct SpeakPopover: View {
    let speak: (String, String?, Double, SampleSpeech.Cut?) -> Void
    @State private var text = ""
    @State private var engine = "system"
    @State private var voice = ""
    @State private var piper = "en_US-lessac-medium"
    @State private var piperVoices: [NeuralVoices.Voice] = []
    @State private var barkLanguage = "en"
    @State private var barkSpeaker = 6
    @State private var cut = "auto"
    @State private var rate = 1.0
    private let voices = SampleSpeech.voices

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Speak into the sampler").font(Theme.title(13)).foregroundStyle(Theme.ink)
            TextField(engine == "bark" ? "e.g. [laughs] oh no… ♪ la la la ♪" : "Words to say, e.g. one two three four", text: $text, onCommit: go)
                .textFieldStyle(.roundedBorder).frame(width: 340)
            Picker("", selection: $engine) {
                Text("System").tag("system")
                Text("Piper").tag("piper")
                Text("Bark").tag("bark")
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 240)
            voiceRow
            HStack {
                Text("Speed").font(Theme.label(11)).foregroundStyle(Theme.ink2)
                Slider(value: $rate, in: 0.5...1.6).frame(width: 160).disabled(engine == "bark")
                Text(String(format: "%.2f×", rate)).font(Theme.value(11)).foregroundStyle(Theme.ink3)
            }
            HStack {
                Text("Cut").font(Theme.label(11)).foregroundStyle(Theme.ink2)
                Picker("", selection: $cut) {
                    Text("Auto").tag("auto")
                    Text("Words").tag("words")
                    Text("Sounds").tag("sounds")
                    Text("Whole").tag("whole")
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 240)
            }
            Text(help).font(Theme.label(11)).foregroundStyle(Theme.ink3).frame(width: 340, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Speak", action: go).keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(16)
    }

    @ViewBuilder private var voiceRow: some View {
        HStack {
            switch engine {
            case "piper": piperPicker
            case "bark": barkPicker
            default: systemPicker
            }
        }
    }

    private var piperPicker: some View {
        Picker("Voice", selection: $piper) {
            if piperVoices.isEmpty { Text(piper).tag(piper) }
            ForEach(Dictionary(grouping: piperVoices, by: \.language).keys.sorted(), id: \.self) { lang in
                Section(lang) {
                    ForEach(piperVoices.filter { $0.language == lang }, id: \.id) { v in
                        Text(v.name + (v.installed ? "" : " ↓")).tag(String(v.id.dropFirst("piper:".count)))
                    }
                }
            }
        }
        .frame(width: 300)
        .task { piperVoices = (try? await NeuralVoices.voices(.piper)) ?? [] }
    }

    @ViewBuilder private var barkPicker: some View {
        Picker("Voice", selection: $barkLanguage) {
            ForEach(NeuralVoices.barkLanguages.sorted(by: { $0.value < $1.value }), id: \.key) { Text($0.value).tag($0.key) }
        }
        .frame(width: 180)
        Picker("Speaker", selection: $barkSpeaker) {
            ForEach(0..<10, id: \.self) { Text("\($0)").tag($0) }
        }
        .frame(width: 110)
    }

    private var systemPicker: some View {
        Picker("Voice", selection: $voice) {
            Text("System voice").tag("")
            ForEach(Dictionary(grouping: voices, by: \.language).keys.sorted(), id: \.self) { lang in
                Section(lang) {
                    ForEach(voices.filter { $0.language == lang }, id: \.id) { v in Text(v.name).tag(v.id) }
                }
            }
        }
        .frame(width: 220)
    }

    private var help: String {
        let what: String
        switch engine {
        case "piper": what = "Piper: open neural voices, run on this Mac. The first use installs Piper and each voice downloads once (↓, ~60 MB). "
        case "bark": what = "Bark: expressive and slow (tens of seconds), each take different. Besides words it makes sounds: [laughs], [sighs], [gasps], [clears throat], hmm…, ♪ sung lines ♪. The first use downloads ~2 GB. "
        default: what = ""
        }
        let how: String
        switch cut {
        case "words": how = "Each word becomes a slice, labelled with the word, on its own key from C2 up."
        case "sounds": how = "Each sound between pauses becomes a slice, on its own key from C2 up."
        case "whole": how = "All of it is one slice, played across the keys at its own pitch on the root note."
        default: how = engine == "bark" ? "Each sound between pauses becomes a slice, on its own key from C2 up." : "Each word becomes a slice, labelled with the word, on its own key from C2 up."
        }
        return what + how
    }

    private func go() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        let v: String?
        switch engine {
        case "piper": v = "piper:" + piper
        case "bark": v = "bark:v2/\(barkLanguage)_speaker_\(barkSpeaker)"
        default: v = voice.isEmpty ? nil : voice
        }
        speak(t, v, rate, SampleSpeech.Cut(rawValue: cut))
    }
}
