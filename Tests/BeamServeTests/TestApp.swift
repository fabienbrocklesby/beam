import BeamCore
import BeamProtocol
import Darwin
import Foundation
import Testing

@testable import BeamServe

/// Beam's end of beam-serve's socket, with a listener on it that answers
/// for `host`, its Mac called Studio at 127.0.0.1.
@MainActor
final class TestApp {
    static let build = ServeBuild(path: "/Applications/Beam.app/Contents/Helpers/beam-serve", hash: "0a1b")

    let path: String
    let listener: ServeSocketListener
    private let connection: DaemonConnection
    private let changes: Changes
    /// Everything beam-serve has told it, in order.
    private(set) var events: [ServeEvent] = []

    init(serving host: TestHost) throws {
        // A socket's path has to fit in 104 bytes.
        path = FileManager.default.temporaryDirectory.appending(path: "bs-\(UUID().uuidString.prefix(8))").path
        let listener = ServeSocketListener(
            listener: try DaemonSocket.listen(at: path), build: Self.build, server: host.server,
            name: DeviceName("Studio"),
            addresses: { [PairingOffer.Address(host: "127.0.0.1", port: $0)].compactMap { $0 } })
        self.listener = listener
        changes = host.changes
        host.server.onChange = { [changes, weak listener] in
            changes.mark()
            listener?.changed()
        }
        connection = DaemonConnection(descriptor: try DaemonSocket.connect(to: path))
        connection.onFrame = { [weak self, changes] frame in
            if let event = try? frame.decode(ServeEvent.self) { self?.events.append(event) }
            changes.mark()
        }
        connection.onClose = { [changes] in changes.mark() }
    }

    func ask(_ request: ServeRequest) throws {
        connection.send(try DaemonFrame(.control, encoding: request).bytes)
    }

    /// What beam-serve says first after `request`. Nil when it says nothing,
    /// which is recorded.
    func answer(to request: ServeRequest, sourceLocation: SourceLocation = #_sourceLocation) async throws
        -> ServeEvent?
    {
        let before = events.count
        try ask(request)
        guard await changes.wait(for: "an answer", sourceLocation: sourceLocation, until: { events.count > before })
        else { return nil }
        return events[before]
    }

    func stop() {
        connection.close()
        listener.stop()
        unlink(path)
    }
}
