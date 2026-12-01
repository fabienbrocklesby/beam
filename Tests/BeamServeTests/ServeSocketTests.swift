import BeamCore
import BeamProtocol
import Darwin
import Foundation
import Testing

@testable import BeamServe

/// beam-serve's socket for Beam, with a server on a port of this machine's
/// own behind it.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ServeSocketTests {
    typealias Key = NoiseHandshake.PrivateKey

    @Test func itSaysWhichBuildAnswers() async throws {
        try await withHost { host in
            let app = try TestApp(serving: host)
            defer { app.stop() }
            #expect(try await app.answer(to: .build) == .build(TestApp.build))
        }
    }

    /// As Beam asks at launch, off its main thread.
    @Test func beamsOneOffQuestionIsAnswered() async throws {
        try await withHost { host in
            let app = try TestApp(serving: host)
            defer { app.stop() }
            let path = app.path
            let answer = try await Task.detached { try ServeSocket.ask(.build, at: path, timeout: 5) }.value
            #expect(answer == .build(TestApp.build))
        }
    }

    @Test func anInviteIsAnOfferOfTheHostsKeyItsPortAndTheCodeOnShowUntilWithdrawn() async throws {
        try await withHost { host in
            let app = try TestApp(serving: host)
            defer { app.stop() }
            guard case .offer(let text?) = try await app.answer(to: .invite) else {
                Issue.record("no offer")
                return
            }
            let offer = try PairingOffer(parsing: text)
            #expect(offer.name == DeviceName("Studio"))
            #expect(offer.key.rawRepresentation == host.key.publicKey.rawRepresentation)
            #expect(offer.addresses.map(\.description) == ["127.0.0.1:\(host.port)"])
            #expect(offer.code == host.server.invitation?.code)

            try app.ask(.withdraw)
            await host.changes.wait(for: "the code to be withdrawn") { host.server.invitation == nil }
        }
    }

    @Test func withAListThatDidNotReadThereIsNoOffer() async throws {
        try await withHost(devices: nil) { host in
            let app = try TestApp(serving: host)
            defer { app.stop() }
            #expect(try await app.answer(to: .invite) == .offer(nil))
        }
    }

    @Test func aWatcherIsToldTheDevicesAndOfEachChange() async throws {
        let phone = Key()
        try await withHost(devices: paired(phone)) { host in
            let app = try TestApp(serving: host)
            defer { app.stop() }
            #expect(try await app.answer(to: .watch) == .devices(paired(phone)))
            try app.ask(.revoke(key: phone.publicKey.hex))
            await host.changes.wait(for: "the revoked device to go") { app.events.last == .devices(PairedDevices()) }
        }
    }

    @Test func whatIsNoRequestIsHungUpOn() async throws {
        try await withHost { host in
            let app = try TestApp(serving: host)
            defer { app.stop() }
            let stranger = DaemonConnection(descriptor: try DaemonSocket.connect(to: app.path))
            var closed = false
            stranger.onClose = { [changes = host.changes] in
                closed = true
                changes.mark()
            }
            stranger.send(DaemonFrame(.control, payload: Array("{}".utf8)).bytes)
            await host.changes.wait(for: "the connection to close") { closed }
        }
    }
}
