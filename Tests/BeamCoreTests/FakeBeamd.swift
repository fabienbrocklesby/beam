import BeamCore
import BeamProtocol
import Darwin
import Dispatch
import Foundation

/// A beamd that answers as a test says: a real socket in a folder of its
/// own, each connection read as beamd reads a control connection. It keeps
/// sessions and their reports as beamd does, starts a session for `create`
/// and ends one for `end`, and leaves every other request to `onRequest`.
@MainActor
final class FakeBeamd {
    let path: String
    /// Its own folder, removed with it.
    let directory: URL
    private let listener: any DispatchSourceRead
    private var connections: [DaemonConnection] = []
    private var reports = AgentReports()
    /// Every request, in the order they arrived.
    private(set) var requests: [ControlRequest] = []
    /// How many connections have closed.
    private(set) var closed = 0
    let changes = Changes()
    /// Its sessions, listed with the reports kept for each.
    var sessions: [ControlEvent.Session] = []
    var supports: Set<ControlRequest.Feature> = [
        .watch, .create, .claim, .colors, .view, .delegation, .paste, .screen, .confirm,
    ]
    /// When set, a `create` starts nothing, as beamd does when the shell
    /// cannot start.
    var failsToCreate = false
    /// Each request, with the connection it came on, once it is handled.
    var onRequest: ((ControlRequest, DaemonConnection) -> Void)?
    /// A session `create` started, once a `list` has shown it: the moment
    /// its agent starts to report.
    var onListed: ((Pane.ID) -> Void)?
    private var unlisted: [Pane.ID] = []

    init() throws {
        // Short, so the socket's path fits an address.
        directory = FileManager.default.temporaryDirectory.appending(path: "bm-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        path = directory.appending(path: "s").path
        let socket = try DaemonSocket.listen(at: path)
        listener = DispatchSource.makeReadSource(fileDescriptor: socket, queue: .main)
        listener.setCancelHandler { close(socket) }
        listener.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.accept(socket) }
        }
        listener.resume()
    }

    isolated deinit {
        listener.cancel()
        for connection in connections { connection.close() }
        try? FileManager.default.removeItem(at: directory)
    }

    func send(_ event: ControlEvent, to connection: DaemonConnection) {
        guard let frame = try? DaemonFrame(.control, encoding: event) else { return }
        connection.send(frame.bytes)
    }

    /// Sends `event` to every connection, as beamd passes a report on.
    func broadcast(_ event: ControlEvent) {
        for connection in connections { send(event, to: connection) }
    }

    /// What the hook of `pane`'s agent reports: kept, and passed on.
    func report(_ event: AgentReport.Event, from pane: Pane.ID, agent: Agent = .codex, reply: String? = nil) {
        let report = AgentReport(pane: pane, agent: agent, event: event, reply: reply)
        reports.record(report)
        broadcast(.report(report))
    }

    /// How many times `request` has arrived.
    func count(_ request: ControlRequest) -> Int {
        requests.count { $0 == request }
    }

    /// The requests of one kind, in order.
    func requests<Value>(_ pick: (ControlRequest) -> Value?) -> [Value] {
        requests.compactMap(pick)
    }

    private func accept(_ socket: Int32) {
        while true {
            let descriptor = Darwin.accept(socket, nil, nil)
            guard descriptor >= 0 else { return }
            let connection = DaemonConnection(descriptor: descriptor)
            connections.append(connection)
            connection.onFrame = { [weak self, weak connection] frame in
                guard let self, let connection, let request = try? frame.decode(ControlRequest.self) else { return }
                requests.append(request)
                handle(request, from: connection)
                onRequest?(request, connection)
                changes.mark()
            }
            connection.onClose = { [weak self, weak connection] in
                self?.connections.removeAll { $0 === connection }
                self?.closed += 1
                self?.changes.mark()
            }
        }
    }

    private func handle(_ request: ControlRequest, from connection: DaemonConnection) {
        switch request {
        case .list:
            let listed = sessions.map { session in
                var session = session
                session.reports = reports.latest(for: session.pane)
                return session
            }
            send(.sessions(listed, supports: supports), to: connection)
            let shown = unlisted
            unlisted = []
            for pane in shown { onListed?(pane) }
        case .create(let create):
            guard !failsToCreate, !sessions.contains(where: { $0.pane == create.pane }) else { return }
            let session = ControlEvent.Session(
                pane: create.pane, reports: [], folder: create.folder, agent: create.agent, size: create.size,
                madeRemotely: true, delegation: create.delegation)
            sessions.append(session)
            unlisted.append(create.pane)
            broadcast(.started(session))
        case .end(let pane):
            sessions.removeAll { $0.pane == pane }
            reports.forget(pane)
            broadcast(.ended(pane: pane))
        default:
            break
        }
    }
}
