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

/// An instrument plugin's parameters, as knobs.
struct InstrumentPluginPanel: View {
    @EnvironmentObject var studio: Studio
    let index: Int
    let track: Track
    let color: Color

    var body: some View {
        let ext = track.patch.external
        let plugin = ext.flatMap { NativePlugins.shared.plugin(id: $0.plugin) }
        PanelSection(title: plugin?.name ?? "Plugin", accent: color) {
            if let plugin, let ext {
                VStack(alignment: .leading, spacing: 10) {
                    Text([plugin.vendor, plugin.version.isEmpty ? "" : "v\(plugin.version)", plugin.summary].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(Theme.label(11)).foregroundStyle(Theme.ink3).fixedSize(horizontal: false, vertical: true)
                    KnobRows(spacing: 4, rowSpacing: 8) {
                        ForEach(plugin.params) { p in
                            Knob(label: p.name, value: ext.params[p.id] ?? p.defaultValue,
                                 mapping: ValueMapping(min: p.min, max: p.max, log: p.log && p.min > 0),
                                 unit: p.unit, defaultValue: p.defaultValue, color: color) { v in
                                try? studio.setInstrumentParams(index, [p.id: v], coalesce: "\(track.id)-plugin-\(p.id)")
                            }
                            .help(help(p))
                        }
                    }
                }
                .frame(minWidth: 300, alignment: .leading)
            } else {
                Label("The instrument plugin \(ext?.plugin ?? "") isn't installed, so this track is silent.", systemImage: "exclamationmark.triangle.fill")
                    .font(Theme.label(11)).foregroundStyle(Theme.red)
                    .frame(minWidth: 300, alignment: .leading)
            }
        }
    }

    private func help(_ p: NativeParam) -> String {
        let choices = p.labels.isEmpty ? "" : p.labels.enumerated()
            .map { "\(String(format: "%g", p.min + Double($0.offset) * max(p.step, 1))) \($0.element)" }.joined(separator: ", ")
        return [p.help.isEmpty ? p.name : p.help, choices].filter { !$0.isEmpty }.joined(separator: ". ")
    }
}
