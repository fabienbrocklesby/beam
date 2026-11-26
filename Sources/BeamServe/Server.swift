import BeamProtocol
import Foundation
import Network
import os

/// beam-serve's door: it listens for devices, and lets each onto a channel
/// by `DeviceAccess`'s rules, or tells it why not.
///
/// Whoever reaches the port is a stranger until a channel message of theirs
/// has opened, and the limits are on what a stranger can make the host hold:
/// how many connections may wait to be confirmed and for how long, and how
/// many channels one device keeps.
final class Server {
    struct Limits {
        /// Connections that have not been confirmed, at once. Past it the
        /// oldest goes: a device that is there confirms in a moment.
        var waiting = 32
        /// How long a connection has to be confirmed. It runs past the
        /// hello: a copied hello is answered, and then waits for a channel
        /// message that never comes.
        var confirmation: TimeInterval = 10
        /// Channels one device keeps. A phone that locks leaves one behind
        /// each time, and the host hears late, so past it the oldest goes.
        var channels = 4
    }

    private let key: NoiseHandshake.PrivateKey
    private let listener: NWListener
    private let limits: Limits
    private let save: (PairedDevices) -> Void
    /// False when the list of devices could not be read. Nobody can then
    /// pair, so the list never changes and nothing is written in its place:
    /// a new list written over one that did not read would unpair every
    /// device in it.
    private let listWasRead: Bool
    private var access: DeviceAccess
    private var connections: [ObjectIdentifier: DeviceConnection] = [:]
    /// Those not yet confirmed, oldest first.
    private var waiting: [ObjectIdentifier] = []
    /// Those confirmed, oldest first.
    private var confirmed: [ObjectIdentifier] = []
    /// Once it listens, with its port.
    var onReady: ((UInt16) -> Void)?
    /// Each time the devices or the code on show may have changed.
    var onChange: (() -> Void)?

    /// Serves `listener`, answering as `key`. `devices` is the list as it
    /// was read, nil when it could not be, and `save` is handed the list
    /// each time it changes.
    init(
        key: NoiseHandshake.PrivateKey, devices: PairedDevices?, listener: NWListener, limits: Limits = Limits(),
        save: @escaping (PairedDevices) -> Void
    ) {
        self.key = key
        self.listener = listener
        self.limits = limits
        self.save = save
        listWasRead = devices != nil
        access = DeviceAccess(devices: devices ?? PairedDevices())
    }

    var devices: PairedDevices { access.devices }

    /// The code on show, if one is.
    var invitation: PairingInvitation? { access.invitation }

    func start() {
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated { self?.accept(connection) }
        }
        listener.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated { self?.listenerChanged(to: state) }
        }
        listener.start(queue: .main)
    }

    func stop() {
        listener.cancel()
        for connection in connections.values { connection.close() }
    }

    /// Starts showing a new code. Nil when the list of devices could not be
    /// read, since whoever paired could not be written down.
    func invite() -> PairingInvitation? {
        guard listWasRead else { return nil }
        let invitation = access.invite(now: Date())
        onChange?()
        return invitation
    }

    func withdraw() {
        access.withdraw()
        onChange?()
    }

    /// Forgets the device and hangs up on it: revoking stops only its next
    /// handshake, and a channel it has open would go on.
    func revoke(_ device: NoiseHandshake.PublicKey) {
        guard access.devices.revoke(device) != nil else { return }
        changed()
        for connection in connections.values where connection.link.device.map(Self.bytes) == Self.bytes(device) {
            connection.close()
        }
    }

    private static func bytes(_ key: NoiseHandshake.PublicKey) -> [UInt8] {
        Array(key.rawRepresentation)
    }

    private func listenerChanged(to state: NWListener.State) {
        switch state {
        case .ready:
            guard let port = listener.port?.rawValue else { return }
            Logger.serve.info("listening on port \(port)")
            onReady?(port)
        case .failed(let error):
            Logger.serve.fault("the listener failed: \(String(describing: error), privacy: .public)")
        default:
            break
        }
    }

    private func accept(_ accepted: NWConnection) {
        let connection = DeviceConnection(accepted, link: DeviceLink(key: key))
        let id = ObjectIdentifier(connection)
        connections[id] = connection
        waiting.append(id)
        connection.onBytes = { [weak self, weak connection] bytes in
            guard let self, let connection else { return }
            receive(bytes, from: connection)
        }
        connection.onClose = { [weak self] in
            self?.connections[id] = nil
            self?.waiting.removeAll { $0 == id }
            self?.confirmed.removeAll { $0 == id }
        }
        connection.setDeadline(limits.confirmation)
        connection.start()
        if waiting.count > limits.waiting, let oldest = waiting.first {
            connections[oldest]?.close()
        }
    }

    private func receive(_ bytes: [UInt8], from connection: DeviceConnection) {
        let step = connection.link.receive(bytes, access: &access, now: Date())
        connection.send(step.bytes)
        if let device = step.confirmed {
            confirm(connection, as: device)
        }
        for event in step.events {
            // No stream is served yet, so each is closed as it opens.
            guard case .opened(let stream, _) = event else { continue }
            connection.send(connection.link.close(stream))
        }
        if step.isOver {
            connection.closeAfterSending()
        }
    }

    /// The device is there: its connection waits no longer, and the list
    /// that now says when it was seen is written down.
    private func confirm(_ connection: DeviceConnection, as device: PairedDevice) {
        let id = ObjectIdentifier(connection)
        connection.clearDeadline()
        waiting.removeAll { $0 == id }
        confirmed.append(id)
        Logger.serve.info("a device is connected: \(device.name.rawValue, privacy: .private)")
        changed()
        let channels = confirmed.filter { connections[$0]?.link.device.map(Self.bytes) == Self.bytes(device.key) }
        for oldest in channels.dropLast(limits.channels) {
            connections[oldest]?.close()
        }
    }

    private func changed() {
        save(access.devices)
        onChange?()
    }
}
