import BeamCore
import Foundation
import Testing

struct AgentHooksTests {
    let hooks = AgentHooks(
        helper: "/Applications/Beam.app/Contents/Helpers/beam",
        antigravity: "/Applications/Beam.app/Contents/Resources/antigravity/hooks")

    /// The folder in the repository that bundle.sh copies into Beam.app.
    private static let antigravityFolder = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Resources/antigravity/hooks")

    @Test func panesLearnTheHelperAndHowEachAgentLoadsItsHooks() {
        let environment = hooks.environment
        #expect(environment["BEAM_CLI"] == "/Applications/Beam.app/Contents/Helpers/beam")
        #expect(environment["BEAM_CLAUDE_SETTINGS"] == AgentHooks.claudeSettings)
        #expect(environment["BEAM_CODEX_HOOKS"] == AgentHooks.codexConfig)
        #expect(environment["BEAM_AGY_DIR"] == "/Applications/Beam.app/Contents/Resources/antigravity/hooks")
        #expect(environment["BEAM_AGY_SETTINGS"] == AgentHooks.antigravitySettings)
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
