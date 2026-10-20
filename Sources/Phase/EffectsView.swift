import PhaseCore
import SwiftUI

struct EffectsView: View {
    @EnvironmentObject var studio: Studio

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            if let i = studio.selectedTrackIndex {
                let t = studio.project.tracks[i]
                EffectChain(title: "\(t.name) inserts", target: i, slots: t.effects, color: Theme.track(t.colorIndex))
            } else {
                Text("Select a track").foregroundStyle(Theme.dim).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Rectangle().fill(Theme.line).frame(width: 1)
            EffectChain(title: "Master bus", target: nil, slots: studio.project.masterEffects, color: Theme.phosphor)
                .frame(width: 380)
        }
        .background(Theme.well)
    }
}

struct EffectChain: View {
    @EnvironmentObject var studio: Studio
    let title: String
    let target: Int?
    let slots: [EffectSlot]
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title).font(Theme.heading(13)).foregroundStyle(Theme.text)
                Spacer()
                Menu {
                    ForEach(EffectKind.allCases, id: \.self) { k in
                        Button("\(k.rawValue.capitalized) — \(EffectCatalog.summary(k))") { _ = try? studio.addEffect(track: target, kind: k) }
                    }
                } label: {
                    Label("Add effect", systemImage: "plus").font(Theme.heading(12))
                }
                .menuStyle(.borderlessButton).fixedSize()
            }
            .padding(.horizontal, 10).frame(height: 34)
            ScrollView(.vertical) {
                if slots.isEmpty {
                    Text("No effects. Signal passes straight through.")
                        .font(.system(size: 12)).foregroundStyle(Theme.faint).padding(20)
                }
                FlowLayout(spacing: 8) {
                    ForEach(Array(slots.enumerated()), id: \.element.id) { i, slot in
                        EffectCard(target: target, index: i, count: slots.count, slot: slot, color: color)
                    }
                }
                .padding(10)
            }
        }
    }
}

struct EffectCard: View {
    @EnvironmentObject var studio: Studio
    let target: Int?
    let index: Int
    let count: Int
    let slot: EffectSlot
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                LatchButton(title: slot.enabled ? "On" : "Off", on: slot.enabled, onColor: color) {
                    try? studio.updateEffect(track: target, index: index, enabled: !slot.enabled)
                }
                Text(slot.kind.rawValue.capitalized).font(Theme.heading(13)).foregroundStyle(slot.enabled ? Theme.text : Theme.dim)
                Spacer(minLength: 8)
                iconButton("chevron.left", disabled: index == 0) { studio.moveEffect(track: target, index: index, by: -1) }
                iconButton("chevron.right", disabled: index == count - 1) { studio.moveEffect(track: target, index: index, by: 1) }
                iconButton("xmark", disabled: false) { studio.removeEffect(track: target, index: index) }
            }
            HStack(spacing: 2) {
                ForEach(EffectCatalog.specs(slot.kind), id: \.name) { spec in
                    Knob(label: spec.label, value: slot.value(spec.name), mapping: ValueMapping(min: spec.min, max: spec.max, log: spec.log),
                         unit: spec.unit, defaultValue: spec.defaultValue, color: slot.enabled ? color : Theme.faint) { v in
                        try? studio.updateEffect(track: target, index: index, params: [spec.name: v], coalesce: "\(slot.id)-\(spec.name)")
                    }
                    .help(spec.help.isEmpty ? spec.label : spec.help)
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.raised))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.line, lineWidth: 0.5))
        .opacity(slot.enabled ? 1 : 0.7)
    }

    private func iconButton(_ symbol: String, disabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(disabled ? Theme.faint : Theme.dim)
                .frame(width: 18, height: 18)
        }
        .buttonStyle(.plain).disabled(disabled)
    }
}
