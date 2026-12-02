import BeamProtocol
import Foundation
import Testing

/// A phone as the app makes one: a `HostLink` on a socket to a server on
/// this machine, sending what the link gives it and keeping what it heard.
@MainActor
final class TestPhone {
    typealias Key = NoiseHandshake.PrivateKey

    let link: HostLink
    private let socket: TestSocket
    /// Everything the link has said, in order.
    private(set) var events: [HostLink.Event] = []
    /// Set once the link is over: the phone has hung up.
    private(set) var isOver = false

    /// A phone of `key` that has said its hello to the host of `host` on
    /// `port`.
    init(key: Key, host: NoiseHandshake.PublicKey, port: UInt16, hello: ClientHello = ClientHello()) throws {
        link = HostLink(key: key, host: host, hello: hello)
        socket = TestSocket(port: port)
        send(try link.start())
    }

    func send(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        socket.send(bytes)
    }

    func hangUp() {
        socket.close()
    }

    /// Whether `condition` came to hold, taking what arrives meanwhile.
    @discardableResult
    func wait(
        for what: String, sourceLocation: SourceLocation = #_sourceLocation, until condition: () -> Bool
    ) async -> Bool {
        await socket.wait(for: what, sourceLocation: sourceLocation) {
            take()
            return condition()
        }
    }

    private func take() {
        let received = socket.take()
        guard !isOver, !received.isEmpty else { return }
        let step = link.receive(received)
        send(step.bytes)
        events += step.events
        if step.isOver {
            isOver = true
            socket.close()
        }
    }

    /// Each list of the host's sessions the link has given, oldest first.
    var lists: [[ControlEvent.Session]] {
        events.compactMap { event in
            guard case .sessions(let sessions) = event else { return nil }
            return sessions
        }
    }

    /// The panes of the latest list, or nil before the first.
    var panes: [PaneID]? {
        lists.last.map { $0.map(\.pane) }
    }

    /// What the views have shown, in order.
    var view: [ViewEvent] {
        events.compactMap { event in
            guard case .view(let event) = event else { return nil }
            return event
        }
    }

    /// What the views have printed.
    var text: String {
        var output: [UInt8] = []
        for case .output(let bytes) in view {
            output += bytes
        }
        return String(decoding: output, as: UTF8.self)
    }

    /// Waits until the views have printed `text`.
    @discardableResult
    func see(_ text: String, sourceLocation: SourceLocation = #_sourceLocation) async -> Bool {
        await wait(for: "\"\(text)\"", sourceLocation: sourceLocation) { self.text.contains(text) }
    }

    /// Waits for the host's first list of sessions and the one after the
    /// link has started to watch, so a change from here on is heard.
    @discardableResult
    func watching(sourceLocation: SourceLocation = #_sourceLocation) async -> Bool {
        await wait(for: "the list after the watch", sourceLocation: sourceLocation) { lists.count >= 2 }
    }
}
