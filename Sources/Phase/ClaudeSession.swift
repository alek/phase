import AppKit
import SwiftTerm

/// Runs the `claude` CLI (or `opencode`, per `AgentBackend`) in a pseudo-terminal, wired to this app's MCP server.
/// The terminal view outlives its window so closing the Claude window keeps the conversation.
@MainActor
final class ClaudeSession: NSObject, ObservableObject, @preconcurrency LocalProcessTerminalViewDelegate {
    enum State: Equatable {
        case idle
        case locating
        case running
        case exited(Int32?)
        case missing
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var title = ""
    @Published private(set) var terminal: LocalProcessTerminalView?
    private(set) weak var window: NSWindow?

    let endpoint: String
    private var claudePath: String?
    /// The agent this session runs; follows the setting each time a session starts.
    @Published private(set) var backend = AgentBackend.current

    /// Where Claude runs: a visible folder for saved projects and exports.
    static let workspace: URL = {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/Phase", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    static let systemPrompt = instructions(tools: "mcp__phase")

    /// What Phase tells the agent; `tools` is how its CLI names the Phase MCP tools.
    static func instructions(tools: String) -> String {
        """
        You are running inside Phase, a macOS synthesizer studio, in a terminal window next to the studio window. \
        The user watches the studio while you work. Control it only through the \(tools) tools: \
        build tracks, design sounds, write notes, mix and export. Every change appears live in the app and can be undone with the history tool. \
        Call get_project before editing so you know the current state, use analyze_mix to check levels since you can't hear, \
        and keep replies short. When you create a track or write its part, fill in its key and about (update_track) so the track's About page \
        explains the key and why. Base harmony on what the song actually plays: analyze_harmony reads every track's notes \
        bar by bar. After writing a pitched part, give it a chart with set_fretboard (its chords at song beats, each with a scale) \
        so the fretboard shows what to play over it. Save projects and exports under \(workspace.path) unless the user says otherwise.
        """
    }

    init(endpoint: String) {
        self.endpoint = endpoint
    }

    /// Starts a session if none is running. `resume` continues the most recent conversation in the workspace.
    func start(resume: Bool = false) {
        switch state {
        case .running, .locating: return
        default: break
        }
        state = .locating
        backend = .current
        let backend = backend
        launches += 1
        let token = launches
        Task {
            let found = await Self.locate(backend)
            guard token == launches else { return } // restarted (or switched agents) while searching
            claudePath = found
            guard let path = claudePath else { state = .missing; return }
            launch(path: path, resume: resume)
        }
    }

    private var launches = 0

    /// Switches agents; a session that was started (or failed to) restarts fresh with the new one.
    func use(_ new: AgentBackend) {
        UserDefaults.standard.set(new.rawValue, forKey: AgentBackend.key)
        guard new != backend else { return }
        window?.title = new.shortName
        if state == .idle { backend = new } else { restart() }
    }

    func restart(resume: Bool = false) {
        terminal?.processDelegate = nil
        terminal?.terminate()
        terminal = nil
        state = .idle
        start(resume: resume)
    }

    private var pending: String?

    /// Types `prompt` into the session and submits it, starting the session first if needed.
    func ask(_ prompt: String) {
        guard state == .running, let terminal else {
            pending = prompt
            start()
            return
        }
        // Sent as text first and Return a beat later, so the CLI takes it as typed input, not a paste.
        terminal.send(txt: prompt)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak terminal] in terminal?.send(txt: "\r") }
    }

    func stop() {
        terminal?.processDelegate = nil
        terminal?.terminate()
    }

    static let openKey = "claudeWindowOpen"
    static let windowID = "claude"
    /// Whether the Claude window is on screen; the studio's claude button toggles it.
    @Published private(set) var isShown = false
    private var pendingTile = false
    private weak var observed: NSWindow?
    private var closeObserver: NSObjectProtocol?

    /// Called by the hosting view so the key monitor can tell this window apart from the studio.
    func attach(to window: NSWindow?) {
        self.window = window
        guard let window else { return }
        if window.title != backend.shortName { window.title = backend.shortName } // Window menu and Mission Control
        if observed !== window {
            observed = window
            if let o = closeObserver { NotificationCenter.default.removeObserver(o) }
            closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.hidden() }
            }
        }
        tileIfReady()
    }

    /// The window appeared: the studio shrinks to make room and Claude takes the rest of the screen.
    func shown() {
        pendingTile = true
        tileIfReady()
    }

    private func tileIfReady() {
        guard pendingTile, let window else { return }
        pendingTile = false
        isShown = true
        arrange(claude: window)
    }

    /// The window closed: the studio grows back over the whole screen.
    private func hidden() {
        isShown = false
        guard !AppDelegate.isTerminating,
              let studio = studioWindow(excluding: window),
              let screen = studio.screen ?? NSScreen.main,
              !studio.styleMask.contains(.fullScreen) else { return }
        studio.setFrame(screen.visibleFrame, display: true, animate: true)
    }

    func toggle(open: () -> Void) {
        if isShown, let window { window.performClose(nil) } else { open() }
    }

    private func studioWindow(excluding claude: NSWindow?) -> NSWindow? {
        NSApp.windows.first { $0 !== claude && $0.isVisible && $0.canBecomeMain && $0.contentView != nil && !($0 is NSPanel) }
    }

    /// Splits the screen by the golden ratio: the studio on the left (61.8%), Claude on the right.
    func arrange(claude: NSWindow? = nil) {
        guard let claude = claude ?? window,
              let studio = studioWindow(excluding: claude),
              let screen = studio.screen ?? claude.screen ?? NSScreen.main,
              !studio.styleMask.contains(.fullScreen) else { return }
        let area = screen.visibleFrame
        let gap: CGFloat = 0
        let studioWidth = ((area.width - gap) * 0.618).rounded()
        studio.setFrame(NSRect(x: area.minX, y: area.minY, width: studioWidth, height: area.height), display: true, animate: false)
        claude.setFrame(NSRect(x: area.minX + studioWidth + gap, y: area.minY, width: area.width - studioWidth - gap, height: area.height),
                        display: true, animate: false)
    }

    private func launch(path: String, resume: Bool) {
        let view = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 720, height: 600))
        view.wantsLayer = true // SwiftTerm paints its background on the layer
        view.processDelegate = self
        view.font = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
        view.nativeBackgroundColor = NSColor(srgbRed: 0.078, green: 0.078, blue: 0.078, alpha: 1)
        view.nativeForegroundColor = NSColor(srgbRed: 0.93, green: 0.93, blue: 0.91, alpha: 1)
        view.caretColor = NSColor(srgbRed: 1, green: 0.357, blue: 0.122, alpha: 1)
        view.optionAsMetaKey = false

        var args: [String]
        var extraEnv: [String] = []
        switch backend {
        case .claude:
            args = ["--mcp-config", mcpConfigFile().path,
                    "--allowedTools", "mcp__phase",
                    "--append-system-prompt", Self.systemPrompt]
        case .opencode:
            // OpenCode merges OPENCODE_CONFIG over the user's own config, so their providers and models still apply.
            args = []
            extraEnv.append("OPENCODE_CONFIG=\(openCodeConfigFile().path)")
        }
        if resume { args.append("--continue") }

        // A login shell gives the CLI the user's PATH (Homebrew, ~/.local/bin, nvm…); "$@" passes
        // the arguments through without any shell quoting.
        var env = Terminal.getEnvironmentVariables(termName: "xterm-256color", trueColor: true)
        for key in ["HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "SSH_AUTH_SOCK"] {
            if let v = ProcessInfo.processInfo.environment[key] { env.append("\(key)=\(v)") }
        }
        env.append("PHASE_MCP_URL=\(endpoint)")
        env += extraEnv
        // The binary's own folder goes first so a node-based install finds its node.
        let dir = (path as NSString).deletingLastPathComponent
        env.append("PATH=\(dir):/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin")
        let shell = Self.userShell
        view.startProcess(executable: shell,
                          args: ["-l", "-c", "exec \"$0\" \"$@\"", path] + args,
                          environment: env,
                          execName: "-" + (shell as NSString).lastPathComponent,
                          currentDirectory: Self.workspace.path)
        terminal = view
        state = .running
        if let prompt = pending {
            pending = nil
            // Give the CLI time to draw its prompt before typing.
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in self?.ask(prompt) }
        }
    }

    /// Writes the MCP config that points the CLI at this app, so it works without `claude mcp add`.
    private func mcpConfigFile() -> URL {
        let url = Self.supportDirectory.appendingPathComponent("claude-mcp.json")
        Self.write(["mcpServers": ["phase": ["type": "http", "url": endpoint]]], to: url)
        return url
    }

    /// Writes OpenCode's config: the studio's MCP server plus Phase's instructions (OpenCode's
    /// counterpart of --append-system-prompt). Kept in Application Support so a user's own opencode.json is untouched.
    private func openCodeConfigFile() -> URL {
        let dir = Self.supportDirectory
        let notes = dir.appendingPathComponent("opencode-instructions.md")
        try? Self.instructions(tools: "phase_*").write(to: notes, atomically: true, encoding: .utf8)
        let url = dir.appendingPathComponent("opencode.json")
        Self.write([
            "$schema": "https://opencode.ai/config.json",
            "mcp": ["phase": ["type": "remote", "url": endpoint, "enabled": true, "oauth": false]],
            "instructions": [notes.path],
        ], to: url)
        return url
    }

    private static var supportDirectory: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Phase", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func write(_ config: [String: Any], to url: URL) {
        if let data = try? JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
            try? data.write(to: url)
        }
    }

    /// A `claude` binary the user picked by hand when the search finds none.
    nonisolated static let chosenPathKey = AgentBackend.claude.chosenPathKey

    /// The user's login shell if it takes `-l -i -c` like sh (zsh, bash); fish and others fall back to zsh.
    nonisolated static var userShell: String {
        var shell = ProcessInfo.processInfo.environment["SHELL"] ?? ""
        if let pw = getpwuid(getuid()), let sh = pw.pointee.pw_shell { shell = String(cString: sh) }
        let name = (shell as NSString).lastPathComponent
        return ["zsh", "bash", "sh", "ksh"].contains(name) && FileManager.default.isExecutableFile(atPath: shell) ? shell : "/bin/zsh"
    }

    /// Finds `claude`: a path the user chose, then the user's shell with its startup files (so PATH set in
    /// .zshrc or .bash_profile and the installer's `alias claude=…` count), then the usual install places.
    nonisolated static func locateClaude() async -> String? { await locate(.claude) }

    /// Finds the agent's binary the same way: chosen path, the user's shell, then the usual install places.
    nonisolated static func locate(_ backend: AgentBackend) async -> String? {
        let fm = FileManager.default
        let name = backend.command
        if let chosen = UserDefaults.standard.string(forKey: backend.chosenPathKey), fm.isExecutableFile(atPath: chosen) { return chosen }
        if let found = await shellLookup(name), fm.isExecutableFile(atPath: found) { return found }
        let home = fm.homeDirectoryForCurrentUser.path
        var candidates = backend.candidates(home: home)
        let nvm = "\(home)/.nvm/versions/node"
        for v in ((try? fm.contentsOfDirectory(atPath: nvm)) ?? []).sorted().reversed() { candidates.append("\(nvm)/\(v)/bin/\(name)") }
        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }

    /// Asks an interactive login shell where `name` is; gives up after a few seconds if a startup file hangs.
    nonisolated private static func shellLookup(_ name: String) async -> String? {
        await withCheckedContinuation { cont in
            DispatchQueue.global().async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: userShell)
                p.arguments = ["-l", "-i", "-c", "printf '\\n__PHASE__%s\\n' \"$(command -v \(name))\""]
                p.environment = ["HOME": NSHomeDirectory(), "USER": NSUserName(), "TERM": "dumb", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
                let out = Pipe()
                p.standardOutput = out
                p.standardError = FileHandle.nullDevice
                p.standardInput = FileHandle.nullDevice
                do { try p.run() } catch { cont.resume(returning: nil); return }
                let timer = DispatchWorkItem { if p.isRunning { p.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + 8, execute: timer)
                let data = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                timer.cancel()
                let text = String(data: data, encoding: .utf8) ?? ""
                guard let line = text.components(separatedBy: "\n").last(where: { $0.hasPrefix("__PHASE__") }) else {
                    cont.resume(returning: nil); return
                }
                cont.resume(returning: resolve(String(line.dropFirst("__PHASE__".count))))
            }
        }
    }

    /// Turns `command -v` output into a path: a plain path, or the target of `alias claude='~/…/claude'`.
    nonisolated static func resolve(_ found: String) -> String? {
        var s = found.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("alias ") {
            guard let eq = s.firstIndex(of: "=") else { return nil }
            s = String(s[s.index(after: eq)...]).trimmingCharacters(in: CharacterSet(charactersIn: "'\" "))
            s = s.split(separator: " ").first.map(String.init) ?? ""
        }
        s = (s as NSString).expandingTildeInPath
        return s.hasPrefix("/") ? s : nil
    }

    // MARK: LocalProcessTerminalViewDelegate

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        self.title = title
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        guard source === terminal else { return }
        state = .exited(exitCode)
    }
}
