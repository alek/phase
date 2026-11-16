import PhaseCore
import SwiftUI

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var studio: Studio

    var body: some View {
        VStack(spacing: 0) {
            TransportBar()
            Hairline()
            VSplitView {
                ArrangementView()
                    .frame(minHeight: 200, idealHeight: 320)
                EditorPane()
                    .frame(minHeight: 280, idealHeight: 430)
            }
        }
        .background(Theme.body)
        .tint(Theme.ink)
        .ignoresSafeArea(.container, edges: .top)
    }
}

struct EditorPane: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var studio: Studio

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Segmented(items: EditorTab.allCases, selection: model.editorTab, title: { $0.rawValue.lowercased() }) {
                    model.editorTab = $0
                }
                Spacer()
                if let t = studio.selectedTrack, let i = studio.selectedTrackIndex {
                    Text(String(format: "%02d", i + 1)).font(Theme.value(12)).foregroundStyle(Theme.ink3)
                    Circle().fill(Theme.track(t.colorIndex)).frame(width: 8, height: 8)
                    Text(t.name).font(Theme.title(13)).foregroundStyle(Theme.ink)
                    Text(t.isAudio ? "audio" : t.patch.engine.rawValue).font(Theme.label(12)).foregroundStyle(Theme.ink2)
                    if let key = t.key {
                        Text(key).font(Theme.label(12)).foregroundStyle(Theme.ink2).lineLimit(1)
                            .padding(.horizontal, 8).frame(height: 20)
                            .background(Capsule().fill(Theme.inset))
                    }
                }
            }
            .padding(.horizontal, 14).frame(height: 44)
            .background(Theme.body)
            Hairline()
            Group {
                switch model.editorTab {
                // An audio clip opens the audio editor; an audio track without one explains how to record.
                case .notes where studio.selectedTrack?.isAudio == true && studio.selectedClipID.flatMap({ studio.clip($0) })?.audio == nil,
                     .synth where studio.selectedTrack?.isAudio == true:
                    AudioTrackNote()
                case .notes: PianoRollView()
                case .about: AboutView()
                case .harmony: HarmonyView()
                case .record: RecordView()
                case .synth: SynthEditorView()
                case .effects: EffectsView()
                case .song: SongView()
                case .agent: AgentPanel()
                }
            }
            .containWidth()
        }
        .background(Theme.body)
    }
}

extension Studio {
    var selectedTrackIndex: Int? { selectedTrackID.flatMap { project.trackIndex(id: $0) } }
    var selectedTrack: Track? { selectedTrackIndex.map { project.tracks[$0] } }
}
