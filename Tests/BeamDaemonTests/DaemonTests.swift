import BeamCore
import Darwin
import Foundation
import Testing

@testable import BeamDaemon

/// beamd's connections, against a `Daemon` of its own in this process: a real
/// socket in a folder of its own, and sessions that run a `TestShell`.
@MainActor
@Suite(.timeLimit(.minutes(2)))
struct DaemonTests {
    private let mac = WindowSize(columns: 80, rows: 24, width: 800, height: 480)
    private let phone = WindowSize(columns: 51, rows: 30, width: 408, height: 510)

    /// A beamd under test, and what its clients need to reach it.
    @MainActor
    private struct Beamd {
        /// Its socket.
        let path: String
        let shell: TestShell
        /// Marked each time it has no session and nobody connected.
        let idle: Changes

        /// Beam's connection, opened as Beam opens it: by asking for the
        /// sessions.
        func control() throws -> Peer {
            let beam = try Peer(connectingTo: path)
            try beam.send(.list)
            return beam
        }

        /// A pane's terminal, attached through beam-attach's frame and past
        /// its shell's start. Starts the pane's session if it has none.
        func pane(_ pane: Pane.ID, size: WindowSize) async throws -> Peer {
            let terminal = try Peer(connectingTo: path)
            let request = AttachRequest(
                pane: pane, size: size, workingDirectory: shell.home.path, environment: shell.environment)
            terminal.send(DaemonFrame(.attach, payload: request.payload))
            await terminal.wait(for: "the shell to start") { terminal.text.contains("ready") }
            return terminal
        }

        /// What `beam hook` does for an agent.
        func report(_ report: AgentReport) throws {
            try DaemonSocket.send(try DaemonFrame(.report, encoding: report), to: path)
        }
    }

    /// Runs `body` against a beamd of its own, then ends its sessions and
    /// waits until it has nothing left, so no shell outlives the test.
    private func withDaemon(_ body: (Beamd) async throws -> Void) async throws {
        let shell = try TestShell()
        defer { shell.remove() }
        let path = shell.home.appending(path: "s").path
        let daemon = Daemon(listener: try DaemonSocket.listen(at: path))
        let idle = Changes()
        daemon.onIdle = { idle.mark() }
        var failure: (any Error)?
        do {
            try await body(Beamd(path: path, shell: shell, idle: idle))
        } catch {
            failure = error
        }
        let before = idle.count
        let last = try Peer(connectingTo: path)
        try last.send(.endAll)
        last.close()
        await idle.wait(for: "beamd to have nothing left") { idle.count > before }
        if let failure { throw failure }
    }

    /// The sessions in the `index`th answer `beam` was given.
    private func sessions(in beam: Peer, answer index: Int = 0) -> [ControlEvent.Session]? {
        let answers = beam.controlEvents.compactMap { event -> [ControlEvent.Session]? in
            guard case .sessions(let sessions, _) = event else { return nil }
            return sessions
        }
        return answers.indices.contains(index) ? answers[index] : nil
    }

    // MARK: What beamd has always done

    @Test func aPaneThatAttachesStartsItsSessionAndBeamIsToldOfIt() async throws {
        try await withDaemon { beamd in
            let empty = try beamd.control()
            await empty.wait(for: "beamd's answer") { sessions(in: empty) != nil }
            #expect(sessions(in: empty) == [])

            let id = Pane.ID()
            let pane = try await beamd.pane(id, size: mac)
            #expect(pane.received.starts(with: ReplaySequence.reset))
            let beam = try beamd.control()
            await beam.wait(for: "beamd's answer") { sessions(in: beam) != nil }
            #expect(sessions(in: beam)?.map(\.pane) == [id])
        }
    }

    // The pane's terminal comes and goes with Beam. The session stays.
    @Test func aSessionOutlivesItsPaneAndIsGivenBackToIt() async throws {
        try await withDaemon { beamd in
            let id = Pane.ID()
            let first = try await beamd.pane(id, size: mac)
            first.type("echo $((6 * 7))\n")
            await first.wait(for: "its output") { first.text.contains("42\r\n") }
            first.close()

            let second = try await beamd.pane(id, size: mac)
            #expect(second.text.contains("42"))
            let beam = try beamd.control()
            await beam.wait(for: "beamd's answer") { sessions(in: beam) != nil }
            #expect(sessions(in: beam)?.count == 1)
        }
    }

    @Test func aReportFromALiveSessionsAgentIsKeptAndPassedOn() async throws {
        try await withDaemon { beamd in
            let id = Pane.ID()
            let pane = try await beamd.pane(id, size: mac)
            let beam = try beamd.control()
            await beam.wait(for: "beamd's answer") { sessions(in: beam) != nil }

            let report = AgentReport(pane: id, agent: .claude, event: .waiting(message: "Needs your permission"))
            try beamd.report(report)
            await beam.wait(for: "the report") { beam.controlEvents.contains(.report(report)) }

            // A Beam that starts later still hears what the agent last said.
            let later = try beamd.control()
            await later.wait(for: "beamd's answer") { sessions(in: later) != nil }
            #expect(sessions(in: later)?.first?.reports == [report])
            #expect(!pane.isClosed)
        }
    }

    @Test func endHangsUpASessionAndItsPaneCloses() async throws {
        try await withDaemon { beamd in
            let id = Pane.ID()
            let pane = try await beamd.pane(id, size: mac)
            let kept = try await beamd.pane(Pane.ID(), size: mac)
            let beam = try beamd.control()
            try beam.send(.end(pane: id))
            await pane.wait(for: "its session to end") { pane.isClosed }
            try beam.send(.list)
            await beam.wait(for: "beamd's second answer") { sessions(in: beam, answer: 1) != nil }
            #expect(sessions(in: beam, answer: 1)?.count == 1)
            #expect(!kept.isClosed)
        }
    }

    @Test func beamdHasNothingLeftOnceItsSessionsAndConnectionsHaveGone() async throws {
        try await withDaemon { beamd in
            let pane = try await beamd.pane(Pane.ID(), size: mac)
            let beam = try beamd.control()
            await beam.wait(for: "beamd's answer") { sessions(in: beam) != nil }
            #expect(beamd.idle.count == 0)
            beam.close()
            pane.type("exit\n")
            await pane.wait(for: "its session to end") { pane.isClosed }
            await beamd.idle.wait(for: "beamd to have nothing left") { beamd.idle.count > 0 }
        }
    }

    // Neither side forgives: a connection that says what beamd cannot read
    // is closed, as is one that opens with a frame that opens nothing.
    @Test func aConnectionBeamdCannotReadIsClosed() async throws {
        try await withDaemon { beamd in
            let stranger = try Peer(connectingTo: beamd.path)
            stranger.send(DaemonFrame(.control, payload: Array("nonsense".utf8)))
            await stranger.wait(for: "to be closed") { stranger.isClosed }
            let typist = try Peer(connectingTo: beamd.path)
            typist.type("ls\n")
            await typist.wait(for: "to be closed") { typist.isClosed }
        }
    }
}
