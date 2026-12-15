import AppKit
import PhaseCore
import SwiftUI

struct AgentPanel: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openClaude) private var openClaude
    @AppStorage(AgentBackend.key) private var agent = AgentBackend.claude

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    status
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .center, spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(agent.shortName), built in").font(Theme.title(12)).foregroundStyle(Theme.ink)
                                Text("Opens \(agent.name) in its own window, already connected to this studio.")
                                    .font(Theme.label(11)).foregroundStyle(Theme.ink2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer()
                            Button { openClaude() } label: {
                                Text("Open \(agent.shortName)  ⌘K")
                                    .font(Theme.title(12)).foregroundStyle(Theme.onInk)
                                    .padding(.horizontal, 14).frame(height: 30)
                                    .background(Capsule().fill(Theme.ink))
                            }
                            .buttonStyle(.plain)
                        }
                        HStack(spacing: 10) {
                            Picker("Agent", selection: Binding(get: { agent }, set: { model.claude.use($0) })) {
                                ForEach(AgentBackend.allCases) { Text($0.name).tag($0) }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .fixedSize()
                            Text(agent == .opencode ? "Any model provider; set one up with opencode auth login." : "Anthropic's agent.")
                                .font(Theme.label(11)).foregroundStyle(Theme.ink3)
                        }
                    }
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.surface))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.line, lineWidth: 1))
                    setupBlock(
                        title: "Claude Code in your own terminal",
                        detail: "Run once, then start a new session.",
                        code: "claude mcp add --transport http --scope user phase \(model.endpoint)")
                    setupBlock(
                        title: "OpenCode in your own terminal",
                        detail: "Add to opencode.json (project) or ~/.config/opencode/opencode.json.",
                        code: """
                        {
                          "mcp": {
                            "phase": { "type": "remote", "url": "\(model.endpoint)", "enabled": true }
                          }
                        }
                        """)
                    setupBlock(
                        title: "Claude Desktop and stdio clients",
                        detail: "Add to the client's MCP config. The bridge opens Phase if it isn't running.",
                        code: """
                        {
                          "mcpServers": {
                            "phase": { "command": "\(model.bridgePath)" }
                          }
                        }
                        """)
                    setupBlock(title: "Any Streamable HTTP client", detail: "Localhost only.", code: model.endpoint)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Try asking").font(Theme.title(12)).foregroundStyle(Theme.ink)
                        Text("“Make a moody 90 bpm lo-fi loop with a Rhodes, a soft kick and a sub bass, then check the mix.”")
                            .font(Theme.label(12)).foregroundStyle(Theme.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(18)
            }
            .frame(width: 480)
            Hairline(vertical: true)
            ActivityLog()
        }
        .background(Theme.body)
    }

    private var status: some View {
        HStack(alignment: .top, spacing: 10) {
            switch model.serverState {
            case .starting:
                Circle().fill(Theme.grey).frame(width: 8, height: 8).padding(.top, 6)
                Text("Starting the MCP server").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.ink)
            case .listening(let p):
                Circle().fill(Theme.green).frame(width: 8, height: 8).padding(.top, 6)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Ready for agents").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.ink)
                    Text("Port \(String(p)), \(model.dispatcher.toolsCount) tools").font(Theme.label(12)).foregroundStyle(Theme.ink2)
                }
            case .failed(let msg):
                Circle().fill(Theme.red).frame(width: 8, height: 8).padding(.top, 6)
                VStack(alignment: .leading, spacing: 2) {
                    Text("The MCP server couldn't start").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.ink)
                    Text("\(msg). Another app may be using port \(String(model.server.port)); set PHASE_MCP_PORT to use a different one.")
                        .font(Theme.label(12)).foregroundStyle(Theme.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func setupBlock(title: String, detail: String, code: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Theme.title(12)).foregroundStyle(Theme.ink)
                Text(detail).font(Theme.label(11)).foregroundStyle(Theme.ink2)
            }
            HStack(alignment: .top, spacing: 10) {
                Text(code)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Theme.ink)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                CopyButton(text: code)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.line, lineWidth: 1))
        }
    }
}

struct CopyButton: View {
    let text: String
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
            Task { try? await Task.sleep(nanoseconds: 1_500_000_000); copied = false }
        } label: {
            Text(copied ? "Copied" : "Copy")
                .font(Theme.label(11))
                .foregroundStyle(copied ? .white : Theme.ink)
                .padding(.horizontal, 10).frame(height: 22)
                .background(Capsule().fill(copied ? Theme.green : Theme.inset))
        }
        .buttonStyle(.plain)
    }
}

struct ActivityLog: View {
    @EnvironmentObject var studio: Studio
    @EnvironmentObject var model: AppModel

    private static let time: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Activity").font(Theme.title(13)).foregroundStyle(Theme.ink)
                if let c = model.dispatcher.clientName {
                    Text(c).font(Theme.label(11)).foregroundStyle(Theme.ink3)
                }
                Spacer()
                Text("\(studio.activity.count) calls").font(Theme.value(11)).foregroundStyle(Theme.ink3)
            }
            .padding(.horizontal, 18).frame(height: 46)
            HStack(spacing: 0) {
                Text("N°").frame(width: 44, alignment: .leading)
                Text("time").frame(width: 70, alignment: .leading)
                Text("tool").frame(width: 140, alignment: .leading)
                Text("detail")
                Spacer()
            }
            .font(Theme.label(10)).foregroundStyle(Theme.ink3)
            .padding(.horizontal, 18).frame(height: 24)
            .overlay(alignment: .bottom) { Hairline() }
            if studio.activity.isEmpty {
                Text("Tool calls from connected agents appear here as they happen.")
                    .font(Theme.label(12)).foregroundStyle(Theme.ink3).padding(18)
                Spacer()
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(studio.activity.enumerated()), id: \.element.id) { i, e in
                                HStack(alignment: .firstTextBaseline, spacing: 0) {
                                    Text(String(format: "%03d", i + 1)).font(Theme.value(11)).foregroundStyle(Theme.ink3).frame(width: 44, alignment: .leading)
                                    Text(Self.time.string(from: e.date)).font(Theme.value(11)).foregroundStyle(Theme.ink2).frame(width: 70, alignment: .leading)
                                    Text(e.tool).font(Theme.title(12)).foregroundStyle(e.ok ? Theme.ink : Theme.red).frame(width: 140, alignment: .leading)
                                    Text(e.detail).font(Theme.label(11)).foregroundStyle(Theme.ink2).lineLimit(2)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 18).padding(.vertical, 9)
                                .overlay(alignment: .bottom) { Hairline() }
                                .id(e.id)
                            }
                        }
                    }
                    .onValueChange(of: studio.activity.count) { _ in
                        if let last = studio.activity.last { withAnimation(.snappy) { proxy.scrollTo(last.id, anchor: .bottom) } }
                    }
                }
            }
        }
    }
}

extension MCPDispatcher {
    var toolsCount: Int { tools.toolNames.count }
}
