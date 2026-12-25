import BeamCore
import BeamProtocol
import Foundation

// The `beam` helper inside Beam.app:
//
// `beam hook <agent>`, run by the hooks Beam gives the agents it starts (see
// AgentHooks) with the hook's payload on stdin. Tells beamd, which runs the
// pane's session and passes reports on to Beam, what the payload means for
// the pane. Prints nothing, but for the title Antigravity's title command
// asks for, and exits 0 whatever becomes of the report: agents show a failing
// hook to the user, and Codex reads a Stop hook's output as a decision. The
// agent carries on the same whether or not Beam heard.
//
// `beam mcp`, Beam's MCP server on stdin and stdout, which lets the agent in
// a pane ask another for help in a pane beside it (see DelegateTools).

let arguments = Array(CommandLine.arguments.dropFirst())
let environment = ProcessInfo.processInfo.environment

func hook(_ agent: Agent) -> Never {
    // Set in every pane Beam starts; an agent run anywhere else has nobody to
    // tell.
    guard let uuid = environment["BEAM_PANE_ID"].flatMap(UUID.init(uuidString:)),
        let socket = environment["BEAM_SOCKET"]
    else { exit(EXIT_SUCCESS) }
    // Set in a delegate's session, whose caller waits for its whole reply.
    let delegate = environment["BEAM_DELEGATION"] != nil
    let payload = FileHandle.standardInput.readDataToEndOfFile()
    if let report = AgentHook.report(from: payload, pane: Pane.ID(uuid: uuid), agent: agent, delegate: delegate) {
        // Fails only when beamd has gone, and the session with it.
        try? DaemonSocket.send(DaemonFrame(.report, encoding: report), to: socket)
    }
    if agent == .antigravity, let title = AgentHook.antigravityTitle(for: payload) {
        FileHandle.standardOutput.write(Data(title.utf8))
    }
    exit(EXIT_SUCCESS)
}

@MainActor
func serve() -> Never {
    // A client that goes mid-write is its end of the stream, not a signal.
    signal(SIGPIPE, SIG_IGN)
    // Beam.app, from the helper's place in it: Contents/Helpers/beam.
    let bundle = Bundle.main.executableURL?.resolvingSymlinksInPath()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let version = bundle.flatMap { Bundle(url: $0)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") }
    let tools = DelegateTools(environment: environment)
    let server = MCPServer(
        name: "beam", version: version as? String ?? "0", instructions: DelegateTools.instructions,
        tools: DelegateTools.tools
    ) { name, arguments in
        await tools.call(name, arguments)
    }
    let stream = LineStream(input: STDIN_FILENO, output: STDOUT_FILENO)
    server.onSend = { stream.send($0) }
    stream.onLine = { server.receive($0) }
    // The agent closed its end: it has gone, and so does its server.
    stream.onEnd = { exit(EXIT_SUCCESS) }
    // The main queue runs on the main thread only while its run loop does,
    // which the main actor counts on. dispatchMain() would exit the thread.
    CFRunLoopRun()
    exit(EXIT_SUCCESS)
}

switch arguments.first {
case "hook" where arguments.count == 2:
    guard let agent = Agent(rawValue: arguments[1]) else { fallthrough }
    hook(agent)
case "mcp" where arguments.count == 1:
    MainActor.assumeIsolated { serve() }
default:
    FileHandle.standardError.write(Data("usage: beam hook <agent> | beam mcp\n".utf8))
    exit(EX_USAGE)
}
