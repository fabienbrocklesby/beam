import BeamProtocol
import Foundation
import Testing

@testable import BeamServe

/// The phone's end of the conversation, `HostLink`, against beam-serve and a
/// real beamd over TCP: pairing, the sessions as they change, and a view.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct HostLinkTests {
    typealias Key = NoiseHandshake.PrivateKey

    private let phoneSize = WindowSize(columns: 51, rows: 30, width: 1173, height: 1560)
    /// As the app asks: what it will show, not all there is.
    private let scrollback = 100

    /// A phone `host` has paired with, on its way in.
    private func phone(_ key: Key, of host: TestHost) throws -> TestPhone {
        try TestPhone(key: key, host: host.key.publicKey, port: host.port)
    }

    // MARK: Pairing

    /// What the phone does with the QR Beam shows: pairs with its code and
    /// is shown the sessions, then comes back as a device the host knows.
    @Test func aPhonePairsFromBeamsOfferAndComesBackKnown() async throws {
        let key = Key()
        try await withBeamd { beamd in
            let pane = try await beamd.session()
            try await withHost(beamd: beamd) { host in
                let app = try TestApp(serving: host)
                defer { app.stop() }
                guard case .offer(let text?) = try await app.answer(to: .invite) else {
                    Issue.record("no offer")
                    return
                }
                let offer = try PairingOffer(parsing: text)
                let pairing = try TestPhone(
                    key: key, host: offer.key, port: try #require(offer.addresses.first).port,
                    hello: ClientHello(code: offer.code, name: DeviceName("Phone")))
                await pairing.wait(for: "the sessions") { pairing.panes == [pane] }
                pairing.hangUp()

                let known = try phone(key, of: host)
                await known.wait(for: "the sessions again") { known.panes == [pane] }
                #expect(!known.isOver)
            }
        }
    }

    @Test func aPhoneTheHostDoesNotKnowIsToldWhyAndHangsUp() async throws {
        try await withHost(devices: PairedDevices()) { host in
            let stranger = try phone(Key(), of: host)
            await stranger.wait(for: "the refusal") { stranger.isOver }
            #expect(stranger.events == [.refused(.unpaired)])
        }
    }

    @Test func aPhoneWithACodeNotOnShowIsToldItNeedsANewOne() async throws {
        try await withHost(devices: PairedDevices()) { host in
            let code = try #require(PairingCode(rawValue: String(repeating: "ab", count: PairingCode.size)))
            let late = try TestPhone(
                key: Key(), host: host.key.publicKey, port: host.port, hello: ClientHello(code: code))
            await late.wait(for: "the refusal") { late.isOver }
            #expect(late.events == [.refused(.code)])
        }
    }

    // MARK: Sessions

    @Test func aPhoneHearsSessionsStartAndEnd() async throws {
        let key = Key()
        try await withBeamd { beamd in
            try await withHost(devices: paired(key), beamd: beamd) { host in
                let phone = try phone(key, of: host)
                guard await phone.watching() else { return }
                #expect(phone.panes == [])
                let pane = try await beamd.session()
                await phone.wait(for: "the session to start") { phone.panes == [pane] }
                try beamd.end(pane)
                await phone.wait(for: "the session to end") { phone.panes == [] }
            }
        }
    }

    /// A host that cannot reach beamd has no sessions to show, and closes
    /// the phone's control stream: the link is over.
    @Test func withNoBeamdThePhoneHangsUp() async throws {
        let key = Key()
        try await withHost(devices: paired(key)) { host in
            let phone = try phone(key, of: host)
            await phone.wait(for: "the phone to hang up") { phone.isOver }
            #expect(phone.lists.isEmpty)
        }
    }

    // MARK: A view

    @Test func aViewShowsTheSessionTakesWhatIsTypedAndTheNewSize() async throws {
        let key = Key()
        try await withBeamd { beamd in
            let pane = try await beamd.session()
            try await withHost(devices: paired(key), beamd: beamd) { host in
                let phone = try phone(key, of: host)
                await phone.wait(for: "the sessions") { phone.panes == [pane] }
                phone.send(phone.link.view(pane, size: phoneSize, scrollback: scrollback))
                await phone.see("ready")
                // Nobody owned the session's size, so the phone does.
                #expect(phone.view.first == .resized(phoneSize, isOwner: true))

                phone.send(phone.link.type(Array("echo $((6 * 7))\n".utf8)))
                await phone.see("42")

                let turned = WindowSize(columns: 113, rows: 14, width: 2532, height: 1170)
                phone.send(phone.link.resize(to: turned))
                await phone.wait(for: "the new size") { phone.view.last == .resized(turned, isOwner: true) }
                phone.send(phone.link.type(Array("stty size\n".utf8)))
                await phone.see("14 113")
            }
        }
    }

    /// A phone shows one session at a time: viewing another lets go of the
    /// first, and what is typed goes to the one on show.
    @Test func viewingAnotherSessionLetsGoOfTheFirst() async throws {
        let key = Key()
        try await withBeamd { beamd in
            let first = try await beamd.session()
            let second = try await beamd.session()
            try await withHost(devices: paired(key), beamd: beamd) { host in
                let phone = try phone(key, of: host)
                guard await phone.watching() else { return }
                // Whose size each session follows, by the latest list.
                let owners = {
                    [first, second].map { pane in phone.lists.last?.first { $0.pane == pane }?.sizeOwner }
                }
                phone.send(phone.link.view(first, size: phoneSize, scrollback: scrollback))
                await phone.see("ready")
                phone.send(phone.link.type(Array("X=first; echo set\n".utf8)))
                await phone.see("set")
                await phone.wait(for: "the phone to own the first") { owners() == [.viewer, nil] }

                phone.send(phone.link.view(second, size: phoneSize, scrollback: scrollback))
                await phone.wait(for: "the phone to own only the second") { owners() == [nil, .viewer] }
                phone.send(phone.link.type(Array("echo \"x=$X.\"\n".utf8)))
                await phone.wait(for: "the echo") { phone.text.contains("x=.") || phone.text.contains("x=first.") }
                // Said by the second session, which was never told X.
                #expect(!phone.text.contains("x=first."))
                #expect(!phone.events.contains(.viewClosed))
            }
        }
    }

    /// A phone that views a session another viewer owns is shown that
    /// size, until it takes the session over.
    @Test func aPhoneTakesOverASessionSomeoneElseIsSizing() async throws {
        let first = Key()
        let second = Key()
        try await withBeamd { beamd in
            let pane = try await beamd.session()
            try await withHost(devices: paired(first, second), beamd: beamd) { host in
                let owner = try phone(first, of: host)
                await owner.wait(for: "the sessions") { owner.panes == [pane] }
                owner.send(owner.link.view(pane, size: phoneSize, scrollback: scrollback))
                await owner.wait(for: "the size") { owner.view.first == .resized(phoneSize, isOwner: true) }

                let smaller = WindowSize(columns: 40, rows: 20, width: 920, height: 1040)
                let other = try phone(second, of: host)
                await other.wait(for: "the sessions") { other.panes == [pane] }
                other.send(other.link.view(pane, size: smaller, scrollback: scrollback))
                await other.wait(for: "the owner's size") { other.view.first == .resized(phoneSize, isOwner: false) }

                other.send(other.link.claim())
                await other.wait(for: "its own size") { other.view.last == .resized(smaller, isOwner: true) }
                await owner.wait(for: "the size to go") { owner.view.last == .resized(smaller, isOwner: false) }
            }
        }
    }

    @Test func aViewOfAPaneWithNoSessionEndsAndCloses() async throws {
        let key = Key()
        try await withBeamd { beamd in
            try await withHost(devices: paired(key), beamd: beamd) { host in
                let phone = try phone(key, of: host)
                await phone.wait(for: "the sessions") { phone.panes != nil }
                phone.send(phone.link.view(PaneID(), size: phoneSize, scrollback: scrollback))
                await phone.wait(for: "the view to close") { phone.events.contains(.viewClosed) }
                #expect(phone.view == [.ended])
                #expect(!phone.isOver)
            }
        }
    }
}
