import BeamCore
import BeamProtocol
import Darwin
import Foundation
import Testing

@testable import BeamDaemon

/// A beamd in this process, on a socket in a folder of its own, whose
/// sessions run a `TestShell`.
@MainActor
final class TestBeamd {
    let path: String
    let shell: TestShell
    private let daemon: Daemon
    /// Marked each time it has no session and nobody connected.
    private let idle = Changes()

    init() throws {
        shell = try TestShell()
        // As beamd's entry point does. A connection whose peer has already
        // gone cannot be told to keep the signal to itself.
        signal(SIGPIPE, SIG_IGN)
        path = shell.home.appending(path: "s").path
        daemon = Daemon(listener: try DaemonSocket.listen(at: path))
        daemon.onIdle = { [idle] in idle.mark() }
    }

    /// Starts a session that runs the test shell, and returns once beamd
    /// lists it, so a view of it finds it there.
    func session(size: WindowSize = WindowSize(columns: 80, rows: 24, width: 800, height: 480)) async throws -> PaneID {
        let pane = PaneID()
        let create = ControlRequest.Create(
            pane: pane, folder: shell.home.path, environment: shell.environment, size: size)
        let control = DaemonConnection(descriptor: try DaemonSocket.connect(to: path))
        defer { control.close() }
        var listed = false
        let changes = Changes()
        control.onFrame = { frame in
            if case .sessions(let sessions, _) = try? frame.decode(ControlEvent.self) {
                listed = sessions.contains { $0.pane == pane }
            }
            changes.mark()
        }
        control.send(try DaemonFrame(.control, encoding: ControlRequest.create(create)).bytes)
        // Answered after the create is done: one connection is read in order.
        control.send(try DaemonFrame(.control, encoding: ControlRequest.list).bytes)
        await changes.wait(for: "beamd to list the session") { listed }
        return pane
    }

    /// Ends `pane`'s session, as closing its pane would.
    func end(_ pane: PaneID) throws {
        let control = DaemonConnection(descriptor: try DaemonSocket.connect(to: path))
        control.send(try DaemonFrame(.control, encoding: ControlRequest.end(pane: pane)).bytes)
        control.closeAfterSending()
    }

    /// Ends every session and waits until beamd has nothing left, so no
    /// shell outlives the test.
    func stop() async throws {
        let before = idle.count
        let last = DaemonConnection(descriptor: try DaemonSocket.connect(to: path))
        last.send(try DaemonFrame(.control, encoding: ControlRequest.endAll).bytes)
        last.closeAfterSending()
        await idle.wait(for: "beamd to have nothing left") { idle.count > before }
        shell.remove()
    }
}

/// Runs `body` against a beamd of its own, then ends its sessions.
@MainActor
func withBeamd(_ body: (TestBeamd) async throws -> Void) async throws {
    let beamd = try TestBeamd()
    var failure: (any Error)?
    do {
        try await body(beamd)
    } catch {
        failure = error
    }
    try await beamd.stop()
    if let failure { throw failure }
}
