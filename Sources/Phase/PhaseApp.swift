import AppKit
import PhaseCore
import SwiftUI
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Set once the app starts quitting, before its windows close.
    static var isTerminating = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        AppDelegate.isTerminating = true
        return .terminateNow
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Single-window app: ignore AppKit's persisted UI state, which can record a session that
        // ended with the window closed and then relaunch with no window at all.
        UserDefaults.standard.set(true, forKey: "ApplePersistenceIgnoreState")
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        // Dev aid: PHASE_SNAPSHOT=/path/out.png writes a PNG of the main window (or the window titled
        // PHASE_SNAPSHOT_WINDOW) every 2 s.
        if let path = ProcessInfo.processInfo.environment["PHASE_SNAPSHOT"] {
            Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
                let windows = NSApp.windows.filter { $0.isVisible && $0.contentView != nil }
                let titled = ProcessInfo.processInfo.environment["PHASE_SNAPSHOT_WINDOW"].flatMap { t in windows.first { $0.title == t } }
                guard let view = (titled ?? windows.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }))?.contentView,
                      let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
                // PHASE_SNAPSHOT_SCROLL=<points> scrolls vertical scroll views down first.
                if let dy = ProcessInfo.processInfo.environment["PHASE_SNAPSHOT_SCROLL"].flatMap(Double.init) {
                    func scrollAll(_ v: NSView) {
                        if let sv = v as? NSScrollView, let doc = sv.documentView,
                           doc.frame.height > sv.contentView.bounds.height + 1 {
                            let maxY = doc.frame.height - sv.contentView.bounds.height
                            sv.contentView.setBoundsOrigin(NSPoint(x: sv.contentView.bounds.origin.x, y: min(dy, maxY)))
                            sv.reflectScrolledClipView(sv.contentView)
                        }
                        v.subviews.forEach(scrollAll)
                    }
                    scrollAll(view)
                    view.layoutSubtreeIfNeeded()
                }
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

enum EditorTab: String, CaseIterable {
    case notes = "Notes", about = "About", harmony = "Harmony", song = "Song", record = "Record", synth = "Synth", effects = "Effects", agent = "Agent"
}

@MainActor
final class AppModel: ObservableObject {
    let studio: Studio
    let dispatcher: MCPDispatcher
    let server: MCPHTTPServer
    @Published var serverState: MCPHTTPServer.State = .starting
    @Published var editorTab: EditorTab = .notes
    /// Section picked on the timeline's section lane or in the song tab.
    @Published var selectedSectionID: String?
    @Published var exportMessage: String?
    /// Track whose instrument plugin fills the window (its full view), if any.
    @Published var pluginStage: String?
    /// The project was started empty on purpose: show the timeline instead of "Start with a sound".
    @Published var emptyProject = false
    /// A drag of one of several selected clips, which the rest follow.
    let clipDrag = ClipGroupDrag()
    /// Track whose name field the Track menu's Rename opened.
    @Published var renamingTrackID: String?
    /// The visualizer fills the window (View › Visualizer).
    @Published var visualizer = false
    let typing = MusicalTyping()
    let harmony = HarmonyModel()
    /// The Claude window on macOS 12–14 (newer systems use a SwiftUI Window scene).
    var legacyClaudeWindow: NSWindow?
    let claude: ClaudeSession
    let recents = RecentProjects()

    init() {
        studio = Studio()
        dispatcher = MCPDispatcher(studio: studio)
        server = MCPHTTPServer(port: PhaseInfo.port, dispatcher: dispatcher)
        claude = ClaudeSession(endpoint: "http://127.0.0.1:\(server.port)/mcp")
        server.onState = { [weak self] s in self?.serverState = s }
        server.start()
        installKeyMonitor()
        recents.follow(studio.$fileURL)
        studio.fretboard = { [weak self] request in try self?.fretboard(request) ?? [:] }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.claude.stop() }
        }
        if let t = ProcessInfo.processInfo.environment["PHASE_TAB"], let tab = EditorTab(rawValue: t) { editorTab = tab }
        if let m = ProcessInfo.processInfo.environment["PHASE_HARMONY"], let mode = HarmonyModel.Mode(rawValue: m) { harmony.setMode(mode, studio: studio) }
    }

    /// Space / Return / Delete act on the transport and clips, and letter keys play the selected
    /// track (musical typing), unless a text field has focus or the Claude window is in front.
    private func installKeyMonitor() {
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self else { return event }
            if let w = NSApp.keyWindow, w.firstResponder is NSText {
                // Esc ends typing in a field so Space and the other keys reach the studio again.
                if event.type == .keyDown, event.keyCode == 53, w !== claude.window {
                    w.makeFirstResponder(nil)
                    return nil
                }
                return event
            }
            // Save/open panels and alerts (whose text fields live out of process) get every key.
            if NSApp.modalWindow != nil || NSApp.keyWindow is NSPanel {
                typing.releaseAll(studio: studio)
                return event
            }
            if let w = claude.window, NSApp.keyWindow === w { return event }
            if event.type == .keyUp {
                return typing.keyUp(event.keyCode, studio: studio) ? nil : event
            }
            guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return event }
            if typing.keyDown(event.keyCode, isRepeat: event.isARepeat, studio: studio) { return nil }
            switch event.keyCode {
            case 53 where visualizer: visualizer = false; return nil
            case 53 where pluginStage != nil: pluginStage = nil; return nil
            case 49: studio.togglePlay(); return nil
            case 36: studio.returnToStart(); return nil
            case 51, 117:
                if studio.selectedClips.count > 1 { studio.removeClips(studio.selectedClips); return nil }
                if let id = studio.selectedClipID { try? studio.removeClip(id); return nil }
                return event
            default: return event
            }
        }
        // A click outside a text field ends typing in it, so the field doesn't keep eating Space.
        NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let window = event.window, window !== self?.claude.window, !(window is NSPanel),
                  let editor = window.firstResponder as? NSText,
                  let hit = window.contentView?.hitTest(event.locationInWindow) else { return event }
            if hit.isDescendant(of: editor.enclosingScrollView ?? editor) { return event }
            var v: NSView? = hit
            while let view = v {
                if view is NSText || view is NSTextField { return event }
                v = view.superview
            }
            window.makeFirstResponder(nil)
            return event
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.typing.releaseAll(studio: self.studio)
            }
        }
    }

    var endpoint: String { "http://127.0.0.1:\(server.port)/mcp" }

    /// Path of the stdio bridge shipped inside the app bundle (or next to a dev build).
    var bridgePath: String {
        let exe = Bundle.main.executableURL?.deletingLastPathComponent()
        return exe?.appendingPathComponent("phase-mcp").path ?? "phase-mcp"
    }

    func openProject() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsOtherFileTypes = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try studio.open(url: url) } catch { alert("Couldn't open project", error) }
    }

    /// Opens a project from File ▸ Open Recent, dropping it from the list if it's gone.
    func openRecent(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            recents.remove(url)
            alert("Couldn't open project", CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: url.path]))
            return
        }
        do { try studio.open(url: url) } catch { alert("Couldn't open project", error) }
    }

    /// Adds audio files to the timeline: onto the selected audio track, or a new one each.
    func importAudio() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        let target = studio.selectedTrackIndex.flatMap { studio.project.tracks[$0].isAudio ? $0 : nil }
        for url in panel.urls {
            do { try studio.importAudio(path: url.path, track: target) } catch { alert("Couldn't import \(url.lastPathComponent)", error) }
        }
        editorTab = .notes
    }

    func saveProject(as: Bool = false) {
        if !`as`, let url = studio.fileURL {
            do { try studio.save(to: url) } catch { alert("Couldn't save project", error) }
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "\(studio.project.name).phase.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try studio.save(to: url) } catch { alert("Couldn't save project", error) }
    }

    func exportAudio() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.wav]
        panel.nameFieldStringValue = "\(studio.project.name).wav"
        let formats: [(name: String, rate: Double, bits: Int)] = [
            ("24-bit, 48 kHz (master)", 48000, 24), ("16-bit, 44.1 kHz dithered (CD, distribution)", 44100, 16),
            ("16-bit, 48 kHz dithered", 48000, 16), ("24-bit, 44.1 kHz", 44100, 24),
        ]
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        popup.addItems(withTitles: formats.map(\.name))
        let label = NSTextField(labelWithString: "Format:")
        let row = NSStackView(views: [label, popup])
        row.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        panel.accessoryView = row
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let format = formats[max(popup.indexOfSelectedItem, 0)]
        exportMessage = "Rendering…"
        Task {
            do {
                let r = try await studio.export(to: url, sampleRate: format.rate, bitDepth: format.bits)
                exportMessage = String(format: "Exported %.1fs, peak %.1f dBFS", r.seconds, r.peakDb)
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch {
                exportMessage = nil
                alert("Couldn't export audio", error)
            }
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            exportMessage = nil
        }
    }

    private func alert(_ title: String, _ error: Error) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = error.localizedDescription
        a.runModal()
    }
}

@main
enum PhaseMain {
    static func main() {
        if #available(macOS 15, *) { PhaseApp.main() } else { LegacyPhaseApp.main() }
    }
}

/// Appearance chosen in View ▸ Appearance ("system", "light" or "dark").
private func scheme(for appearance: String) -> ColorScheme? {
    switch appearance {
    case "light": return .light
    case "dark": return .dark
    default: return nil
    }
}

private let defaultAppearance = ProcessInfo.processInfo.environment["PHASE_APPEARANCE"] ?? "system"

/// The studio window's content with its environment.
private struct StudioRoot: View {
    let model: AppModel
    let appearance: String

    var body: some View {
        ContentView()
            .environmentObject(model)
            .environmentObject(model.studio)
            .environmentObject(model.studio.live)
            .environmentObject(model.studio.live.meters)
            .environmentObject(model.typing)
            .environmentObject(model.harmony)
            .environmentObject(model.studio.recorder)
            .environmentObject(model.studio.plugins)
            .frame(minWidth: 860, minHeight: 600)
            .preferredColorScheme(scheme(for: appearance))
            .modifier(ReopenClaude())
    }
}

@available(macOS 15, *)
struct PhaseApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = AppModel()
    @AppStorage("appearance") private var appearance = defaultAppearance

    var body: some Scene {
        WindowGroup("Phase") {
            StudioRoot(model: model, appearance: appearance)
                .modifier(ClaudeWindowOpener())
        }
        .windowStyle(.hiddenTitleBar)
        // Single-window app: always present the studio at launch rather than restoring a
        // previous session that may have ended with the window closed.
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.presented)
        .commands { PhaseCommands(model: model, appearance: $appearance, legacy: false) }

        Window("Claude", id: ClaudeSession.windowID) {
            ClaudeWindow()
                .environmentObject(model)
                .environmentObject(model.studio)
                .environmentObject(model.claude)
                .frame(minWidth: 420, minHeight: 360)
                .preferredColorScheme(.dark) // the terminal is always dark
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 560, height: 860)
        .defaultPosition(.trailing)
        .restorationBehavior(.disabled)
    }
}

/// The app on macOS 12–14: the same studio, with the Claude window hosted in AppKit.
struct LegacyPhaseApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = AppModel()
    @AppStorage("appearance") private var appearance = defaultAppearance

    var body: some Scene {
        WindowGroup("Phase") {
            StudioRoot(model: model, appearance: appearance)
                .environment(\.openClaude, OpenClaudeAction { [model] in model.showClaudeWindow() })
        }
        .windowStyle(.hiddenTitleBar)
        .commands { PhaseCommands(model: model, appearance: $appearance, legacy: true) }
    }
}

struct PhaseCommands: Commands {
    let model: AppModel
    @Binding var appearance: String
    let legacy: Bool

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Project") { model.emptyProject = false; model.studio.newProject() }.keyboardShortcut("n")
            Menu("New from Template") {
                ForEach(Studio.templates, id: \.name) { t in
                    Button(t.name) { model.studio.newProject(template: t) }
                }
            }
            Button("Open…") { model.openProject() }.keyboardShortcut("o")
            OpenRecentMenu(recents: model.recents) { model.openRecent($0) }
        }
        CommandGroup(replacing: .saveItem) {
            Button("Save") { model.saveProject() }.keyboardShortcut("s")
            Button("Save As…") { model.saveProject(as: true) }.keyboardShortcut("s", modifiers: [.command, .shift])
            Divider()
            Button("Import Audio…") { model.importAudio() }.keyboardShortcut("i", modifiers: [.command, .shift])
            Button("Export Audio…") { model.exportAudio() }.keyboardShortcut("e")
        }
        CommandGroup(replacing: .undoRedo) {
            Button("Undo") { model.studio.undo() }.keyboardShortcut("z")
            Button("Redo") { model.studio.redo() }.keyboardShortcut("z", modifiers: [.command, .shift])
        }
        CommandGroup(after: .toolbar) {
            Button("Zoom In") { NotificationCenter.default.post(name: .arrangeZoom, object: "in") }.keyboardShortcut("=")
            Button("Zoom Out") { NotificationCenter.default.post(name: .arrangeZoom, object: "out") }.keyboardShortcut("-")
            Button("Zoom to Fit Song") { NotificationCenter.default.post(name: .arrangeZoom, object: "fit") }.keyboardShortcut("0")
            FollowPlayheadToggle()
            Button(model.visualizer ? "Hide Visualizer" : "Visualizer") { model.visualizer.toggle() }
                .keyboardShortcut("v", modifiers: [.command, .shift])
            ScoreModeToggle()
            ChordLaneToggle()
            Divider()
            Picker("Appearance", selection: $appearance) {
                Text("System").tag("system")
                Text("Light").tag("light")
                Text("Dark").tag("dark")
            }
        }
        CommandMenu("Transport") {
            Button("Play / Stop  (Space)") { model.studio.togglePlay() }
            Button("Return to Start  (Return)") { model.studio.returnToStart() }
            Button("Toggle Loop") { model.studio.setLoop(enabled: !model.studio.project.loopEnabled) }.keyboardShortcut("l")
            Button("Loop Whole Song") { model.studio.loopWholeSong() }.keyboardShortcut("l", modifiers: [.command, .shift])
            Button("Loop Selected Clip") { if let id = model.studio.selectedClipID { model.studio.loopClip(id) } }
                .keyboardShortcut("l", modifiers: [.command, .option])
            Button("Set Loop Start at Playhead") { model.studio.setLoopEdgeAtPlayhead(end: false) }.keyboardShortcut("[", modifiers: [.command, .option])
            Button("Set Loop End at Playhead") { model.studio.setLoopEdgeAtPlayhead(end: true) }.keyboardShortcut("]", modifiers: [.command, .option])
            Button("Record") { model.studio.recorder.toggleTake() }.keyboardShortcut("r")
            Divider()
            Button("All Notes Off") { model.studio.panic() }.keyboardShortcut(".", modifiers: [.command])
            Divider()
            AudioBufferPicker(host: model.studio.host)
        }
        CommandGroup(before: .windowList) {
            if #available(macOS 13, *), !legacy {
                OpenClaudeButton()
            } else {
                Button { model.showClaudeWindow() } label: { AgentTitle() }.keyboardShortcut("k")
            }
            Button { model.claude.arrange() } label: { AgentTitle(prefix: "Arrange Studio and ") }.keyboardShortcut("k", modifiers: [.command, .option])
            Divider()
        }
        CommandMenu("Track") {
            Button("Add Track") { _ = try? model.studio.addTrack(preset: "Init Saw") }.keyboardShortcut("t", modifiers: [.command, .shift])
            Button("Unmute All") { model.studio.unmuteAll() }.keyboardShortcut("u", modifiers: [.command, .option])
            Divider()
            Button("Rename Track…") {
                if let id = model.studio.selectedTrackID { model.renamingTrackID = id }
            }
            Divider()
            Button("Delete Selected Clips  (Delete)") {
                if model.studio.selectedClips.count > 1 { model.studio.removeClips(model.studio.selectedClips) }
                else if let id = model.studio.selectedClipID { try? model.studio.removeClip(id) }
            }
            Button("Duplicate Selected Clip") {
                if let id = model.studio.selectedClipID { _ = try? model.studio.duplicateClip(id) }
            }.keyboardShortcut("d")
        }
    }
}

@available(macOS 13, *)
struct OpenClaudeButton: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button { openWindow(id: ClaudeSession.windowID) } label: { AgentTitle() }.keyboardShortcut("k")
    }
}

/// Makes `openClaude` open the Claude `Window` scene.
@available(macOS 13, *)
private struct ClaudeWindowOpener: ViewModifier {
    @Environment(\.openWindow) private var openWindow
    func body(content: Content) -> some View {
        content.environment(\.openClaude, OpenClaudeAction { openWindow(id: ClaudeSession.windowID) })
    }
}

/// Reopens the Claude window at launch if it was open when the app last quit.
private struct ReopenClaude: ViewModifier {
    @Environment(\.openClaude) private var openClaude
    func body(content: Content) -> some View {
        content.onAppear {
            if UserDefaults.standard.bool(forKey: ClaudeSession.openKey) { openClaude() } else {
                // Without Claude beside it, the studio starts over the whole screen, as it is
                // after Claude is closed.
                DispatchQueue.main.async { StudioWindow.fill() }
            }
        }
    }
}

/// Transport › Audio Buffer: frames per hardware buffer. Smaller means less delay between a key
/// (or MIDI note, or a sound coming in) and hearing it, at more CPU.
struct AudioBufferPicker: View {
    let host: AudioHost?
    @AppStorage(AudioHost.bufferDefaultsKey) private var frames = 128

    var body: some View {
        Picker("Audio Buffer", selection: Binding(get: { frames }, set: { v in
            frames = v
            host?.setBufferFrames(v)
        })) {
            ForEach(AudioHost.bufferChoices, id: \.self) { n in
                let ms = Double(n) / (host?.core.sampleRate ?? 48000) * 1000
                Text(String(format: "%d samples (%.1f ms)%@", n, ms, n == 128 ? ", default" : "")).tag(n)
            }
        }
        .disabled(host == nil)
    }
}

/// View › Follow Playhead: the timeline turns the page as the song plays.
struct FollowPlayheadToggle: View {
    @AppStorage("followPlayhead") private var follow = true
    var body: some View {
        Toggle("Follow Playhead", isOn: $follow).keyboardShortcut("f", modifiers: [.command, .shift])
    }
}
