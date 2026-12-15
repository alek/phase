import PhaseCore
import SwiftUI

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var studio: Studio

    var body: some View {
        VStack(spacing: 0) {
            TransportBar()
            Hairline()
            if model.visualizer {
                VisualizerView()
            } else if let stage = pluginStage {
                PluginStageView(index: stage.index, track: stage.track, plugin: stage.plugin)
            } else {
                VSplitView {
                    ArrangementView()
                        .frame(minHeight: 200, idealHeight: 320)
                    EditorPane()
                        .frame(minHeight: 280, idealHeight: 430)
                }
            }
        }
        .background(Theme.body)
        .tint(Theme.ink)
        .ignoresSafeArea(.container, edges: .top)
    }
}

extension ContentView {
    /// The track whose plugin is open full size, while it still plays a plugin that draws.
    private var pluginStage: (index: Int, track: Track, plugin: NativePlugin)? {
        // Dev aid: PHASE_PLUGIN_STAGE=1 opens the selected track's plugin full size.
        let dev = ProcessInfo.processInfo.environment["PHASE_PLUGIN_STAGE"] != nil ? studio.selectedTrackID : nil
        guard let id = model.pluginStage ?? dev, let i = studio.project.trackIndex(id: id) else { return nil }
        let t = studio.project.tracks[i]
        guard t.patch.engine == .external, let p = t.patch.external.flatMap({ NativePlugins.shared.plugin(id: $0.plugin) }) else { return nil }
        return (i, t, p)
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
                    Text(t.isAudio ? "audio" : t.patch.instrumentName).font(Theme.label(12)).foregroundStyle(Theme.ink2)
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
