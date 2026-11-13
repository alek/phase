import PhaseCore
import SwiftUI

/// The selected track's About page: the key it is in and why, written by Claude when it builds
/// the part (or by hand), next to what the notes themselves fit.
struct AboutView: View {
    @EnvironmentObject var studio: Studio

    var body: some View {
        if let i = studio.selectedTrackIndex {
            let track = studio.project.tracks[i]
            HStack(spacing: 0) {
                AboutEditor(track: track, index: i)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Hairline(vertical: true)
                if !track.isAudio && track.patch.engine != .drums {
                    DetectedKeys(track: track, index: i)
                        .frame(width: 300)
                }
            }
            .background(Theme.body)
        } else {
            Text("Select a track to see its About page.")
                .font(Theme.label(12)).foregroundStyle(Theme.ink3)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct AboutEditor: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var model: AppModel
    @Environment(\.openClaude) private var openClaude
    let track: Track
    let index: Int
    @State private var key = ""
    @State private var about = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("key").font(Theme.label(11)).foregroundStyle(Theme.ink3).frame(width: 44, alignment: .leading)
                TextField("e.g. A minor", text: $key)
                    .textFieldStyle(.plain)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Spacer(minLength: 0)
                Button {
                    model.claude.ask(prompt)
                    openClaude()
                } label: {
                    Label("Ask Claude to explain", systemImage: "sparkles")
                        .font(Theme.label(12)).foregroundStyle(Theme.onInk)
                        .padding(.horizontal, 12).frame(height: 26)
                        .background(Capsule().fill(Theme.ink))
                }
                .buttonStyle(.plain).fixedSize()
                .help("Claude reads the project and writes this track's key and the reasons for it")
            }
            HStack(alignment: .top, spacing: 10) {
                Text("about").font(Theme.label(11)).foregroundStyle(Theme.ink3).frame(width: 44, alignment: .leading)
                    .padding(.top, 2)
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $about)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.ink)
                        .lineSpacing(3)
                        .clearTextBackground()
                    if about.isEmpty {
                        Text(track.isAudio
                             ? "Notes about this recording."
                             : "Why this part is in this key: how it sits against the other tracks' chords, borrowed or outside notes, where it modulates, and what it does in the song.\n\nClaude fills this in when it creates a track. You can also write it yourself.")
                            .font(.system(size: 13)).foregroundStyle(Theme.ink3)
                            .padding(.leading, 5)
                            .allowsHitTesting(false)
                    }
                }
            }
        }
        .padding(16)
        .onAppear(perform: load)
        .onValueChange(of: track.id) { _ in load() }
        // Claude (or undo) changing the text replaces the draft.
        .onValueChange(of: track.key ?? "") { if $0 != key { key = $0 } }
        .onValueChange(of: track.about ?? "") { if $0 != about { about = $0 } }
        .onValueChange(of: key) { v in
            guard v != (track.key ?? "") else { return }
            studio.updateTrack(index, coalesce: "key-\(track.id)") { $0.key = v.isEmpty ? nil : v }
        }
        .onValueChange(of: about) { v in
            guard v != (track.about ?? "") else { return }
            studio.updateTrack(index, coalesce: "about-\(track.id)") { $0.about = v.isEmpty ? nil : v }
        }
    }

    private func load() {
        key = track.key ?? ""
        about = track.about ?? ""
    }

    private var prompt: String {
        "Write the About for track \(track.id) (\(track.name)): get_project, look at its notes and the other tracks, " +
        "then update_track with key (the key or scale(s) the part is in) and about (why that key, how it sits against the " +
        "other tracks' chords, any borrowed or outside notes or modulations, and the part's role). A few short lines."
    }
}

/// What the track's notes fit, against the song as a whole.
private struct DetectedKeys: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var model: AppModel
    let track: Track
    let index: Int

    var body: some View {
        let keys = HS.keys(of: track)
        let weights = HS.pitchWeights(of: track)
        let song = songKey
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 14) {
                Text("From the notes").font(Theme.title(12)).foregroundStyle(Theme.ink)
                if keys.isEmpty {
                    Text("No notes yet.").font(Theme.label(11)).foregroundStyle(Theme.ink3)
                } else {
                    PitchClassBars(weights: weights, scale: keys[0].scale)
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(keys) { k in
                            HStack(spacing: 8) {
                                Text(k.scale.name).font(Theme.label(12)).foregroundStyle(Theme.ink).lineLimit(1)
                                Spacer(minLength: 4)
                                Text("\(Int((k.fit * 100).rounded()))%").font(Theme.value(11)).foregroundStyle(Theme.ink2)
                                    .help("Share of the part's sounding time on notes of this scale")
                                Button("Use") { studio.updateTrack(index) { $0.key = k.scale.name } }
                                    .buttonStyle(.plain).font(Theme.label(11)).foregroundStyle(Theme.ink2)
                                    .help("Set the track's key to \(k.scale.name)")
                            }
                            .frame(height: 22)
                        }
                    }
                    if let song, let best = keys.first {
                        Hairline()
                        relation(of: best.scale, weights: weights, song: song)
                    }
                    Button {
                        model.editorTab = .harmony
                    } label: {
                        Label("Explore moves in Harmony", systemImage: "circle.hexagongrid")
                            .font(Theme.label(12)).foregroundStyle(Theme.ink)
                            .padding(.horizontal, 12).frame(height: 24)
                            .background(Capsule().fill(Theme.inset))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(14)
        }
    }

    /// The key of every other pitched track together.
    private var songKey: HS.Scale? {
        var all = Track(id: "song", name: "song", colorIndex: 0)
        all.clips = studio.project.tracks.filter { $0.id != track.id && !$0.isAudio && $0.patch.engine != .drums && !$0.mute }.flatMap(\.clips)
        return HS.keys(of: all, limit: 1).first?.scale
    }

    private func relation(of key: HS.Scale, weights: [Double], song: HS.Scale) -> some View {
        let names = HS.rootNames
        let outside = (0..<12).filter { weights[$0] > 0 && song.mask & (1 << $0) == 0 }
        let same = key.mask == song.mask
        let text: String
        if outside.isEmpty {
            text = same ? (key.root == song.root ? "Same key as the rest of the song." : "Same notes as the rest of the song (\(song.name)), centered on \(names[key.root]).")
                        : "Every note sits inside the rest of the song's \(song.name)."
        } else {
            text = "Against the rest of the song (\(song.name)) it adds \(outside.map { names[$0] }.joined(separator: ", ")): borrowed or outside color."
        }
        return VStack(alignment: .leading, spacing: 4) {
            Text("Rest of the song").font(Theme.label(11)).foregroundStyle(Theme.ink3)
            Text(text).font(Theme.label(12)).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Twelve bars, C to B: how long each pitch class sounds, scale tones of `scale` in ink.
private struct PitchClassBars: View {
    let weights: [Double]
    let scale: HS.Scale

    var body: some View {
        let peak = max(weights.max() ?? 0, 1e-9)
        HStack(alignment: .bottom, spacing: 4) {
            ForEach(0..<12, id: \.self) { pc in
                let inScale = scale.mask & (1 << pc) != 0
                VStack(spacing: 3) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(pc == scale.root ? Theme.accent : (inScale ? Theme.ink2 : Theme.ink3.opacity(0.5)))
                        .frame(height: max(2, 44 * weights[pc] / peak))
                    Text(HS.rootNames[pc]).font(.system(size: 8, weight: .medium))
                        .foregroundStyle(inScale ? Theme.ink2 : Theme.ink3)
                        .lineLimit(1).minimumScaleFactor(0.7)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 60, alignment: .bottom)
        .help("How long each note sounds in this part; \(scale.name) tones in ink, the root in orange")
    }
}
