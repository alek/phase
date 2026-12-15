import Foundation
import SwiftUI

/// The coding agent the agent window runs: Claude Code (the default) or OpenCode, which works with
/// many model providers. Both reach the studio through the same MCP server.
enum AgentBackend: String, CaseIterable, Identifiable {
    case claude
    case opencode

    /// UserDefaults key for the chosen agent.
    static let key = "agentBackend"

    static var current: AgentBackend {
        UserDefaults.standard.string(forKey: key).flatMap(AgentBackend.init(rawValue:)) ?? .claude
    }

    var id: String { rawValue }

    /// Product name, for headings and menus.
    var name: String {
        switch self {
        case .claude: return "Claude Code"
        case .opencode: return "OpenCode"
        }
    }

    /// Short name, for window titles and buttons ("Open Claude").
    var shortName: String {
        switch self {
        case .claude: return "Claude"
        case .opencode: return "OpenCode"
        }
    }

    /// The program's name on PATH.
    var command: String { rawValue }

    /// UserDefaults key for a binary the user picked by hand when the search finds none.
    var chosenPathKey: String { "\(rawValue)Path" }

    var install: String {
        switch self {
        case .claude: return "curl -fsSL https://claude.ai/install.sh | bash"
        case .opencode: return "curl -fsSL https://opencode.ai/install | bash"
        }
    }

    /// The usual install places, checked after the user's shell.
    func candidates(home: String) -> [String] {
        switch self {
        case .claude:
            return ["\(home)/.claude/local/claude", "\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude",
                    "\(home)/.npm-global/bin/claude", "\(home)/.bun/bin/claude", "\(home)/.volta/bin/claude", "\(home)/Library/pnpm/claude"]
        case .opencode:
            return ["\(home)/.opencode/bin/opencode", "/opt/homebrew/bin/opencode", "/usr/local/bin/opencode", "\(home)/.local/bin/opencode",
                    "\(home)/.npm-global/bin/opencode", "\(home)/.bun/bin/opencode", "\(home)/.volta/bin/opencode", "\(home)/Library/pnpm/opencode"]
        }
    }
}

/// A menu title naming the chosen agent ("Claude", "Arrange Studio and OpenCode").
struct AgentTitle: View {
    var prefix = ""
    @AppStorage(AgentBackend.key) private var agent = AgentBackend.claude
    var body: some View { Text(prefix + agent.shortName) }
}
