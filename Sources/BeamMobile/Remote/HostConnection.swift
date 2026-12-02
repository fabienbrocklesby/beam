import BeamProtocol
import Foundation
import Network
import os

/// The phone's connection to its Mac: a `HostLink` over TCP.
///
/// It dials every address the Mac offered at once and keeps the first that
/// connects. A dial that waits is left to wait, since Network.framework tries
/// it again as the network changes, and the first connection after install
/// waits ("Network is down") on the local network prompt until it is
/// allowed. A dial refused is given up: a Mac that answers with nothing
/// listening has said beam-serve is not running, and waiting on the network
/// would not change that.
///
/// A connection that ends is not an error: every lock of the phone ends one,
/// and the Mac takes it as the phone being away.
final class HostConnection {
    /// The Mac's sessions, as they are now.
    var onSessions: (([ControlEvent.Session]) -> Void)?
    /// The Mac would not have this phone, and why.
    var onRefused: ((HostReply.Refusal) -> Void)?
    /// The connection is over, for whatever reason, and nothing more will be
    /// said. Not called after `cancel`.
    var onClose: (() -> Void)?
    /// What the session on show sent, for whoever shows it.
    var onView: ((HostLink.Event) -> Void)?

    private let link: HostLink
    private let addresses: [PairingOffer.Address]
    /// The dials still trying.
    private var dials: [NWConnection] = []
    /// The dial that connected.
    private var connection: NWConnection?
    private var isOver = false

    init(
        key: NoiseHandshake.PrivateKey, host: NoiseHandshake.PublicKey, addresses: [PairingOffer.Address],
        hello: ClientHello
    ) {
        link = HostLink(key: key, host: host, hello: hello)
        self.addresses = addresses
    }

    func start() {
        for address in addresses {
            guard let port = NWEndpoint.Port(rawValue: address.port) else { continue }
            let dial = NWConnection(host: NWEndpoint.Host(address.host), port: port, using: .tcp)
            // Called on the main queue, which it is started on.
            dial.stateUpdateHandler = { [weak self, weak dial] state in
                MainActor.assumeIsolated {
                    guard let self, let dial else { return }
                    self.dial(dial, became: state)
                }
            }
            dials.append(dial)
            dial.start(queue: .main)
        }
        if dials.isEmpty { end() }
    }

    /// Ends the connection without telling `onClose`.
    func cancel() {
        onClose = nil
        end()
    }

    /// Shows `pane`'s session at `size`. The one on show before it closes.
    func view(_ pane: PaneID, size: WindowSize, colors: TerminalColors?, scrollback: Int) {
        send(link.view(pane, size: size, colors: colors, scrollback: scrollback))
    }

    func closeView() {
        send(link.closeView())
    }

    func type(_ input: [UInt8]) {
        send(link.type(input))
    }

    func resize(to size: WindowSize) {
        send(link.resize(to: size))
    }

    func claim() {
        send(link.claim())
    }

    private func dial(_ dial: NWConnection, became state: NWConnection.State) {
        switch state {
        case .ready:
            guard connection == nil, !isOver else { return }
            connection = dial
            for other in dials where other !== dial { other.cancel() }
            dials = []
            do {
                send(try link.start())
            } catch {
                Logger.app.error("No hello: \(error)")
                return end()
            }
            receive()
        case .waiting(.posix(.ECONNREFUSED)):
            Logger.app.info("The Mac refused the connection")
            dial.cancel()
        case .waiting(let error):
            Logger.app.info("Waiting to reach the Mac: \(error)")
        case .failed(let error):
            Logger.app.info("The connection to the Mac ended: \(error)")
            dial.cancel()
        case .cancelled:
            if dial === connection {
                end()
            } else {
                dials.removeAll { $0 === dial }
                if connection == nil, dials.isEmpty { end() }
            }
        case .setup, .preparing:
            break
        @unknown default:
            break
        }
    }

    private func receive() {
        // Called on the main queue, which the connection was started on.
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 65536) {
            [weak self] content, _, isComplete, error in
            MainActor.assumeIsolated { self?.received(content, isComplete: isComplete || error != nil) }
        }
    }

    private func received(_ content: Data?, isComplete: Bool) {
        guard !isOver else { return }
        if let content, !content.isEmpty {
            let step = link.receive(content)
            send(step.bytes)
            for event in step.events {
                deliver(event)
            }
            if step.isOver { return end() }
        }
        if isComplete {
            end()
        } else if !isOver {
            receive()
        }
    }

    private func deliver(_ event: HostLink.Event) {
        switch event {
        case .sessions(let sessions): onSessions?(sessions)
        case .refused(let refusal): onRefused?(refusal)
        case .view, .viewClosed: onView?(event)
        }
    }

    private func send(_ bytes: [UInt8]) {
        guard !bytes.isEmpty, let connection else { return }
        connection.send(content: Data(bytes), completion: .idempotent)
    }

    private func end() {
        guard !isOver else { return }
        isOver = true
        link.end()
        connection?.cancel()
        connection = nil
        for dial in dials { dial.cancel() }
        dials = []
        let onClose = self.onClose
        self.onClose = nil
        onClose?()
    }
}
