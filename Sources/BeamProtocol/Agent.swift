/// A coding agent CLI the launcher can start in a pane.
public enum Agent: String, CaseIterable, Codable, Sendable {
    case claude, codex, gemini, antigravity, kimi

    public var name: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .gemini: "Gemini"
        case .antigravity: "Antigravity"
        case .kimi: "Kimi"
        }
    }
}
