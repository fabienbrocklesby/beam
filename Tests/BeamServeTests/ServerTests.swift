import BeamProtocol
import Foundation
import Network
import Testing

@testable import BeamServe

/// beam-serve's door, on a port of this machine's own, with devices that
/// connect to it over TCP.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ServerTests {
    typealias Key = NoiseHandshake.PrivateKey

    /// A server under test, and what its devices need to reach it.
    @MainActor
    private final class Host {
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

        /// Nil when the server never came to listen, which is recorded.
        init?(devices: PairedDevices?, limits: Server.Limits) async throws {
            // On this machine only: nothing here is for the network.
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
            let listener = try NWListener(using: parameters)
            server = Server(key: key, devices: devices, listener: listener, limits: limits) { [saved] list in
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
        /// stream. Nil when the host would not have it.
        func confirmed(
            _ key: Key, saying hello: ClientHello = ClientHello()
        ) async throws -> (device: TestDevice, socket: TestSocket)? {
            let (device, socket) = device(key)
            socket.send(try device.hello(hello))
            guard await socket.wait(for: "the host's reply", until: { socket.receivedCount > 0 }) else { return nil }
            device.receive(socket.take())
            guard device.reply == HostReply() else { return nil }
            let seen = changes.count
            socket.send(try device.open(with: try DaemonFrame(.control, encoding: ControlRequest.list)).bytes)
            guard await changes.wait(for: "the device to be confirmed", until: { changes.count > seen }) else {
                return nil
            }
            return (device, socket)
        }
    }

    /// Runs `body` against a server of its own, then stops it.
    private func withHost(
        devices: PairedDevices? = PairedDevices(), limits: Server.Limits = Server.Limits(),
        _ body: (Host) async throws -> Void
    ) async throws {
        guard let host = try await Host(devices: devices, limits: limits) else { return }
        defer { host.server.stop() }
        try await body(host)
    }

    private func paired(_ keys: Key...) -> PairedDevices {
        var devices = PairedDevices()
        let then = Date(timeIntervalSince1970: 1_700_000_000)
        for key in keys {
            devices.add(PairedDevice(key: key.publicKey, name: DeviceName("Phone"), added: then, lastSeen: then))
        }
        return devices
    }

    // MARK: Who is let in

    @Test func aDeviceThatSaysTheCodeIsPairedAndTheListIsWrittenDown() async throws {
        try await withHost { host in
            let phone = Key()
            let code = try #require(host.server.invite()).code
            let hello = ClientHello(code: code, name: DeviceName("Sam's Phone"))
            guard try await host.confirmed(phone, saying: hello) != nil else {
                Issue.record("the device was not let in")
                return
            }
            #expect(host.server.devices[phone.publicKey]?.name == DeviceName("Sam's Phone"))
            #expect(host.server.invitation == nil)
            #expect(host.lists.last == host.server.devices)
            #expect(host.lists.last?.all.count == 1)
        }
    }

    // Each time a device connects the list says when, so it is written
    // down again.
    @Test func aPairedDeviceIsLetInAndMarkedAsSeen() async throws {
        let phone = Key()
        try await withHost(devices: paired(phone)) { host in
            let before = try #require(host.server.devices[phone.publicKey]).lastSeen
            guard try await host.confirmed(phone) != nil else {
                Issue.record("the device was not let in")
                return
            }
            let seen = try #require(host.server.devices[phone.publicKey]).lastSeen
            #expect(seen > before)
            #expect(host.lists.last?[phone.publicKey]?.lastSeen == seen)
        }
    }

    @Test func aStrangerIsToldItIsNotPairedThenHungUpOn() async throws {
        try await withHost(devices: paired(Key())) { host in
            let (device, socket) = host.device()
            socket.send(try device.hello())
            await socket.wait(for: "to be hung up on") { socket.isClosed }
            device.receive(socket.take())
            #expect(device.reply == HostReply(refusing: .unpaired))
            #expect(host.lists.isEmpty)
            #expect(host.server.devices.all.count == 1)
        }
    }

    // A list written over one that did not read would unpair every device
    // in it.
    @Test func aListThatDidNotReadIsNeverWrittenOverAndNobodyPairs() async throws {
        try await withHost(devices: nil) { host in
            #expect(host.server.invite() == nil)
            let (device, socket) = host.device()
            socket.send(try device.hello())
            await socket.wait(for: "to be hung up on") { socket.isClosed }
            device.receive(socket.take())
            #expect(device.reply == HostReply(refusing: .unpaired))
            host.server.revoke(Key().publicKey)
            host.server.withdraw()
            #expect(host.lists.isEmpty)
        }
    }

    // MARK: What a stranger can make it hold

    // The time runs until a device is confirmed, not until its hello: a
    // copied hello is answered, and then waits for what never comes.
    @Test func aConnectionNotConfirmedInTimeIsClosed() async throws {
        let phone = Key()
        var limits = Server.Limits()
        limits.confirmation = 0.3
        try await withHost(devices: paired(phone), limits: limits) { host in
            let silent = host.device().socket
            let (device, answered) = host.device(phone)
            answered.send(try device.hello())
            await answered.wait(for: "the host's reply") { answered.receivedCount > 0 }
            #expect(!answered.isClosed)
            #expect(!silent.isClosed)

            await silent.wait(for: "to be hung up on") { silent.isClosed }
            await answered.wait(for: "to be hung up on") { answered.isClosed }
            #expect(host.lists.isEmpty)
        }
    }

    @Test func aConfirmedConnectionIsKeptPastThatTime() async throws {
        let phone = Key()
        var limits = Server.Limits()
        // Long enough to be confirmed in, whatever else the machine is doing.
        limits.confirmation = 1
        try await withHost(devices: paired(phone), limits: limits) { host in
            guard let (_, socket) = try await host.confirmed(phone) else {
                Issue.record("the device was not let in")
                return
            }
            // One that says nothing is the clock: it is given the same time.
            let silent = host.device().socket
            await silent.wait(for: "to be hung up on") { silent.isClosed }
            #expect(!socket.isClosed)
        }
    }

    // A device that is there is confirmed in a moment, so the oldest of
    // those still waiting is the one least likely to be anyone. A device
    // that has been confirmed waits no longer, so no number of
    // strangers pushes it out.
    @Test func pastTheMostThatMayWaitTheOldestGoes() async throws {
        let phone = Key()
        var limits = Server.Limits()
        limits.waiting = 2
        try await withHost(devices: paired(phone), limits: limits) { host in
            guard let confirmed = try await host.confirmed(phone)?.socket else {
                Issue.record("the device was not let in")
                return
            }
            let first = host.device().socket
            let second = host.device().socket
            let third = host.device().socket
            await first.wait(for: "to be hung up on") { first.isClosed }
            #expect(!second.isClosed)
            #expect(!third.isClosed)
            #expect(!confirmed.isClosed)
        }
    }

    // A phone that locks leaves a channel behind, and the host hears late.
    @Test func aDeviceKeepsOnlySoManyChannelsAndTheOldestGoes() async throws {
        let phone = Key()
        var limits = Server.Limits()
        limits.channels = 2
        try await withHost(devices: paired(phone), limits: limits) { host in
            guard let first = try await host.confirmed(phone)?.socket,
                let second = try await host.confirmed(phone)?.socket,
                let third = try await host.confirmed(phone)?.socket
            else {
                Issue.record("the device was not let in")
                return
            }
            await first.wait(for: "to be hung up on") { first.isClosed }
            #expect(!second.isClosed)
            #expect(!third.isClosed)
        }
    }

    // Revoking stops only the next handshake, so the host hangs up as well.
    @Test func revokingADeviceHangsUpOnItAndItsNextHelloIsRefused() async throws {
        let phone = Key()
        let tablet = Key()
        try await withHost(devices: paired(phone, tablet)) { host in
            guard let revoked = try await host.confirmed(phone)?.socket,
                let kept = try await host.confirmed(tablet)?.socket
            else {
                Issue.record("the devices were not let in")
                return
            }
            host.server.revoke(phone.publicKey)
            await revoked.wait(for: "to be hung up on") { revoked.isClosed }
            #expect(!kept.isClosed)
            #expect(host.lists.last?[phone.publicKey] == nil)
            #expect(host.lists.last?[tablet.publicKey] != nil)

            let (device, socket) = host.device(phone)
            socket.send(try device.hello())
            await socket.wait(for: "to be hung up on") { socket.isClosed }
            device.receive(socket.take())
            #expect(device.reply == HostReply(refusing: .unpaired))
        }
    }

    // MARK: Streams

    @Test func aStreamIsClosedAsItOpens() async throws {
        let phone = Key()
        try await withHost(devices: paired(phone)) { host in
            guard let (device, socket) = try await host.confirmed(phone) else {
                Issue.record("the device was not let in")
                return
            }
            await socket.wait(for: "its stream to be closed") {
                device.receive(socket.take())
                return device.events == [.closed(1)]
            }
        }
    }
}
