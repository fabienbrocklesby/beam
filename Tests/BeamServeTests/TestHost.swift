import BeamProtocol
import Foundation
import Network
import Testing

@testable import BeamServe

/// A server under test on a port of this machine's own, and what its
/// devices need to reach it.
@MainActor
final class TestHost {
    typealias Key = NoiseHandshake.PrivateKey

    /// What the server asked to have written down, in order.
    private final class Saved {
        var lists: [PairedDevices] = []
    }

    let key = Key()
    let server: Server
    let port: UInt16
    /// Marked each time the devices or the code on show changed.
    let changes = Changes()
    private let saved = Saved()

    /// Nil when the server never came to listen, which is recorded. Its
    /// streams go to the beamd at `daemon`.
    init?(
        devices: PairedDevices?, limits: Server.Limits, daemon: String, reads: HostReads, setup: PaneSetup
    ) async throws {
        // On this machine only: nothing here is for the network.
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        server = Server(
            key: key, devices: devices, listener: listener, daemon: daemon, reads: reads, setup: setup,
            limits: limits
        ) {
            [saved] list in
            saved.lists.append(list)
        }
        var listening: UInt16?
        server.onReady = { [changes] port in
            listening = port
            changes.mark()
        }
        server.onChange = { [changes] in changes.mark() }
        server.start()
        guard await changes.wait(for: "the server to listen", until: { listening != nil }), let listening else {
            return nil
        }
        port = listening
    }

    /// Every list the server asked to have written down.
    var lists: [PairedDevices] { saved.lists }

    /// A device and its socket, connected and saying nothing yet.
    func device(_ key: Key = Key()) -> (device: TestDevice, socket: TestSocket) {
        (TestDevice(key: key, host: self.key.publicKey), TestSocket(port: port))
    }

    /// A device that has said `hello` and been confirmed by opening a
    /// stream with `first`. Nil when the host would not have it.
    func confirmed(
        _ key: Key, saying hello: ClientHello = ClientHello(), opening first: DaemonFrame? = nil
    ) async throws -> (device: TestDevice, socket: TestSocket)? {
        let (device, socket) = device(key)
        socket.send(try device.hello(hello))
        guard await socket.wait(for: "the host's reply", until: { socket.receivedCount > 0 }) else { return nil }
        device.receive(socket.take())
        guard device.reply == HostReply() else { return nil }
        let seen = changes.count
        let first = try first ?? DaemonFrame(.control, encoding: ControlRequest.list)
        socket.send(try device.open(with: first).bytes)
        guard await changes.wait(for: "the device to be confirmed", until: { changes.count > seen }) else {
            return nil
        }
        return (device, socket)
    }
}

/// Runs `body` against a server of its own, then stops it. With no beamd,
/// its streams go to a socket nothing listens on. Sessions a device makes
/// start as `setup` has them, by default with the test shell's environment
/// and a Beam.app with nothing in it.
@MainActor
func withHost(
    devices: PairedDevices? = PairedDevices(), limits: Server.Limits = Server.Limits(), beamd: TestBeamd? = nil,
    setup: PaneSetup? = nil, _ body: (TestHost) async throws -> Void
) async throws {
    let daemon = beamd?.path ?? FileManager.default.temporaryDirectory.appending(path: "no-beamd-\(UUID())").path
    let setup =
        setup
        ?? PaneSetup(
            environment: beamd?.shell.variables ?? [:], home: beamd?.shell.home.path ?? "/Users/me",
            bundle: URL(filePath: "/Gone.app"), shell: "/bin/sh")
    guard
        let host = try await TestHost(devices: devices, limits: limits, daemon: daemon, reads: .fake, setup: setup)
    else {
        return
    }
    defer { host.server.stop() }
    try await body(host)
}

extension HostReads {
    /// A Mac called Studio, with two agents, one workspace and one folder
    /// that lists.
    static let fake = HostReads(
        name: "Studio", version: "0.3.0", home: "/Users/me", agents: { [.claude, .codex] },
        folders: { [ControlEvent.Folder(name: "beam", path: "/Users/me/Code/beam")] },
        listing: { $0 == "/Users/me/Code" ? ["beam", "site"] : nil })
}

/// A list of devices paired a while ago, each named Phone.
func paired(_ keys: NoiseHandshake.PrivateKey...) -> PairedDevices {
    var devices = PairedDevices()
    let then = Date(timeIntervalSince1970: 1_700_000_000)
    for key in keys {
        devices.add(PairedDevice(key: key.publicKey, name: DeviceName("Phone"), added: then, lastSeen: then))
    }
    return devices
}
