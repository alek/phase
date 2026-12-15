import PhaseCore
import SwiftUI

/// Native (.phaseplugin) effects in an Add Effect menu.
struct NativeEffectMenu: View {
    @EnvironmentObject var studio: Studio
    let target: EffectTarget

    var body: some View {
        let all = NativePlugins.shared.effects
        Menu("Phase Plugins (\(all.count))") {
            if all.isEmpty { Text("No Phase plugins installed") }
            ForEach(all) { p in
                Button(p.summary.isEmpty ? p.name : "\(p.name): \(p.summary)") { _ = try? studio.addNativeEffect(target, plugin: p) }
            }
            Divider()
            NativePluginActions()
        }
    }
}

/// Rescan, and open the folder plugins go in.
struct NativePluginActions: View {
    @EnvironmentObject var studio: Studio

    var body: some View {
        Button("Reload Plugins") {
            NativePlugins.shared.reload()
            studio.refreshEngine()
        }
        Button("Show Plugins Folder") {
            let url = NativePlugins.userFolder
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            NSWorkspace.shared.open(url)
        }
    }
}

/// A native effect card's first line: who makes it, or that it is missing.
struct NativeEffectBody: View {
    let slot: EffectSlot

    var body: some View {
        let plugin = slot.native.flatMap { NativePlugins.shared.plugin(id: $0) }
        HStack(spacing: 10) {
            if let plugin {
                Text([plugin.vendor, plugin.version.isEmpty ? "" : "v\(plugin.version)"].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(Theme.label(11)).foregroundStyle(Theme.ink3).lineLimit(1)
            } else {
                Label("\(slot.native ?? "Plugin") isn't installed: audio passes through", systemImage: "exclamationmark.triangle.fill")
                    .font(Theme.label(11)).foregroundStyle(Theme.red).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .frame(minWidth: 240)
    }
}

/// The instrument plugins a track can play.
struct InstrumentPluginMenu: View {
    @EnvironmentObject var studio: Studio
    let index: Int

    var body: some View {
        let all = NativePlugins.shared.instruments
        Menu {
            if all.isEmpty { Text("No instrument plugins installed") }
            ForEach(all) { p in
                Button(p.summary.isEmpty ? p.name : "\(p.name): \(p.summary)") { try? studio.setInstrument(index, plugin: p) }
            }
            Divider()
            NativePluginActions()
        } label: {
            HStack(spacing: 6) {
                Text("Plugins").font(Theme.label(12))
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
            }
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 12).frame(height: 28)
            .background(Capsule().fill(Theme.surface))
            .overlay(Capsule().stroke(Theme.line, lineWidth: 1))
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
    }
}

/// An instrument plugin's parameters, as knobs (menus for choices). A plugin that draws itself
/// shows its picture beside its main parameters instead, with a button to open it full size.
struct InstrumentPluginPanel: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var studio: Studio
    let index: Int
    let track: Track
    let color: Color

    var body: some View {
        let ext = track.patch.external
        let plugin = ext.flatMap { NativePlugins.shared.plugin(id: $0.plugin) }
        PanelSection(title: plugin?.name ?? "Plugin", accent: color) {
            if let plugin, let ext {
                if plugin.draws { compact(plugin, ext) } else { knobs(plugin, ext, plugin.params) }
            } else {
                Label("The instrument plugin \(ext?.plugin ?? "") isn't installed, so this track is silent.", systemImage: "exclamationmark.triangle.fill")
                    .font(Theme.label(11)).foregroundStyle(Theme.red)
                    .frame(minWidth: 300, alignment: .leading)
            }
        }
    }

    private func credits(_ plugin: NativePlugin) -> some View {
        Text([plugin.vendor, plugin.version.isEmpty ? "" : "v\(plugin.version)", plugin.summary].filter { !$0.isEmpty }.joined(separator: " · "))
            .font(Theme.label(11)).foregroundStyle(Theme.ink3).fixedSize(horizontal: false, vertical: true)
    }

    private func knobs(_ plugin: NativePlugin, _ ext: ExternalInstrument, _ params: [NativeParam]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            credits(plugin)
            KnobRows(spacing: 4, rowSpacing: 8) {
                ForEach(params) { p in
                    PluginParamControl(index: index, trackID: track.id, param: p, value: ext.params[p.id] ?? p.defaultValue, color: color)
                }
            }
        }
        .frame(minWidth: 300, alignment: .leading)
    }

    /// The picture, the main parameters, and the way to the full view.
    private func compact(_ plugin: NativePlugin, _ ext: ExternalInstrument) -> some View {
        let main = plugin.params.filter(\.main)
        return HStack(alignment: .top, spacing: 16) {
            LivePluginPicture(plugin: plugin, params: ext.params, color: color)
                .frame(width: 196, height: 196)
                .onTapGesture(count: 2) { model.pluginStage = track.id }
                .help("Double-click to open \(plugin.name) full size")
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    credits(plugin).frame(maxWidth: 320, alignment: .leading)
                    Spacer(minLength: 0)
                    Button { model.pluginStage = track.id } label: {
                        Label("Open", systemImage: "arrow.up.left.and.arrow.down.right").font(Theme.label(12)).foregroundStyle(Theme.ink)
                            .padding(.horizontal, 12).frame(height: 26)
                            .background(Capsule().fill(Theme.inset))
                    }
                    .buttonStyle(.plain).fixedSize()
                    .help("Every parameter, with the picture as big as the window")
                }
                KnobRows(spacing: 4, rowSpacing: 8) {
                    ForEach(main.isEmpty ? plugin.params : main) { p in
                        PluginParamControl(index: index, trackID: track.id, param: p, value: ext.params[p.id] ?? p.defaultValue, color: color)
                    }
                }
                if !main.isEmpty && main.count < plugin.params.count {
                    Text("\(plugin.params.count - main.count) more in the full view").font(Theme.label(10)).foregroundStyle(Theme.ink3)
                }
            }
            .frame(minWidth: 330, alignment: .leading)
        }
    }

    static func help(_ p: NativeParam) -> String {
        let choices = p.labels.isEmpty ? "" : p.labels.enumerated()
            .map { "\(String(format: "%g", p.min + Double($0.offset) * max(p.step, 1))) \($0.element)" }.joined(separator: ", ")
        return [p.help.isEmpty ? p.name : p.help, choices].filter { !$0.isEmpty }.joined(separator: ". ")
    }
}

/// Every instrument a track can switch to, keeping its clips: the presets by category, then
/// the instrument plugins. The current one is ticked.
struct InstrumentChoices: View {
    @EnvironmentObject var studio: Studio
    let index: Int
    let track: Track

    var body: some View {
        let groups = Dictionary(grouping: Presets.all, by: \.category).sorted { $0.key < $1.key }
        ForEach(groups, id: \.key) { cat, list in
            Menu(cat) {
                ForEach(list, id: \.name) { pr in
                    Button((pr.patch == track.patch ? "✓ " : "") + "\(pr.name) (\(pr.patch.engine.rawValue))") {
                        try? studio.setSynth(index, preset: pr.name)
                    }
                }
            }
        }
        let plugins = NativePlugins.shared.instruments
        if !plugins.isEmpty {
            Section("Instrument plugins") {
                ForEach(plugins) { p in
                    Button((track.patch.external?.plugin == p.id ? "✓ " : "") + p.name) { try? studio.setInstrument(index, plugin: p) }
                }
            }
        }
    }
}
