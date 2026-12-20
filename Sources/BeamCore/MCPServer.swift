import Foundation

/// A Model Context Protocol server, as an agent CLI runs one: JSON-RPC
/// messages a line each, one way on the server's stdin and the other on its
/// stdout (`LineStream`). Written by hand, as Beam needs a handful of
/// methods and no dependency.
///
/// Each tool call runs in a task of its own, so a call that waits never
/// holds up a ping or another call, and a client that cancels one stops it
/// unanswered.
@MainActor
public final class MCPServer {
    public struct Tool: Sendable {
        public var name: String
        /// Short: a client puts it in front of the model on every turn.
        public var description: String
        /// The arguments it takes, as a JSON Schema object.
        public var inputSchema: JSONValue

        public init(name: String, description: String, inputSchema: JSONValue) {
            self.name = name
            self.description = description
            self.inputSchema = inputSchema
        }
    }

    /// What a tool call gives back: text for the model, and whether the
    /// call failed, which the model is shown too.
    public struct Reply: Equatable, Sendable {
        public var text: String
        public var isError: Bool

        public init(_ text: String, isError: Bool = false) {
            self.text = text
            self.isError = isError
        }

        public static func failure(_ text: String) -> Reply {
            Reply(text, isError: true)
        }
    }

    /// The protocol versions it answers in. A client that asks for one of
    /// them gets it; any other gets the newest. Claude and Antigravity ask
    /// for 2025-11-25, Codex for 2025-06-18, and each took either.
    static let versions = ["2025-06-18", "2025-11-25"]

    private let name: String
    private let version: String
    private let instructions: String
    private let tools: [Tool]
    private let call: @MainActor (String, [String: JSONValue]) async -> Reply
    /// The calls still running, by their request's ID.
    private var calls: [JSONValue: Task<Void, Never>] = [:]
    /// Each message it sends, as one line of JSON without the newline.
    public var onSend: ((Data) -> Void)?

    /// A server named `name` at `version` that tells the model
    /// `instructions` as it starts and runs `call` for each of `tools`.
    public init(
        name: String, version: String, instructions: String, tools: [Tool],
        call: @escaping @MainActor (String, [String: JSONValue]) async -> Reply
    ) {
        self.name = name
        self.version = version
        self.instructions = instructions
        self.tools = tools
        self.call = call
    }

    /// Takes one line the client sent.
    public func receive(_ line: Data) {
        guard line.contains(where: { !Self.isSpace($0) }) else { return }
        guard let message = try? JSONDecoder().decode(JSONValue.self, from: line), case .object = message else {
            return fail(.null, code: -32700, "Parse error")
        }
        // Without a method it is a response, and this server asks nothing.
        guard let method = message["method"]?.string else { return }
        let params = message["params"]
        guard let id = message["id"] else { return notified(method, params: params) }
        switch method {
        case "initialize":
            let asked = params?["protocolVersion"]?.string
            let version = Self.versions.first { $0 == asked } ?? Self.versions[Self.versions.count - 1]
            answer(
                id,
                [
                    "protocolVersion": .string(version),
                    "capabilities": ["tools": [:]],
                    "serverInfo": ["name": .string(name), "version": .string(self.version)],
                    "instructions": .string(instructions),
                ])
        case "ping":
            answer(id, [:])
        case "tools/list":
            let listed = tools.map { tool -> JSONValue in
                ["name": .string(tool.name), "description": .string(tool.description), "inputSchema": tool.inputSchema]
            }
            answer(id, ["tools": .array(listed)])
        case "tools/call":
            start(id, params: params)
        default:
            fail(id, code: -32601, "Method not found: \(method)")
        }
    }

    private func notified(_ method: String, params: JSONValue?) {
        guard method == "notifications/cancelled", let id = params?["requestId"] else { return }
        calls.removeValue(forKey: id)?.cancel()
    }

    private func start(_ id: JSONValue, params: JSONValue?) {
        guard let name = params?["name"]?.string, tools.contains(where: { $0.name == name }) else {
            return fail(id, code: -32602, "Unknown tool: \(params?["name"]?.string ?? "none")")
        }
        var arguments: [String: JSONValue] = [:]
        if case .object(let given)? = params?["arguments"] { arguments = given }
        calls[id] = Task { [call] in
            let reply = await call(name, arguments)
            guard !Task.isCancelled else { return }
            calls[id] = nil
            answer(
                id,
                [
                    "content": [["type": "text", "text": .string(reply.text)]],
                    "isError": .bool(reply.isError),
                ])
        }
    }

    private func answer(_ id: JSONValue, _ result: JSONValue) {
        send(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private func fail(_ id: JSONValue, code: Int, _ message: String) {
        send(["jsonrpc": "2.0", "id": id, "error": ["code": .int(code), "message": .string(message)]])
    }

    private func send(_ message: JSONValue) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        // Encoding a JSONValue cannot fail: it holds nothing but JSON.
        guard let line = try? encoder.encode(message) else { return }
        onSend?(line)
    }

    private static func isSpace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
    }
}
