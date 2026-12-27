import BeamProtocol

// What an agent is told of the tools. Short: a client puts every word of it in
// front of the model on each turn.
extension DelegateTools {
    /// Sent as the server starts. Antigravity drops it, so its own copy
    /// rides in the rules Beam gives it.
    public static let instructions = """
        Beam runs you in a terminal pane. These tools ask another coding agent for help in a pane beside yours, \
        which the user sees and can type into, or hand the work over to one. Call agents first: it says who you \
        can ask, and gives the user's rules for when to. A delegate has not seen your conversation, so give it what \
        it needs. Tell the user in one line whenever you ask or hand off.
        """

    public static let tools: [MCPServer.Tool] = {
        let askable = JSONValue.array(Agent.allCases.filter { $0.launchCommand() != nil }.map { .string($0.rawValue) })
        let session: JSONValue = ["type": "string", "description": "The delegate's session, as ask gave it."]
        let model: JSONValue = [
            "type": "string",
            "description":
                "For a new agent, when the task or the user's rules call for another than the user's default.",
        ]
        let effort: JSONValue = [
            "type": "string",
            "description":
                "For a new agent, by how hard the task is: low, medium, high or xhigh; claude and codex also max. The user's default unless set.",
        ]
        return [
            MCPServer.Tool(
                name: "agents",
                description:
                    "Who you can ask, the delegates you have open, and the user's rules for asking. Call it first.",
                inputSchema: ["type": "object", "properties": [:]]),
            MCPServer.Tool(
                name: "ask",
                description:
                    "Ask another agent in a new pane beside yours, or send a follow up to one you asked (session). Waits for the answer unless wait is false, and returns within three minutes either way.",
                inputSchema: [
                    "type": "object",
                    "properties": [
                        "agent": ["type": "string", "enum": askable, "description": "The agent to start."],
                        "session": ["type": "string", "description": "A delegate you asked before, for a follow up."],
                        "prompt": ["type": "string", "description": "What to ask, and what to send back."],
                        "model": model,
                        "effort": effort,
                        "wait": ["type": "boolean", "description": "Wait for the answer. True unless set."],
                    ],
                    "required": ["prompt"],
                ]),
            MCPServer.Tool(
                name: "wait",
                description:
                    "Wait for a delegate's answer, or until it needs the user. Returns within three minutes: call it again while the delegate works.",
                inputSchema: [
                    "type": "object",
                    "properties": [
                        "session": session,
                        "timeout": ["type": "integer", "description": "Seconds, 170 at most."],
                    ],
                    "required": ["session"],
                ]),
            MCPServer.Tool(
                name: "read",
                description: "A delegate's screen as text: what it is doing, or what it asks the user.",
                inputSchema: [
                    "type": "object",
                    "properties": [
                        "session": session,
                        "rows": ["type": "integer", "description": "Rows from the bottom, 60 unless set."],
                    ],
                    "required": ["session"],
                ]),
            MCPServer.Tool(
                name: "close",
                description: "End a delegate you are done with, and close its pane.",
                inputSchema: ["type": "object", "properties": ["session": session], "required": ["session"]]),
            MCPServer.Tool(
                name: "handoff",
                description:
                    "Hand the rest of the work to another agent in a new pane, with a brief: the goal, what is done, what is left, the files, how to check it. Then stop, and tell the user.",
                inputSchema: [
                    "type": "object",
                    "properties": [
                        "agent": ["type": "string", "enum": askable],
                        "brief": ["type": "string"],
                        "model": model,
                        "effort": effort,
                    ],
                    "required": ["agent", "brief"],
                ]),
        ]
    }()
}
