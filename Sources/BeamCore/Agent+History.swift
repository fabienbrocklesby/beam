import BeamProtocol
import Foundation

// The conversations an agent's CLI keeps on disk, for the agents Beam can
// list and resume them for.
extension Agent {
    /// Whether Beam lists the agent's past conversations: it reads the
    /// histories of Claude Code, Codex and Antigravity, and no other.
    public var listsConversations: Bool {
        switch self {
        case .claude, .codex, .antigravity: true
        case .gemini, .kimi: false
        }
    }

    /// The agent's conversations that ran in `folder` or in a folder inside
    /// it, newest first, from the history of the user whose home folder is
    /// `home`. Reads files, so callers keep it off the main thread.
    public func conversations(in folder: String, home: String) -> [Conversation] {
        switch self {
        case .claude: ClaudeHistory(home: home).conversations(in: folder)
        case .codex: CodexHistory(home: home).conversations(in: folder)
        case .antigravity: AntigravityHistory(home: home).conversations(in: folder)
        case .gemini, .kimi: []
        }
    }
}
