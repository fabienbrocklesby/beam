import BeamCore
import BeamProtocol
import Darwin
import Dispatch
import os

/// Accepts connections on beamd's socket and keeps every session, by pane,
/// with what its agent last reported. Any number of control connections are
/// served at once: Beam's, and one for each remote client.
final class Daemon {
    /// What this beamd takes beyond the first three requests, which it names
    /// in each `sessions` answer.
    private static let features: Set<ControlRequest.Feature> = [
        .watch, .create, .claim, .colors, .view, .delegation, .paste, .screen, .confirm,
    ]

    /// A session, and what only beamd knows of it.
    private struct Running {
        let session: Session
        /// What its shell started with, one `KEY=value` each: a delegate its
        /// agent asks for starts from it.
        let environment: [String]
        /// The agent a `create` request made it to run.
        var agent: Agent?
        /// Whether a `create` request made it, rather than a pane.
        var madeRemotely = false
        /// Set when an agent in another session asked for it.
        var delegation: Delegation?
        /// Set as a delegate is made and with each paste: the next turn it
        /// starts is one its caller asked for.
        var expectsTurn = false
        /// Set once a delegate starts a turn its caller did not ask for:
        /// the user sent it a prompt of their own.
        var takenOver = false
        /// How the connections that watch were last told it is listed. Nil
        /// until they have been told it started.
        var announced: ControlEvent.Session?
    }

    /// A control connection: Beam's, or a remote client's.
    private struct Control {
        let connection: DaemonConnection
        /// Whether it asked to hear sessions start, change and end.
        var watches = false
        /// The sessions that changed while it still had events to take. It
        /// is told where each came to rest once it has taken them.
        var behindOn: Set<Pane.ID> = []
    }

    private let listener: any DispatchSourceRead
    private var sessions: [Pane.ID: Running] = [:]
    /// Connections that have not yet said what they are for, by descriptor.
    private var connections: [Int32: DaemonConnection] = [:]
    private var controls: [ObjectIdentifier: Control] = [:]
    /// The control connection that asks the user before an agent starts
    /// another: Beam's, once it has said so.
    private var confirmer: ObjectIdentifier?
    /// Questions for the user not yet answered: the connection that asked,
    /// by the pane its delegate would run in.
    private var questions: [Pane.ID: ObjectIdentifier] = [:]
    /// Viewers of sessions that have ended, each kept until it has taken the
    /// last of what it was sent, so beamd does not go from under one.
    private var leaving: [ObjectIdentifier: DaemonConnection] = [:]
    private var reports = AgentReports()
    /// The colours of Beam's theme, once Beam has given them, for every
    /// session's pane.
    private var colors: TerminalColors?
    /// Each time no session runs and nobody is connected: beamd has nothing
    /// left to keep, and what it does then is its owner's to say.
    var onIdle: (() -> Void)?

    /// Serves sessions on `listener`, a listening socket, which it closes
    /// when it goes.
    init(listener socket: Int32) {
        listener = DispatchSource.makeReadSource(fileDescriptor: socket, queue: .main)
        listener.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.accept(socket) }
        }
        listener.setCancelHandler { close(socket) }
        listener.resume()
    }

    isolated deinit {
        listener.cancel()
    }

    private func accept(_ socket: Int32) {
        // One event may stand for several connections.
        while true {
            let descriptor = Darwin.accept(socket, nil, nil)
            guard descriptor >= 0 else { return }
            let connection = DaemonConnection(descriptor: descriptor)
            connection.onBroken = { error in
                Logger.daemon.error("closing a connection that sent \(String(describing: error), privacy: .public)")
            }
            connections[descriptor] = connection
            connection.onFrame = { [weak self, weak connection] frame in
                guard let self, let connection else { return }
                open(connection, descriptor: descriptor, with: frame)
            }
            connection.onClose = { [weak self] in
                self?.connections[descriptor] = nil
                self?.checkIdle()
            }
        }
    }

    /// The first frame says what the connection is for.
    private func open(_ connection: DaemonConnection, descriptor: Int32, with frame: DaemonFrame) {
        connections[descriptor] = nil
        switch frame.kind {
        case .attach:
            attach(connection, with: frame)
        case .control:
            serve(connection, opening: frame)
        case .report:
            record(frame)
            connection.close()
        case .view:
            view(connection, with: frame)
        case .input, .resize, .claim, .output, .resized, .ended:
            Logger.daemon.error(
                "closing a connection that opened with \(String(describing: frame.kind), privacy: .public)")
            connection.close()
        }
    }

    // MARK: Sessions

    /// Attaches a pane to its session, starting the session if it has none.
    private func attach(_ connection: DaemonConnection, with frame: DaemonFrame) {
        guard let request = try? AttachRequest(payload: frame.payload) else {
            Logger.daemon.error("closing a connection that sent a malformed attach request")
            connection.close()
            return
        }
        if let running = sessions[request.pane] {
            running.session.attach(connection, size: request.size)
            return
        }
        guard
            let session = start(
                request.pane, size: request.size, environment: request.environment,
                directory: request.workingDirectory)
        else {
            connection.close()
            return
        }
        // Ahead of the announcement, so the session starts as its pane's.
        session.attach(connection, size: request.size)
        announceStart(of: request.pane)
    }

    /// Attaches a viewer to its pane's session. A view never starts one:
    /// there would be nothing to come back to, so the viewer is told the
    /// session has ended and is let go.
    private func view(_ connection: DaemonConnection, with frame: DaemonFrame) {
        guard let request = try? frame.decode(ViewRequest.self) else {
            Logger.daemon.error("closing a connection that sent a malformed view request")
            connection.close()
            return
        }
        guard let running = sessions[request.pane] else {
            connection.send(ViewEvent.ended.frame.bytes)
            connection.closeAfterSending()
            return
        }
        running.session.attach(connection, viewing: request)
    }

    /// Starts a session with nobody attached, for a client with no pane to
    /// start it from. A pane that has a session keeps it: a client that asks
    /// again, after its connection dropped, gets the one it made.
    private func create(_ request: ControlRequest.Create) {
        guard sessions[request.pane] == nil else { return }
        var environment = request.environment
        if let delegation = request.delegation {
            guard let caller = sessions[delegation.caller] else {
                Logger.daemon.error(
                    "not starting a delegate whose caller \(delegation.caller, privacy: .public) has gone")
                return
            }
            environment = Self.environment(caller.environment, overriddenBy: request.environment)
        }
        guard let session = start(request.pane, size: request.size, environment: environment, directory: request.folder)
        else { return }
        sessions[request.pane]?.agent = request.agent
        sessions[request.pane]?.madeRemotely = true
        sessions[request.pane]?.delegation = request.delegation
        sessions[request.pane]?.expectsTurn = request.delegation != nil
        if let input = request.initialInput { session.type(input) }
        announceStart(of: request.pane)
    }

    /// `base` with each variable `overrides` sets replaced or added, in
    /// `base`'s order, then the new ones in theirs.
    private static func environment(_ base: [String], overriddenBy overrides: [String]) -> [String] {
        let name = { (entry: String) in entry.split(separator: "=", maxSplits: 1).first.map(String.init) ?? entry }
        let replaced = Set(overrides.map(name))
        return base.filter { !replaced.contains(name($0)) } + overrides
    }

    /// Starts `pane`'s session and keeps it until its shell exits. Nil when
    /// the shell could not be started.
    private func start(_ pane: Pane.ID, size: WindowSize, environment: [String], directory: String) -> Session? {
        let session: Session
        do {
            session = try Session(pane: pane, size: size, environment: environment, directory: directory)
        } catch {
            Logger.daemon.error(
                "could not start a session for \(pane, privacy: .public): \(String(describing: error), privacy: .public)"
            )
            return nil
        }
        session.paneColors = colors
        // A turn of the main queue later: a session says so from inside what
        // changed it, and a burst of changes, an agent animating its title,
        // is then announced once, as where it came to rest.
        session.onChange = { [weak self] in
            DispatchQueue.main.async { self?.announceChange(of: pane) }
        }
        session.onEnd = { [weak self] in
            guard let self else { return }
            sessions[pane] = nil
            reports.forget(pane)
            send(.ended(pane: pane), to: watchers)
            checkIdle()
        }
        session.onViewerDismissed = { [weak self] viewer in self?.letGo(viewer) }
        sessions[pane] = Running(session: session, environment: environment)
        return session
    }

    /// Keeps a viewer whose session has ended until it has taken the last of
    /// the output, or hangs up.
    private func letGo(_ viewer: DaemonConnection) {
        let id = ObjectIdentifier(viewer)
        leaving[id] = viewer
        viewer.onClose = { [weak self] in
            self?.leaving[id] = nil
            self?.checkIdle()
        }
        viewer.closeAfterSending()
    }

    /// A session as `list` gives it. A delegate's kept reply goes only
    /// there, for a caller that asks after the report went by.
    private func listing(_ pane: Pane.ID, _ running: Running) -> ControlEvent.Session {
        let session = running.session
        return ControlEvent.Session(
            pane: pane, reports: reports.latest(for: pane), folder: session.folder, title: session.title,
            agent: running.agent, size: session.size, sizeOwner: session.sizeOwner,
            madeRemotely: running.madeRemotely ? true : nil, delegation: running.delegation,
            takenOver: running.takenOver ? true : nil)
    }

    /// A session as the connections that watch are told of it: without a
    /// reply, which they heard as it arrived, rather than up to 32KB again
    /// each time a title changes.
    private func announcement(_ pane: Pane.ID, _ running: Running) -> ControlEvent.Session {
        var listed = listing(pane, running)
        listed.reports = listed.reports.map(\.withoutReply)
        return listed
    }

    private func announceStart(of pane: Pane.ID) {
        guard let running = sessions[pane] else { return }
        let listed = announcement(pane, running)
        sessions[pane]?.announced = listed
        send(.started(listed), to: watchers)
    }

    /// Tells the connections that watch how `pane`'s session is listed now,
    /// unless that is what they were last told. One that has not taken what
    /// it was sent is told later, and once: a title changes for as long as
    /// an agent works, and what waited for a watcher that had stopped
    /// reading would have no bound.
    private func announceChange(of pane: Pane.ID) {
        // Before its start is announced, a change is part of the start.
        guard let running = sessions[pane], let announced = running.announced else { return }
        let listed = announcement(pane, running)
        guard listed != announced else { return }
        sessions[pane]?.announced = listed
        var current: [DaemonConnection] = []
        for (id, control) in controls where control.watches {
            if control.connection.pendingCount > 0 {
                controls[id]?.behindOn.insert(pane)
            } else {
                current.append(control.connection)
            }
        }
        send(.changed(listed), to: current)
    }

    /// Tells a connection that has taken everything it was sent where each
    /// session that changed meanwhile came to rest.
    private func catchUp(_ id: ObjectIdentifier) {
        guard let control = controls[id], !control.behindOn.isEmpty else { return }
        // First: sending drains, which comes back through here.
        controls[id]?.behindOn = []
        for pane in control.behindOn {
            guard let listed = sessions[pane]?.announced else { continue }
            send(.changed(listed), to: [control.connection])
        }
    }

    // MARK: Control connections

    /// Takes `connection` as a control connection, answering its requests
    /// and passing on reports as they arrive, whatever others are open.
    private func serve(_ connection: DaemonConnection, opening frame: DaemonFrame) {
        let id = ObjectIdentifier(connection)
        controls[id] = Control(connection: connection)
        connection.onFrame = { [weak self, weak connection] frame in
            guard let self, let connection else { return }
            receive(frame, from: connection)
        }
        connection.onClose = { [weak self] in
            self?.controls[id] = nil
            self?.settleQuestions(of: id)
            self?.checkIdle()
        }
        connection.onDrain = { [weak self] in self?.catchUp(id) }
        receive(frame, from: connection)
    }

    private func receive(_ frame: DaemonFrame, from connection: DaemonConnection) {
        guard frame.kind == .control, let request = try? frame.decode(ControlRequest.self) else {
            Logger.daemon.error("closing a control connection that sent something else")
            connection.close()
            return
        }
        switch request {
        case .list:
            let live = sessions.map { listing($0.key, $0.value) }
            send(.sessions(live, supports: Self.features), to: [connection])
        case .end(let pane):
            sessions[pane]?.session.hangUp()
        case .endAll:
            for running in sessions.values { running.session.hangUp() }
        case .watch:
            controls[ObjectIdentifier(connection)]?.watches = true
        case .create(let request):
            create(request)
        case .claim(let pane):
            sessions[pane]?.session.claimForPane()
        case .colors(let colors):
            self.colors = colors
            for running in sessions.values { running.session.paneColors = colors }
        case .paste(let pane, let text):
            guard sessions[pane] != nil else { return }
            sessions[pane]?.expectsTurn = true
            sessions[pane]?.session.paste(text)
        case .screen(let pane, let rows):
            send(.screen(pane: pane, text: sessions[pane]?.session.screen(rows: rows)), to: [connection])
        case .confirms:
            confirmer = ObjectIdentifier(connection)
        case .confirm(let question):
            ask(question, for: connection)
        case .decide(let pane, let allowed):
            guard ObjectIdentifier(connection) == confirmer, let asker = questions.removeValue(forKey: pane),
                let agent = controls[asker]?.connection
            else { return }
            send(.confirmed(pane: pane, answer: allowed ? .allowed : .declined), to: [agent])
        case .host, .agents, .folders, .listing:
            Logger.daemon.error("closing a control connection that asked what only beam-serve answers")
            connection.close()
        }
    }

    /// Puts an agent's question to Beam, which asks the user, or answers it
    /// at once when no Beam that asks is connected.
    private func ask(_ question: DelegateQuestion, for agent: DaemonConnection) {
        guard let confirmer, let beam = controls[confirmer]?.connection else {
            send(.confirmed(pane: question.pane, answer: .unavailable), to: [agent])
            return
        }
        questions[question.pane] = ObjectIdentifier(agent)
        send(.confirm(question), to: [beam])
    }

    /// A control connection has gone. Beam's leaves every question open
    /// unanswerable; an agent's withdraws the questions it asked.
    private func settleQuestions(of id: ObjectIdentifier) {
        if id == confirmer {
            confirmer = nil
            let unanswered = questions
            questions = [:]
            for (pane, asker) in unanswered {
                guard let agent = controls[asker]?.connection else { continue }
                send(.confirmed(pane: pane, answer: .unavailable), to: [agent])
            }
        }
        for (pane, asker) in questions where asker == id {
            questions[pane] = nil
            guard let confirmer, let beam = controls[confirmer]?.connection else { continue }
            send(.confirmed(pane: pane, answer: .withdrawn), to: [beam])
        }
    }

    /// Keeps a report from a live session's agent and passes it on to every
    /// control connection. A report for any other pane comes from one that
    /// has gone.
    private func record(_ frame: DaemonFrame) {
        guard let report = try? frame.decode(AgentReport.self) else {
            Logger.daemon.error("dropping a report that is not one")
            return
        }
        guard let running = sessions[report.pane] else { return }
        let before = reports.latest(for: report.pane).last?.event
        reports.record(report)
        // Passed on below, so it is no news of the session after that.
        sessions[report.pane]?.announced?.reports = reports.latest(for: report.pane).map(\.withoutReply)
        send(.report(report), to: controls.values.map(\.connection))
        guard running.delegation != nil, report.event == .working, Self.startsTurn(after: before) else { return }
        if running.expectsTurn {
            sessions[report.pane]?.expectsTurn = false
        } else if !running.takenOver {
            sessions[report.pane]?.takenOver = true
            announceChange(of: report.pane)
        }
    }

    /// Whether an agent that reports it is working has started a new turn,
    /// rather than carried on with one, after reporting `last`.
    private static func startsTurn(after last: AgentReport.Event?) -> Bool {
        switch last {
        case .working, .waiting: false
        case nil, .started, .done, .idle, .ended: true
        }
    }

    /// The connections that asked to hear sessions start, change and end.
    /// An older Beam hangs up on an event it cannot read, so no other is
    /// sent one.
    private var watchers: [DaemonConnection] {
        controls.values.filter(\.watches).map(\.connection)
    }

    private func send(_ event: ControlEvent, to connections: [DaemonConnection]) {
        do {
            let bytes = try DaemonFrame(.control, encoding: event).bytes
            for connection in connections { connection.send(bytes) }
        } catch {
            Logger.daemon.error("could not encode an event: \(String(describing: error), privacy: .public)")
        }
    }

    private func checkIdle() {
        guard sessions.isEmpty, connections.isEmpty, controls.isEmpty, leaving.isEmpty else { return }
        onIdle?()
    }
}
