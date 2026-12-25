import BeamCore
import BeamProtocol
import Foundation
import Testing

/// Payloads and transcripts from a real Antigravity CLI 1.6.1 session,
/// trimmed to the fields that matter plus a few that do not. Its hooks send
/// camelCase JSON; its title command sends snake case.
struct AntigravityHookTests {
    private let pane = Pane.ID()
    private static let conversation = "c83590a6-cfaa-4cd8-95d8-2d224dc6c5ba"
    private static let transcriptPath =
        "/Users/me/.gemini/antigravity-cli/brain/\(conversation)/.system_generated/logs/transcript_full.jsonl"

    /// What every hook payload carries, `hookEventName` and the event's own
    /// fields aside.
    private static let common = #"""
        "conversationId":"\#(conversation)","rootConversationId":"\#(conversation)",\#
        "cwd":"/Users/me/project","workspacePaths":["/Users/me/project",\#
        "/Applications/Beam.app/Contents/Resources/antigravity/hooks"],"transcriptPath":"\#(transcriptPath)",\#
        "modelName":"gemini-4-hydrogen-low","lastUserInput":"Run echo hello > out.txt"
        """#

    private static func hook(_ name: String, _ fields: String = "") -> String {
        "{\(common),\"hookEventName\":\"\(name)\"\(fields.isEmpty ? "" : ",")\(fields)}"
    }

    /// A transcript's lines, one JSON object a step, as agy writes them.
    private static func transcript(_ steps: [String]) -> Data {
        Data(steps.map { $0 + "\n" }.joined().utf8)
    }

    private static let prompt =
        #"{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","content":"<USER_REQUEST>\nRun echo hello > out.txt\n</USER_REQUEST>"}"#
    private static let system =
        #"{"step_index":1,"source":"SYSTEM_SDK","type":"SYSTEM_MESSAGE","status":"DONE","content":"A system message injected by a hook."}"#
    private static let toolCall =
        #"{"step_index":2,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","model":"gemini-4-hydrogen-low","tool_calls":[{"name":"run_command","args":{"CommandLine":"echo hello > out.txt","WaitMsBeforeAsync":5000}}]}"#
    private static let toolResult =
        #"{"step_index":3,"source":"MODEL","type":"GENERIC","status":"DONE","exit_code":0,"content":"Command exited with code 0.\n\nNo output from the command."}"#
    private static func answer(_ text: String) -> String {
        #"{"step_index":4,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","model":"gemini-4-hydrogen-low","output_tokens":21,"content":"\#(text)"}"#
    }

    private func report(
        _ json: String, delegate: Bool = false, transcript: [String] = [prompt, system, answer("Done.")]
    ) -> AgentReport? {
        AgentHook.report(from: Data(json.utf8), pane: pane, agent: .antigravity, delegate: delegate) { path in
            path == Self.transcriptPath ? Self.transcript(transcript) : nil
        }
    }

    private func event(_ json: String) -> AgentReport.Event? {
        report(json)?.event
    }

    // MARK: Hooks

    // agy starts a conversation with its first prompt, not at launch.
    @Test func aNewConversationReportsItsID() {
        #expect(event(Self.hook("SessionStart")) == .started(session: Self.conversation))
    }

    @Test func eachModelCallAndEachToolResultMeansWorking() {
        #expect(event(Self.hook("PreInvocation", #""invocationNum":0,"initialNumSteps":1"#)) == .working)
        #expect(event(Self.hook("PreInvocation", #""invocationNum":1,"initialNumSteps":4"#)) == .working)
        #expect(
            event(Self.hook("PostToolUse", #""error":"","stepIdx":3,"result":"Command exited with code 0.""#))
                == .working)
    }

    @Test func aToolResultNamesTheFilesItsCommandLineNames() {
        let json = Self.hook(
            "PostToolUse",
            #""error":"","toolCall":{"args":{"CommandLine":"mkdir -p shots && printf 'x' > shots/pic.png","toolSummary":"Write pic.png"},"id":"call_1","name":"run_command"}"#
        )
        #expect(report(json)?.files == AgentReport.Files(directory: "/Users/me/project", names: ["shots/pic.png"]))
    }

    /// A tool call of some other shape must never cost the report itself.
    @Test func anUnexpectedToolCallStillReportsWorking() {
        for call in [#""a string""#, #"{"args":"x"}"#, #"{"args":{"CommandLine":7}}"#, "null"] {
            let json = Self.hook("PostToolUse", #""toolCall":\#(call)"#)
            #expect(report(json)?.event == .working, "\(call)")
            #expect(report(json)?.files == nil, "\(call)")
        }
    }

    // Beam does not register these: each would only repeat a state.
    @Test func eventsThatChangeNothingReportNothing() {
        #expect(event(Self.hook("PreToolUse", #""stepIdx":3"#)) == nil)
        #expect(event(Self.hook("PostInvocation", #""invocationNum":1"#)) == nil)
        #expect(event(#"{"conversationId":"\#(Self.conversation)"}"#) == nil)
        #expect(event("not json") == nil)
    }

    // MARK: Stop

    @Test func stoppingIsDoneWithTheFirstLineOfTheTranscriptsAnswer() {
        let stop = Self.hook("Stop", #""terminationReason":"NO_TOOL_CALL","fullyIdle":true,"error":"""#)
        let report = report(
            stop,
            transcript: [
                Self.prompt, Self.system, Self.toolCall, Self.toolResult, Self.answer(#"Ran it.\n\nExit code 0."#),
            ])
        #expect(report?.event == .done(message: "Ran it."))
        #expect(report?.reply == nil)
    }

    // The agent that asked waits for the whole answer.
    @Test func aDelegateRepliesWithTheWholeAnswer() {
        let stop = Self.hook("Stop", #""terminationReason":"NO_TOOL_CALL","error":"""#)
        let report = report(
            stop, delegate: true, transcript: [Self.prompt, Self.answer(#"Two problems.\n\n1. One.\n2. Two."#)])
        #expect(report?.event == .done(message: "Two problems."))
        #expect(report?.reply == "Two problems.\n\n1. One.\n2. Two.")
    }

    @Test func stoppingNamesTheFilesTheAnswerMentions() {
        let stop = Self.hook("Stop", #""terminationReason":"NO_TOOL_CALL","error":"""#)
        #expect(
            report(stop, transcript: [Self.prompt, Self.answer("Saved `shot.png`.")])?.files
                == AgentReport.Files(directory: "/Users/me/project", names: ["shot.png"]))
    }

    // Seen in 16a: a cancelled turn writes no answer, and a turn a hook ends
    // before the model runs writes none either. The turn before's answer is
    // not this one's.
    @Test func aTurnThatWroteNoAnswerIsDoneWithNone() {
        let stop = Self.hook("Stop", #""terminationReason":"TERMINAL_CUSTOM_HOOK","error":"""#)
        let earlier = [Self.prompt, Self.answer("The earlier answer.")]
        for steps in [
            earlier + [Self.prompt, Self.system], earlier + [Self.prompt, Self.toolCall, Self.toolResult], [],
        ] {
            let report = report(stop, delegate: true, transcript: steps)
            #expect(report?.event == .done(message: nil), "\(steps.count)")
            #expect(report?.reply == nil, "\(steps.count)")
        }
    }

    // The steps after the answer, and a line cut short, are passed over.
    @Test func theAnswerIsTheLastModelTextAfterTheLastPrompt() {
        let stop = Self.hook("Stop", #""terminationReason":"NO_TOOL_CALL","error":"""#)
        let steps = [
            Self.prompt, Self.answer("The first answer."), Self.prompt, Self.answer("The second answer."), Self.system,
            #"{"step_index":9,"type":"GEN"#,
        ]
        #expect(report(stop, transcript: steps)?.event == .done(message: "The second answer."))
    }

    @Test func aTranscriptThatCannotBeReadIsNoAnswer() {
        let stop = Self.hook("Stop", #""terminationReason":"NO_TOOL_CALL","error":"""#)
        let report = AgentHook.report(from: Data(stop.utf8), pane: pane, agent: .antigravity, delegate: true) { _ in
            nil
        }
        #expect(report?.event == .done(message: nil))
        #expect(report?.reply == nil)
    }

    // Seen in 16a, with a key the API refused.
    @Test func aFailedTurnIsDoneWithItsError() {
        let error =
            "generating and executing: Error 400, Message: API key not valid. Please pass a valid API key., Status: INVALID_ARGUMENT"
        let stop = Self.hook("Stop", #""terminationReason":"ERROR","fullyIdle":true,"error":"\#(error)""#)
        let report = report(stop, delegate: true)
        #expect(report?.event == .done(message: error))
        #expect(report?.reply == error)
        #expect(report?.files == nil)
    }

    // Never seen in 16a, where Esc ran no Stop at all, but the reason exists.
    @Test func aCancelledTurnIsIdle() {
        #expect(event(Self.hook("Stop", #""terminationReason":"USER_CANCELED","error":"""#)) == .idle)
    }

    @Test func onlyAStopReadsTheTranscript() {
        var read: [String] = []
        for name in ["SessionStart", "PreInvocation", "PostToolUse", "PreToolUse", "PostInvocation", "Stop"] {
            _ = AgentHook.report(from: Data(Self.hook(name).utf8), pane: pane, agent: .antigravity) { path in
                read.append(path)
                return nil
            }
        }
        #expect(read == [Self.transcriptPath])
    }

    // MARK: The title command

    /// A title payload as agy sends its title command, with `fields` added.
    private static func title(_ fields: String) -> String {
        #"""
        {"cwd":"/Users/me/project","session_id":"\#(conversation)","conversation_id":"\#(conversation)",\#
        "transcript_path":"/Users/me/.gemini/antigravity/brain/\#(conversation)/.system_generated/logs/transcript.jsonl",\#
        "model":{"id":"Gemini Hydrogen (Low)","display_name":"Gemini Hydrogen (Low)","effort":"low"},\#
        "workspace":{"current_dir":"/Users/me/project","project_dir":"/Users/me/project"},"version":"1.6.1",\#
        "product":"antigravity","cycle_mode":"accept-edits","sandbox":{"enabled":false},"terminal_width":120,\#(fields)}
        """#
    }

    // No hook fires while a permission prompt waits: the title command says
    // so. It does not name the tool.
    @Test func aPendingToolConfirmationWaitsOnTheUser() {
        #expect(
            event(Self.title(#""agent_state":"tool_use","tool_confirmation_pending":true"#))
                == .waiting(message: "Needs your permission"))
    }

    // Esc mid turn runs no Stop: idle is the only sign. It also follows every
    // Stop, and comes as agy starts; AgentActivity takes it only over working.
    @Test func anIdleTitleReportsIdle() {
        #expect(event(Self.title(#""agent_state":"idle""#)) == .idle)
    }

    // Working is a hook's to say: the title runs every few hundred
    // milliseconds, and one landing after Stop would read as a new turn.
    @Test func otherTitleStatesReportNothing() {
        for state in [
            #""agent_state":"working""#, #""agent_state":"tool_use""#,
            #""agent_state":"tool_use","tool_confirmation_pending":false"#, #""agent_state":"authenticating""#,
        ] {
            #expect(event(Self.title(state)) == nil, "\(state)")
        }
    }

    @Test func theReportIsForThePaneAndAntigravity() {
        #expect(
            report(Self.title(#""agent_state":"idle""#))
                == AgentReport(pane: pane, agent: .antigravity, event: .idle))
    }

    // MARK: The window's title

    private func title(_ payload: String) -> String? { AgentHook.antigravityTitle(for: Data(payload.utf8)) }

    @Test func theTitleIsTheConversationsOwn() {
        #expect(
            title(Self.title(#""agent_state":"working","conversation_title":"Fix the parser""#)) == "Fix the parser")
        #expect(title(Self.title(#""agent_state":"idle","conversation_title":" \nFix it\nnow""#)) == "Fix it")
    }

    /// Without one the shell's title would stay, which is the whole command
    /// Beam typed.
    @Test func aConversationWithoutATitleHasTheAgentsName() {
        #expect(title(Self.title(#""agent_state":"idle""#)) == "Antigravity")
        #expect(title(Self.title(#""agent_state":"idle","conversation_title":"""#)) == "Antigravity")
    }

    /// agy reads what a hook prints as its answer.
    @Test func aHookPrintsNoTitle() {
        #expect(title(Self.hook("Stop", #""conversation_title":"Fix the parser""#)) == nil)
        #expect(title("not JSON") == nil)
    }
}
