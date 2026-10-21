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
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

enum EditorTab: String, CaseIterable {
    case notes = "Notes", synth = "Synth", effects = "Effects", agent = "Agent"
}

@MainActor
final class AppModel: ObservableObject {
    let studio: Studio
    let dispatcher: MCPDispatcher
    let server: MCPHTTPServer
    @Published var serverState: MCPHTTPServer.State = .starting
    @Published var editorTab: EditorTab = .notes
    @Published var exportMessage: String?
    let typing = MusicalTyping()
    let claude: ClaudeSession

    init() {
        studio = Studio()
        dispatcher = MCPDispatcher(studio: studio)
        server = MCPHTTPServer(port: PhaseInfo.port, dispatcher: dispatcher)
        claude = ClaudeSession(endpoint: "http://127.0.0.1:\(server.port)/mcp")
        server.onState = { [weak self] s in self?.serverState = s }
        server.start()
        installKeyMonitor()
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.claude.stop() }
        }
        if let t = ProcessInfo.processInfo.environment["PHASE_TAB"], let tab = EditorTab(rawValue: t) { editorTab = tab }
    }

    /// Space / Return / Delete act on the transport and clips, and letter keys play the selected
    /// track (musical typing), unless a text field has focus or the Claude window is in front.
    private func installKeyMonitor() {
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self else { return event }
            if NSApp.keyWindow?.firstResponder is NSText { return event }
            if let w = claude.window, NSApp.keyWindow === w { return event }
            if event.type == .keyUp {
                return typing.keyUp(event.keyCode, studio: studio) ? nil : event
            }
            guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return event }
            if typing.keyDown(event.keyCode, isRepeat: event.isARepeat, studio: studio) { return nil }
            switch event.keyCode {
            case 49: studio.togglePlay(); return nil
            case 36: studio.returnToStart(); return nil
            case 51, 117:
                if let id = studio.selectedClipID { try? studio.removeClip(id); return nil }
                return event
            default: return event
            }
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
        guard panel.runModal() == .OK, let url = panel.url else { return }
        exportMessage = "Rendering…"
        Task {
            do {
                let r = try await studio.export(to: url)
                exportMessage = String(format: "Exported %.1fs, peak %.1f dBFS", r.seconds, r.peakDb)
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch {
                exportMessage = nil
                alert("Couldn't export audio", error)
            }
            try? await Task.sleep(for: .seconds(4))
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
struct PhaseApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = AppModel()
    @AppStorage("appearance") private var appearance = ProcessInfo.processInfo.environment["PHASE_APPEARANCE"] ?? "system"

    private var scheme: ColorScheme? {
        switch appearance {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }

    var body: some Scene {
        WindowGroup("Phase") {
            ContentView()
                .environmentObject(model)
                .environmentObject(model.studio)
                .environmentObject(model.studio.live)
                .environmentObject(model.typing)
                .frame(minWidth: 860, minHeight: 600)
                .preferredColorScheme(scheme)
                .modifier(ReopenClaude())
        }
        .windowStyle(.hiddenTitleBar)
        // Single-window app: always present the studio at launch rather than restoring a
        // previous session that may have ended with the window closed.
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.presented)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Project") { model.studio.newProject() }.keyboardShortcut("n")
                Button("Open…") { model.openProject() }.keyboardShortcut("o")
            }
            CommandGroup(replacing: .saveItem) {
                Button("Save") { model.saveProject() }.keyboardShortcut("s")
                Button("Save As…") { model.saveProject(as: true) }.keyboardShortcut("s", modifiers: [.command, .shift])
                Divider()
                Button("Export Audio…") { model.exportAudio() }.keyboardShortcut("e")
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { model.studio.undo() }.keyboardShortcut("z")
                Button("Redo") { model.studio.redo() }.keyboardShortcut("z", modifiers: [.command, .shift])
            }
            CommandGroup(after: .toolbar) {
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
                Divider()
                Button("All Notes Off") { model.studio.panic() }.keyboardShortcut(".", modifiers: [.command])
            }
            CommandGroup(before: .windowList) {
                OpenClaudeButton()
                Button("Arrange Studio and Claude") { model.claude.arrange() }.keyboardShortcut("k", modifiers: [.command, .option])
                Divider()
            }
            CommandMenu("Track") {
                Button("Add Track") { _ = try? model.studio.addTrack(preset: "Init Saw") }.keyboardShortcut("t", modifiers: [.command, .shift])
                Button("Unmute All") { model.studio.unmuteAll() }.keyboardShortcut("u", modifiers: [.command, .option])
                Divider()
                Button("Delete Selected Clip  (Delete)") {
                    if let id = model.studio.selectedClipID { try? model.studio.removeClip(id) }
                }
                Button("Duplicate Selected Clip") {
                    if let id = model.studio.selectedClipID { _ = try? model.studio.duplicateClip(id) }
                }.keyboardShortcut("d")
            }
        }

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

struct OpenClaudeButton: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("Claude") { openWindow(id: ClaudeSession.windowID) }.keyboardShortcut("k")
    }
}

/// Reopens the Claude window at launch if it was open when the app last quit.
private struct ReopenClaude: ViewModifier {
    @Environment(\.openWindow) private var openWindow
    func body(content: Content) -> some View {
        content.onAppear {
            if UserDefaults.standard.bool(forKey: ClaudeSession.openKey) { openWindow(id: ClaudeSession.windowID) }
        }
    }
}
