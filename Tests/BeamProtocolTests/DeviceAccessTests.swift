import BeamProtocol
import CryptoKit
import Foundation
import Testing

/// Whom a host lets in, and when what a hello asked for happens: not when
/// the hello arrives, which a copy of an old one does as well, but when the
/// first message on its channel opens.
struct DeviceAccessTests {
    typealias Key = NoiseHandshake.PrivateKey

    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let host = Key()
    private let phone = Key()
    private let tablet = Key()
    private let prologue = Array("beam".utf8)

    private func after(_ seconds: TimeInterval) -> Date {
        start.addingTimeInterval(seconds)
    }

    private func miss(of code: PairingCode) throws -> PairingCode {
        let digits = code.rawValue
        return try #require(PairingCode(rawValue: digits.dropLast() + (digits.hasSuffix("0") ? "1" : "0")))
    }

    private func hello(_ code: PairingCode? = nil, _ name: String? = nil) -> ClientHello {
        ClientHello(code: code, name: name.map { DeviceName($0) })
    }

    /// What a host makes of a hello off the wire: what it said, and the key
    /// it proved.
    private func heard(
        _ hello: [UInt8], by server: inout NoiseHandshake
    ) throws -> (said: ClientHello, key: NoiseHandshake.PublicKey) {
        let payload = try server.read(hello)
        let key = server.peer
        return (try #require(ClientHello(payload: payload)), try #require(key))
    }

    /// A host that has paired with `key`, the whole way, at `start`.
    private func hostPaired(with key: Key, as name: String) throws -> DeviceAccess {
        var access = DeviceAccess()
        let code = access.invite(now: start).code
        let admission = try access.admit(hello(code, name), from: key.publicKey, now: start)
        _ = try access.confirm(admission, now: start)
        return access
    }

    // MARK: A hello is not yet its device

    @Test func aHelloWithTheCodeChangesNothingUntilItsFirstChannelMessageOpens() throws {
        var access = DeviceAccess()
        let code = access.invite(now: start).code
        var client = NoiseHandshake.initiator(key: phone, peer: host.publicKey, prologue: prologue)
        var server = NoiseHandshake.responder(key: host, prologue: prologue)

        let sent = try client.write(try hello(code, "Phone").payload())
        let (said, key) = try heard(sent, by: &server)
        let admission = try access.admit(said, from: key, now: start)
        #expect(admission.key.rawRepresentation == phone.publicKey.rawRepresentation)
        // Answered, and so far that is all: the code is still good and no
        // device has been added.
        _ = try client.read(try server.write())
        #expect(access.devices.all.isEmpty)
        #expect(access.invitation?.isMet(by: code, now: start) == true)

        var near = try client.channel()
        var far = try server.channel()
        _ = try far.receiving.open(try near.sending.seal(Array("first".utf8)))
        let device = try access.confirm(admission, now: after(2))
        let paired = PairedDevice(key: phone.publicKey, name: DeviceName("Phone"), added: after(2), lastSeen: after(2))
        #expect(device == paired)
        #expect(access.devices.all == [device])
        #expect(access.invitation == nil)
    }

    // Whoever copied a pairing device's hello off the wire can send it
    // again, and is answered. It cannot read the answer or seal a message,
    // so its channel never opens and the code is left for the device.
    @Test func aCopyOfAPairingHelloPairsNobodyAndSpendsNothing() throws {
        var access = DeviceAccess()
        let code = access.invite(now: start).code
        var client = NoiseHandshake.initiator(key: phone, peer: host.publicKey, prologue: prologue)
        let copied = try client.write(try hello(code, "Phone").payload())

        for _ in 0..<8 {
            var server = NoiseHandshake.responder(key: host, prologue: prologue)
            let (said, key) = try heard(copied, by: &server)
            _ = try access.admit(said, from: key, now: start)
            _ = try server.write()
            var far = try server.channel()
            #expect(throws: NoiseCipher.Failure.refused) {
                try far.receiving.open([UInt8](repeating: 7, count: 32))
            }
        }
        #expect(access.devices.all.isEmpty)
        #expect(access.invitation?.isMet(by: code, now: start) == true)

        // The device itself, the same hello and all, still pairs.
        var server = NoiseHandshake.responder(key: host, prologue: prologue)
        let (said, key) = try heard(copied, by: &server)
        let admission = try access.admit(said, from: key, now: start)
        _ = try client.read(try server.write())
        var near = try client.channel()
        var far = try server.channel()
        _ = try far.receiving.open(try near.sending.seal([]))
        #expect(try access.confirm(admission, now: start).name == DeviceName("Phone"))
    }

    // The same copy, sent once the device has paired: it is a paired
    // device's hello now, and is answered. Nothing else follows from it.
    @Test func aCopyOfAPairedDevicesHelloLeavesItsRecordAlone() throws {
        let access = try hostPaired(with: phone, as: "Phone")
        let record = try #require(access.devices[phone.publicKey])
        _ = try access.admit(hello(nil, "Somebody else's"), from: phone.publicKey, now: after(3600))
        #expect(access.devices[phone.publicKey] == record)
    }

    // MARK: Pairing

    @Test func aDeviceThatSaysNoNameIsPairedWithNone() throws {
        var access = DeviceAccess()
        let code = access.invite(now: start).code
        let admission = try access.admit(hello(code), from: phone.publicKey, now: start)
        #expect(try access.confirm(admission, now: start).name == DeviceName(""))
    }

    @Test func aCodeIsGoodOnce() throws {
        var access = DeviceAccess()
        let code = access.invite(now: start).code
        let admission = try access.admit(hello(code, "Phone"), from: phone.publicKey, now: start)
        _ = try access.confirm(admission, now: start)
        #expect(throws: DeviceAccess.Refusal.code) {
            try access.admit(hello(code, "Tablet"), from: tablet.publicKey, now: after(1))
        }
        #expect(access.devices[tablet.publicKey] == nil)
    }

    // Two devices can both have said the code before either has opened a
    // channel. It pairs one.
    @Test func ofTwoDevicesThatSaidTheCodeTheFirstThereIsPaired() throws {
        var access = DeviceAccess()
        let code = access.invite(now: start).code
        let first = try access.admit(hello(code, "Phone"), from: phone.publicKey, now: start)
        let second = try access.admit(hello(code, "Tablet"), from: tablet.publicKey, now: start)
        _ = try access.confirm(second, now: after(1))
        #expect(throws: DeviceAccess.Refusal.code) { try access.confirm(first, now: after(1)) }
        #expect(access.devices.all.map(\.name) == [DeviceName("Tablet")])
    }

    @Test func aStrangerIsRefused() throws {
        let access = try hostPaired(with: phone, as: "Phone")
        #expect(throws: DeviceAccess.Refusal.unpaired) { try access.admit(hello(), from: tablet.publicKey, now: start) }
        #expect(throws: DeviceAccess.Refusal.unpaired) {
            try access.admit(hello(nil, "Phone"), from: tablet.publicKey, now: start)
        }
        // A code, with none on show.
        #expect(throws: DeviceAccess.Refusal.code) {
            try access.admit(hello(PairingInvitation(now: start).code), from: tablet.publicKey, now: start)
        }
        #expect(access.devices.all.count == 1)
    }

    // Whoever knows a host's key can say wrong codes all day: a device that
    // was revoked, or whoever photographed an old QR. Nobody guesses 128
    // bits that way, and they must not be able to close the invitation on
    // the device it is shown to, at its hello or before its channel opens.
    @Test func noNumberOfWrongCodesClosesAnInvitation() throws {
        var access = DeviceAccess()
        let code = access.invite(now: start).code
        let miss = try miss(of: code)
        for _ in 0..<100 {
            #expect(throws: DeviceAccess.Refusal.code) {
                try access.admit(hello(miss), from: tablet.publicKey, now: start)
            }
        }
        let admission = try access.admit(hello(code, "Phone"), from: phone.publicKey, now: start)
        for _ in 0..<100 {
            #expect(throws: DeviceAccess.Refusal.code) {
                try access.admit(hello(miss), from: tablet.publicKey, now: start)
            }
        }
        #expect(try access.confirm(admission, now: start).name == DeviceName("Phone"))
        #expect(access.devices.all.count == 1)
    }

    @Test func aCodeThatRanOutBeforeTheChannelOpenedPairsNobody() throws {
        var access = DeviceAccess()
        let code = access.invite(now: start).code
        let admission = try access.admit(hello(code, "Phone"), from: phone.publicKey, now: after(299))
        #expect(throws: DeviceAccess.Refusal.code) { try access.confirm(admission, now: after(300)) }
        #expect(access.devices.all.isEmpty)
        #expect(throws: DeviceAccess.Refusal.code) {
            try access.admit(hello(code), from: phone.publicKey, now: after(300))
        }
    }

    @Test func aNewInvitationEndsTheOneBefore() throws {
        var access = DeviceAccess()
        let old = access.invite(now: start).code
        let admission = try access.admit(hello(old, "Phone"), from: phone.publicKey, now: start)
        let new = access.invite(now: after(10)).code
        #expect(new != old)
        #expect(throws: DeviceAccess.Refusal.code) { try access.confirm(admission, now: after(11)) }
        #expect(throws: DeviceAccess.Refusal.code) {
            try access.admit(hello(old), from: phone.publicKey, now: after(11))
        }
        let again = try access.admit(hello(new, "Phone"), from: phone.publicKey, now: after(12))
        #expect(try access.confirm(again, now: after(12)).added == after(12))
    }

    // Closing the QR takes the code off show.
    @Test func aWithdrawnInvitationPairsNobody() throws {
        var access = DeviceAccess()
        let code = access.invite(now: start).code
        let admission = try access.admit(hello(code, "Phone"), from: phone.publicKey, now: start)
        access.withdraw()
        #expect(access.invitation == nil)
        #expect(throws: DeviceAccess.Refusal.code) { try access.confirm(admission, now: start) }
        #expect(throws: DeviceAccess.Refusal.code) { try access.admit(hello(code), from: phone.publicKey, now: start) }
        #expect(access.devices.all.isEmpty)
    }

    // MARK: A device the host knows

    @Test func aPairedDeviceIsLetInWithNothingToSayAndSeenOnceItIsThere() throws {
        var access = try hostPaired(with: phone, as: "Phone")
        let admission = try access.admit(hello(), from: phone.publicKey, now: after(3600))
        #expect(access.devices[phone.publicKey]?.lastSeen == start)
        let device = try access.confirm(admission, now: after(3601))
        let seen = PairedDevice(key: phone.publicKey, name: DeviceName("Phone"), added: start, lastSeen: after(3601))
        #expect(device == seen)
        #expect(access.devices.all == [device])
    }

    @Test func aPairedDeviceThatSaysANewNameIsRenamedOnceItIsThere() throws {
        var access = try hostPaired(with: phone, as: "Phone")
        let admission = try access.admit(hello(nil, "Sam's Phone"), from: phone.publicKey, now: after(60))
        #expect(access.devices[phone.publicKey]?.name == DeviceName("Phone"))
        #expect(try access.confirm(admission, now: after(60)).name == DeviceName("Sam's Phone"))
        #expect(access.devices[phone.publicKey]?.name == DeviceName("Sam's Phone"))
    }

    @Test func aRevokedDeviceIsAStranger() throws {
        var access = try hostPaired(with: phone, as: "Phone")
        access.devices.revoke(phone.publicKey)
        #expect(throws: DeviceAccess.Refusal.unpaired) {
            try access.admit(hello(), from: phone.publicKey, now: after(60))
        }
    }

    // Revoked between its hello and its first message: the answer it was
    // given gets it nothing.
    @Test func aDeviceRevokedBeforeItsChannelOpensIsNotLetIn() throws {
        var access = try hostPaired(with: phone, as: "Phone")
        let admission = try access.admit(hello(), from: phone.publicKey, now: after(60))
        access.devices.revoke(phone.publicKey)
        #expect(throws: DeviceAccess.Refusal.unpaired) { try access.confirm(admission, now: after(61)) }
        #expect(access.devices.all.isEmpty)
    }

    // A paired device has nothing to gain from a code, so one it gets
    // wrong changes nothing: it is let in, and the code on show stays good.
    @Test func aPairedDevicesWrongCodeChangesNothing() throws {
        var access = try hostPaired(with: phone, as: "Phone")
        let code = access.invite(now: after(60)).code
        let miss = try miss(of: code)
        for _ in 0..<8 {
            let admission = try access.admit(hello(miss), from: phone.publicKey, now: after(61))
            _ = try access.confirm(admission, now: after(61))
        }
        #expect(access.invitation?.isMet(by: code, now: after(61)) == true)
    }

    // A device that scans the QR again, though the host still knows it:
    // the code is spent as by any pairing, and the device stays the one it
    // was.
    @Test func aPairedDeviceThatSaysTheCodeSpendsIt() throws {
        var access = try hostPaired(with: phone, as: "Phone")
        let code = access.invite(now: after(60)).code
        let admission = try access.admit(hello(code, "Phone again"), from: phone.publicKey, now: after(61))
        #expect(access.invitation != nil)
        let device = try access.confirm(admission, now: after(62))
        #expect(access.invitation == nil)
        #expect(device.added == start)
        #expect(device.name == DeviceName("Phone again"))
        #expect(access.devices.all == [device])
    }

    @Test func aHostStartsWithTheDevicesItWroteDown() throws {
        let known = try hostPaired(with: phone, as: "Phone").devices
        let access = DeviceAccess(devices: known)
        #expect(access.invitation == nil)
        #expect(access.devices == known)
        _ = try access.admit(hello(), from: phone.publicKey, now: after(60))
    }
}
