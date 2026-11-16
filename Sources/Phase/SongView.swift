import PhaseCore
import SwiftUI

typealias KG = KeyGraph

// MARK: Shared menus

/// Keys to pick from: the key graph's first, then every root in the common modes.
struct KeyMenuItems: View {
    @EnvironmentObject var studio: Studio
    let current: String?
    let pick: (String?) -> Void

    var body: some View {
        let graph = studio.project.keyGraph?.nodes.map(\.key) ?? []
        if !graph.isEmpty {
            Section("Key graph") {
                ForEach(graph, id: \.self) { k in Button(mark(k)) { pick(k) } }
            }
        }
        ForEach(["major", "minor", "dorian", "mixolydian", "lydian", "phrygian", "harmonic minor"], id: \.self) { mode in
            Menu(mode.capitalized) {
                ForEach(0..<12, id: \.self) { r in
                    let s = HarmonicSpace.Scale(root: r, type: HarmonicSpace.scaleTypes.first { $0.name == mode }!)
                    Button(mark(s.spelledName)) { pick(s.spelledName) }
                }
            }
        }
        if current != nil {
            Divider()
            Button("No Key (carry on)") { pick(nil) }
        }
    }

    private func mark(_ k: String) -> String {
        current.flatMap(HarmonicSpace.scale) == HarmonicSpace.scale(k) ? "✓ \(k)" : k
    }
}

struct GrooveMenuItems: View {
    let current: Groove?
    let pick: (Groove?) -> Void

    var body: some View {
        ForEach(Groove.presets, id: \.name) { p in
            Button(current == p.groove ? "✓ \(p.name)" : p.name) { pick(p.groove.isStraight ? nil : p.groove) }
        }
    }
}

private let meters: [(Int, Int)] = [(2, 4), (3, 4), (4, 4), (5, 4), (6, 4), (7, 4), (6, 8), (7, 8), (9, 8), (12, 8)]

/// A short line for a section: tempo, meter, groove and key.
func sectionSummary(_ s: SongSection, in p: Project) -> String {
    var parts: [String] = []
    let t = p.tempo(at: s.start)
    if let r = s.rampTo { parts.append("♩\(Int(t.rounded()))→\(Int(r.rounded()))") } else if s.tempo != nil { parts.append("♩\(Int(t.rounded()))") }
    if let b = s.beatsPerBar { parts.append("\(b)/\(s.beatUnit ?? 4)") }
    if let g = s.groove { parts.append(g.presetName?.lowercased() ?? "groove") }
    if let k = s.key { parts.append(HarmonicSpace.scale(k)?.spelledName ?? k) }
    return parts.joined(separator: " · ")
}

// MARK: Timeline lane

/// Left end of the section lane, in the track header column.
struct SectionHeaderCell: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 8) {
            Text("sections").font(Theme.label(11)).foregroundStyle(Theme.ink3)
            Spacer()
            Menu {
                AddSectionMenuItems()
            } label: {
                Image(systemName: "plus").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.ink2)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("Add a section, or lay out a whole song form")
            Button { model.editorTab = .song } label: {
                Image(systemName: "point.3.connected.trianglepath.dotted").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.ink2)
            }
            .buttonStyle(.plain)
            .help("Song form: sections, tempo, groove and the key graph")
        }
        .padding(.horizontal, 12)
    }
}

struct AddSectionMenuItems: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var model: AppModel

    static let forms: [(String, [(String, Int)])] = [
        ("Pop", [("Intro", 4), ("Verse", 8), ("Chorus", 8), ("Verse", 8), ("Chorus", 8), ("Bridge", 8), ("Chorus", 8), ("Outro", 4)]),
        ("Electronic", [("Intro", 16), ("Build", 8), ("Drop", 16), ("Break", 16), ("Build", 8), ("Drop", 16), ("Outro", 8)]),
        ("AABA", [("A", 8), ("A", 8), ("B", 8), ("A", 8)]),
        ("Verse–chorus", [("Verse", 8), ("Chorus", 8), ("Verse", 8), ("Chorus", 8)]),
        ("Blues (12-bar ×3)", [("Head", 12), ("Solo", 12), ("Head", 12)]),
    ]

    var body: some View {
        Button("Add SongSection at Playhead") { add(at: studio.live.beat) }
        Button("Add SongSection After the Last") {
            let p = studio.project
            add(at: p.sectionList.last.map { p.sectionEnd($0) } ?? 0)
        }
        Menu("Lay Out a Song Form") {
            ForEach(Self.forms, id: \.0) { f in
                Button("\(f.0): \(f.1.map(\.0).joined(separator: " "))") {
                    let ids = studio.layOutSections(f.1)
                    model.selectedSectionID = ids.first
                }
            }
        }
    }

    private func add(at beat: Double) {
        let n = studio.project.sectionList.count
        let names = ["Intro", "Verse", "Chorus", "Verse", "Chorus", "Bridge", "Chorus", "Outro"]
        if let id = try? studio.addSection(name: n < names.count ? names[n] : "Section \(n + 1)", start: beat) {
            model.selectedSectionID = id
        }
    }
}

/// Sections over the timeline: name, tempo, meter, groove and key; drag one to move it.
struct SectionLane: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var model: AppModel
    let ppb: Double
    let height: CGFloat
    @State private var dragStart: Double?

    var body: some View {
        let p = studio.project
        let list = p.sectionList
        let bad = Set((p.keyGraph?.violations(in: list) ?? []).map(\.to.id))
        ZStack(alignment: .topLeading) {
            Color.clear.contentShape(Rectangle())
                .contextMenu { AddSectionMenuItems() }
            if list.isEmpty {
                Text("No sections yet. Use + to mark Intro, Verse, Drop… with their own tempo, groove and key.")
                    .font(Theme.label(10)).foregroundStyle(Theme.ink3)
                    .padding(.leading, 8).frame(height: height)
                    .allowsHitTesting(false)
            }
            ForEach(list) { s in
                block(s, end: p.sectionEnd(s), flagged: bad.contains(s.id))
            }
        }
        .frame(height: height)
        .background(Theme.body)
    }

    private func block(_ s: SongSection, end: Double, flagged: Bool) -> some View {
        let selected = model.selectedSectionID == s.id
        let color = Theme.track(s.colorIndex ?? 0)
        let width = max(4, (end - s.start) * ppb - 2)
        return HStack(spacing: 6) {
            if flagged {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 9)).foregroundStyle(Theme.orange)
                    .help("The key graph doesn't allow this key change")
            }
            Text(s.name).font(Theme.title(11)).foregroundStyle(Theme.ink).lineLimit(1).fixedSize()
            Text(sectionSummary(s, in: studio.project)).font(Theme.value(10)).foregroundStyle(Theme.ink2).lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .frame(width: width, height: height - 6, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(color.opacity(selected ? 0.32 : 0.16)))
        .overlay(alignment: .leading) { Rectangle().fill(color).frame(width: 3) }
        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).stroke(selected ? color : Color.clear, lineWidth: 1.5))
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .contentShape(Rectangle())
        .offset(x: s.start * ppb + 1, y: 3)
        .onTapGesture {
            model.selectedSectionID = s.id
            model.editorTab = .song
        }
        .gesture(
            DragGesture(minimumDistance: 4)
                .onChanged { g in
                    let p = studio.project
                    if dragStart == nil { dragStart = s.start }
                    let list = p.sectionList
                    let i = list.firstIndex { $0.id == s.id } ?? 0
                    let meter = p.meterMap
                    let lo = i > 0 ? list[i - 1].start + Double(meter.beatsPerBar(at: list[i - 1].start)) : 0
                    let hi = i + 1 < list.count ? list[i + 1].start - Double(meter.beatsPerBar(at: s.start)) : .infinity
                    let target = meter.barStart(at: max(0, dragStart! + g.translation.width / ppb) + Double(meter.beatsPerBar(at: s.start)) / 2)
                    let at = min(max(target, lo), hi)
                    if at != s.start { studio.updateSection(s.id, coalesce: "sectiondrag") { $0.start = at } }
                }
                .onEnded { _ in dragStart = nil }
        )
        .contextMenu { SectionMenuItems(section: s) }
        .help("\(s.name): click to edit in the song tab, drag to move, right-click for tempo, groove and key")
    }
}

struct SectionMenuItems: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var model: AppModel
    let section: SongSection

    var body: some View {
        Button("Edit \(section.name)…") { model.selectedSectionID = section.id; model.editorTab = .song }
        Menu("Key") { KeyMenuItems(current: section.key) { k in studio.updateSection(section.id) { $0.key = k } } }
        Menu("Groove") { GrooveMenuItems(current: section.groove) { g in studio.setGroove(section: section.id, g) } }
        Menu("Meter") {
            ForEach(meters, id: \.0) { m in
                Button("\(m.0)/\(m.1)") { studio.updateSection(section.id) { $0.beatsPerBar = m.0; $0.beatUnit = m.1 } }
            }
            Button("Carry On") { studio.updateSection(section.id) { $0.beatsPerBar = nil; $0.beatUnit = nil } }
        }
        Button("Loop This Section") {
            let p = studio.project
            studio.setLoop(enabled: true, start: section.start, end: p.sectionEnd(section))
        }
        Divider()
        Button("Delete Section") { studio.removeSection(section.id) }
    }
}

// MARK: Song tab

/// The song's form: sections with their tempo, meter, groove and key, and the key graph.
struct SongView: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var model: AppModel

    var body: some View {
        GeometryReader { g in
            if g.size.width > 900 {
                HStack(spacing: 0) {
                    SectionsPanel().frame(width: max(420, g.size.width * 0.5))
                    Hairline(vertical: true)
                    KeyGraphPanel().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                VStack(spacing: 0) {
                    SectionsPanel().frame(maxHeight: .infinity)
                    Hairline()
                    KeyGraphPanel().frame(maxHeight: .infinity)
                }
            }
        }
        .background(Theme.body)
    }
}

private struct SectionsPanel: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var model: AppModel

    var body: some View {
        let p = studio.project
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text("Sections").font(Theme.title(13)).foregroundStyle(Theme.ink)
                Text("\(p.sectionList.count)").font(Theme.value(11)).foregroundStyle(Theme.ink3)
                Spacer()
                Menu { AddSectionMenuItems() } label: {
                    Label("Add", systemImage: "plus").font(Theme.label(12)).foregroundStyle(Theme.ink)
                }
                .menuStyle(.borderlessButton).fixedSize()
            }
            .padding(.horizontal, 14).frame(height: 40)
            Hairline()
            ScrollView {
                VStack(spacing: 8) {
                    if p.sectionList.isEmpty {
                        Text("Mark the song's parts. Each section can change tempo (or ramp it), meter, groove (swing, shuffle, push, humanize) and key; the timeline shows them above the ruler.")
                            .font(Theme.label(12)).foregroundStyle(Theme.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.vertical, 8)
                    }
                    ForEach(p.sectionList) { s in SectionCard(section: s) }
                    if !p.sectionList.isEmpty { TrackGrooveCard() }
                }
                .padding(12)
            }
        }
    }
}

private struct SectionCard: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var model: AppModel
    let section: SongSection
    @State private var name = ""
    @State private var showGroove = false

    var body: some View {
        let p = studio.project
        let s = section
        let selected = model.selectedSectionID == s.id
        let meter = p.meterMap
        let end = p.sectionEnd(s)
        let bars = (end - s.start) / Double(meter.beatsPerBar(at: s.start))
        let violation = p.keyGraph?.violations(in: p.sectionList).first { $0.to.id == s.id }
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle().fill(Theme.track(s.colorIndex ?? 0)).frame(width: 9, height: 9)
                TextField("Name", text: $name, onCommit: { studio.updateSection(s.id) { $0.name = name.isEmpty ? s.name : name } })
                    .textFieldStyle(.plain).font(Theme.title(13)).frame(maxWidth: 160)
                Text("bar \(meter.position(at: s.start).bar + 1) · \(bars == bars.rounded() ? "\(Int(bars))" : String(format: "%.1f", bars)) bars · \(timeString(p.seconds(at: s.start)))")
                    .font(Theme.value(11)).foregroundStyle(Theme.ink3).lineLimit(1)
                Spacer()
                Button { studio.seek(s.start) } label: { Image(systemName: "arrow.right.to.line").font(.system(size: 11)) }
                    .buttonStyle(.plain).foregroundStyle(Theme.ink2).help("Move the playhead here")
                Menu { SectionMenuItems(section: s) } label: { Image(systemName: "ellipsis").font(.system(size: 12, weight: .bold)) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().foregroundStyle(Theme.ink2)
            }
            HStack(spacing: 14) {
                field("tempo") {
                    HStack(spacing: 4) {
                        DragNumber(value: s.tempo ?? p.tempo(at: s.start), range: 20...400) { v in
                            studio.updateSection(s.id, coalesce: "sectempo\(s.id)") { $0.tempo = v }
                        }
                        .opacity(s.tempo == nil ? 0.5 : 1)
                        if s.tempo != nil {
                            clear { studio.updateSection(s.id) { $0.tempo = nil } }
                        }
                    }
                }
                field("ramp to") {
                    HStack(spacing: 4) {
                        if let r = s.rampTo {
                            DragNumber(value: r, range: 20...400) { v in studio.updateSection(s.id, coalesce: "secramp\(s.id)") { $0.rampTo = v } }
                            clear { studio.updateSection(s.id) { $0.rampTo = nil } }
                        } else {
                            Button("—") { studio.updateSection(s.id) { $0.rampTo = (s.tempo ?? p.tempo(at: s.start)) + 10 } }
                                .buttonStyle(.plain).font(Theme.value(13)).foregroundStyle(Theme.ink3)
                                .help("Ramp the tempo across the section (accelerando or ritardando)")
                        }
                    }
                }
                field("meter") {
                    Menu {
                        ForEach(meters, id: \.0) { m in
                            Button("\(m.0)/\(m.1)") { studio.updateSection(s.id) { $0.beatsPerBar = m.0; $0.beatUnit = m.1 } }
                        }
                        Button("Carry On") { studio.updateSection(s.id) { $0.beatsPerBar = nil; $0.beatUnit = nil } }
                    } label: {
                        let m = meter.meter(at: s.start)
                        Text("\(m.0)/\(m.1)").font(Theme.value(13)).foregroundStyle(s.beatsPerBar == nil ? Theme.ink3 : Theme.ink)
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                }
                field("groove") {
                    Menu {
                        GrooveMenuItems(current: s.groove) { g in studio.setGroove(section: s.id, g) }
                        Divider()
                        Button(showGroove ? "Hide Settings" : "Fine-Tune…") { showGroove.toggle() }
                    } label: {
                        Text(s.groove.map { $0.presetName ?? "custom" } ?? "straight").font(Theme.label(12))
                            .foregroundStyle(s.groove == nil ? Theme.ink3 : Theme.ink)
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                }
                field("key") {
                    Menu { KeyMenuItems(current: s.key) { k in studio.updateSection(s.id) { $0.key = k } } } label: {
                        Text(s.key.flatMap { HarmonicSpace.scale($0)?.spelledName } ?? s.key ?? "—").font(Theme.label(12))
                            .foregroundStyle(violation != nil ? Theme.orange : (s.key == nil ? Theme.ink3 : Theme.ink))
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                }
                Spacer(minLength: 0)
            }
            if let v = violation {
                Text("\(v.from.key!) → \(v.to.key!) isn't a transition in the key graph (\(KG.relation(from: v.from.key!, to: v.to.key!))).")
                    .font(Theme.label(11)).foregroundStyle(Theme.orange)
            }
            if showGroove || (s.groove != nil && s.groove?.presetName == nil) {
                GrooveEditor(groove: s.groove ?? Groove()) { g in studio.updateSection(s.id, coalesce: "secgroove\(s.id)") { $0.groove = g.isStraight ? nil : g } }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(selected ? Theme.track(s.colorIndex ?? 0) : Theme.line, lineWidth: selected ? 1.5 : 1))
        .contentShape(Rectangle())
        .onTapGesture { model.selectedSectionID = s.id }
        .onAppear { name = s.name }
        .onValueChange(of: s.name) { name = $0 }
    }

    private func field<C: View>(_ label: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            content().frame(height: 18)
            Text(label).font(Theme.label(10)).foregroundStyle(Theme.ink3)
        }
    }

    private func clear(_ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: "xmark.circle.fill").font(.system(size: 10)) }
            .buttonStyle(.plain).foregroundStyle(Theme.ink3).help("Carry on from the section before")
    }
}

func timeString(_ secs: Double) -> String {
    let s = max(0, secs)
    return String(format: "%d:%04.1f", Int(s) / 60, s.truncatingRemainder(dividingBy: 60))
}

/// Knobs for a groove: swing (and its grid), push, humanize, velocity humanize, accent.
struct GrooveEditor: View {
    let groove: Groove
    let onChange: (Groove) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Knob(label: "swing", value: groove.swing, mapping: ValueMapping(min: 0.5, max: 0.75, log: false), unit: "%", defaultValue: 0.5, color: Theme.accent) { v in
                var g = groove; g.swing = v; onChange(g)
            }
            VStack(spacing: 4) {
                Segmented(items: [0.5, 0.25], selection: groove.grid, title: { $0 == 0.5 ? "8th" : "16th" }) { v in
                    var g = groove; g.grid = v; onChange(g)
                }
                .fixedSize()
                Text("grid").font(Theme.label(10)).foregroundStyle(Theme.ink2)
            }
            Knob(label: "push", value: groove.push, mapping: ValueMapping(min: -0.1, max: 0.1, log: false), unit: " beats", defaultValue: 0) { v in
                var g = groove; g.push = v; onChange(g)
            }
            Knob(label: "humanize", value: groove.humanize, mapping: ValueMapping(min: 0, max: 1, log: false), defaultValue: 0) { v in
                var g = groove; g.humanize = v; onChange(g)
            }
            Knob(label: "velocity", value: groove.velocityHumanize, mapping: ValueMapping(min: 0, max: 1, log: false), defaultValue: 0) { v in
                var g = groove; g.velocityHumanize = v; onChange(g)
            }
            Knob(label: "accent", value: groove.accent, mapping: ValueMapping(min: 0, max: 1, log: false), defaultValue: 0) { v in
                var g = groove; g.accent = v; onChange(g)
            }
        }
    }
}

/// How much each track follows the section grooves.
private struct TrackGrooveCard: View {
    @EnvironmentObject var studio: Studio

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Tracks in the groove").font(Theme.title(12)).foregroundStyle(Theme.ink)
            Text("0 keeps a track on the grid (a straight bass under swung drums).").font(Theme.label(11)).foregroundStyle(Theme.ink3)
            ForEach(Array(studio.project.tracks.enumerated()), id: \.element.id) { i, t in
                HStack(spacing: 10) {
                    Circle().fill(Theme.track(t.colorIndex)).frame(width: 7, height: 7)
                    Text(t.name).font(Theme.label(12)).foregroundStyle(Theme.ink).frame(width: 120, alignment: .leading).lineLimit(1)
                    BarFader(value: t.grooveAmount ?? 1, mapping: ValueMapping(min: 0, max: 1, log: false), defaultValue: 1, color: Theme.accent, height: 12) { v in
                        studio.updateTrack(i, coalesce: "groove\(t.id)") { $0.grooveAmount = v >= 0.999 ? nil : v }
                    }
                    Text("\(Int(((t.grooveAmount ?? 1) * 100).rounded()))%").font(Theme.value(11)).foregroundStyle(Theme.ink2).frame(width: 36, alignment: .trailing)
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.line, lineWidth: 1))
    }
}

// MARK: Key graph

private struct KeyGraphPanel: View {
    @EnvironmentObject var studio: Studio
    @State private var selected: String?
    @State private var seed = 1.0
    @State private var message: String?

    var body: some View {
        let p = studio.project
        let g = p.keyGraph ?? KeyGraph()
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text("Key graph").font(Theme.title(13)).foregroundStyle(Theme.ink)
                Text("the key changes the song may make").font(Theme.label(11)).foregroundStyle(Theme.ink3).lineLimit(1)
                Spacer()
                Menu {
                    KeyMenuItems(current: nil) { k in
                        if let k { selected = try? studio.addKeyNode(k) }
                    }
                } label: { Label("Key", systemImage: "plus").font(Theme.label(12)).foregroundStyle(Theme.ink) }
                    .menuStyle(.borderlessButton).fixedSize()
                Menu {
                    let home = selected.flatMap { g.node($0)?.key } ?? p.sectionList.first?.key ?? p.tracks.compactMap(\.key).first
                    if let home {
                        Button("Around \(home)") { try? studio.suggestKeyGraph(around: home) }
                    }
                    Menu("Around…") {
                        KeyMenuItems(current: nil) { k in if let k { try? studio.suggestKeyGraph(around: k) } }
                    }
                    if !g.nodes.isEmpty {
                        Divider()
                        Button("Clear Graph") { studio.setKeyGraph(nil); selected = nil }
                    }
                } label: { Label("Suggest", systemImage: "wand.and.stars").font(Theme.label(12)).foregroundStyle(Theme.ink) }
                    .menuStyle(.borderlessButton).fixedSize()
            }
            .padding(.horizontal, 14).frame(height: 40)
            Hairline()
            if g.nodes.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Describe where the song can modulate: add keys, then connect them. A section's key change that the graph doesn't allow is flagged on the timeline, and Walk assigns keys to the sections along the graph.")
                        .font(Theme.label(12)).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
                    Text("Start with Suggest to build one around the song's key.").font(Theme.label(12)).foregroundStyle(Theme.ink3)
                }
                .padding(14)
                Spacer()
            } else {
                KeyGraphCanvas(graph: g, selected: $selected)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Hairline()
                footer(g)
            }
        }
    }

    private func footer(_ g: KeyGraph) -> some View {
        let p = studio.project
        let violations = g.violations(in: p.sectionList)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Button {
                    do {
                        let keys = try studio.applyKeyWalk(seed: UInt64(seed), from: selected)
                        message = "Sections: " + keys.joined(separator: " → ")
                    } catch { message = error.localizedDescription }
                } label: {
                    Label("Walk → sections", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                        .font(Theme.label(12)).foregroundStyle(Theme.onInk)
                        .padding(.horizontal, 12).frame(height: 26)
                        .background(Capsule().fill(Theme.ink))
                }
                .buttonStyle(.plain)
                .help("Give each section the next key along a random walk of the graph (from the selected key, else the start)")
                Text("seed").font(Theme.label(11)).foregroundStyle(Theme.ink3)
                DragNumber(value: seed, range: 1...999) { seed = $0 }
                Spacer()
                if let id = selected, let n = g.node(id) {
                    Text(n.key).font(Theme.title(12)).foregroundStyle(Theme.ink)
                    Button(g.start == id ? "start" : "Make start") { studio.mutate { $0.keyGraph?.start = id } }
                        .buttonStyle(.plain).font(Theme.label(11)).foregroundStyle(g.start == id ? Theme.ink3 : Theme.accent)
                        .disabled(g.start == id)
                    Button { studio.removeKeyNode(id); selected = nil } label: { Image(systemName: "trash").font(.system(size: 11)) }
                        .buttonStyle(.plain).foregroundStyle(Theme.ink2).help("Remove this key")
                }
            }
            if let message { Text(message).font(Theme.label(11)).foregroundStyle(Theme.ink2).lineLimit(2) }
            ForEach(Array(violations.enumerated()), id: \.offset) { _, v in
                Text("⚠︎ \(v.from.name) → \(v.to.name): \(v.from.key!) → \(v.to.key!) isn't allowed")
                    .font(Theme.label(11)).foregroundStyle(Theme.orange)
            }
            if let id = selected {
                let out = g.edges(from: id)
                if !out.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(out) { e in edgeRow(e, g) }
                    }
                }
                Text("Click another key to allow a move there (again to remove it). Drag keys to arrange them.")
                    .font(Theme.label(11)).foregroundStyle(Theme.ink3)
            }
        }
        .padding(12)
    }

    private func edgeRow(_ e: KeyGraph.Edge, _ g: KeyGraph) -> some View {
        let from = g.node(e.from)?.key ?? "", to = g.node(e.to)?.key ?? ""
        return HStack(spacing: 8) {
            Text("→ \(to)").font(Theme.label(12)).foregroundStyle(Theme.ink).frame(width: 110, alignment: .leading)
            Text(e.label ?? KG.relation(from: from, to: to)).font(Theme.label(11)).foregroundStyle(Theme.ink2).frame(width: 120, alignment: .leading).lineLimit(1)
            Text(KG.pivots(from: from, to: to).prefix(2).joined(separator: ", ")).font(Theme.value(10)).foregroundStyle(Theme.ink3).lineLimit(1)
                .help("Pivot chords: in both keys")
            Spacer(minLength: 4)
            Text("weight").font(Theme.label(10)).foregroundStyle(Theme.ink3)
            DragNumber(value: e.weight, range: 0...10, step: 0.5, format: "%.1f", font: Theme.value(12)) { v in
                studio.mutate(coalesce: "edge\(e.id)") { p in
                    if let i = p.keyGraph?.edges.firstIndex(where: { $0.id == e.id }) { p.keyGraph!.edges[i].weight = v }
                }
            }
            Button { studio.removeKeyEdge(from: e.from, to: e.to) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                .buttonStyle(.plain).foregroundStyle(Theme.ink3)
        }
    }
}

/// The key graph drawn as keys and arrows; click to select and connect, drag to arrange.
private struct KeyGraphCanvas: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var live: LiveState
    let graph: KeyGraph
    @Binding var selected: String?
    @State private var drag: (id: String, origin: CGPoint)?

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let current = studio.project.sectionKey(at: live.beat).flatMap { graph.node(key: $0)?.id }
            ZStack(alignment: .topLeading) {
                Canvas { ctx, _ in
                    for e in graph.edges {
                        guard let a = graph.node(e.from), let b = graph.node(e.to) else { continue }
                        let p0 = point(a, size), p1 = point(b, size)
                        let hot = e.from == selected
                        // Bend each arrow to its right so a pair of opposite moves shows as two curves.
                        let mid = CGPoint(x: (p0.x + p1.x) / 2, y: (p0.y + p1.y) / 2)
                        let dx = p1.x - p0.x, dy = p1.y - p0.y, len = max(1, hypot(dx, dy))
                        let ux = dx / len, uy = dy / len
                        // Start and end at the edge of each key's capsule (about 104 × 30 pt).
                        let trim = min(52 / max(abs(ux), 1e-3), 15 / max(abs(uy), 1e-3)) + 3
                        let ctl = CGPoint(x: mid.x - uy * 22, y: mid.y + ux * 22)
                        let start = CGPoint(x: p0.x + ux * trim - uy * 6, y: p0.y + uy * trim + ux * 6)
                        let end = CGPoint(x: p1.x - ux * trim - uy * 6, y: p1.y - uy * trim + ux * 6)
                        var path = Path()
                        path.move(to: start)
                        path.addQuadCurve(to: end, control: ctl)
                        let color = hot ? Theme.accent : Theme.ink3
                        ctx.stroke(path, with: .color(color.opacity(hot ? 0.9 : 0.6)), lineWidth: 1 + min(3, e.weight) * 0.6)
                        // Arrowhead along the curve's last direction.
                        let ax = end.x - ctl.x, ay = end.y - ctl.y, al = max(1, hypot(ax, ay))
                        let hx = ax / al, hy = ay / al
                        var head = Path()
                        head.move(to: end)
                        head.addLine(to: CGPoint(x: end.x - hx * 8 - hy * 4, y: end.y - hy * 8 + hx * 4))
                        head.addLine(to: CGPoint(x: end.x - hx * 8 + hy * 4, y: end.y - hy * 8 - hx * 4))
                        head.closeSubpath()
                        ctx.fill(head, with: .color(color))
                        if hot {
                            let label = e.label ?? KG.relation(from: a.key, to: b.key)
                            ctx.draw(Text(label).font(Theme.label(10)).foregroundColor(Theme.ink2), at: CGPoint(x: ctl.x, y: ctl.y))
                        }
                    }
                }
                ForEach(graph.nodes) { n in
                    node(n, isStart: graph.start == n.id, isCurrent: current == n.id)
                        .position(point(n, size))
                        .gesture(
                            DragGesture(minimumDistance: 3)
                                .onChanged { g in
                                    if drag?.id != n.id { drag = (n.id, point(n, size)) }
                                    let o = drag!.origin
                                    let x = min(max((o.x + g.translation.width) / size.width, 0.06), 0.94)
                                    let y = min(max((o.y + g.translation.height) / size.height, 0.08), 0.92)
                                    studio.mutate(coalesce: "keymove\(n.id)") { p in
                                        if let i = p.keyGraph?.nodes.firstIndex(where: { $0.id == n.id }) { p.keyGraph!.nodes[i].x = x; p.keyGraph!.nodes[i].y = y }
                                    }
                                }
                                .onEnded { _ in drag = nil }
                        )
                        .onTapGesture { tap(n) }
                        .contextMenu {
                            Button("Make Start Key") { studio.mutate { $0.keyGraph?.start = n.id } }
                            Menu("Allow Move To") {
                                ForEach(KG.neighbors(of: n.key), id: \.key) { nb in
                                    Button("\(nb.key) (\(nb.label))") { try? studio.addKeyEdge(from: n.key, to: nb.key) }
                                }
                            }
                            Button("Remove Key") { studio.removeKeyNode(n.id); if selected == n.id { selected = nil } }
                        }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { selected = nil }
        }
        .padding(8)
    }

    private func point(_ n: KeyGraph.Node, _ size: CGSize) -> CGPoint { CGPoint(x: n.x * size.width, y: n.y * size.height) }

    private func tap(_ n: KeyGraph.Node) {
        if let s = selected, s != n.id {
            // Connect (or disconnect) the selected key to this one.
            if graph.edges.contains(where: { $0.from == s && $0.to == n.id }) {
                studio.removeKeyEdge(from: s, to: n.id)
            } else if let from = graph.node(s) {
                try? studio.addKeyEdge(from: from.key, to: n.key)
            }
        } else {
            selected = selected == n.id ? nil : n.id
        }
    }

    private func node(_ n: KeyGraph.Node, isStart: Bool, isCurrent: Bool) -> some View {
        let minor = n.key.contains("minor")
        let color = minor ? Theme.blue : Theme.green
        let on = selected == n.id
        return HStack(spacing: 4) {
            if isStart { Image(systemName: "play.fill").font(.system(size: 7)) }
            Text(n.key).font(Theme.title(12))
        }
        .foregroundStyle(on ? Color.white : Theme.ink)
        .padding(.horizontal, 10).frame(height: 26)
        .background(Capsule().fill(on ? color : Theme.surface))
        .overlay(Capsule().stroke(isCurrent ? Theme.accent : color.opacity(0.8), lineWidth: isCurrent ? 2.5 : 1.2))
        .shadow(color: Color.black.opacity(0.08), radius: 2, y: 1)
        .help(isCurrent ? "\(n.key): the key at the playhead" : n.key)
    }
}
