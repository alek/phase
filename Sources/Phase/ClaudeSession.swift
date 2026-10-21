import AppKit
import SwiftTerm

/// Runs the `claude` CLI in a pseudo-terminal, wired to this app's MCP server.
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

    /// Where Claude runs: a visible folder for saved projects and exports.
    static let workspace: URL = {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/Phase", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    static let systemPrompt = """
        You are running inside Phase, a macOS synthesizer studio, in a terminal window next to the studio window. \
        The user watches the studio while you work. Control it only through the mcp__phase tools: \
        build tracks, design sounds, write notes, mix and export. Every change appears live in the app and can be undone with the history tool. \
        Call get_project before editing so you know the current state, use analyze_mix to check levels since you can't hear, \
        and keep replies short. Save projects and exports under \(workspace.path) unless the user says otherwise.
        """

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
        Task {
            claudePath = await Self.locateClaude()
            guard let path = claudePath else { state = .missing; return }
            launch(path: path, resume: resume)
        }
    }

    func restart(resume: Bool = false) {
        terminal?.processDelegate = nil
        terminal?.terminate()
        terminal = nil
        state = .idle
        start(resume: resume)
    }

    func stop() {
        terminal?.processDelegate = nil
        terminal?.terminate()
    }

    static let openKey = "claudeWindowOpen"
    static let windowID = "claude"
    private var tiled = false

    /// Called by the hosting view so the key monitor can tell this window apart from the studio.
    /// The first time the window appears in a launch, it is tiled beside the studio; after that it
    /// stays wherever the user moves or resizes it.
    func attach(to window: NSWindow?) {
        self.window = window
        guard let window, !tiled else { return }
        tiled = true
        arrange(claude: window)
    }

    /// Splits the screen by the golden ratio: the studio on the left (61.8%), Claude on the right.
    func arrange(claude: NSWindow? = nil) {
        guard let claude = claude ?? window,
              let studio = NSApp.windows.first(where: { $0 !== claude && $0.isVisible && $0.canBecomeMain && $0.contentView != nil }),
              let screen = studio.screen ?? claude.screen ?? NSScreen.main else { return }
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

        var args = ["--mcp-config", mcpConfigFile().path,
                    "--allowedTools", "mcp__phase",
                    "--append-system-prompt", Self.systemPrompt]
        if resume { args.append("--continue") }

        // A login shell gives the CLI the user's PATH (Homebrew, ~/.local/bin, nvm…); "$@" passes
        // the arguments through without any shell quoting.
        var env = Terminal.getEnvironmentVariables(termName: "xterm-256color", trueColor: true)
        for key in ["HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "SSH_AUTH_SOCK"] {
            if let v = ProcessInfo.processInfo.environment[key] { env.append("\(key)=\(v)") }
        }
        env.append("PHASE_MCP_URL=\(endpoint)")
        view.startProcess(executable: "/bin/zsh",
                          args: ["-l", "-c", "exec \"$0\" \"$@\"", path] + args,
                          environment: env,
                          execName: "-zsh",
                          currentDirectory: Self.workspace.path)
        terminal = view
        state = .running
    }

    /// Writes the MCP config that points the CLI at this app, so it works without `claude mcp add`.
    private func mcpConfigFile() -> URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Phase", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("claude-mcp.json")
        let config: [String: Any] = ["mcpServers": ["phase": ["type": "http", "url": endpoint]]]
        if let data = try? JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
            try? data.write(to: url)
        }
        return url
    }

    /// Finds `claude` on the user's login-shell PATH.
    nonisolated static func locateClaude() async -> String? {
        await withCheckedContinuation { cont in
            DispatchQueue.global().async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/bin/zsh")
                p.arguments = ["-l", "-c", "command -v claude"]
                let out = Pipe()
                p.standardOutput = out
                p.standardError = FileHandle.nullDevice
                do { try p.run() } catch { cont.resume(returning: nil); return }
                p.waitUntilExit()
                let s = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let path = s.split(separator: "\n").last.map(String.init) ?? ""
                cont.resume(returning: p.terminationStatus == 0 && path.hasPrefix("/") ? path : nil)
            }
        }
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
