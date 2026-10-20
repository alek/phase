import PhaseCore
import SwiftUI

struct EffectsView: View {
    @EnvironmentObject var studio: Studio

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            if let i = studio.selectedTrackIndex {
                let t = studio.project.tracks[i]
                EffectChain(title: t.name, subtitle: "track inserts", target: i, slots: t.effects)
            } else {
                Text("Select a track").font(Theme.label(12)).foregroundStyle(Theme.ink2).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Hairline(vertical: true)
            EffectChain(title: "Master", subtitle: "bus", target: nil, slots: studio.project.masterEffects)
                .frame(width: 400)
        }
        .background(Theme.body)
    }
}

struct EffectChain: View {
    @EnvironmentObject var studio: Studio
    let title: String
    let subtitle: String
    let target: Int?
    let slots: [EffectSlot]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title).font(Theme.title(13)).foregroundStyle(Theme.ink)
                Text(subtitle).font(Theme.label(11)).foregroundStyle(Theme.ink3)
                Spacer()
                Menu {
                    ForEach(EffectKind.allCases, id: \.self) { k in
                        Button("\(k.rawValue.capitalized): \(EffectCatalog.summary(k))") { _ = try? studio.addEffect(track: target, kind: k) }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "plus").font(.system(size: 9, weight: .bold))
                        Text("Add effect").font(Theme.label(12))
                    }
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, 12).frame(height: 28)
                    .background(Capsule().fill(Theme.surface))
                    .overlay(Capsule().stroke(Theme.line, lineWidth: 1))
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
            .padding(.horizontal, 14).frame(height: 46)
            ScrollView(.vertical) {
                if slots.isEmpty {
                    Text("No effects. The signal passes straight through.")
                        .font(Theme.label(12)).foregroundStyle(Theme.ink3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14).padding(.top, 6)
                }
                FlowLayout(spacing: 10) {
                    ForEach(Array(slots.enumerated()), id: \.element.id) { i, slot in
                        EffectCard(target: target, index: i, count: slots.count, slot: slot, color: effectColor(slot.kind))
                    }
                }
                .padding(.horizontal, 14).padding(.bottom, 14)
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
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(String(format: "%02d", index + 1)).font(Theme.value(11)).foregroundStyle(Theme.ink3)
                Circle().fill(slot.enabled ? color : Theme.grey).frame(width: 7, height: 7)
                Text(slot.kind.rawValue).font(Theme.title(12)).foregroundStyle(slot.enabled ? Theme.ink : Theme.ink3)
                PillToggle(title: slot.enabled ? "on" : "bypassed", on: slot.enabled, onColor: Theme.ink) {
                    try? studio.updateEffect(track: target, index: index, enabled: !slot.enabled)
                }
                Spacer(minLength: 8)
                iconButton("chevron.left", disabled: index == 0) { studio.moveEffect(track: target, index: index, by: -1) }
                iconButton("chevron.right", disabled: index == count - 1) { studio.moveEffect(track: target, index: index, by: 1) }
                iconButton("xmark", disabled: false) { studio.removeEffect(track: target, index: index) }
            }
            HStack(spacing: 4) {
                ForEach(EffectCatalog.specs(slot.kind), id: \.name) { spec in
                    Knob(label: spec.label, value: slot.value(spec.name), mapping: ValueMapping(min: spec.min, max: spec.max, log: spec.log),
                         unit: spec.unit, defaultValue: spec.defaultValue, color: slot.enabled ? color : Theme.grey) { v in
                        try? studio.updateEffect(track: target, index: index, params: [spec.name: v], coalesce: "\(slot.id)-\(spec.name)")
                    }
                    .help(spec.help.isEmpty ? spec.label : spec.help)
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.line, lineWidth: 1))
    }

    private func iconButton(_ symbol: String, disabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 9, weight: .bold)).foregroundStyle(disabled ? Theme.ink3.opacity(0.5) : Theme.ink2)
                .frame(width: 20, height: 20)
                .background(Circle().fill(Theme.inset))
        }
        .buttonStyle(.plain).disabled(disabled)
    }
}

/// Encoder color by effect family: space blue, tone green, dynamics and dirt orange.
func effectColor(_ k: EffectKind) -> Color {
    switch k {
    case .chorus, .phaser, .delay, .reverb: return Theme.blue
    case .eq, .autofilter: return Theme.green
    case .drive, .bitcrush, .compressor: return Theme.orange
    }
}
