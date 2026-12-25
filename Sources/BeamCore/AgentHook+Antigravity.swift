import BeamProtocol
import Foundation

// Antigravity CLI (`agy`) reports through two routes, both running
// `beam hook antigravity`: the hooks in Beam's `.agents` folder, with
// camelCase payloads of their own, and the per session title command, whose
// snake case payload is the only sign a permission prompt waits or that Esc
// ended a turn. A payload with `hookEventName` is a hook's; one with
// `agent_state` the title's.
extension AgentHook {
    private struct AntigravityPayload: Decodable {
        let hookEventName: String?
        let conversationId: String?
        let cwd: String?
        let toolCall: ToolCall?
        let terminationReason: String?
        let error: String?
        let transcriptPath: String?
        let agentState: String?
        let toolConfirmationPending: Bool?
        let conversationTitle: String?
    }

    /// The part of a tool call that names files: `run_command`'s command
    /// line. Read leniently, so a call of another shape costs no report.
    private struct ToolCall: Decodable {
        var commandLine: String?

        private enum CodingKeys: String, CodingKey {
            case args
        }

        private enum ArgumentKeys: String, CodingKey {
            case commandLine = "CommandLine"
        }

        init(from decoder: any Decoder) {
            let arguments = try? decoder.container(keyedBy: CodingKeys.self)
                .nestedContainer(keyedBy: ArgumentKeys.self, forKey: .args)
            commandLine = try? arguments?.decodeIfPresent(String.self, forKey: .commandLine)
        }
    }

    /// A step of agy's transcript, one JSON object a line.
    private struct Step: Decodable {
        let type: String?
        let content: String?
    }

    /// A file's bytes, mapped rather than read: agy's transcript holds the
    /// whole conversation, and only its end matters.
    public static func mapped(_ path: String) -> Data? {
        try? Data(contentsOf: URL(filePath: path), options: .alwaysMapped)
    }

    /// What agy's hook or title `data` from `pane` reports, as
    /// `report(from:pane:agent:delegate:transcript:)` does for the others.
    static func antigravityReport(
        from data: Data, pane: Pane.ID, delegate: Bool, transcript: (String) -> Data?
    ) -> AgentReport? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let payload = try? decoder.decode(AntigravityPayload.self, from: data) else { return nil }
        func report(_ event: AgentReport.Event, mentioning names: [String] = [], reply: String? = nil) -> AgentReport {
            let files =
                names.isEmpty ? nil : AgentReport.Files(directory: payload.cwd, names: Array(names.prefix(filesLimit)))
            return AgentReport(
                pane: pane, agent: .antigravity, event: event, files: files, reply: delegate ? cut(reply) : nil)
        }
        switch payload.hookEventName {
        case nil:
            // The title command's: the state of agy's interface.
            if payload.toolConfirmationPending == true { return report(.waiting(message: "Needs your permission")) }
            return payload.agentState == "idle" ? report(.idle) : nil
        case "SessionStart":
            return report(.started(session: payload.conversationId.flatMap(typeable)))
        case "PreInvocation":
            return report(.working)
        case "PostToolUse":
            // A tool result also means a permission prompt was answered.
            return report(.working, mentioning: payload.toolCall?.commandLine.map(FileMention.names(in:)) ?? [])
        case "Stop":
            switch payload.terminationReason {
            case "USER_CANCELED":
                return report(.idle)
            case "ERROR":
                return report(.done(message: payload.error.flatMap(summary)), reply: payload.error)
            default:
                let answer = payload.transcriptPath.flatMap(transcript).flatMap(answer(in:))
                return report(
                    .done(message: answer.flatMap(summary)), mentioning: answer.map(FileMention.names(in:)) ?? [],
                    reply: answer)
            }
        default:
            return nil
        }
    }

    /// The window title to answer agy's title command with: its
    /// conversation's, or its name before there is one. Without an answer the
    /// title stays the shell's, the whole command Beam typed. Nil for a
    /// hook's payload, whose output agy reads as a decision.
    public static func antigravityTitle(for data: Data) -> String? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let payload = try? decoder.decode(AntigravityPayload.self, from: data), payload.hookEventName == nil,
            payload.agentState != nil
        else { return nil }
        return payload.conversationTitle.flatMap(summary) ?? Agent.antigravity.name
    }

    /// The answer that ends the last turn in agy's `transcript`: the text of
    /// the last model response after the last prompt. Steps are read from
    /// the end, so a long conversation costs no more than its last turn. A
    /// turn that was cancelled, or ended before the model answered in text,
    /// has none, whatever the turn before it said.
    private static func answer(in transcript: Data) -> String? {
        let decoder = JSONDecoder()
        var end = transcript.endIndex
        while true {
            let newline = transcript[..<end].lastIndex(of: UInt8(ascii: "\n"))
            let start = newline.map { transcript.index(after: $0) } ?? transcript.startIndex
            // A blank line, or one cut short, is passed over.
            if let step = try? decoder.decode(Step.self, from: transcript[start..<end]) {
                switch step.type {
                case "USER_INPUT":
                    return nil
                case "PLANNER_RESPONSE":
                    if let content = step.content, !content.isEmpty { return content }
                default:
                    break
                }
            }
            guard let newline else { return nil }
            end = newline
        }
    }
}
