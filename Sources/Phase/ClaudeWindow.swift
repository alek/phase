import AppKit
import PhaseCore
import SwiftTerm
import SwiftUI

/// The second window: an embedded Claude Code session that drives the studio over MCP.
struct ClaudeWindow: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var session: ClaudeSession

    var body: some View {
        VStack(spacing: 0) {
            ClaudeHeader()
            Hairline()
            ZStack {
                SwiftUI.Color(hex: 0x141414) // matches the terminal background
                switch session.state {
                case .running:
                    TerminalHost(session: session).padding(.leading, 12).padding(.top, 8)
                case .idle, .locating:
                    ProgressView().controlSize(.small)
                case .missing:
                    MissingClaude()
                case .exited(let code):
                    ExitedSession(code: code)
                }
            }
            Hairline()
            ClaudeActivityStrip()
        }
        .background(WindowReader { session.attach(to: $0) })
        .onAppear {
            session.start()
            session.shown()
            UserDefaults.standard.set(true, forKey: ClaudeSession.openKey)
        }
        .onDisappear {
            // Remember whether to reopen at launch; windows closing during quit don't count.
            if !AppDelegate.isTerminating { UserDefaults.standard.set(false, forKey: ClaudeSession.openKey) }
        }
    }
}

private struct ClaudeHeader: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var session: ClaudeSession

    var body: some View {
        HStack(spacing: 12) {
            Text("claude").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink)
            HStack(spacing: 6) {
                Circle().fill(serverColor).frame(width: 7, height: 7)
                Text(serverText).font(Theme.label(11)).foregroundStyle(Theme.ink2).lineLimit(1)
            }
            .help(serverHelp)
            Spacer(minLength: 8)
            Button("Folder") { NSWorkspace.shared.open(ClaudeSession.workspace) }
                .buttonStyle(HeaderButton())
                .help("Show \(ClaudeSession.workspace.path), where Claude saves projects and exports")
            Button("Resume") { session.restart(resume: true) }
                .buttonStyle(HeaderButton())
                .help("Restart and continue the most recent conversation")
            Button("New") { session.restart() }
                .buttonStyle(HeaderButton())
                .help("Start a fresh Claude session")
        }
        .padding(.leading, 80) // clear the traffic lights in the hidden title bar
        .padding(.trailing, 12)
        .frame(height: 44)
        .background(Theme.body)
    }

    private var serverColor: SwiftUI.Color {
        switch model.serverState {
        case .listening: return Theme.green
        case .starting: return Theme.grey
        case .failed: return Theme.red
        }
    }

    private var serverText: String {
        switch model.serverState {
        case .listening: return "connected"
        case .starting: return "starting"
        case .failed: return "offline"
        }
    }

    private var serverHelp: String {
        switch model.serverState {
        case .listening(let p): return "Connected to the studio's MCP server on port \(String(p))"
        case .starting: return "Starting the studio's MCP server"
        case .failed(let m): return "The studio's MCP server couldn't start: \(m)"
        }
    }
}

private struct HeaderButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.label(11))
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 10).frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(configuration.isPressed ? Theme.line : Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Theme.line, lineWidth: 1))
    }
}

/// The most recent tool call, so the link between the conversation and the studio stays visible.
private struct ClaudeActivityStrip: View {
    @EnvironmentObject var studio: Studio

    var body: some View {
        HStack(spacing: 10) {
            if let e = studio.activity.last {
                let recent = Date().timeIntervalSince(e.date) < 2
                Circle().fill(recent ? Theme.accent : (e.ok ? Theme.ink3 : Theme.red)).frame(width: 6, height: 6)
                Text(e.tool).font(.system(size: 11, weight: .semibold, design: .monospaced)).foregroundStyle(Theme.ink)
                Text(e.detail).font(Theme.label(11)).foregroundStyle(Theme.ink2).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 8)
                Text("\(studio.activity.count) calls").font(Theme.value(11)).foregroundStyle(Theme.ink3)
            } else {
                Text("Studio changes made by Claude show up here and in the studio window.")
                    .font(Theme.label(11)).foregroundStyle(Theme.ink3)
                Spacer()
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 30)
        .background(Theme.body)
    }
}

private struct MissingClaude: View {
    @EnvironmentObject var session: ClaudeSession
    private let install = "curl -fsSL https://claude.ai/install.sh | bash"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Claude Code wasn't found").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.ink)
            Text("Phase runs the claude command-line tool in this window. Install it in Terminal, sign in once by running claude, then try again. If it is installed, choose the claude program; `command -v claude` in Terminal shows where it is.")
                .font(Theme.label(12)).foregroundStyle(Theme.ink2)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Text(install).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.ink).textSelection(.enabled)
                Spacer()
                CopyButton(text: install)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.surface))
            HStack(spacing: 8) {
                Button("Try Again") { session.restart() }.buttonStyle(HeaderButton())
                Button("Choose claude…") { choose() }.buttonStyle(HeaderButton())
                    .help("Already installed? Pick the claude program (Terminal: command -v claude)")
            }
        }
        .frame(maxWidth: 460)
        .padding(24)
    }
}

extension MissingClaude {
    private func choose() {
        let panel = NSOpenPanel()
        panel.message = "Choose the claude program"
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        guard panel.runModal() == .OK, let url = panel.url else { return }
        UserDefaults.standard.set(url.path, forKey: ClaudeSession.chosenPathKey)
        session.restart()
    }
}

private struct ExitedSession: View {
    @EnvironmentObject var session: ClaudeSession
    let code: Int32?

    var body: some View {
        VStack(spacing: 12) {
            Text("Claude session ended").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink)
            if let code, code != 0 {
                Text("Exit code \(code)").font(Theme.value(11)).foregroundStyle(Theme.ink3)
            }
            HStack(spacing: 8) {
                Button("Resume Last") { session.restart(resume: true) }.buttonStyle(HeaderButton())
                Button("New Session") { session.restart() }.buttonStyle(HeaderButton())
            }
        }
    }
}

/// Hosts the session's long-lived terminal view.
private struct TerminalHost: NSViewRepresentable {
    let session: ClaudeSession

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        install(in: container)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        install(in: container)
    }

    private func install(in container: NSView) {
        guard let term = session.terminal, term.superview !== container else { return }
        container.subviews.forEach { $0.removeFromSuperview() }
        term.removeFromSuperview()
        term.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(term)
        NSLayoutConstraint.activate([
            term.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            term.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            term.topAnchor.constraint(equalTo: container.topAnchor),
            term.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        DispatchQueue.main.async { term.window?.makeFirstResponder(term) }
    }
}

/// Reports the NSWindow hosting a SwiftUI view.
struct WindowReader: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { onWindow(v.window) }
        return v
    }

    func updateNSView(_ v: NSView, context: Context) {
        DispatchQueue.main.async { onWindow(v.window) }
    }
}
