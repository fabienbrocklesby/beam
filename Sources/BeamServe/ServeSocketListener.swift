import BeamCore
import BeamProtocol
import Darwin
import Dispatch
import os

/// beam-serve's end of its socket beside beamd's (`ServeSocket`), which
/// Beam asks which build this is, for a code to show, for the devices, and
/// to revoke one. On the main queue, as `Server` is.
final class ServeSocketListener {
    private let source: any DispatchSourceRead
    private let build: ServeBuild
    private let server: Server
    private let name: DeviceName
    private let addresses: (UInt16) -> [PairingOffer.Address]
    private var connections: [Int32: DaemonConnection] = [:]
    /// Those that asked to watch the devices.
    private var watchers: Set<Int32> = []

    /// Serves `socket`, a listening one, which it closes when it stops,
    /// answering as `build` about `server`. An offer names the Mac `name`,
    /// at the `addresses` of the port it listens on.
    init(
        listener socket: Int32, build: ServeBuild, server: Server, name: DeviceName,
        addresses: @escaping (UInt16) -> [PairingOffer.Address]
    ) {
        self.build = build
        self.server = server
        self.name = name
        self.addresses = addresses
        source = DispatchSource.makeReadSource(fileDescriptor: socket, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.accept(socket) }
        }
        source.setCancelHandler { close(socket) }
        source.resume()
    }

    func stop() {
        source.cancel()
        for connection in connections.values { connection.close() }
    }

    /// Each time the devices or the code on show may have changed.
    func changed() {
        guard let frame = try? DaemonFrame(.control, encoding: ServeEvent.devices(server.devices)) else { return }
        for descriptor in watchers { connections[descriptor]?.send(frame.bytes) }
    }

    private func accept(_ socket: Int32) {
        // One event may stand for several connections.
        while true {
            let descriptor = Darwin.accept(socket, nil, nil)
            guard descriptor >= 0 else { return }
            let connection = DaemonConnection(descriptor: descriptor)
            connections[descriptor] = connection
            connection.onFrame = { [weak self, weak connection] frame in
                guard let self, let connection else { return }
                answer(frame, on: connection, descriptor: descriptor)
            }
            connection.onClose = { [weak self] in
                self?.connections[descriptor] = nil
                self?.watchers.remove(descriptor)
            }
        }
    }

    private func answer(_ frame: DaemonFrame, on connection: DaemonConnection, descriptor: Int32) {
        guard frame.kind == .control, let request = try? frame.decode(ServeRequest.self) else {
            Logger.serve.error("closing a local connection that sent what is no request")
            return connection.close()
        }
        switch request {
        case .build:
            send(.build(build), on: connection)
        case .invite:
            send(.offer(offer()?.text), on: connection)
        case .withdraw:
            server.withdraw()
        case .watch:
            watchers.insert(descriptor)
            send(.devices(server.devices), on: connection)
        case .revoke(let hex):
            guard let key = NoiseHandshake.PublicKey(hex: hex) else { return }
            server.revoke(key)
        }
    }

    /// A new code, and where to dial with it. Nil when the server cannot
    /// pair anyone or does not listen yet.
    private func offer() -> PairingOffer? {
        guard let port = server.port, let invitation = server.invite() else { return nil }
        return PairingOffer(name: name, key: server.publicKey, addresses: addresses(port), code: invitation.code)
    }

    private func send(_ event: ServeEvent, on connection: DaemonConnection) {
        guard let frame = try? DaemonFrame(.control, encoding: event) else { return }
        connection.send(frame.bytes)
    }
}
