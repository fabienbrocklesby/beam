import BeamCore
import BeamProtocol
import Testing

@testable import BeamDaemon

/// The harness itself, where it has let other tests down.
@MainActor
@Suite(.timeLimit(.minutes(2)))
struct PeerTests {
    // Tests share a process, and a shell one of them starts inherits every
    // descriptor not marked otherwise. A peer's end held open by such a shell
    // is not seen to close until that shell exits, which fails whatever test
    // waits on it whenever another one is slow.
    @Test func aPeersCloseIsSeenWhileAShellStartedSinceStillRuns() async throws {
        let (peer, connection) = try Peer.pair()
        let closed = Changes()
        connection.onClose = { closed.mark() }
        let shell = try TestShell()
        defer { shell.remove() }
        let session = try Session(
            pane: Pane.ID(), size: WindowSize(columns: 80, rows: 24, width: 800, height: 480),
            environment: shell.environment, directory: shell.home.path)
        let ended = Changes()
        session.onEnd = { ended.mark() }

        peer.close()
        await closed.wait(for: "the connection to see its peer go") { closed.count > 0 }
        session.hangUp()
        await ended.wait(for: "the shell to go") { ended.count > 0 }
    }
}
