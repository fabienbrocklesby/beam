import BeamProtocol
import Foundation

// What is typed into a shell to start an agent or carry one on, and where a
// shell finds it.
extension Agent {
    /// The program's name on `PATH`, which on its own starts a new session.
    public var command: String {
        switch self {
        case .antigravity: "agy"
        case .claude, .codex, .gemini, .kimi: rawValue
        }
    }

    /// Picks up the agent's most recent session in the current directory.
    public var resumeCommand: String {
        switch self {
        case .claude: "claude --continue"
        case .codex: "codex resume --last"
        case .gemini: "gemini --resume"
        case .antigravity: "agy --continue"
        case .kimi: "kimi --continue"
        }
    }

    /// The agent `command` runs, judged by its first word.
    public init?(command: String) {
        guard let program = command.split(separator: " ", maxSplits: 1).first,
            let agent = Agent.allCases.first(where: { $0.command == program })
        else { return nil }
        self = agent
    }

    /// Picks up exactly `session`, for the agents that take one: Claude and
    /// Codex, whose hooks report it, and Antigravity.
    public func resumeCommand(session: String) -> String? {
        switch self {
        case .claude: "claude --resume \(Shell.escape(session))"
        case .codex: "codex resume \(Shell.escape(session))"
        case .antigravity: "agy --conversation \(Shell.escape(session))"
        case .gemini, .kimi: nil
        }
    }

    /// The efforts the agent can be started at, least first; a model may take
    /// fewer. Empty for the agents that cannot be asked.
    public var efforts: [String] {
        let shared = ["low", "medium", "high", "xhigh"]
        return switch self {
        case .claude: shared + ["max"]
        case .codex: shared + ["max", "ultra"]
        case .antigravity: shared
        case .gemini, .kimi: []
        }
    }

    /// The variable a delegate's session holds its first prompt in.
    public static let promptVariable = "BEAM_PROMPT"

    /// Starts the agent on the prompt in `$BEAM_PROMPT`, staying interactive,
    /// for an agent another agent asked for; nil for the agents that cannot
    /// be asked. `session` is a new conversation's ID, for Claude, the one
    /// agent that takes one; the others report theirs from their first hook.
    /// The prompt comes last, so the hooks can go in after the program's
    /// name.
    public func launchCommand(model: String? = nil, effort: String? = nil, session: String? = nil) -> String? {
        var words = [command]
        switch self {
        case .claude:
            if let session { words += ["--session-id", Shell.escape(session)] }
            if let model { words += ["--model", Shell.escape(model)] }
            if let effort { words += ["--effort", Shell.escape(effort)] }
        case .codex:
            if let model { words += ["-m", Shell.escape(model)] }
            if let effort { words += ["-c", Shell.escape("model_reasoning_effort=" + effort)] }
        case .antigravity:
            if let model { words += ["--model", Shell.escape(model)] }
            if let effort { words += ["--effort", Shell.escape(effort)] }
            words.append("-i")
        case .gemini, .kimi:
            return nil
        }
        return (words + [#""$\#(Self.promptVariable)""#]).joined(separator: " ")
    }

    /// What a pane that was running `command` when Beam quit runs when it
    /// starts again: an agent's resume form, so its conversation carries on,
    /// or any other command as it was. `session` is the one the agent last
    /// reported, which beats the folder's most recent when there are two.
    public static func resuming(_ command: String, session: String? = nil) -> String {
        guard let agent = Agent(command: command) else { return command }
        return session.flatMap(agent.resumeCommand(session:)) ?? agent.resumeCommand
    }

    /// Where a shell with `path` as its `PATH` finds the agent, or nil if it
    /// would not. Relative entries are skipped: a pane's shell resolves them
    /// against its own directory, which Beam cannot know in advance.
    public func location(onPath path: String, isExecutable: (String) -> Bool) -> String? {
        path.split(separator: ":")
            .lazy
            .filter { $0.hasPrefix("/") }
            .map { (String($0) as NSString).appendingPathComponent(self.command) }
            .first(where: isExecutable)
    }
}
