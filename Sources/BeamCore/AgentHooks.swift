import BeamProtocol
import Foundation

/// How the agents in a pane report their state: each agent CLI is given
/// hooks that run the `beam` helper, which passes the hook's payload on to
/// beamd, at the pane's `BEAM_SOCKET`, with the pane it came from.
///
/// The hooks ride in on the agent's own command line, so the user's settings
/// files are never edited: Antigravity's in a folder of Beam.app's that the
/// command line adds. Beam types that command line into the user's shell
/// with the definitions left in variables, which keeps what the user sees and
/// what their history keeps short. An agent the user types gets the same
/// arguments from the bundled zsh integration
/// (`Resources/shell-integration/zsh`), which a test holds to `typed`.
///
/// With Let Agents Ask Each Other on, Beam's MCP server (`beam mcp`) goes in
/// beside the hooks the same way, and beside the user's own servers.
public struct AgentHooks: Equatable, Sendable {
    /// The `beam` helper inside Beam.app.
    public let helper: String
    /// The folder inside Beam.app holding the two agy is given with
    /// `--add-dir`, whose `.agents` it loads for that session alone:
    /// `hooks`, and `mcp`, which adds Beam's server.
    public let antigravity: String
    /// Whether agents may ask each other, through Beam's MCP server.
    public var delegates: Bool

    public init(helper: String, antigravity: String, delegates: Bool) {
        self.helper = helper
        self.antigravity = antigravity
        self.delegates = delegates
    }

    /// Variables for a pane's environment: the helper, each agent's hook
    /// definitions and, for agents that may ask each other, how each loads
    /// Beam's server.
    public var environment: [String: String] {
        var environment = [
            "BEAM_CLI": helper,
            "BEAM_CLAUDE_SETTINGS": Self.claudeSettings,
            "BEAM_CODEX_HOOKS": Self.codexConfig,
            "BEAM_AGY_DIR": (antigravity as NSString).appendingPathComponent(delegates ? "mcp" : "hooks"),
            "BEAM_AGY_SETTINGS": Self.antigravitySettings,
        ]
        if delegates {
            // The helper's path is written in: an MCP server has no trust to
            // keep, and Codex passes its servers no BEAM_CLI.
            let command = Self.quoted(helper)
            environment["BEAM_CLAUDE_MCP"] = #"{"mcpServers":{"beam":{"command":\#(command),"args":["mcp"]}}}"#
            environment["BEAM_CODEX_MCP"] =
                #"mcp_servers.beam={command=\#(command),args=["mcp"],env_vars=["BEAM_PANE_ID","BEAM_SOCKET"],tool_timeout_sec=3600}"#
        }
        return environment
    }

    /// `command` as Beam types it: an agent that takes hooks gets the
    /// arguments that load them right after its program name, where every
    /// form of its command accepts them.
    public func typed(_ command: String) -> String {
        let arguments: String
        switch Agent(command: command) {
        case .claude:
            // --mcp-config takes every word up to the next option, which a
            // prompt would join as a file: --settings closes the list.
            arguments =
                (delegates ? #"--mcp-config "$BEAM_CLAUDE_MCP" "# : "") + #"--settings "$BEAM_CLAUDE_SETTINGS""#
        case .codex:
            // Its own -c, so the hooks' definition, and its trust, stand.
            arguments = #"-c "$BEAM_CODEX_HOOKS""# + (delegates ? #" -c "$BEAM_CODEX_MCP""# : "")
        case .antigravity: arguments = #"--add-dir "$BEAM_AGY_DIR" --settings "$BEAM_AGY_SETTINGS""#
        case .gemini, .kimi, nil: return command
        }
        let words = command.split(separator: " ", maxSplits: 1)
        return ([words[0], Substring(arguments)] + words.dropFirst()).joined(separator: " ")
    }

    /// Every hook runs the helper through `$BEAM_CLI`, so a definition is the
    /// same wherever Beam.app lives. Codex asks the user to trust each hook
    /// definition once, and would ask again if it changed.
    private static func handler(_ agent: Agent) -> String { #""$BEAM_CLI" hook \#(agent.rawValue)"# }

    /// For `claude --settings`, which adds these hooks to the user's own.
    /// Matched to `AgentHook`: every event it reads from Claude Code.
    public static let claudeSettings: String = {
        let events = [
            "SessionStart", "UserPromptSubmit", "PermissionRequest", "PostToolUse", "PostToolUseFailure",
            "Notification", "Stop", "StopFailure", "SessionEnd",
        ]
        let command = handler(.claude).replacing("\"", with: #"\""#)
        let group = #"[{"hooks":[{"type":"command","command":"\#(command)"}]}]"#
        return #"{"hooks":{"# + events.map { #""\#($0)":\#(group)"# }.joined(separator: ",") + "}}"
    }()

    /// For `codex -c`, which reads the value as TOML. Codex keeps the user's
    /// own hooks, and their trust, beside a `hooks` table set this way.
    /// Matched to `AgentHook`: every event it reads from Codex.
    public static let codexConfig: String = {
        let events = ["PermissionRequest", "PostToolUse", "SessionEnd", "SessionStart", "Stop", "UserPromptSubmit"]
        let command = handler(.codex).replacing("\"", with: #"\""#)
        let group = #"[{hooks=[{type="command",command="\#(command)"}]}]"#
        return "hooks={" + events.map { "\($0)=\(group)" }.joined(separator: ",") + "}"
    }()

    /// `text` as a quoted string in JSON or TOML, which escape alike: a
    /// quote, a backslash and the control characters.
    private static func quoted(_ text: String) -> String {
        var quoted = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"", "\\": quoted += "\\" + String(scalar)
            case "\u{0}"..<" ", "\u{7F}": quoted += "\\u" + String(format: "%04X", scalar.value)
            default: quoted.unicodeScalars.append(scalar)
            }
        }
        return quoted + "\""
    }

    /// For `agy --settings`, which refuses hooks: its title command, run
    /// whenever the session's state changes, is the only sign a permission
    /// prompt waits or that Esc ended a turn. The helper prints the title.
    /// Matched to `AgentHook`'s title reading.
    public static let antigravitySettings = "{\(antigravityTitle)}"

    /// The same for a delegate, which also trusts `folder`, where its caller
    /// already works, so agy does not stop to ask. For its session alone: agy
    /// saves nothing it is given this way, and takes this list in place of
    /// the user's. It matches a folder by the exact path its shell has for
    /// it, which may go through a link, so both forms are given.
    public static func antigravitySettings(trusting folder: String) -> String {
        let resolved = realpath(folder, nil)
        defer { free(resolved) }
        let real = resolved.map { String(cString: $0) } ?? folder
        let paths = (real == folder ? [folder] : [folder, real]).map(quoted).joined(separator: ",")
        return #"{\#(antigravityTitle),"trustedWorkspaces":[\#(paths)]}"#
    }

    private static let antigravityTitle = #""title":{"command":\#(quoted(handler(.antigravity)))}"#
}
