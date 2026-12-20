import BeamProtocol
import Foundation

/// The limits Beam holds an agent to when it asks another, read from the
/// rules file's frontmatter. The rest of the file is for the agents, which
/// route by it; Beam never reads it.
public struct AgentRules: Equatable, Sendable {
    /// When Beam asks the user before it opens a delegate.
    public enum Confirm: String, Sendable {
        /// Before every new delegate.
        case always
        /// Before the first in each workspace.
        case first
        case never
    }

    /// The agents that may be asked.
    public var agents: [Agent]
    /// How deep delegates may go: 2 lets a delegate ask one more.
    public var depth: Int
    /// How many delegates may be open at once, whoever asked.
    public var open: Int
    public var confirm: Confirm

    public init(agents: [Agent], depth: Int, open: Int, confirm: Confirm) {
        self.agents = agents
        self.depth = depth
        self.open = open
        self.confirm = confirm
    }

    /// Beam's own, as the shipped file says them.
    public static let defaults = AgentRules(
        agents: [.claude, .codex, .antigravity], depth: 2, open: 3, confirm: .always)

    /// The rules in `text`, a Markdown file that opens with `---`, a line of
    /// `key: value` each, and `---`. Without that frontmatter, or for a key
    /// missing from it or a value Beam cannot read, the default holds: a
    /// typo never lifts a limit.
    public init(parsing text: String) {
        self = .defaults
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        guard lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") else { return }
        for line in lines[1..<end] {
            let setting = line.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0]
            let parts = setting.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { continue }
            let value = parts[1].trimmingCharacters(in: .whitespaces)
            switch parts[0].trimmingCharacters(in: .whitespaces).lowercased() {
            case "agents": agents = value.split(separator: ",").compactMap { Self.agent(named: $0) }
            case "depth": depth = Self.count(value) ?? depth
            case "open": open = Self.count(value) ?? open
            case "confirm": confirm = Confirm(rawValue: value.lowercased()) ?? confirm
            default: continue
            }
        }
    }

    /// An agent as the rules name it, or as it is typed.
    private static func agent(named name: Substring) -> Agent? {
        let name = name.trimmingCharacters(in: .whitespaces).lowercased()
        return Agent.allCases.first { $0.rawValue == name || $0.command == name }
    }

    private static func count(_ value: String) -> Int? {
        Int(value).flatMap { $0 >= 0 ? $0 : nil }
    }
}
