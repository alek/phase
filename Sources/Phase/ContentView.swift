import PhaseCore
import SwiftUI

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var studio: Studio

    var body: some View {
        VStack(spacing: 0) {
            TransportBar()
            Rectangle().fill(Theme.line).frame(height: 1)
            VSplitView {
                ArrangementView()
                    .frame(minHeight: 200, idealHeight: 320)
                EditorPane()
                    .frame(minHeight: 280, idealHeight: 420)
            }
        }
        .background(Theme.panel)
        .tint(Color(hex: 0xB9B2A3))
        .ignoresSafeArea(.container, edges: .top)
    }
}

struct EditorPane: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var studio: Studio

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                ForEach(EditorTab.allCases, id: \.self) { tab in
                    Button { model.editorTab = tab } label: {
                        Text(tab.rawValue)
                            .font(Theme.heading(13))
                            .foregroundStyle(model.editorTab == tab ? Theme.text : Theme.dim)
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(alignment: .bottom) {
                                if model.editorTab == tab { Rectangle().fill(Theme.phosphor).frame(height: 2) }
                            }
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                if let t = studio.selectedTrack {
                    Circle().fill(Theme.track(t.colorIndex)).frame(width: 8, height: 8)
                    Text(t.name).font(Theme.heading(13)).foregroundStyle(Theme.text)
                    Text(t.patch.engine.label).font(Theme.legend(11)).foregroundStyle(Theme.dim)
                }
            }
            .padding(.horizontal, 10)
            .background(Theme.panel)
            Rectangle().fill(Theme.line).frame(height: 1)
            Group {
                switch model.editorTab {
                case .notes: PianoRollView()
                case .synth: SynthEditorView()
                case .effects: EffectsView()
                case .agent: AgentPanel()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.panel)
    }
}

extension Studio {
    var selectedTrackIndex: Int? { selectedTrackID.flatMap { project.trackIndex(id: $0) } }
    var selectedTrack: Track? { selectedTrackIndex.map { project.tracks[$0] } }
}
