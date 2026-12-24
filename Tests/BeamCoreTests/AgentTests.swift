import BeamCore
import BeamProtocol
import Testing

struct AgentTests {
    @Test func eachAgentStartsANewSessionWithItsOwnProgram() {
        #expect(Agent.allCases.map(\.command) == ["claude", "codex", "gemini", "agy", "kimi"])
    }

    @Test func resumingAnAgentPicksUpItsLastSessionInTheFolder() {
        #expect(Agent.resuming("claude") == "claude --continue")
        #expect(Agent.resuming("codex") == "codex resume --last")
        #expect(Agent.resuming("gemini") == "gemini --resume")
        #expect(Agent.resuming("agy") == "agy --continue")
        #expect(Agent.resuming("kimi") == "kimi --continue")
    }

    @Test func resumingTwiceIsTheSameAsOnce() {
        for agent in Agent.allCases {
            #expect(Agent.resuming(Agent.resuming(agent.command)) == agent.resumeCommand)
        }
    }

    @Test func anAgentThatReportedItsSessionResumesExactlyThatOne() {
        #expect(Agent.resuming("claude", session: "00893aaf-19fa") == "claude --resume 00893aaf-19fa")
        #expect(Agent.resuming("claude --resume old", session: "new") == "claude --resume new")
        #expect(Agent.resuming("codex", session: "11111111-2222") == "codex resume 11111111-2222")
        #expect(Agent.resuming("agy", session: "9cab848f-7145") == "agy --conversation 9cab848f-7145")
        #expect(Agent.resuming("claude", session: nil) == "claude --continue")
        #expect(Agent.resuming("npm run dev", session: "abc") == "npm run dev")
    }

    /// Session IDs come from state.json, which anyone can edit, and are typed
    /// into a shell.
    @Test func aSessionIsQuotedForTheShell() {
        #expect(Agent.resuming("claude", session: "a; rm -rf ~") == #"claude --resume a\;\ rm\ -rf\ ~"#)
    }

    @Test func otherCommandsRunAgainAsTheyWere() {
        #expect(Agent.resuming("npm run dev") == "npm run dev")
        #expect(Agent.resuming("claudette") == "claudette")
        #expect(Agent.resuming("") == "")
    }

    @Test func anAgentIsKnownByItsCommandsFirstWord() {
        #expect(Agent(command: "codex resume --last") == .codex)
        #expect(Agent(command: "kimi") == .kimi)
        #expect(Agent(command: "agy --continue") == .antigravity)
        #expect(Agent(command: "antigravity") == nil)
        #expect(Agent(command: "claudette --continue") == nil)
        #expect(Agent(command: "") == nil)
    }

    @Test func anAgentIsFoundInTheFirstPathEntryThatHasIt() {
        let executables: Set = ["/b/claude", "/c/claude"]
        #expect(Agent.claude.location(onPath: "/a:/b:/c", isExecutable: executables.contains) == "/b/claude")
        #expect(Agent.codex.location(onPath: "/a:/b:/c", isExecutable: executables.contains) == nil)
    }

    @Test func relativePathEntriesAreSkipped() {
        let executables: Set = ["claude", "bin/claude", "/b/claude"]
        #expect(Agent.claude.location(onPath: "::bin:/b", isExecutable: executables.contains) == "/b/claude")
        #expect(Agent.claude.location(onPath: "", isExecutable: executables.contains) == nil)
    }
}

struct AgentHistoryTests {
    /// Gemini's CLI cannot resume a conversation by its ID, and Kimi's keeps
    /// none Beam reads.
    @Test func claudeCodexAndAntigravityListTheirConversations() {
        #expect(Agent.allCases.filter(\.listsConversations) == [.claude, .codex, .antigravity])
    }

    @Test func everyAgentThatListsConversationsCanResumeOne() {
        for agent in Agent.allCases where agent.listsConversations {
            #expect(agent.resumeCommand(session: "abc") != nil)
        }
    }
}

/// How Beam starts an agent another agent asked for: the first prompt is read
/// from the session's environment, never typed into the agent, so the shell's
/// history keeps only the variable (checked in 16a against each CLI).
struct AgentLaunchTests {
    @Test func claudeStartsOnThePromptWithTheSessionBeamPicked() {
        #expect(Agent.claude.launchCommand() == #"claude "$BEAM_PROMPT""#)
        #expect(
            Agent.claude.launchCommand(model: "opus", effort: "high", session: "5a1e0000-0000-4000-8000-00000000beef")
                == #"claude --session-id 5a1e0000-0000-4000-8000-00000000beef --model opus --effort high "$BEAM_PROMPT""#
        )
    }

    // Codex has no effort flag, only its config key, and picks its own
    // thread ID, which its first hook reports.
    @Test func codexTakesItsEffortAsAConfigKey() {
        #expect(Agent.codex.launchCommand() == #"codex "$BEAM_PROMPT""#)
        #expect(
            Agent.codex.launchCommand(model: "gpt-6.3-astra", effort: "high", session: "ignored")
                == #"codex -m gpt-6.3-astra -c model_reasoning_effort=high "$BEAM_PROMPT""#)
    }

    // agy runs a prompt and stays interactive only with `-i`.
    @Test func antigravityStartsInteractiveOnThePrompt() {
        #expect(Agent.antigravity.launchCommand() == #"agy -i "$BEAM_PROMPT""#)
        #expect(
            Agent.antigravity.launchCommand(model: "gemini-4-hydrogen", effort: "low")
                == #"agy --model gemini-4-hydrogen --effort low -i "$BEAM_PROMPT""#)
    }

    @Test func geminiAndKimiCannotBeAsked() {
        #expect(Agent.gemini.launchCommand() == nil)
        #expect(Agent.kimi.launchCommand() == nil)
    }

    /// A model and an effort come from another agent's tool call, and are
    /// typed into a shell.
    @Test func whatTheCallerChoseIsQuotedForTheShell() {
        #expect(
            Agent.claude.launchCommand(model: "opus; rm -rf ~", effort: "$(id)")
                == #"claude --model opus\;\ rm\ -rf\ ~ --effort \$\(id\) "$BEAM_PROMPT""#)
        #expect(
            Agent.codex.launchCommand(effort: "x y") == #"codex -c model_reasoning_effort=x\ y "$BEAM_PROMPT""#)
    }

    // The hooks go in right after the program's name, and the prompt stays
    // last: Claude's `--mcp-config` would read a prompt after it as a file.
    @Test func hooksGoInAfterTheProgramsName() throws {
        let hooks = AgentHooks(
            helper: "/Applications/Beam.app/Contents/Helpers/beam",
            antigravity: "/Applications/Beam.app/Contents/Resources/antigravity", delegates: false)
        for agent in [Agent.claude, .codex, .antigravity] {
            let command = try #require(agent.launchCommand(model: "m"))
            #expect(Agent(command: command) == agent)
            #expect(hooks.typed(command).hasSuffix(#""$BEAM_PROMPT""#))
        }
    }
}
