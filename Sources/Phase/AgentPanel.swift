import AppKit
import PhaseCore
import SwiftUI

struct AgentPanel: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var studio: Studio

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    status
                    setupBlock(
                        title: "Claude Code",
                        detail: "Run once in a terminal:",
                        code: "claude mcp add --transport http phase \(model.endpoint)")
                    setupBlock(
                        title: "Claude Desktop and other stdio clients",
                        detail: "Add to the client's MCP config. The bridge launches Phase if it isn't running.",
                        code: """
                        {
                          "mcpServers": {
                            "phase": { "command": "\(model.bridgePath)" }
                          }
                        }
                        """)
                    setupBlock(title: "Any Streamable HTTP client", detail: "Endpoint (localhost only):", code: model.endpoint)
                    Text("Try asking: “Make a moody 90 bpm lo-fi loop with a Rhodes, a soft kick and a sub bass, then check the mix.”")
                        .font(.system(size: 12)).foregroundStyle(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
            }
            .frame(width: 460)
            Rectangle().fill(Theme.line).frame(width: 1)
            ActivityLog()
        }
        .background(Theme.well)
    }

    private var status: some View {
        HStack(spacing: 8) {
            switch model.serverState {
            case .starting:
                Circle().fill(Theme.dim).frame(width: 8, height: 8)
                Text("Starting the MCP server…").font(Theme.heading(14)).foregroundStyle(Theme.text)
            case .listening(let p):
                Circle().fill(Theme.ok).frame(width: 8, height: 8)
                Text("Listening on port \(String(p)) — \(model.dispatcher.toolsCount) tools available")
                    .font(Theme.heading(14)).foregroundStyle(Theme.text)
            case .failed(let msg):
                Circle().fill(Theme.danger).frame(width: 8, height: 8)
                VStack(alignment: .leading) {
                    Text("The MCP server couldn't start").font(Theme.heading(14)).foregroundStyle(Theme.text)
                    Text("\(msg). Another app may be using port \(model.server.port); set PHASE_MCP_PORT to use a different one.")
                        .font(.system(size: 11)).foregroundStyle(Theme.dim)
                }
            }
        }
    }

    private func setupBlock(title: String, detail: String, code: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(Theme.heading(13)).foregroundStyle(Theme.text)
            Text(detail).font(.system(size: 11)).foregroundStyle(Theme.dim)
            HStack(alignment: .top) {
                Text(code)
                    .font(Theme.readout(11))
                    .foregroundStyle(Theme.phosphor)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.borderless)
                    .help("Copy")
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 5).fill(Theme.panel))
        }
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
            HStack {
                Text("Agent activity").font(Theme.heading(13)).foregroundStyle(Theme.text)
                if let c = model.dispatcher.clientName {
                    Text(c).font(Theme.legend(11)).foregroundStyle(Theme.dim)
                }
                Spacer()
            }
            .padding(.horizontal, 12).frame(height: 32)
            Rectangle().fill(Theme.line).frame(height: 0.5)
            if studio.activity.isEmpty {
                Text("Tool calls from connected agents will appear here.")
                    .font(.system(size: 12)).foregroundStyle(Theme.faint).padding(14)
                Spacer()
            } else {
                ScrollViewReader { proxy in
                    List(studio.activity) { e in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(Self.time.string(from: e.date)).font(Theme.readout(10)).foregroundStyle(Theme.faint)
                            Text(e.tool).font(Theme.heading(12)).foregroundStyle(e.ok ? Theme.phosphor : Theme.danger)
                                .frame(width: 130, alignment: .leading)
                            Text(e.detail).font(.system(size: 11)).foregroundStyle(Theme.dim).lineLimit(2)
                        }
                        .id(e.id)
                        .listRowBackground(Color.clear)
                    }
                    .scrollContentBackground(.hidden)
                    .onChange(of: studio.activity.count) { _, _ in
                        if let last = studio.activity.last { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                }
            }
        }
    }
}

extension MCPDispatcher {
    var toolsCount: Int { tools.toolNames.count }
}
