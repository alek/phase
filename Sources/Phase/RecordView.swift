import AppKit
import PhaseCore
import SwiftUI

/// Record mode: every input channel of the audio interface with its meter and arm switch, the
/// MIDI channels coming in and which tracks they record onto, and the take controls.
struct RecordView: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var recorder: Recorder

    var body: some View {
        VStack(spacing: 0) {
            RecordToolbar()
            Hairline()
            HStack(spacing: 0) {
                AudioInputsPanel()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Hairline(vertical: true)
                MIDIInputsPanel()
                    .frame(width: 330)
            }
        }
        .onAppear { recorder.setPanelOpen(true) }
        .onDisappear { recorder.setPanelOpen(false) }
    }
}

private struct RecordToolbar: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var recorder: Recorder

    var body: some View {
        HStack(spacing: 12) {
            RecordButton(size: 30)
            TakeStatus()
            Spacer(minLength: 8)
            if let m = recorder.message {
                Text(m).font(Theme.label(11)).foregroundStyle(Theme.ink2).lineLimit(1).truncationMode(.middle)
                    .layoutPriority(-1)
            }
            SynthControls()
            CalibrateMenu()
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                DragNumber(value: recorder.offsetMs, range: -200...500, step: 0.5, format: "%.1f", font: Theme.value(13)) { recorder.offsetMs = $0 }
                Text("ms offset").font(Theme.label(10)).foregroundStyle(Theme.ink3)
            }
            .help("Moves recorded audio earlier by this much, to cancel latency CoreAudio can't see (an external synth's own delay, for example). Drag to change.")
            Button {
                let url = recorder.recordingsFolder()
                try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } label: {
                Label("Takes", systemImage: "folder").font(Theme.label(11)).foregroundStyle(Theme.ink2)
            }
            .buttonStyle(.plain)
            .help("Show the recordings folder: \(recorder.recordingsFolder().path)")
        }
        .padding(.horizontal, 14).frame(height: 44)
    }
}

/// Arms every input that records a MIDI track's synth, and whether to mute those MIDI tracks after.
private struct SynthControls: View {
    @EnvironmentObject var recorder: Recorder

    var body: some View {
        let synths = recorder.synthTracks
        if !synths.isEmpty {
            let allOn = synths.allSatisfy { recorder.isArmed($0.id) }
            HStack(spacing: 8) {
                Button {
                    recorder.armSynths(!allOn)
                } label: {
                    Label(allOn ? "Disarm synths" : "Arm synths", systemImage: "pianokeys")
                        .font(Theme.label(11)).foregroundStyle(allOn ? Color.white : Theme.ink)
                        .padding(.horizontal, 10).frame(height: 22)
                        .background(Capsule().fill(allOn ? Theme.red : Theme.inset))
                }
                .buttonStyle(.plain).fixedSize()
                .disabled(recorder.isRecording)
                .help("Arm every input that records a synth: \(synths.map(\.name).joined(separator: ", ")). The MIDI tracks driving them play during the take.")
                PillToggle(title: "mute MIDI after", on: recorder.muteSourcesAfterTake) { recorder.muteSourcesAfterTake.toggle() }
                    .fixedSize()
                    .help("After recording a synth, mute the MIDI track that played it, so playback has the recording and not the synth on top")
            }
        }
    }
}

/// Measures the real record latency by playing notes on a track and listening on an input.
private struct CalibrateMenu: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var recorder: Recorder

    var body: some View {
        // Listen on the first armed audio input, else input 1.
        let listening = studio.project.tracks.first { $0.isAudio && recorder.isArmed($0.id) }
        let channel = listening?.audioInput?.channel ?? 0
        let device = listening.flatMap { recorder.inputDevice(of: $0) } ?? recorder.device
        let input = device.map { "\($0.label(channel)) of \($0.name)" } ?? "In \(channel + 1)"
        let synth = listening?.audioInput?.source
        // The synth wired to that input first, then tracks with a MIDI output.
        let sources = studio.project.tracks.filter { !$0.isAudio }
            .sorted { ($0.id == synth ? 0 : $0.midiOut != nil ? 1 : 2) < ($1.id == synth ? 0 : $1.midiOut != nil ? 1 : 2) }
        Menu {
            Section("Play test notes on…  (listening on \(input))") {
                ForEach(sources) { t in
                    Button(t.midiOut.map { "\(t.name) → \($0.device) ch \($0.channel)" } ?? t.name) {
                        recorder.calibrate(channel: channel, device: device, trackID: t.id)
                    }
                }
            }
            Divider()
            Button("Reset offset to 0") { recorder.offsetMs = 0 }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "metronome").font(.system(size: 10, weight: .semibold))
                Text(recorder.calibrating ? "Listening…" : "Calibrate")
            }
            .font(Theme.label(11)).foregroundStyle(recorder.calibrating ? Theme.red : Theme.ink2)
        }
        .labelMenuStyle().buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .disabled(recorder.isRecording || recorder.calibrating || recorder.device == nil)
        .help("Measure the real delay of your setup: plays five short notes on a track (through its MIDI output, so the synth's own delay counts) and listens on \(input). Use a percussive sound. Sets the offset.")
    }
}

/// Elapsed time of the running take, or a hint when idle.
private struct TakeStatus: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var recorder: Recorder
    @EnvironmentObject var live: LiveState

    var body: some View {
        let n = studio.project.tracks.filter { recorder.isArmed($0.id) }.count
        if recorder.isRecording, let started = recorder.takeStartedAt {
            let secs = max(0, Date().timeIntervalSince(started))
            HStack(spacing: 6) {
                Text("recording").font(Theme.label(12)).foregroundStyle(Theme.red)
                Text(String(format: "%d:%04.1f", Int(secs) / 60, secs.truncatingRemainder(dividingBy: 60)))
                    .font(Theme.value(13)).foregroundStyle(Theme.ink)
                Text("· \(n) track\(n == 1 ? "" : "s")").font(Theme.label(11)).foregroundStyle(Theme.ink3)
            }
        } else {
            let p = studio.project
            let looping = p.loopEnabled && live.beat < p.loopEnd
            Text(n == 0 ? "Arm inputs or tracks, then record (⌘R)"
                 : looping ? "\(n) armed · ⌘R loops, last pass kept"
                 : "\(n) armed · ⌘R records from the playhead")
                .font(Theme.label(12)).foregroundStyle(Theme.ink2).lineLimit(1).fixedSize()
                .help(looping ? "The loop is on: the take wraps with it and every pass lands on the loop, so the recording loops exactly like the MIDI. Record two passes for a seamless loop: the second one starts with the first one's tail." : "")
        }
    }
}

/// Red record switch: starts a take (and playback), or punches out of the running one.
struct RecordButton: View {
    @EnvironmentObject var recorder: Recorder
    var size: CGFloat = 36

    var body: some View {
        Button { recorder.toggleTake() } label: {
            ZStack {
                Circle().fill(recorder.isRecording ? Theme.red : Theme.inset)
                Circle().fill(recorder.isRecording ? Color.white : Theme.red).frame(width: size * 0.34, height: size * 0.34)
            }
            .frame(width: size, height: size)
        }
        .buttonStyle(.plain)
        .help(recorder.isRecording ? "Punch out: stop recording, keep playing (⌘R)" : "Record the armed tracks from the playhead (⌘R)")
    }
}

/// Small arm switch for a track or input.
struct ArmButton: View {
    let on: Bool
    var size: CGFloat = 20
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().fill(on ? Theme.red : Theme.inset)
                Circle().fill(on ? Color.white : Theme.red.opacity(0.75)).frame(width: size * 0.36, height: size * 0.36)
            }
            .frame(width: size, height: size)
        }
        .buttonStyle(.plain)
    }
}

// MARK: Audio

private struct AudioInputsPanel: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var recorder: Recorder

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text("audio in").font(Theme.title(12)).foregroundStyle(Theme.ink)
                Menu {
                    ForEach(recorder.devices) { d in
                        Button { recorder.select(d) } label: {
                            let title = "\(d.name)  ·  \(d.channels) in"
                            if d.uid == recorder.device?.uid { Label(title, systemImage: "checkmark") } else { Text(title) }
                        }
                    }
                    Divider()
                    Button("Refresh") { recorder.refreshDevices() }
                } label: {
                    HStack(spacing: 4) {
                        Text(recorder.device?.name ?? "No input device").font(Theme.label(12)).foregroundStyle(Theme.ink)
                        Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold)).foregroundStyle(Theme.ink2)
                    }
                }
                .labelMenuStyle().buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .disabled(recorder.isRecording)
                if let d = recorder.device {
                    Text("\(d.channels) channel\(d.channels == 1 ? "" : "s") · \(String(format: "%g", d.sampleRate / 1000)) kHz").font(Theme.label(11)).foregroundStyle(Theme.ink3)
                }
                Spacer()
                if let d = recorder.device {
                    let allOn = (0..<d.channels).allSatisfy { c in recorder.tracks(for: c).contains { recorder.isArmed($0.id) } }
                    Button(allOn ? "Disarm all" : "Arm all") {
                        for c in 0..<d.channels { recorder.armInput(c, !allOn) }
                    }
                    .buttonStyle(.plain).font(Theme.label(11)).foregroundStyle(Theme.ink2)
                    .disabled(recorder.isRecording)
                    .help("Arm every input channel, each onto its own audio track")
                }
            }
            .padding(.horizontal, 14).frame(height: 38)

            if recorder.permission == .denied || recorder.permission == .restricted {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Phase needs microphone access to record its inputs.").font(Theme.label(12)).foregroundStyle(Theme.ink)
                    Button("Open Privacy Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
                .padding(14)
            }

            if let d = recorder.device {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 196), spacing: 8)], spacing: 8) {
                        ForEach(0..<d.channels, id: \.self) { c in
                            InputStrip(channel: c, label: d.label(c))
                        }
                    }
                    .padding(.horizontal, 14).padding(.bottom, 14)
                }
            } else {
                Text("No audio inputs found. Connect an interface, or allow microphone access.")
                    .font(Theme.label(12)).foregroundStyle(Theme.ink2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

/// The audio track an input records onto: pick any audio track (one with no input yet, or moved
/// from another input), or a new one.
private struct TargetMenu: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var recorder: Recorder
    let channel: Int
    let tracks: [Track]

    var body: some View {
        let audio = studio.project.tracks.filter(\.isAudio)
        Menu {
            Section("Record this input onto") {
                ForEach(audio) { t in
                    let here = tracks.contains { $0.id == t.id }
                    Button {
                        if let d = recorder.device { recorder.setInput(t.id, device: d, channel: channel) }
                    } label: {
                        let title = t.name + (t.audioInput?.isAssigned == false ? "  (no input)" : "")
                        if here { Label(title, systemImage: "checkmark") } else { Text(title) }
                    }
                }
                Button("New audio track") {
                    _ = studio.addAudioTrack(channel: channel, name: recorder.device?.label(channel), device: recorder.device)
                }
            }
            if !tracks.isEmpty {
                Divider()
                Button("Stop recording onto \(tracks.map(\.name).joined(separator: ", "))") {
                    for t in tracks { recorder.clearInput(t.id) }
                }
            }
        } label: {
            HStack(spacing: 3) {
                Text(tracks.first.map { "→ \($0.name)" + (tracks.count > 1 ? " +\(tracks.count - 1)" : "") } ?? "→ new audio track")
                Image(systemName: "chevron.down").font(.system(size: 6, weight: .bold))
            }
            .font(Theme.label(10)).foregroundStyle(tracks.isEmpty ? Theme.ink3 : Theme.ink2).lineLimit(1)
        }
        .labelMenuStyle().buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .disabled(recorder.isRecording || recorder.device == nil)
        .help("Which audio track this input records onto")
    }
}

/// One input channel: arm, number, name, meter, and the track it records onto.
private struct InputStrip: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var recorder: Recorder
    let channel: Int
    let label: String

    var body: some View {
        let tracks = recorder.tracks(for: channel)
        let armed = tracks.contains { recorder.isArmed($0.id) }
        let level = channel < recorder.levels.count ? recorder.levels[channel] : 0
        HStack(spacing: 10) {
            ArmButton(on: armed, size: 22) { recorder.armInput(channel, !armed) }
                .disabled(recorder.isRecording)
                .help(armed ? "Disarm" : "Arm: record this input onto its own audio track")
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(String(format: "%02d", channel + 1)).font(Theme.value(11)).foregroundStyle(Theme.ink3)
                    Text(label).font(Theme.label(12)).foregroundStyle(Theme.ink).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(level > 0.00002 ? String(format: "%.0f", 20 * log10(Double(level))) : "–∞")
                        .font(Theme.value(10)).foregroundStyle(level > 0.89 ? Theme.red : Theme.ink3)
                }
                LevelMeter(level: level).frame(height: 5)
                HStack(spacing: 6) {
                    TargetMenu(channel: channel, tracks: tracks)
                    Spacer(minLength: 2)
                    SourceMenu(channel: channel, source: tracks.first?.audioInput?.source)
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(armed ? Theme.red.opacity(0.6) : Theme.line, lineWidth: 1))
    }
}

/// Which MIDI track's external synth is wired to an input, if any.
private struct SourceMenu: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var recorder: Recorder
    let channel: Int
    let source: String?

    var body: some View {
        let midi = studio.project.tracks.filter { !$0.isAudio }
        let current = source.flatMap { id in midi.first { $0.id == id } }
        Menu {
            Section("This input records the synth played by…") {
                ForEach(midi) { t in
                    Button { recorder.setSource(channel: channel, t.id) } label: {
                        let title = t.midiOut.map { "\(t.name)  →  \($0.device) ch \($0.channel)" } ?? t.name
                        if t.id == source { Label(title, systemImage: "checkmark") } else { Text(title) }
                    }
                }
            }
            Divider()
            Button { recorder.setSource(channel: channel, nil) } label: {
                if current == nil { Label("Nothing: a guitar, mic or other instrument", systemImage: "checkmark") } else { Text("Nothing: a guitar, mic or other instrument") }
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "pianokeys").font(.system(size: 8, weight: .semibold))
                Text(current.map { "from \($0.name)" } ?? "synth?")
            }
            .font(Theme.label(10)).foregroundStyle(current == nil ? Theme.ink3 : Theme.ink)
        }
        .labelMenuStyle().buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .disabled(recorder.isRecording)
        .help(current.map { "Records \($0.name)'s synth: \($0.name) plays while this records, and is muted after if \"mute MIDI after\" is on" }
              ?? "If an external synth driven by one of your MIDI tracks is plugged into this input, pick that track")
    }
}

// MARK: MIDI

private struct MIDIInputsPanel: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var recorder: Recorder

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("midi in").font(Theme.title(12)).foregroundStyle(Theme.ink)
                    .help("Armed tracks play and record notes from the channel they listen to, so each device or channel lands on its own track. With nothing armed, MIDI in plays the selected track.")
                Text(studio.midiInputs.isEmpty ? "no devices" : studio.midiInputs.joined(separator: ", "))
                    .font(Theme.label(11)).foregroundStyle(Theme.ink3).lineLimit(1).truncationMode(.tail)
            }
            .padding(.horizontal, 14).frame(height: 38)
            ChannelActivity().padding(.horizontal, 14).padding(.bottom, 10)
            Hairline()
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(studio.project.tracks.enumerated()).filter { !$0.element.isAudio }, id: \.element.id) { i, t in
                        MIDITrackRow(track: t, index: i)
                    }
                }
            }
        }
    }
}

/// Sixteen lights, one per MIDI channel, that flash when notes arrive.
private struct ChannelActivity: View {
    @EnvironmentObject var recorder: Recorder

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { ctx in
            HStack(spacing: 4) {
                ForEach(1...16, id: \.self) { ch in
                    let lit = recorder.midiSeen[ch].map { ctx.date.timeIntervalSince($0) < 0.35 } ?? false
                    let ever = recorder.midiSeen[ch] != nil
                    VStack(spacing: 3) {
                        RoundedRectangle(cornerRadius: 2).fill(lit ? Theme.green : (ever ? Theme.ink3 : Theme.inset)).frame(height: 6)
                        Text("\(ch)").font(Theme.value(9)).foregroundStyle(ever ? Theme.ink2 : Theme.ink3)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .help("Incoming MIDI channels. A light stays grey once a channel has been heard.")
    }
}

private struct MIDITrackRow: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var recorder: Recorder
    let track: Track
    let index: Int

    var body: some View {
        let armed = recorder.isArmed(track.id)
        HStack(spacing: 10) {
            ArmButton(on: armed) { recorder.toggleArm(track.id) }
                .help(armed ? "Disarm" : "Arm: play and record MIDI input on this track")
            Circle().fill(Theme.track(track.colorIndex)).frame(width: 8, height: 8)
            Text(track.name).font(Theme.label(12)).foregroundStyle(Theme.ink).lineLimit(1)
            Spacer(minLength: 4)
            MIDIInChannelMenu(track: track, index: index)
        }
        .padding(.horizontal, 14).frame(height: 36)
        .background(armed ? Theme.red.opacity(0.06) : Color.clear)
        .overlay(alignment: .bottom) { Hairline() }
    }
}

/// Picker for the MIDI channel a track listens to when armed.
struct MIDIInChannelMenu: View {
    @EnvironmentObject var studio: Studio
    let track: Track
    let index: Int

    var body: some View {
        Menu {
            Button { studio.updateTrack(index) { $0.midiInChannel = nil } } label: {
                if track.midiInChannel == nil { Label("Any channel", systemImage: "checkmark") } else { Text("Any channel") }
            }
            Divider()
            ForEach(1...16, id: \.self) { ch in
                Button { studio.updateTrack(index) { $0.midiInChannel = ch } } label: {
                    if track.midiInChannel == ch { Label("Channel \(ch)", systemImage: "checkmark") } else { Text("Channel \(ch)") }
                }
            }
        } label: {
            HStack(spacing: 3) {
                Text(track.midiInChannel.map { "ch \($0)" } ?? "any ch")
                Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold))
            }
            .font(Theme.label(11)).foregroundStyle(Theme.ink2)
        }
        .labelMenuStyle().buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help("MIDI channel this track takes when armed")
    }
}

/// Picker for the input channel an audio track records from.
struct AudioInputMenu: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var recorder: Recorder
    let track: Track
    let index: Int
    /// A small round button (short track rows) instead of the "in 3" label.
    var compact = false

    var body: some View {
        let ch = track.audioInput?.channel ?? 0
        let synth = track.audioInput?.source.flatMap { id in studio.project.tracks.first { $0.id == id } }
        let current = recorder.inputDevice(of: track)
        let missing = recorder.inputMissing(track)
        let assigned = track.audioInput?.isAssigned ?? false
        Menu {
            Button("Find Input by Playing…") { recorder.detectInput(track.id) }
                .disabled(recorder.detecting)
            Divider()
            // Every interface, each with its channels; the current one first. "●" marks channels
            // with signal right now (open inputs only).
            let devices = recorder.devices.sorted { ($0.uid == current?.uid ? 0 : 1, $0.name) < ($1.uid == current?.uid ? 0 : 1, $1.name) }
            ForEach(devices) { d in
                Section(d.name) {
                    ForEach(0..<d.channels, id: \.self) { c in
                        let title = "\(String(format: "%02d", c + 1))  \(d.label(c))\(recorder.hasSignal(d, c) ? "   ● signal" : "")"
                        Button { recorder.setInput(track.id, device: d, channel: c) } label: {
                            if assigned && c == ch && d.uid == current?.uid && !missing { Label(title, systemImage: "checkmark") } else { Text(title) }
                        }
                    }
                }
            }
            if devices.isEmpty { Text("No audio inputs found") }
            Button { recorder.clearInput(track.id) } label: {
                if assigned { Text("No input (playback only)") } else { Label("No input (playback only)", systemImage: "checkmark") }
            }
            Button("Refresh interfaces") { recorder.refreshDevices() }
            Divider()
            Section("Records the synth played by") {
                ForEach(studio.project.tracks.filter { !$0.isAudio }) { t in
                    Button { studio.updateTrack(index) { $0.audioInput?.source = t.id } } label: {
                        if t.id == track.audioInput?.source { Label(t.name, systemImage: "checkmark") } else { Text(t.name) }
                    }
                }
                Button { studio.updateTrack(index) { $0.audioInput?.source = nil } } label: {
                    if track.audioInput?.source == nil { Label("Nothing (guitar, mic…)", systemImage: "checkmark") } else { Text("Nothing (guitar, mic…)") }
                }
            }
        } label: {
            if compact {
                // Same size as a MIDI track's output button; blue when it records a synth.
                Text(assigned ? "\(ch + 1)" : "–").font(Theme.value(10))
                    .foregroundStyle(synth != nil || missing ? Color.white : Theme.ink2)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(missing ? Theme.red : synth != nil ? Theme.blue : Theme.inset))
            } else {
                HStack(spacing: 3) {
                    Image(systemName: missing ? "exclamationmark.triangle.fill" : "waveform").font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(missing ? Theme.red : Theme.ink2)
                    Text(assigned ? "\(Self.short(current?.name)) \(ch + 1)" : "no input")
                    if synth != nil { Image(systemName: "pianokeys").font(.system(size: 8, weight: .semibold)) }
                    Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold))
                }
                .font(Theme.label(11)).foregroundStyle(Theme.ink2)
            }
        }
        .labelMenuStyle().buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .disabled(recorder.isRecording)
        .help(assigned ? help(channel: ch, device: current, synth: synth, missing: missing)
              : "No input yet: the track plays its clips. Click to pick the interface and channel it records.")
    }

    private func help(channel ch: Int, device: AudioInputDevice?, synth: Track?, missing: Bool) -> String {
        var s = ""
        if missing { s += "\(track.audioInput?.deviceName ?? "Its interface") isn't connected: using \(device?.name ?? "no input"). " }
        s += "Records input \(ch + 1)"
        if let d = device { s += " (\(d.label(ch))) of \(d.name)" }
        if let synth { s += ", playing \(synth.name)'s synth" }
        return s + ". Click to pick an interface and channel."
    }

    /// A short form of an interface name for the track header: "M-Track Eight" → "M-Track".
    static func short(_ name: String?) -> String {
        guard let name else { return "in" }
        let skip: Set<String> = ["m-audio", "focusrite", "behringer", "presonus", "steinberg", "universal", "audio", "apple", "the"]
        let words = name.split(separator: " ").map(String.init).filter { !skip.contains($0.lowercased()) }
        if name.localizedCaseInsensitiveContains("microphone") { return "mic" }
        return String((words.first ?? name).prefix(10))
    }
}

/// A small live meter of an audio track's input channel: grey and empty while its input is
/// closed (it opens when the track is armed or selected).
struct InputMeter: View {
    @EnvironmentObject var recorder: Recorder
    let track: Track
    var vertical = false

    var body: some View {
        let level = recorder.inputLevel(of: track)
        Group {
            if let level {
                LevelMeter(level: level, vertical: vertical)
            } else {
                Capsule().stroke(Theme.line, lineWidth: 1)
            }
        }
        .frame(width: vertical ? 4 : 34, height: vertical ? 18 : 5)
        .opacity(track.audioInput?.isAssigned ?? false ? 1 : 0.4)
        .help(help(level))
    }

    private func help(_ level: Float?) -> String {
        guard track.audioInput?.isAssigned ?? false else { return "No input chosen yet" }
        guard let level else { return "Input level: select or arm the track to listen to its input" }
        let db = level > 0.00002 ? String(format: "%.0f dB", 20 * log10(Double(level))) : "silence"
        return "Input level of \(recorder.inputDevice(of: track)?.name ?? "its interface") input \((track.audioInput?.channel ?? 0) + 1): \(db)"
    }
}

/// Shown in the Notes and Synth tabs when an audio track is selected.
struct AudioTrackNote: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var recorder: Recorder
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 10) {
            if let t = studio.selectedTrack, let i = studio.selectedTrackIndex {
                Text("Audio track").font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.ink)
                HStack(spacing: 8) {
                    ArmButton(on: recorder.isArmed(t.id)) { recorder.toggleArm(t.id) }
                    Text("records").font(Theme.label(12)).foregroundStyle(Theme.ink2)
                    AudioInputMenu(track: t, index: i)
                    if let d = recorder.inputDevice(of: t) {
                        Text("of \(d.name)").font(Theme.label(12)).foregroundStyle(Theme.ink2)
                    }
                }
                Button("Open Record") { model.editorTab = .record }
                    .buttonStyle(.plain).font(Theme.label(12)).foregroundStyle(Theme.blue)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Waveform of an audio clip's region.
struct AudioWaveform: View {
    let region: AudioRegion
    let seconds: Double

    var body: some View {
        Canvas { ctx, size in
            guard let d = AudioPool.data(region.file), seconds > 0, size.width > 1 else { return }
            let peaks = d.peaks, perPeak = Double(SampleData.peakBlock) / d.sampleRate
            let mid = size.height / 2
            var path = Path()
            var x: CGFloat = 0
            while x < size.width {
                let t0 = region.offset + Double(x / size.width) * seconds
                let t1 = region.offset + Double((x + 1) / size.width) * seconds
                let a = Int(t0 / perPeak), b = max(a + 1, Int(t1 / perPeak))
                guard a < peaks.count else { break }
                var m: Float = 0
                for k in max(0, a)..<min(b, peaks.count) { m = max(m, peaks[k]) }
                // Square-root scale so quiet takes stay readable.
                let h = max(0.5, CGFloat(min(1, m).squareRoot()) * mid)
                path.addRect(CGRect(x: x, y: mid - h, width: 1, height: 2 * h))
                x += 1
            }
            ctx.fill(path, with: .color(.white.opacity(0.75)))
        }
    }
}

/// Red band over an armed track showing the take being recorded.
struct RecordingBand: View {
    @EnvironmentObject var recorder: Recorder
    @EnvironmentObject var live: LiveState
    @EnvironmentObject var studio: Studio
    let track: Track
    let ppb: Double

    var body: some View {
        // Nothing during the count-in: the take starts when the transport does.
        if recorder.isRecording, recorder.isArmed(track.id), let start = recorder.takeStart, let elapsed = recorder.takeElapsedBeats {
            let loop = recorder.takeLoopRegion
            let pass = fold(start + elapsed, loop).pass
            let from = pass == 0 ? start : (loop?.start ?? start)
            let to = live.beat
            if to > from {
                let peaks = track.isAudio ? recorder.livePeaks(for: track) : nil
                Canvas { ctx, size in
                    let band = CGRect(x: from * ppb, y: 6, width: (to - from) * ppb, height: size.height - 12)
                    let shape = Path(roundedRect: band, cornerRadius: 6)
                    // An audio take replaces what it records over: hide the old clips under it.
                    if track.isAudio { ctx.fill(shape, with: .color(Theme.body)) }
                    ctx.fill(shape, with: .color(Theme.red.opacity(0.18)))
                    ctx.stroke(shape, with: .color(Theme.red.opacity(0.7)), lineWidth: 1)
                    // What has come in so far, drawn as it records.
                    guard let peaks, !peaks.peaks.isEmpty else { return }
                    let mid = band.midY, half = band.height / 2 - 3
                    let beatsPerPeak = peaks.beatsPerPeak
                    // About one line per point: skip peaks when zoomed out, keeping the loudest.
                    let stride = max(1, Int((1 / (beatsPerPeak * ppb)).rounded(.down)))
                    var wave = Path()
                    // Skip what came in before the take's start (the count-in), as the finished take does.
                    var i = max(0, Int(((start - peaks.firstBeat) / beatsPerPeak).rounded(.up)))
                    while i < peaks.peaks.count {
                        let b = peaks.firstBeat + Double(i) * beatsPerPeak
                        let f = fold(b, loop)
                        if f.pass == pass && f.beat <= to {
                            let pk = peaks.peaks[i..<min(i + stride, peaks.peaks.count)].max() ?? 0
                            let h = max(0.5, CGFloat(pow(Double(min(pk, 1)), 0.7)) * half)
                            let x = f.beat * ppb
                            wave.addRect(CGRect(x: x, y: mid - h, width: max(1, CGFloat(stride) * beatsPerPeak * ppb * 0.8), height: 2 * h))
                        }
                        i += stride
                    }
                    ctx.fill(wave, with: .color(Theme.red.opacity(0.85)))
                }
                .allowsHitTesting(false)
            }
        }
    }

    /// Where an unwrapped beat of the take lands when it wraps around the loop, and on which pass.
    private func fold(_ b: Double, _ loop: (start: Double, end: Double)?) -> (beat: Double, pass: Int) {
        guard let loop, loop.end > loop.start, b >= loop.end else { return (b, 0) }
        let len = loop.end - loop.start
        let k = ((b - loop.end) / len).rounded(.down)
        return (loop.start + (b - loop.end - k * len), Int(k) + 1)
    }
}
