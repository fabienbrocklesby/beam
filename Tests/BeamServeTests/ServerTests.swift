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

    // MARK: Its port

    /// beam-serve forgets a port it could not have, so the next start takes
    /// another.
    @Test func aPortThatIsTakenIsSaidToHaveFailed() async throws {
        try await withHost { host in
            let parameters = NWParameters.tcp
            let port = try #require(NWEndpoint.Port(rawValue: host.port))
            parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
            let setup = PaneSetup(environment: [:], home: "/Users/me", bundle: URL(filePath: "/Gone.app"), shell: "")
            let second = Server(
                key: Key(), devices: PairedDevices(), listener: try NWListener(using: parameters), daemon: "/nowhere",
                reads: .fake, setup: setup
            ) { _ in }
            defer { second.stop() }
            var failed = false
            second.onFailed = { [changes = host.changes] in
                failed = true
                changes.mark()
            }
            second.start()
            await host.changes.wait(for: "the second listener to fail") { failed }
        }
    }
}
