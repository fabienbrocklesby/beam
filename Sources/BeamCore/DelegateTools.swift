import BeamProtocol
import Foundation

/// Beam's MCP tools, which `beam mcp` serves to an agent in a pane: ask
/// another agent for help in a pane beside its own, wait for the answer,
/// send follow ups, read its screen, close it, or hand the work over.
///
/// Each call opens a control connection of its own, and all that outlasts it
/// is what the caller has been told: beamd knows every session, who asked for
/// it and how it stands, so an agent that restarts orphans nothing. Every
/// tool acts only on delegates the calling pane asked for, never on the
/// user's other panes.
@MainActor
public final class DelegateTools {
    public struct Limits: Sendable {
        /// The longest a call waits: under the 180 seconds Antigravity gives
        /// one, the least of the three agents.
        public var call: Duration
        /// The longest a follow up may take to reach the delegate's hook.
        /// Under a second in every agent tried.
        public var paste: Duration
        /// The longest a delegate may take to begin its turn before its
        /// caller is told. A few seconds in every agent tried.
        public var begin: Duration

        public init(
            call: Duration = .seconds(170), paste: Duration = .seconds(10), begin: Duration = .seconds(30)
        ) {
            self.call = call
            self.paste = paste
            self.begin = begin
        }
    }

    /// Why a call did nothing, in words for the agent.
    struct Refusal: Error {
        let text: String

        init(_ text: String) {
            self.text = text
        }
    }

    /// Where a delegate has got to, as a caller is told it.
    enum Outcome: Equatable {
        /// Its turn ended with this reply.
        case done(String?)
        case waiting(String)
        /// It has said nothing of its turn: it may be asking the user
        /// something first, such as whether to trust the folder.
        case notBegun
        /// Still at it when the call ran out of time.
        case working
        /// Its turn stopped without an answer: the user interrupted it.
        case stopped
        case ended
        case takenOver
    }

    /// The longest prompt or brief taken, in bytes of UTF-8: it rides in
    /// the delegate's environment, then on its command line.
    static let promptLimit = 64 * 1024
    static let defaultRows = 60
    static let mostRows = 1000
    /// What every tool needs of beamd beyond the first requests.
    private static let needed: Set<ControlRequest.Feature> = [.watch, .delegation, .paste, .screen, .confirm]
    /// The size a delegate starts at when its caller's is not known. Beam
    /// gives it its pane's soon after.
    static let fallbackSize = WindowSize(columns: 80, rows: 24, width: 800, height: 480)

    private let pane: Pane.ID?
    private let socket: String?
    private let hooks: AgentHooks
    private let rulesFile: AgentRulesFile
    private let limits: Limits
    private let isInstalled: (Agent) -> Bool
    /// The delegates the caller was last told wait on the user, or may.
    private var knownWaiting: Set<Pane.ID> = []

    /// Tools for the agent in `pane`, whose beamd listens at `socket`.
    public init(
        pane: Pane.ID?, socket: String?, hooks: AgentHooks, rulesFile: AgentRulesFile, limits: Limits = Limits(),
        isInstalled: @escaping (Agent) -> Bool
    ) {
        self.pane = pane
        self.socket = socket
        self.hooks = hooks
        self.rulesFile = rulesFile
        self.limits = limits
        self.isInstalled = isInstalled
    }

    /// Tools for the agent whose environment `beam mcp` was started with.
    public convenience init(environment: [String: String]) {
        let path = environment["PATH"] ?? ""
        self.init(
            pane: environment["BEAM_PANE_ID"].flatMap(UUID.init(uuidString:)).map { Pane.ID(uuid: $0) },
            socket: environment["BEAM_SOCKET"],
            // Only `typed` is used, which names variables, not paths. The
            // server runs only for a caller started with agents asking each
            // other, and a delegate starts from that caller's environment.
            hooks: AgentHooks(helper: environment["BEAM_CLI"] ?? "", antigravity: "", delegates: true),
            rulesFile: .standard
        ) { agent in
            agent.location(onPath: path, isExecutable: FileManager.default.isExecutableFile(atPath:)) != nil
        }
    }

    /// Whether a beamd that says it `supports` these can run the tools.
    ///
    /// Beam asks before it gives an agent the tools. One from before 0.3.0
    /// keeps a single control connection, so a tool that connected only to
    /// learn it is too old would hang up on Beam.
    public static func canRun(on supports: Set<ControlRequest.Feature>?) -> Bool {
        needed.isSubset(of: supports ?? [])
    }

    /// Runs the tool `name` on `arguments`.
    public func call(_ name: String, _ arguments: [String: JSONValue]) async -> MCPServer.Reply {
        do {
            switch name {
            case "agents": return try await agents()
            case "ask": return try await ask(arguments)
            case "wait": return try await wait(arguments)
            case "read": return try await read(arguments)
            case "close": return try await close(arguments)
            case "handoff": return try await handoff(arguments)
            default: return .failure("Beam has no tool named \(name).")
            }
        } catch let refusal as Refusal {
            return .failure(refusal.text)
        } catch {
            // A cancelled call's reply is never sent.
            return .failure("Beam's sessions went away mid call: ask the user whether Beam is still running.")
        }
    }

    // MARK: The tools

    private func agents() async throws -> MCPServer.Reply {
        let text = rulesFile.text()
        let rules = AgentRules(parsing: text ?? "")
        let link = try await connect(before: .now + limits.call)
        defer { link.control.close() }
        let depth = link.me.delegation?.depth ?? 0
        var lines = [
            depth == 0
                ? "You run in Beam pane \(link.me.pane), which the user started."
                : "You run in Beam pane \(link.me.pane), a delegate \(depth) deep: another agent asked for you."
        ]
        let askable = rules.agents.filter { $0.launchCommand() != nil && isInstalled($0) }
        if depth >= rules.depth {
            lines.append("You can ask no one: the user's rules allow delegates \(rules.depth) deep.")
        } else if askable.isEmpty {
            lines.append("No agent can be asked: none that the rules list is installed.")
        } else {
            lines.append("You can ask: " + askable.map { "\($0.rawValue) (\($0.name))" }.joined(separator: ", ") + ".")
        }
        let open = link.sessions.filter { $0.delegation != nil }
        lines.append("Delegates open in Beam: \(open.count), of the \(rules.open) the rules allow.")
        for session in open where session.delegation?.caller == link.me.pane {
            let kind = session.delegation?.kind == .handoff ? "handed off" : "asked"
            lines.append("- \(session.pane): \(Self.name(of: session)), \(kind), \(Self.state(of: session))")
        }
        switch rules.confirm {
        case .always: lines.append("Beam asks the user before each new delegate starts.")
        case .first: lines.append("Beam asks the user before the first delegate in each workspace.")
        case .never: break
        }
        lines.append("")
        lines.append(
            text.map { "The user's rules, from \(rulesFile.url.path):\n\n\($0)" }
                ?? "The user has no rules file, so Beam's defaults hold.")
        return MCPServer.Reply(lines.joined(separator: "\n"))
    }

    private func ask(_ arguments: [String: JSONValue]) async throws -> MCPServer.Reply {
        let prompt = try Self.text(arguments["prompt"], called: "prompt")
        let wait = arguments["wait"]?.bool ?? true
        if let session = arguments["session"] {
            guard Self.option(arguments["model"]) == nil, Self.option(arguments["effort"]) == nil else {
                throw Refusal(
                    "A follow up keeps the model and effort it was started with: ask a new one to change them.")
            }
            return try await followUp(try Self.pane(session), prompt: prompt, wait: wait)
        }
        return try await start(
            .ask, agent: arguments["agent"], prompt: prompt, model: Self.option(arguments["model"]),
            effort: Self.option(arguments["effort"]), wait: wait)
    }

    private func handoff(_ arguments: [String: JSONValue]) async throws -> MCPServer.Reply {
        try await start(
            .handoff, agent: arguments["agent"], prompt: try Self.text(arguments["brief"], called: "brief"),
            model: Self.option(arguments["model"]), effort: Self.option(arguments["effort"]), wait: false)
    }

    private func wait(_ arguments: [String: JSONValue]) async throws -> MCPServer.Reply {
        let pane = try Self.pane(arguments["session"])
        let asked = arguments["timeout"]?.int.map { Duration.seconds(max($0, 1)) } ?? limits.call
        let deadline = ContinuousClock.now + min(asked, limits.call)
        let link = try await connect(before: deadline)
        defer { link.control.close() }
        let session = try link.delegate(pane)
        let outcome: Outcome
        switch Self.outcome(of: session) {
        case .waiting where knownWaiting.contains(pane), nil:
            outcome = try await follow(pane, from: Self.lastState(of: session), on: link.control, before: deadline)
        case .some(let now):
            outcome = now
        }
        return reply(outcome, from: session)
    }

    private func read(_ arguments: [String: JSONValue]) async throws -> MCPServer.Reply {
        let pane = try Self.pane(arguments["session"])
        let rows = min(max(arguments["rows"]?.int ?? Self.defaultRows, 1), Self.mostRows)
        let deadline = ContinuousClock.now + limits.call
        let link = try await connect(before: deadline)
        defer { link.control.close() }
        let session = try link.delegate(pane)
        try link.control.send(.screen(pane: pane, rows: rows))
        let answer = try await link.control.next(before: deadline) { event -> String?? in
            guard case .screen(let screened, let text) = event, screened == pane else { return nil }
            return .some(text)
        }
        guard let screen = answer ?? nil else { throw Refusal("\(Self.name(of: session)) has ended.") }
        return MCPServer.Reply("\(Self.name(of: session))'s screen, its last \(rows) rows at most:\n\n\(screen)")
    }

    private func close(_ arguments: [String: JSONValue]) async throws -> MCPServer.Reply {
        let pane = try Self.pane(arguments["session"])
        let deadline = ContinuousClock.now + limits.call
        let link = try await connect(before: deadline)
        defer { link.control.close() }
        let session = try link.delegate(pane)
        try link.control.send(.end(pane: pane))
        // Answered once beamd has taken the end: hanging up sooner could
        // leave it unsent.
        try link.control.send(.list)
        _ = try await link.control.next(before: deadline, Self.sessions)
        return MCPServer.Reply("Closing \(Self.name(of: session)). Its pane goes once it has ended.")
    }

    // MARK: Starting a delegate

    /// Starts `agent` on `prompt` in a pane beside the caller's, once the
    /// rules, the limits and, if they say so, the user allow it.
    private func start(
        _ kind: Delegation.Kind, agent named: JSONValue?, prompt: String, model: String?, effort: String?, wait: Bool
    ) async throws -> MCPServer.Reply {
        let deadline = ContinuousClock.now + limits.call
        let rules = AgentRules(parsing: rulesFile.text() ?? "")
        let agent = try askable(named, rules: rules)
        let effort = try Self.effort(effort, for: agent)
        // Claude alone takes a new conversation's ID, so its conversation is
        // known before any hook reports it.
        let conversation = agent == .claude ? UUID().uuidString.lowercased() : nil
        guard let command = agent.launchCommand(model: model, effort: effort, session: conversation) else {
            throw Refusal("\(agent.name) cannot be asked yet.")
        }
        let link = try await connect(before: deadline)
        defer { link.control.close() }
        guard rules.depth > 0, rules.open > 0 else {
            throw Refusal("The user's rules let no agent ask another: do the work yourself.")
        }
        let depth = (link.me.delegation?.depth ?? 0) + 1
        guard depth <= rules.depth else {
            throw Refusal(
                "You are a delegate yourself, and the user's rules allow delegates \(rules.depth) deep: do the work yourself, or tell your caller."
            )
        }
        let open = link.sessions.count { $0.delegation != nil }
        guard open < rules.open else {
            throw Refusal(
                "Beam has as many delegates open as the user's rules allow, \(open): close one you are done with first."
            )
        }
        let pane = Pane.ID()
        let delegation = Delegation(caller: link.me.pane, kind: kind, depth: depth)
        let folder = link.me.folder ?? FileManager.default.currentDirectoryPath
        if rules.confirm != .never {
            try await confirm(
                DelegateQuestion(
                    pane: pane, agent: agent, delegation: delegation,
                    asker: link.me.reports.last?.agent ?? link.me.agent, folder: folder, prompt: prompt,
                    firstInWorkspace: rules.confirm == .first), on: link.control, before: deadline)
        }
        var environment = [
            "BEAM_PANE_ID=\(pane)", "\(Agent.promptVariable)=\(prompt)", "BEAM_DELEGATION=\(kind.rawValue)",
        ]
        if agent == .antigravity {
            environment.append("BEAM_AGY_SETTINGS=\(AgentHooks.antigravitySettings(trusting: folder))")
        }
        let create = ControlRequest.Create(
            pane: pane, folder: folder, environment: environment,
            size: link.me.size ?? Self.fallbackSize, initialInput: hooks.typed(command) + "\r", agent: agent,
            delegation: delegation)
        try link.control.send(.create(create))
        try link.control.send(.list)
        let listed = try await link.control.next(before: deadline, Self.sessions)
        guard let started = listed?.first(where: { $0.pane == pane }) else {
            throw Refusal("Beam could not start \(agent.name).")
        }
        let name = Self.name(of: started)
        switch kind {
        case .handoff:
            return MCPServer.Reply(
                "Handed off to \(name), in a pane beside yours. Stop here, and tell the user in one line.")
        case .ask where !wait:
            return MCPServer.Reply("Asked \(name), in a pane beside yours. Call wait with its session for the answer.")
        case .ask:
            return reply(
                try await follow(pane, from: Self.lastState(of: started), on: link.control, before: deadline),
                from: started)
        }
    }

    /// The agent `named` names, when the rules let it be asked and it is
    /// installed.
    private func askable(_ named: JSONValue?, rules: AgentRules) throws -> Agent {
        let name = named?.string?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        guard let agent = Agent(rawValue: name) ?? Agent(command: name) else {
            throw Refusal("Name the agent to ask: claude, codex or antigravity.")
        }
        guard agent.launchCommand() != nil else { throw Refusal("\(agent.name) cannot be asked yet.") }
        guard rules.agents.contains(agent) else {
            throw Refusal("The user's rules do not let you ask \(agent.name). Call agents to see who you can ask.")
        }
        guard isInstalled(agent) else { throw Refusal("\(agent.name) is not installed.") }
        return agent
    }

    /// Puts `question` to the user through Beam, and returns once they
    /// allow it. Hanging up withdraws it, so Beam puts the question away.
    private func confirm(
        _ question: DelegateQuestion, on control: DaemonControl, before deadline: ContinuousClock.Instant
    ) async throws {
        try control.send(.confirm(question))
        let answer = try await control.next(before: deadline) { event -> DelegateQuestion.Answer? in
            guard case .confirmed(let pane, let answer) = event, pane == question.pane else { return nil }
            return answer
        }
        switch answer {
        case .allowed:
            return
        case .declined:
            throw Refusal(
                "The user said no to asking \(question.agent.name) for this. Do not ask again: carry on yourself, or ask the user."
            )
        case .unavailable:
            throw Refusal(
                "Beam could not ask the user, who allows each new delegate: Beam is not running, or is too old. Ask the user to open Beam, or to set confirm: never in \(rulesFile.url.path)."
            )
        case .withdrawn, nil:
            throw Refusal("The user did not answer Beam's question in time. Ask them, in one line, whether to go on.")
        }
    }

    // MARK: Follow ups

    /// Pastes `prompt` into the caller's delegate in `pane`, which must sit
    /// at its prompt, and returns once its hook says the prompt reached it.
    private func followUp(_ pane: Pane.ID, prompt: String, wait: Bool) async throws -> MCPServer.Reply {
        let deadline = ContinuousClock.now + limits.call
        let link = try await connect(before: deadline)
        defer { link.control.close() }
        let session = try link.delegate(pane)
        let name = Self.name(of: session)
        guard session.delegation?.kind == .ask else {
            throw Refusal("You handed \(name) the work: it is not yours to prompt.")
        }
        guard session.takenOver != true else {
            throw Refusal("The user has taken \(name) over with a prompt of their own: send it nothing more.")
        }
        switch Self.lastState(of: session) {
        case .done, .idle:
            break
        case .working:
            throw Refusal("\(name) is still working: wait for it before you send more.")
        case .waiting(let message):
            throw Refusal("\(name) is waiting on the user (\(message)), and takes nothing more until they answer.")
        case .ended:
            throw Refusal("\(name) has ended.")
        case .started, nil:
            throw Refusal("\(name) has not finished starting: call wait first.")
        }
        try link.control.send(.paste(pane: pane, text: prompt))
        let taken = try await link.control.next(before: min(deadline, .now + limits.paste)) { event -> Bool? in
            switch event {
            case .report(let report) where report.pane == pane && report.event == .working: true
            case .ended(let ended) where ended == pane: false
            default: nil
            }
        }
        guard let taken else {
            // Sent again, it could go twice.
            throw Refusal(
                "\(name) gave no sign it took the prompt within \(limits.paste.components.seconds) seconds: the text may sit unsent in its composer. Read its screen before you send anything more."
            )
        }
        guard taken else { throw Refusal("\(name) has ended.") }
        guard wait else { return MCPServer.Reply("Sent to \(name). Call wait with its session for the answer.") }
        // Its hook said working, which `next` took above.
        return reply(try await follow(pane, from: .working, on: link.control, before: deadline), from: session)
    }

    // MARK: Waiting

    /// Where the delegate in `pane`, last at `state`, gets to next, from what
    /// beamd passes on; where it stands once `deadline` passes, or sooner if
    /// it does not begin. A prompt it waits on already is one the caller
    /// knows of.
    private func follow(
        _ pane: Pane.ID, from state: AgentReport.Event?, on control: DaemonControl,
        before deadline: ContinuousClock.Instant
    ) async throws -> Outcome {
        var state = state
        func outcome(after event: ControlEvent) -> Outcome? {
            switch event {
            case .report(let report) where report.pane == pane:
                // As in AgentReports, idle ends only a turn still working:
                // Antigravity's title command says idle as it starts, and
                // again after each answer.
                guard report.event != .idle || state == .working else { return nil }
                // Claude Code tells of one prompt twice, through two hooks.
                if case .waiting = report.event, case .waiting = state { return nil }
                state = report.event
                return Self.outcome(of: report)
            case .changed(let session) where session.pane == pane && session.takenOver == true:
                return .takenOver
            case .ended(let ended) where ended == pane:
                return .ended
            default:
                return nil
            }
        }
        if !Self.hasBegun(state), !knownWaiting.contains(pane) {
            let begun = try await control.next(before: min(deadline, .now + limits.begin)) { event -> Outcome?? in
                if let outcome = outcome(after: event) { return .some(outcome) }
                return Self.hasBegun(state) ? .some(nil) : nil
            }
            guard let begun else { return .notBegun }
            if let begun { return begun }
        }
        if let outcome = try await control.next(before: deadline, outcome(after:)) { return outcome }
        if case .waiting(let message) = state { return .waiting(message) }
        return Self.hasBegun(state) ? .working : .notBegun
    }

    /// Whether an agent last at `state` has said anything of a turn.
    private static func hasBegun(_ state: AgentReport.Event?) -> Bool {
        switch state {
        case .started, nil: false
        case .working, .waiting, .done, .idle, .ended: true
        }
    }

    /// Where `session` stands by what it last reported; nil while it works.
    static func outcome(of session: ControlEvent.Session) -> Outcome? {
        if session.takenOver == true { return .takenOver }
        return session.reports.last { report in
            guard case .started = report.event else { return true }
            return false
        }.flatMap(outcome(of:))
    }

    /// What `report` ends a wait with; nil for one that carries on.
    private static func outcome(of report: AgentReport) -> Outcome? {
        switch report.event {
        case .done(let message): .done(report.reply ?? message)
        case .waiting(let message): .waiting(message)
        case .idle: .stopped
        case .ended: .ended
        case .started, .working: nil
        }
    }

    /// The last state `session`'s agent reported, its start passed over.
    private static func lastState(of session: ControlEvent.Session) -> AgentReport.Event? {
        session.reports.last?.event
    }

    private func reply(_ outcome: Outcome, from session: ControlEvent.Session) -> MCPServer.Reply {
        let name = Self.name(of: session)
        switch outcome {
        case .waiting, .notBegun: knownWaiting.insert(session.pane)
        case .done, .working, .stopped, .ended, .takenOver: knownWaiting.remove(session.pane)
        }
        return switch outcome {
        case .done(let reply):
            MCPServer.Reply("\(name) answered:\n\n\(reply ?? "(nothing)")")
        case .waiting(let message):
            MCPServer.Reply(
                "\(name) is waiting on the user: \(message). Tell the user, in one line, to answer it in its pane, then call wait again."
            )
        case .notBegun:
            MCPServer.Reply(
                "\(name) has not said it began: it may be asking the user something first, such as whether to trust the folder or Beam's hooks. Read its screen, tell the user, in one line, what it needs in its pane, then call wait again."
            )
        case .working:
            MCPServer.Reply("\(name) is still working. Call wait again with its session.")
        case .stopped:
            MCPServer.Reply(
                "\(name) stopped without an answer: the user may have interrupted it. Read its screen, or ask the user."
            )
        case .ended:
            MCPServer.Reply("\(name) has ended.")
        case .takenOver:
            MCPServer.Reply("The user has taken \(name) over with a prompt of their own: send it nothing more.")
        }
    }

    /// How `session` stands, in a few words.
    private static func state(of session: ControlEvent.Session) -> String {
        switch outcome(of: session) {
        case .done: "answered"
        case .waiting(let message): "waiting on the user: \(message)"
        case nil where !hasBegun(lastState(of: session)): "starting"
        case .notBegun: "starting"
        case .working, nil: "working"
        case .stopped: "stopped without an answer"
        case .ended: "ended"
        case .takenOver: "taken over by the user"
        }
    }

    /// "Codex (session …)", as the caller is told of it.
    private static func name(of session: ControlEvent.Session) -> String {
        "\(session.agent?.name ?? "The delegate") (session \(session.pane))"
    }

    // MARK: beamd

    /// A call's connection to beamd, and how its sessions stood once it was
    /// told of every change.
    private struct Link {
        let control: DaemonControl
        let sessions: [ControlEvent.Session]
        /// The caller's own session.
        let me: ControlEvent.Session

        /// The session in `pane`, when it is a delegate the caller asked for.
        func delegate(_ pane: Pane.ID) throws -> ControlEvent.Session {
            guard let session = sessions.first(where: { $0.pane == pane }), session.delegation?.caller == me.pane else {
                throw Refusal("No delegate of yours has session \(pane): it has ended, or was never yours.")
            }
            return session
        }
    }

    /// Connects to beamd, makes sure it takes what the tools send, and asks
    /// to be told of every change before it lists the sessions, so nothing
    /// that happens after the listing goes unheard.
    private func connect(before deadline: ContinuousClock.Instant) async throws -> Link {
        guard let pane, let socket else { throw Refusal("Beam's agent tools work only in a pane of Beam's.") }
        let control: DaemonControl
        do {
            control = try DaemonControl(path: socket)
        } catch {
            throw Refusal("Beam's sessions are not running: ask the user to open Beam.")
        }
        try control.send(.list)
        guard let (_, supports) = try await control.next(before: deadline, Self.answer) else {
            throw Refusal("Beam's sessions did not answer.")
        }
        guard Self.canRun(on: supports) else {
            control.close()
            throw Refusal(
                "Beam's sessions run on a Beam too old to start agents for agents. Ask the user to quit Beam, ending its sessions, and open it again."
            )
        }
        try control.send(.watch)
        try control.send(.list)
        guard let sessions = try await control.next(before: deadline, Self.sessions) else {
            throw Refusal("Beam's sessions did not answer.")
        }
        guard let me = sessions.first(where: { $0.pane == pane }) else {
            throw Refusal("This pane's session is not one of Beam's.")
        }
        return Link(control: control, sessions: sessions, me: me)
    }

    private static func answer(_ event: ControlEvent) -> ([ControlEvent.Session], Set<ControlRequest.Feature>?)? {
        guard case .sessions(let sessions, let supports) = event else { return nil }
        return (sessions, supports)
    }

    private static func sessions(_ event: ControlEvent) -> [ControlEvent.Session]? {
        answer(event)?.0
    }

    // MARK: Arguments

    private static func text(_ value: JSONValue?, called name: String) throws -> String {
        guard let text = value?.string, text.contains(where: { !$0.isWhitespace }) else {
            throw Refusal("Give a \(name).")
        }
        guard text.utf8.count <= promptLimit else {
            throw Refusal("The \(name) is over 64KB: put the detail in a file, and point to it.")
        }
        return text
    }

    /// The text of an option, nil when it is empty: some clients fill in
    /// every one they know of.
    private static func option(_ value: JSONValue?) -> String? {
        let text = value?.string?.trimmingCharacters(in: .whitespaces) ?? ""
        return text.isEmpty ? nil : text
    }

    /// `named` as `agent` takes it. One it does not know is refused here:
    /// Claude Code and Antigravity would start on the user's default instead,
    /// and the caller would not hear of it.
    private static func effort(_ named: String?, for agent: Agent) throws -> String? {
        guard let effort = named?.lowercased() else { return nil }
        guard agent.efforts.contains(effort) else {
            throw Refusal(
                "\(agent.name) has no \(effort) effort: use \(agent.efforts.joined(separator: ", ")), or leave it out.")
        }
        return effort
    }

    private static func pane(_ value: JSONValue?) throws -> Pane.ID {
        guard let text = value?.string, let uuid = UUID(uuidString: text.trimmingCharacters(in: .whitespaces)) else {
            throw Refusal("Give the session of a delegate you asked, as ask or agents gave it.")
        }
        return Pane.ID(uuid: uuid)
    }
}
