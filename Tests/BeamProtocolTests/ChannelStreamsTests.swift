import BeamProtocol
import CryptoKit
import Foundation
import Testing

/// Every layer between a device and a host at once, as the two programs
/// will stack them: bytes on a wire, Noise messages cut from the bytes, the
/// handshake, then each of the channel's messages opened into a stream frame
/// and the streams' bytes into the local protocol's frames.
struct ChannelStreamsTests {
    typealias Key = NoiseHandshake.PrivateKey

    private let prologue = Array("beam".utf8)
    private let size = WindowSize(columns: 51, rows: 30, width: 408, height: 510)

    /// `frames` as they go on the wire: each sealed as one Noise message
    /// and sent behind its length.
    private func wire(_ frames: [StreamFrame], sealedBy cipher: inout NoiseCipher) throws -> [UInt8] {
        var bytes: [UInt8] = []
        for frame in frames {
            bytes += try NoiseMessageReader.framed(try cipher.seal(frame.bytes))
        }
        return bytes
    }

    /// What `wire`, arriving `step` bytes to a read, comes to at an end.
    private func take(
        _ wire: [UInt8], by step: Int, reader: inout NoiseMessageReader, cipher: inout NoiseCipher,
        table: inout StreamTable
    ) throws -> StreamTable.Received {
        var all = StreamTable.Received()
        for start in stride(from: 0, to: wire.count, by: step) {
            reader.append(wire[start..<min(start + step, wire.count)])
            while let message = reader.next() {
                let received = table.receive(try StreamFrame(try cipher.open(message)))
                all.events += received.events
                all.replies += received.replies
            }
        }
        return all
    }

    @Test func aDeviceOpensStreamsAndItsHostAnswersThroughEveryLayer() throws {
        let hostKey = Key()
        var client = NoiseHandshake.initiator(key: Key(), peer: hostKey.publicKey, prologue: prologue)
        var server = NoiseHandshake.responder(key: hostKey, prologue: prologue)
        var hostReader = NoiseMessageReader()
        var phoneReader = NoiseMessageReader()

        // The handshake's two messages are cut from the same bytes the
        // channel's will be, here a byte to a read.
        for byte in try NoiseMessageReader.framed(try client.write(try ClientHello().payload())) {
            #expect(hostReader.next() == nil)
            hostReader.append([byte])
        }
        let hello = hostReader.next()
        #expect(ClientHello(payload: try server.read(try #require(hello))) == ClientHello())
        phoneReader.append(try NoiseMessageReader.framed(try server.write()))
        let reply = phoneReader.next()
        _ = try client.read(try #require(reply))
        var near = try client.channel()
        var far = try server.channel()
        var phone = StreamTable.client()
        var host = StreamTable.host()

        // The device opens a control stream and a view of one pane.
        let list = try DaemonFrame(.control, encoding: ControlRequest.list)
        let view = try DaemonFrame(.view, encoding: ViewRequest(pane: PaneID(), size: size, scrollback: 200))
        let control = phone.open(with: list)
        let viewing = phone.open(with: view)
        let opening = try #require(control).frames + (try #require(viewing).frames)
        let asked = try take(
            try wire(opening, sealedBy: &near.sending), by: 7, reader: &hostReader, cipher: &far.receiving, table: &host
        )
        #expect(asked == StreamTable.Received(events: [.opened(1, list), .opened(2, view)]))

        // The host answers both. The view's replay is a megabyte, which is
        // seventeen messages, and what the control stream has to say goes
        // between two of them without waiting for the last.
        let sessions = try DaemonFrame(.control, encoding: ControlEvent.sessions([], supports: [.watch, .view]))
        let resized = ViewEvent.resized(size, isOwner: true).frame
        let replay = ViewEvent.output((0..<DaemonFrame.maximumPayload).map { UInt8(truncatingIfNeeded: $0 &* 31) })
            .frame
        let ended = ViewEvent.ended.frame
        var answer = StreamFrame.data(splitting: resized.bytes + replay.bytes + ended.bytes, on: 2)
        #expect(answer.count == 17)
        answer.insert(contentsOf: StreamFrame.data(splitting: sessions.bytes, on: 1), at: 5)
        let closed = host.close(2)
        answer.append(try #require(closed))
        let answered = try take(
            try wire(answer, sealedBy: &far.sending), by: 4093, reader: &phoneReader, cipher: &near.receiving,
            table: &phone)
        let heard: [StreamTable.Event] = [
            .frame(2, resized), .frame(1, sessions), .frame(2, replay), .frame(2, ended), .closed(2),
        ]
        #expect(answered == StreamTable.Received(events: heard))
        #expect(try ViewEvent(replay) == .output(replay.payload))

        // What the device typed before it heard the stream had closed is
        // dropped at the host, and the control stream goes on.
        let typed = StreamFrame.data(splitting: DaemonFrame(.input, payload: Array("ls\r".utf8)).bytes, on: 2)
        let watch = try DaemonFrame(.control, encoding: ControlRequest.watch)
        let later = try take(
            try wire(typed + StreamFrame.data(splitting: watch.bytes, on: 1), sealedBy: &near.sending), by: 1,
            reader: &hostReader, cipher: &far.receiving, table: &host)
        #expect(later == StreamTable.Received(events: [.frame(1, watch)]))
    }

    /// A device's first messages on a new channel as they go on the wire,
    /// an `open` and its first frame and then another `open`, and the
    /// host's end of the channel. A tuple cannot hold a channel.
    private struct Opening: ~Copyable {
        var sent: [UInt8]
        var more: [UInt8]
        var far: NoiseHandshake.Channel
    }

    private func openingOnTheWire() throws -> Opening {
        let hostKey = Key()
        var client = NoiseHandshake.initiator(key: Key(), peer: hostKey.publicKey, prologue: prologue)
        var server = NoiseHandshake.responder(key: hostKey, prologue: prologue)
        _ = try server.read(try client.write())
        _ = try client.read(try server.write())
        var near = try client.channel()
        var phone = StreamTable.client()
        let opening = phone.open(with: try DaemonFrame(.control, encoding: ControlRequest.list))
        let sent = try wire(try #require(opening).frames, sealedBy: &near.sending)
        let more = try wire([StreamFrame(.open, stream: 2)], sealedBy: &near.sending)
        return Opening(sent: sent, more: more, far: try server.channel())
    }

    // A message changed on the wire does not open, and after it nothing
    // does: what is over is the connection, not one stream.
    @Test func aChannelWhoseBytesWereChangedOnTheWireOpensNothingMore() throws {
        var opening = try openingOnTheWire()
        opening.sent[NoiseMessageReader.lengthSize + 3] ^= 1

        var reader = NoiseMessageReader()
        var host = StreamTable.host()
        #expect(throws: NoiseCipher.Failure.refused) {
            try take(opening.sent, by: 64, reader: &reader, cipher: &opening.far.receiving, table: &host)
        }
        #expect(host.count == 0)
        #expect(throws: NoiseCipher.Failure.refused) {
            try take(opening.more, by: 64, reader: &reader, cipher: &opening.far.receiving, table: &host)
        }
        #expect(host.count == 0)
    }

    // The length in front of a message is not sealed with it, and need not
    // be: bytes cut at any other length are not the message that was
    // sealed. A longer one may wait for bytes that never come, which is
    // all a wire can do to a connection anyway.
    @Test(arguments: [-21, -1, 1, 9, 300])
    func aLengthChangedOnTheWireOpensNothing(_ change: Int) throws {
        var opening = try openingOnTheWire()
        let length = Int(opening.sent[0]) + change
        try #require(length >= 0)
        opening.sent[0] = UInt8(length & 0xff)
        opening.sent[1] = UInt8(length >> 8)

        var reader = NoiseMessageReader()
        var host = StreamTable.host()
        do {
            let received = try take(
                opening.sent + opening.more, by: 64, reader: &reader, cipher: &opening.far.receiving, table: &host)
            #expect(received == StreamTable.Received())
        } catch {
            #expect(error as? NoiseCipher.Failure == .refused)
        }
        #expect(host.count == 0)
    }
}
