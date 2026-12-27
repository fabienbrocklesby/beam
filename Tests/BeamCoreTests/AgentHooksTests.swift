import BeamCore
import Foundation
import Testing

struct AgentHooksTests {
    let hooks = AgentHooks(
        helper: "/Applications/Beam.app/Contents/Helpers/beam",
        antigravity: "/Applications/Beam.app/Contents/Resources/antigravity", delegates: false)
    /// With Let Agents Ask Each Other on.
    let delegating = AgentHooks(
        helper: "/Applications/Beam.app/Contents/Helpers/beam",
        antigravity: "/Applications/Beam.app/Contents/Resources/antigravity", delegates: true)

    /// The folders in the repository that bundle.sh copies into Beam.app.
    private static let antigravity = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Resources/antigravity")
    private static let antigravityFolder = antigravity.appending(path: "hooks")
    private static let antigravityMCPFolder = antigravity.appending(path: "mcp")

    @Test func panesLearnTheHelperAndHowEachAgentLoadsItsHooks() {
        let environment = hooks.environment
        #expect(environment["BEAM_CLI"] == "/Applications/Beam.app/Contents/Helpers/beam")
        #expect(environment["BEAM_CLAUDE_SETTINGS"] == AgentHooks.claudeSettings)
        #expect(environment["BEAM_CODEX_HOOKS"] == AgentHooks.codexConfig)
        #expect(environment["BEAM_AGY_DIR"] == "/Applications/Beam.app/Contents/Resources/antigravity/hooks")
        #expect(environment["BEAM_AGY_SETTINGS"] == AgentHooks.antigravitySettings)
        #expect(environment["BEAM_CLAUDE_MCP"] == nil)
        #expect(environment["BEAM_CODEX_MCP"] == nil)
    }

    // Off, nothing starts Beam's MCP server; on, every agent gets it per
    // launch, beside the user's own servers.
    @Test func withAgentsAskingEachOtherPanesLearnHowEachLoadsBeamsServer() throws {
        let environment = delegating.environment
        #expect(environment["BEAM_CLAUDE_SETTINGS"] == AgentHooks.claudeSettings)
        #expect(environment["BEAM_CODEX_HOOKS"] == AgentHooks.codexConfig)
        let claude = try JSONDecoder().decode(
            JSONValue.self, from: Data(try #require(environment["BEAM_CLAUDE_MCP"]).utf8))
        #expect(
            claude == [
                "mcpServers": ["beam": ["command": "/Applications/Beam.app/Contents/Helpers/beam", "args": ["mcp"]]]
            ])
        #expect(
            environment["BEAM_CODEX_MCP"]
                == #"mcp_servers.beam={command="/Applications/Beam.app/Contents/Helpers/beam",args=["mcp"],env_vars=["BEAM_PANE_ID","BEAM_SOCKET"],tool_timeout_sec=3600}"#
        )
        #expect(environment["BEAM_AGY_DIR"] == "/Applications/Beam.app/Contents/Resources/antigravity/mcp")
    }

    // The helper's path is written into JSON and TOML, which quote alike.
    @Test func aHelperPathOfAnyCharactersIsQuoted() throws {
        let helper = "/Users/me/My \"Apps\"\\\u{7}/Beam.app/Contents/Helpers/beam"
        let environment = AgentHooks(helper: helper, antigravity: "/a", delegates: true).environment
        let claude = try JSONDecoder().decode(
            JSONValue.self, from: Data(try #require(environment["BEAM_CLAUDE_MCP"]).utf8))
        #expect(claude == ["mcpServers": ["beam": ["command": .string(helper), "args": ["mcp"]]]])
        #expect(
            environment["BEAM_CODEX_MCP"]?.hasPrefix(
                #"mcp_servers.beam={command="/Users/me/My \"Apps\"\\\u0007/Beam.app/"#)
                == true)
    }

    @Test func agentsThatTakeHooksGetThemRightAfterTheirProgramName() {
        #expect(hooks.typed("claude") == #"claude --settings "$BEAM_CLAUDE_SETTINGS""#)
        #expect(hooks.typed("claude --resume abc") == #"claude --settings "$BEAM_CLAUDE_SETTINGS" --resume abc"#)
        #expect(hooks.typed("codex") == #"codex -c "$BEAM_CODEX_HOOKS""#)
        #expect(hooks.typed("codex resume --last") == #"codex -c "$BEAM_CODEX_HOOKS" resume --last"#)
        let agy = #"agy --add-dir "$BEAM_AGY_DIR" --settings "$BEAM_AGY_SETTINGS""#
        #expect(hooks.typed("agy") == agy)
        #expect(hooks.typed("agy --continue") == agy + " --continue")
        #expect(hooks.typed(#"agy --effort low -i "$BEAM_PROMPT""#) == agy + #" --effort low -i "$BEAM_PROMPT""#)
    }

    // Claude's --mcp-config takes every word up to the next option, so
    // --settings follows it. Codex's hooks keep their own -c, and their
    // trust. agy's folder carries the server.
    @Test func withAgentsAskingEachOtherBeamsServerGoesInBesideTheHooks() {
        #expect(
            delegating.typed("claude --resume abc")
                == #"claude --mcp-config "$BEAM_CLAUDE_MCP" --settings "$BEAM_CLAUDE_SETTINGS" --resume abc"#)
        #expect(delegating.typed("codex") == #"codex -c "$BEAM_CODEX_HOOKS" -c "$BEAM_CODEX_MCP""#)
        #expect(delegating.typed("agy") == hooks.typed("agy"))
        #expect(delegating.typed("npm run dev") == "npm run dev")
    }

    @Test func otherCommandsAreTypedAsTheyAre() {
        #expect(hooks.typed("gemini --resume") == "gemini --resume")
        #expect(hooks.typed("kimi") == "kimi")
        #expect(hooks.typed("agyx") == "agyx")
        #expect(hooks.typed("npm run dev") == "npm run dev")
        #expect(hooks.typed("claudette") == "claudette")
    }

    /// Every hook runs the helper through the variable, so the definition is
    /// the same wherever Beam.app lives: Codex asks the user to trust a hook
    /// once per definition.
    @Test func claudeSettingsRunTheHelperOnEveryEventBeamReads() throws {
        let settings = try JSONDecoder().decode(ClaudeSettings.self, from: Data(AgentHooks.claudeSettings.utf8))
        #expect(
            settings.hooks.keys.sorted() == [
                "Notification", "PermissionRequest", "PostToolUse", "PostToolUseFailure", "SessionEnd",
                "SessionStart", "Stop", "StopFailure", "UserPromptSubmit",
            ])
        for groups in settings.hooks.values {
            #expect(groups.count == 1)
            #expect(groups.first?.hooks == [.init(type: "command", command: #""$BEAM_CLI" hook claude"#)])
        }
    }

    @Test func codexConfigIsOneHooksTableForItsConfigFlag() {
        let group = #"[{hooks=[{type="command",command="\"$BEAM_CLI\" hook codex"}]}]"#
        let events = ["PermissionRequest", "PostToolUse", "SessionEnd", "SessionStart", "Stop", "UserPromptSubmit"]
        #expect(AgentHooks.codexConfig == "hooks={" + events.map { "\($0)=\(group)" }.joined(separator: ",") + "}")
    }

    // Antigravity refuses hooks in --settings; its title command is the one
    // per session setting that reports, while a permission prompt waits.
    @Test func antigravitySettingsRunTheHelperAsTheTitleCommand() throws {
        let settings = try JSONDecoder().decode(
            [String: [String: String]].self, from: Data(AgentHooks.antigravitySettings.utf8))
        #expect(settings == ["title": ["command": #""$BEAM_CLI" hook antigravity"#]])
    }

    // agy matches a folder by the path its shell has for it, which may go
    // through a link or not. A parent does not count.
    @Test func antigravitySettingsForADelegateTrustItsFolderByEitherPath() throws {
        let made = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let folder = made.appending(path: #"a "quoted" folder"#)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: made) }
        let link = made.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        let real = try #require(try folder.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath)

        for (path, trusted) in [(real, [real]), (link.path, [link.path, real])] {
            let settings = try JSONDecoder().decode(
                JSONValue.self, from: Data(AgentHooks.antigravitySettings(trusting: path).utf8))
            let expected: JSONValue = [
                "title": ["command": #""$BEAM_CLI" hook antigravity"#],
                "trustedWorkspaces": .array(trusted.map(JSONValue.string)),
            ]
            #expect(settings == expected)
        }
    }

    /// agy loads the hooks in the `.agents` folder of each folder added with
    /// `--add-dir`, for that session alone: exactly the events `AgentHook`
    /// reads from it, tool events under a matcher.
    @Test func theBundledAntigravityHooksRunTheHelperOnEveryEventBeamReads() throws {
        let data = try Data(contentsOf: Self.antigravityFolder.appending(path: ".agents/hooks.json"))
        let handler: JSONValue = ["type": "command", "command": #""$BEAM_CLI" hook antigravity"#]
        let expected: JSONValue = [
            "beam": [
                "SessionStart": [handler],
                "PreInvocation": [handler],
                "PostToolUse": [["matcher": "*", "hooks": [handler]]],
                "Stop": [handler],
            ]
        ]
        #expect(try JSONDecoder().decode(JSONValue.self, from: data) == expected)
    }

    /// The folder agy gets with Let Agents Ask Each Other on: the same hooks,
    /// Beam's server, and its instructions as a rule, since agy drops an MCP
    /// server's `instructions`. agy runs a server's command without a shell.
    @MainActor
    @Test func theAntigravityMCPFolderAddsBeamsServerAndItsInstructions() throws {
        let agents = Self.antigravityMCPFolder.appending(path: ".agents")
        #expect(
            try Data(contentsOf: agents.appending(path: "hooks.json"))
                == Data(contentsOf: Self.antigravityFolder.appending(path: ".agents/hooks.json")))
        let servers = try JSONDecoder().decode(
            JSONValue.self, from: Data(contentsOf: agents.appending(path: "mcp_config.json")))
        #expect(servers == ["mcpServers": ["beam": ["command": "/bin/sh", "args": ["-c", #"exec "$BEAM_CLI" mcp"#]]]])
        let rules = try String(contentsOf: agents.appending(path: "rules/AGENTS.md"), encoding: .utf8)
        #expect(rules.contains(DelegateTools.instructions))
    }

    // An MCP server or rules there would reach every agy Beam starts, with
    // the agents feature on or off.
    @Test func theAntigravityFolderHoldsOnlyTheHooks() throws {
        let files = try #require(
            FileManager.default.enumerator(at: Self.antigravityFolder, includingPropertiesForKeys: [.isRegularFileKey]))
        let paths = files.compactMap { $0 as? URL }
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .map { $0.path.replacing(Self.antigravityFolder.path + "/", with: "") }
        #expect(paths == [".agents/hooks.json"])
    }

    private struct ClaudeSettings: Decodable {
        struct Group: Decodable {
            let hooks: [Handler]
        }
        struct Handler: Decodable, Equatable {
            let type: String
            let command: String
        }
        let hooks: [String: [Group]]
    }
}
