import Foundation
import Network
import Testing

/// A device's socket to a server on this machine: what it has been sent, and
/// a way to wait for more.
@MainActor
final class TestSocket {
    private let connection: NWConnection
    /// Everything it has read, and how much of that `take` has handed over.
    private var received: [UInt8] = []
    private var taken = 0
    /// Set once the server has hung up and all sent before that is read.
    private(set) var isClosed = false
    /// Whether it asks for what arrives. One that does not leaves it to
    /// pile up in the network, as a device that has stopped reading does.
    private var reads = true
    private var asking = false
    private let changes = Changes()

    init(port: UInt16) {
        let port = NWEndpoint.Port(rawValue: port) ?? .any
        connection = NWConnection(host: .ipv4(.loopback), port: port, using: .tcp)
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                switch state {
                case .failed, .cancelled: self?.ended()
                default: break
                }
            }
        }
        connection.start(queue: .main)
        ask()
    }

    isolated deinit {
        connection.cancel()
    }

    var receivedCount: Int { received.count }

    /// What has arrived since it was last asked.
    func take() -> [UInt8] {
        defer { taken = received.count }
        return Array(received[taken...])
    }

    func send(_ bytes: [UInt8]) {
        connection.send(content: Data(bytes), completion: .idempotent)
    }

    func close() {
        connection.cancel()
    }

    /// Stops reading. What is already asked for may still arrive.
    func pause() {
        reads = false
    }

    func resume() {
        reads = true
        ask()
    }

    /// Whether `condition` came to hold. Gives up once the server has hung
    /// up without it.
    @discardableResult
    func wait(
        for what: String, sourceLocation: SourceLocation = #_sourceLocation, until condition: () -> Bool
    ) async -> Bool {
        await changes.wait(for: what, unless: { isClosed }, sourceLocation: sourceLocation, until: condition)
    }

    private func ask() {
        guard !isClosed, reads, !asking else { return }
        asking = true
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) {
            [weak self] content, _, isComplete, error in
            MainActor.assumeIsolated { self?.took(content, isOver: isComplete || error != nil) }
        }
    }

    private func took(_ content: Data?, isOver: Bool) {
        asking = false
        if let content { received += content }
        if isOver {
            ended()
        } else {
            ask()
        }
        changes.mark()
    }

    private func ended() {
        isClosed = true
        changes.mark()
    }
}
