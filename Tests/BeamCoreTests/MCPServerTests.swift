import BeamCore
import Foundation
import Testing

/// The server as an agent CLI meets it: a JSON-RPC message a line in, and a
/// line out for each one that is answered.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct MCPServerTests {
    /// A server with two tools, and the messages it sends.
    @MainActor
    private final class Client {
        let server: MCPServer
        /// What it has sent and the test has not taken yet.
        private var lines: [Data] = []
        private var waiter: CheckedContinuation<Void, Never>?
        /// Set once `hold` has seen its call cancelled.
        private var cancelled = false
        private var cancelWaiter: CheckedContinuation<Void, Never>?

        init() {
            let tools = [
                MCPServer.Tool(
                    name: "echo", description: "Says it back.",
                    inputSchema: ["type": "object", "properties": ["text": ["type": "string"]]]),
                MCPServer.Tool(name: "hold", description: "Waits until cancelled.", inputSchema: ["type": "object"]),
            ]
            var cancelledHere: (() -> Void)?
            server = MCPServer(name: "beam", version: "0.4.0", instructions: "Ask before you hand off.", tools: tools) {
                name, arguments in
                switch name {
                case "echo":
                    guard let text = arguments["text"]?.string else { return .failure("No text.") }
                    return MCPServer.Reply(text)
                default:
                    // A call that waits, as `wait` does, until it is told
                    // to stop.
                    try? await Task.sleep(for: .seconds(60))
                    if Task.isCancelled { cancelledHere?() }
                    return MCPServer.Reply("Too late.")
                }
            }
            server.onSend = { [weak self] line in
                self?.lines.append(line)
                self?.waiter?.resume()
                self?.waiter = nil
            }
            cancelledHere = { [weak self] in
                self?.cancelled = true
                self?.cancelWaiter?.resume()
                self?.cancelWaiter = nil
            }
        }

        func send(_ message: JSONValue) throws {
            server.receive(try JSONEncoder().encode(message))
        }

        /// Once `hold` has seen its call cancelled.
        func cancellation() async {
            if !cancelled { await withCheckedContinuation { cancelWaiter = $0 } }
        }

        /// The next message the server sends.
        func next() async throws -> JSONValue {
            if lines.isEmpty { await withCheckedContinuation { waiter = $0 } }
            let line = lines.removeFirst()
            #expect(!line.contains(0x0A))
            return try JSONDecoder().decode(JSONValue.self, from: line)
        }
    }

    private func request(_ id: JSONValue, _ method: String, _ params: JSONValue? = nil) -> JSONValue {
        var message: JSONValue = ["jsonrpc": "2.0", "id": id, "method": .string(method)]
        if let params, case .object(var members) = message {
            members["params"] = params
            message = .object(members)
        }
        return message
    }

    // Every client asks this first, and initializes once told there is none.
    @Test func discoveryIsAMethodItDoesNotHave() async throws {
        let client = Client()
        try client.send(request(1, "server/discover"))
        let answer = try await client.next()
        #expect(answer["id"] == 1)
        #expect(answer["error"]?["code"] == -32601)
        #expect(answer["result"] == nil)
    }

    @Test func itInitializesInTheVersionAskedWhenItKnowsIt() async throws {
        let client = Client()
        for (asked, answered) in [
            ("2025-06-18", "2025-06-18"), ("2025-11-25", "2025-11-25"), ("2026-07-28", "2025-11-25"),
        ] {
            try client.send(request("init", "initialize", ["protocolVersion": .string(asked), "capabilities": [:]]))
            let answer = try await client.next()
            #expect(answer["jsonrpc"] == "2.0")
            #expect(answer["id"] == "init")
            #expect(answer["result"]?["protocolVersion"] == .string(answered))
            #expect(answer["result"]?["serverInfo"] == ["name": "beam", "version": "0.4.0"])
            #expect(answer["result"]?["capabilities"] == ["tools": [:]])
            #expect(answer["result"]?["instructions"] == "Ask before you hand off.")
        }
    }

    @Test func itListsItsTools() async throws {
        let client = Client()
        try client.send(request(2, "tools/list"))
        let tools = try #require(try await client.next()["result"]?["tools"])
        #expect(
            tools == [
                [
                    "name": "echo", "description": "Says it back.",
                    "inputSchema": ["type": "object", "properties": ["text": ["type": "string"]]],
                ],
                ["name": "hold", "description": "Waits until cancelled.", "inputSchema": ["type": "object"]],
            ])
    }

    @Test func aToolsAnswerIsTextAndSaysWhetherItFailed() async throws {
        let client = Client()
        try client.send(request(3, "tools/call", ["name": "echo", "arguments": ["text": "Kia ora"]]))
        #expect(
            try await client.next()["result"]
                == ["content": [["type": "text", "text": "Kia ora"]], "isError": false])
        try client.send(request(4, "tools/call", ["name": "echo"]))
        #expect(
            try await client.next()["result"]
                == ["content": [["type": "text", "text": "No text."]], "isError": true])
    }

    @Test func aToolItDoesNotHaveIsAnError() async throws {
        let client = Client()
        try client.send(request(5, "tools/call", ["name": "delete", "arguments": [:]]))
        let answer = try await client.next()
        #expect(answer["id"] == 5)
        #expect(answer["error"]?["code"] == -32602)
    }

    // A notification is never answered, and neither is a call the client
    // cancelled (Claude cancels on Esc, Codex when its time is up).
    @Test func aCancelledCallStopsAndIsNotAnswered() async throws {
        let client = Client()
        try client.send(["jsonrpc": "2.0", "method": "notifications/initialized"])
        try client.send(request(6, "tools/call", ["name": "hold", "arguments": [:]]))
        try client.send(["jsonrpc": "2.0", "method": "notifications/cancelled", "params": ["requestId": 6]])
        await client.cancellation()
        try client.send(request(7, "ping"))
        let answer = try await client.next()
        #expect(answer["id"] == 7)
        #expect(answer["result"] == [:])
    }

    @Test func aLineThatIsNoMessageIsAParseError() async throws {
        let client = Client()
        client.server.receive(Data("{not json".utf8))
        let answer = try await client.next()
        #expect(answer["id"] == .null)
        #expect(answer["error"]?["code"] == -32700)
    }

    // A response from the client, to nothing this server asked, and a blank
    // line are passed over.
    @Test func whatNeedsNoAnswerGetsNone() async throws {
        let client = Client()
        try client.send(["jsonrpc": "2.0", "id": 9, "result": [:]])
        client.server.receive(Data("  ".utf8))
        try client.send(request(10, "ping"))
        #expect(try await client.next()["id"] == 10)
    }
}
