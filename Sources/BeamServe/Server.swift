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
        /// How long a view is kept for a device whose connection has gone.
        /// A phone that locks loses its connection, and is most often back
        /// within a few minutes.
        var kept: TimeInterval = 300
        /// Bytes one stream may have waiting to be sent before it is
        /// closed. Past what a view's buffer holds, its device would come
        /// back to a new view in any case.
        var inFlight = ResumeBuffer.defaultCapacity
        /// Bytes waiting to be sent on one connection past which it is not
        /// read until they go, so a device that takes no answers cannot have
        /// the host pile them up. About one read's worth.
        var unsent = 64 << 10
    }

    private let key: NoiseHandshake.PrivateKey
    private let listener: NWListener
    private let limits: Limits
    private let save: (PairedDevices) -> Void
    /// beamd's socket, which streams are served from.
    private let daemon: String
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
    private var views: [RemoteView.Key: RemoteView] = [:]
    private let control: RemoteControl
    /// Once it listens, with its port.
    var onReady: ((UInt16) -> Void)?
    /// Each time the devices or the code on show may have changed.
    var onChange: (() -> Void)?
    /// Once, when it cannot listen: the port is taken, say.
    var onFailed: (() -> Void)?

    /// Serves `listener`, answering as `key`, and streams from the beamd at
    /// `daemon`, starting `beamd` when none runs there, and about the Mac
    /// from `reads`. A session a device makes starts as `setup` has it.
    /// `devices` is the list as it was read, nil when it could not be, and
    /// `save` is handed the list each time it changes.
    init(
        key: NoiseHandshake.PrivateKey, devices: PairedDevices?, listener: NWListener, daemon: String,
        beamd: String? = nil, reads: HostReads, setup: PaneSetup, limits: Limits = Limits(),
        save: @escaping (PairedDevices) -> Void
    ) {
        self.key = key
        self.listener = listener
        self.daemon = daemon
        control = RemoteControl(path: daemon, beamd: beamd, reads: reads, setup: setup, inFlight: limits.inFlight)
        self.limits = limits
        self.save = save
        listWasRead = devices != nil
        access = DeviceAccess(devices: devices ?? PairedDevices())
    }

    var devices: PairedDevices { access.devices }

    /// What a device's handshake is made to.
    var publicKey: NoiseHandshake.PublicKey { key.publicKey }

    /// Once it listens.
    var port: UInt16? { listener.port?.rawValue }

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
        for view in views.values { view.end() }
        control.stop()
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
        for (key, view) in views where key.device == Self.bytes(device) {
            view.end()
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
            onFailed?()
        default:
            break
        }
    }

    private func accept(_ accepted: NWConnection) {
        let connection = DeviceConnection(accepted, link: DeviceLink(key: key), readLimit: limits.unsent)
        let id = ObjectIdentifier(connection)
        connections[id] = connection
        waiting.append(id)
        connection.onBytes = { [weak self, weak connection] bytes in
            guard let self, let connection else { return }
            receive(bytes, from: connection)
        }
        connection.onClose = { [weak self, weak connection] in
            guard let self, let connection else { return }
            closed(connection)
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
            switch event {
            case .opened(let stream, let frame):
                open(stream, with: frame, on: connection)
            case .frame(let stream, let frame):
                if let view = view(on: connection, stream: stream) {
                    view.forward(frame)
                } else {
                    control.receive(frame, on: stream, of: connection)
                }
            case .closed(let stream):
                if let view = view(on: connection, stream: stream) {
                    // On purpose: the device is done with it.
                    view.end()
                } else {
                    control.close(stream, on: connection)
                }
            }
        }
        if step.isOver {
            connection.closeAfterSending()
        }
    }

    /// Its views are kept for the device to come back to.
    private func closed(_ connection: DeviceConnection) {
        let id = ObjectIdentifier(connection)
        connections[id] = nil
        waiting.removeAll { $0 == id }
        confirmed.removeAll { $0 == id }
        for view in views.values where view.isShown(on: connection) {
            view.hide()
        }
        control.closed(connection)
    }

    private func view(on connection: DeviceConnection, stream: UInt32) -> RemoteView? {
        views.values.first { $0.isShown(on: connection, stream: stream) }
    }

    /// A stream's first frame says what it is: a control or a view.
    private func open(_ stream: UInt32, with frame: DaemonFrame, on connection: DeviceConnection) {
        if frame.kind == .control {
            return control.open(stream, on: connection, with: frame)
        }
        guard let device = connection.link.device, let request = try? frame.decode(ViewRequest.self) else {
            return connection.close(stream)
        }
        let key = RemoteView.Key(device: Self.bytes(device), pane: request.pane)
        if let kept = views[key] {
            if let offset = request.offset, let owed = kept.buffer.frames(after: offset) {
                kept.show(on: connection, stream: stream, owed: owed)
                kept.resize(to: request.size)
                return
            }
            kept.end()
        }
        do {
            let view = try RemoteView(path: daemon, opening: frame, request: request, limits: limits)
            view.onEnd = { [weak self, weak view] in
                guard let self, let view, views[key] === view else { return }
                views[key] = nil
            }
            views[key] = view
            view.show(on: connection, stream: stream)
        } catch {
            // No beamd runs, so the pane has no session, and the device is
            // told as beamd would tell it.
            connection.send(ViewEvent.ended.frame, on: stream)
            connection.close(stream)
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
