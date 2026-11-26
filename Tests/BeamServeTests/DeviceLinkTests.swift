import BeamProtocol
import Foundation
import Testing

@testable import BeamServe

/// One connection from a device, as beam-serve holds its end, with a device
/// at the other and no network between them.
@MainActor
struct DeviceLinkTests {
    typealias Key = NoiseHandshake.PrivateKey

    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let host = Key()
    private let phone = Key()

    private func after(_ seconds: TimeInterval) -> Date {
        start.addingTimeInterval(seconds)
    }

    private func list() throws -> DaemonFrame {
        try DaemonFrame(.control, encoding: ControlRequest.list)
    }

    /// A host that has paired with `key`, at `start`.
    private func paired(with key: Key, as name: String = "Phone") throws -> DeviceAccess {
        var access = DeviceAccess()
        let code = access.invite(now: start).code
        let hello = ClientHello(code: code, name: DeviceName(name))
        _ = try access.confirm(try access.admit(hello, from: key.publicKey, now: start), now: start)
        return access
    }

    /// A link and a device that have said hello: the device has its reply.
    private func greeted(
        _ hello: ClientHello = ClientHello(), access: inout DeviceAccess
    ) throws -> (link: DeviceLink, device: TestDevice) {
        let link = DeviceLink(key: host)
        let device = TestDevice(key: phone, host: host.publicKey)
        let step = link.receive(try device.hello(hello), access: &access, now: start)
        device.receive(step.bytes)
        return (link, device)
    }

    // MARK: A device that is let in

    @Test func aPairedDeviceIsAnsweredThenConfirmedByItsFirstChannelMessage() throws {
        var access = try paired(with: phone)
        let link = DeviceLink(key: host)
        let device = TestDevice(key: phone, host: host.publicKey)

        let answered = link.receive(try device.hello(), access: &access, now: after(60))
        #expect(answered.confirmed == nil)
        #expect(answered.events.isEmpty)
        #expect(!answered.isOver)
        #expect(link.device == nil)
        device.receive(answered.bytes)
        #expect(device.reply == HostReply())
        // Answered, and so far that is all: a hello can be a copy.
        #expect(access.devices[phone.publicKey]?.lastSeen == start)

        let opened = try device.open(with: try list())
        let step = link.receive(opened.bytes, access: &access, now: after(61))
        let seen = PairedDevice(key: phone.publicKey, name: DeviceName("Phone"), added: start, lastSeen: after(61))
        #expect(step.confirmed == seen)
        #expect(access.devices.all == [seen])
        #expect(step.events == [.opened(opened.stream, try list())])
        #expect(step.bytes.isEmpty)
        #expect(!step.isOver)
        #expect(link.device?.rawRepresentation == phone.publicKey.rawRepresentation)
    }

    @Test func aDeviceThatSaysTheCodeIsPairedOnceItsChannelOpens() throws {
        var access = DeviceAccess()
        let code = access.invite(now: start).code
        let (link, device) = try greeted(ClientHello(code: code, name: DeviceName("Sam's Phone")), access: &access)
        #expect(device.reply == HostReply())
        #expect(access.devices.all.isEmpty)
        #expect(access.invitation != nil)

        let step = link.receive(try device.open(with: try list()).bytes, access: &access, now: after(3))
        let added = PairedDevice(
            key: phone.publicKey, name: DeviceName("Sam's Phone"), added: after(3), lastSeen: after(3))
        #expect(step.confirmed == added)
        #expect(access.devices.all == [added])
        #expect(access.invitation == nil)
    }

    // A device is confirmed once: every message after its first is only
    // what it says.
    @Test func aDeviceIsConfirmedOnce() throws {
        var access = try paired(with: phone)
        let (link, device) = try greeted(access: &access)
        let opened = try device.open(with: try list())
        #expect(link.receive(opened.bytes, access: &access, now: after(1)).confirmed != nil)
        let watch = try DaemonFrame(.control, encoding: ControlRequest.watch)
        let step = link.receive(try device.send(watch, on: opened.stream), access: &access, now: after(9))
        #expect(step.confirmed == nil)
        #expect(step.events == [.frame(opened.stream, watch)])
        #expect(access.devices[phone.publicKey]?.lastSeen == after(1))
    }

    // MARK: A device that is not

    // Told why, so it stops trying and can say so. A hang up alone reads
    // like a network that dropped.
    @Test func aDeviceTheHostHasNotPairedWithIsToldSoAndThatIsAll() throws {
        var access = try paired(with: Key())
        let link = DeviceLink(key: host)
        let device = TestDevice(key: phone, host: host.publicKey)
        let step = link.receive(try device.hello(), access: &access, now: start)
        #expect(step.isOver)
        #expect(step.confirmed == nil)
        device.receive(step.bytes)
        #expect(device.reply == HostReply(refusing: .unpaired))
        #expect(access.devices.all.count == 1)
        #expect(link.isOver)
    }

    @Test func aDeviceThatSaysACodeNotOnShowIsToldSo() throws {
        var access = DeviceAccess()
        let old = access.invite(now: start).code
        access.invite(now: start)
        let link = DeviceLink(key: host)
        let device = TestDevice(key: phone, host: host.publicKey)
        let step = link.receive(try device.hello(ClientHello(code: old)), access: &access, now: start)
        #expect(step.isOver)
        device.receive(step.bytes)
        #expect(device.reply == HostReply(refusing: .code))
        #expect(access.devices.all.isEmpty)
        #expect(access.invitation != nil)
    }

    // Not a device of Beam's, or not one this host can make out. It is owed
    // no answer.
    @Test func aHelloThatCannotBeReadIsHungUpOnUnanswered() throws {
        var access = try paired(with: phone)
        let garbage = try NoiseMessageReader.framed([UInt8](repeating: 7, count: 96))
        let other = TestDevice(key: phone, host: host.publicKey, prologue: Array("beam 2".utf8))
        let stranger = TestDevice(key: phone, host: Key().publicKey)
        let wordy = TestDevice(key: phone, host: host.publicKey)
        let hellos = [
            garbage, try other.hello(), try stranger.hello(), try wordy.hello(payload: Array("hello".utf8)),
            try NoiseMessageReader.framed([]),
        ]
        for hello in hellos {
            let link = DeviceLink(key: host)
            let step = link.receive(hello, access: &access, now: start)
            #expect(step.isOver)
            #expect(step.bytes.isEmpty)
            #expect(link.isOver)
        }
    }

    // A hello proves which key sealed it, not that its holder is there now.
    // Whoever sends a copy is answered, cannot read the answer, and can say
    // nothing after it that opens.
    @Test func aCopyOfAHelloIsAnsweredAndPairsNobody() throws {
        var access = DeviceAccess()
        let code = access.invite(now: start).code
        let device = TestDevice(key: phone, host: host.publicKey)
        let hello = try device.hello(ClientHello(code: code, name: DeviceName("Phone")))

        let link = DeviceLink(key: host)
        let answered = link.receive(hello, access: &access, now: start)
        #expect(!answered.isOver)
        #expect(!answered.bytes.isEmpty)
        let guess = try NoiseMessageReader.framed([UInt8](repeating: 0, count: 64))
        let step = link.receive(guess, access: &access, now: after(1))
        #expect(step.isOver)
        #expect(step.confirmed == nil)
        #expect(step.bytes.isEmpty)
        #expect(access.devices.all.isEmpty)
        #expect(access.invitation?.isMet(by: code, now: after(1)) == true)
    }

    // Between the hello and the channel everything can still change.
    @Test func aDeviceRevokedBeforeItsChannelOpensIsHungUpOn() throws {
        var access = try paired(with: phone)
        let (link, device) = try greeted(access: &access)
        access.devices.revoke(phone.publicKey)
        let step = link.receive(try device.open(with: try list()).bytes, access: &access, now: after(1))
        #expect(step.isOver)
        #expect(step.confirmed == nil)
        #expect(step.events.isEmpty)
        #expect(access.devices.all.isEmpty)
        #expect(link.device == nil)
    }

    // MARK: The channel

    @Test func aMessageThatDoesNotOpenEndsTheLink() throws {
        var access = try paired(with: phone)
        let (link, device) = try greeted(access: &access)
        let opened = try device.open(with: try list())
        _ = link.receive(opened.bytes, access: &access, now: after(1))

        var damaged = try device.send(try list(), on: opened.stream)
        damaged[NoiseMessageReader.lengthSize + 2] ^= 1
        let step = link.receive(damaged, access: &access, now: after(2))
        #expect(step.isOver)
        #expect(step.events.isEmpty)
        // What follows it cannot be trusted either.
        let later = link.receive(try device.send(try list(), on: opened.stream), access: &access, now: after(3))
        #expect(later.isOver)
        #expect(later.events.isEmpty)
        #expect(later.bytes.isEmpty)
    }

    // A channel carries stream frames and nothing else.
    @Test func aMessageTooShortToBeAFrameEndsTheLink() throws {
        var access = try paired(with: phone)
        let (link, device) = try greeted(access: &access)
        _ = link.receive(try device.open(with: try list()).bytes, access: &access, now: after(1))
        // One byte short of a frame's header.
        let step = link.receive(try device.sealed([1, 2, 3, 4]), access: &access, now: after(2))
        #expect(step.isOver)
        #expect(step.events.isEmpty)
    }

    // A read ends wherever the network cut it.
    @Test func howeverTheBytesAreSplitTheSameIsHeard() throws {
        var access = try paired(with: phone)
        let link = DeviceLink(key: host)
        let device = TestDevice(key: phone, host: host.publicKey)
        var sent: [UInt8] = []
        var confirmed = 0
        var events: [StreamTable.Event] = []
        let deliver = { (bytes: [UInt8], step: Int) in
            for offset in stride(from: 0, to: bytes.count, by: step) {
                let read = bytes[offset..<min(offset + step, bytes.count)]
                let taken = link.receive(read, access: &access, now: self.start)
                sent += taken.bytes
                confirmed += taken.confirmed == nil ? 0 : 1
                events += taken.events
                #expect(!taken.isOver)
            }
        }
        deliver(try device.hello(), 1)
        device.receive(sent)
        let first = try device.open(with: try list())
        let second = try device.open(with: try DaemonFrame(.control, encoding: ControlRequest.watch))
        let large = DaemonFrame(.input, payload: [UInt8](repeating: 9, count: 200_000))
        // Several messages to a read, and one message over several reads.
        deliver(first.bytes + second.bytes + (try device.send(large, on: first.stream)), 50_000)
        #expect(confirmed == 1)
        let watch = try DaemonFrame(.control, encoding: ControlRequest.watch)
        #expect(events == [.opened(1, try list()), .opened(2, watch), .frame(1, large)])
    }

    // MARK: What the host sends

    @Test func whatTheHostSendsOnAStreamOpensAtTheDevice() throws {
        var access = try paired(with: phone)
        let (link, device) = try greeted(access: &access)
        let opened = try device.open(with: try list())
        _ = link.receive(opened.bytes, access: &access, now: after(1))

        let sessions = try DaemonFrame(.control, encoding: ControlEvent.sessions([], supports: [.watch]))
        // A megabyte is many messages.
        let replay = DaemonFrame(.output, payload: [UInt8](repeating: 3, count: DaemonFrame.maximumPayload))
        device.receive(link.send(sessions, on: opened.stream) + link.send(replay, on: opened.stream))
        #expect(device.events == [.frame(opened.stream, sessions), .frame(opened.stream, replay)])
        #expect(!device.isBroken)

        device.receive(link.close(opened.stream))
        #expect(device.events.last == .closed(opened.stream))
        // Nothing is sent on a stream that is not open, or twice closed.
        #expect(link.send(sessions, on: opened.stream).isEmpty)
        #expect(link.close(opened.stream).isEmpty)
        #expect(link.send(sessions, on: 99).isEmpty)
    }

    // What the table owes the other end is sent without the owner asking.
    @Test func aStreamTheHostWillNotHaveIsClosedAtTheDevice() throws {
        var access = try paired(with: phone)
        let (link, device) = try greeted(access: &access)
        let opened = try device.open(with: try list())
        _ = link.receive(opened.bytes, access: &access, now: after(1))
        // Bytes that are no frame of the local protocol.
        let garbage = try device.wire([StreamFrame(.data, stream: opened.stream, payload: [0xEE, 0, 0, 0, 0])])
        let step = link.receive(garbage, access: &access, now: after(2))
        #expect(step.events == [.closed(opened.stream)])
        #expect(!step.isOver)
        device.receive(step.bytes)
        #expect(device.events == [.closed(opened.stream)])
    }

    @Test func nothingIsSentBeforeADeviceIsConfirmedOrOnceALinkIsOver() throws {
        var access = try paired(with: phone)
        let (link, device) = try greeted(access: &access)
        let frame = try list()
        #expect(link.send(frame, on: 1).isEmpty)
        _ = link.receive(try device.open(with: frame).bytes, access: &access, now: after(1))
        #expect(!link.send(frame, on: 1).isEmpty)
        link.end()
        #expect(link.isOver)
        #expect(link.send(frame, on: 1).isEmpty)
        #expect(link.receive(try device.send(frame, on: 1), access: &access, now: after(2)).isOver)
    }
}
