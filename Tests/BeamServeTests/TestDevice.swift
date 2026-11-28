import BeamProtocol
import Foundation

/// A device's end of a connection, made of what `BeamProtocol` gives a phone
/// and with no socket in it: it writes what a device sends, and reads what a
/// host answers.
final class TestDevice {
    typealias Key = NoiseHandshake.PrivateKey

    enum Failure: Error {
        case noChannel
        case noStream
    }

    let key: Key
    private var handshake: NoiseHandshake?
    private var channel: NoiseHandshake.Channel?
    private var reader = NoiseMessageReader()
    private var table = StreamTable.client()
    /// What the host said to its hello, once that has arrived.
    private(set) var reply: HostReply?
    /// Everything its streams have heard.
    private(set) var events: [StreamTable.Event] = []
    /// What the session printed, as each view was sent it, kept as it
    /// arrives: a view can be sent megabytes.
    private var outputs: [UInt32: [UInt8]] = [:]
    /// Set once the host sent something that did not open or made no sense.
    private(set) var isBroken = false

    init(key: Key = Key(), host: NoiseHandshake.PublicKey, prologue: [UInt8] = NoiseHandshake.prologue) {
        self.key = key
        handshake = .initiator(key: key, peer: host, prologue: prologue)
    }

    /// Its hello, as it goes on the wire.
    func hello(_ hello: ClientHello = ClientHello()) throws -> [UInt8] {
        try self.hello(payload: try hello.payload())
    }

    /// A hello that says `payload`, whatever that is.
    func hello(payload: [UInt8]) throws -> [UInt8] {
        guard let message = try handshake?.write(payload) else { throw Failure.noChannel }
        return try NoiseMessageReader.framed(message)
    }

    /// Takes what the host sent: its reply, then whatever is on the channel.
    func receive(_ bytes: [UInt8]) {
        reader.append(bytes)
        while !isBroken, let message = reader.next() {
            if reply == nil {
                guard let reply = readReply(message) else {
                    isBroken = true
                    return
                }
                self.reply = reply
                openChannel()
            } else {
                guard let plain = try? channel?.receiving.open(message), let frame = try? StreamFrame(plain) else {
                    isBroken = true
                    return
                }
                hear(table.receive(frame).events)
            }
        }
    }

    private func hear(_ heard: [StreamTable.Event]) {
        events += heard
        for case .frame(let stream, let frame) in heard {
            guard case .output(let bytes) = try? ViewEvent(frame) else { continue }
            outputs[stream, default: []] += bytes
        }
    }

    private func readReply(_ message: [UInt8]) -> HostReply? {
        guard let payload = try? handshake?.read(message) else { return nil }
        return HostReply(payload: payload)
    }

    private func openChannel() {
        channel = try? handshake?.channel()
        handshake = nil
    }

    /// `plain` sealed as one message, as it goes on the wire, whether or
    /// not it is a frame.
    func sealed(_ plain: [UInt8]) throws -> [UInt8] {
        guard let sealed = try channel?.sending.seal(plain) else { throw Failure.noChannel }
        return try NoiseMessageReader.framed(sealed)
    }

    /// `frames` sealed, as they go on the wire.
    func wire(_ frames: [StreamFrame]) throws -> [UInt8] {
        try frames.flatMap { try sealed($0.bytes) }
    }

    /// Opens a stream with `first`, and gives its number and what to send.
    func open(with first: DaemonFrame) throws -> (stream: UInt32, bytes: [UInt8]) {
        guard let opened = table.open(with: first) else { throw Failure.noStream }
        return (opened.stream, try wire(opened.frames))
    }

    /// `frame` on `stream`, as it goes on the wire.
    func send(_ frame: DaemonFrame, on stream: UInt32) throws -> [UInt8] {
        try wire(StreamFrame.data(splitting: frame.bytes, on: stream))
    }

    /// Closes `stream`, and gives what to send.
    func close(_ stream: UInt32) throws -> [UInt8] {
        guard let closing = table.close(stream) else { throw Failure.noStream }
        return try wire([closing])
    }

    /// The frames that have arrived whole on `stream`.
    func frames(on stream: UInt32) -> [DaemonFrame] {
        events.compactMap { event in
            guard case .frame(stream, let frame) = event else { return nil }
            return frame
        }
    }

    /// What the session printed, as the view on `stream` was sent it.
    func output(on stream: UInt32) -> [UInt8] {
        outputs[stream] ?? []
    }

    func text(on stream: UInt32) -> String {
        String(decoding: output(on: stream), as: UTF8.self)
    }

    /// How many bytes of the view on `stream` it holds: what it would say
    /// to have the view go on from there.
    func held(on stream: UInt32) -> UInt64 {
        frames(on: stream).reduce(0) { $0 + UInt64($1.byteCount) }
    }
}
