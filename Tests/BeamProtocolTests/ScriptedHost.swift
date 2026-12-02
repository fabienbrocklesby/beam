import BeamProtocol

/// A host's end made of what `BeamProtocol` gives one, with no socket and no
/// beamd: it answers a hello, hears the device's streams, and sends whatever
/// a test has it send, including what no real host would.
final class ScriptedHost {
    enum Failure: Error {
        case noMessage
        case noChannel
    }

    let key = NoiseHandshake.PrivateKey()
    private var handshake: NoiseHandshake?
    private var channel: NoiseHandshake.Channel?
    private var reader = NoiseMessageReader()
    private var table = StreamTable.host()
    /// Everything the device's streams did, in order.
    private(set) var events: [StreamTable.Event] = []

    init() {
        handshake = .responder(key: key, prologue: NoiseHandshake.prologue)
    }

    /// Reads the hello in `bytes` and answers it with `payload`, whatever
    /// that is: by default, the reply that lets the device in.
    func answer(_ bytes: [UInt8], with payload: [UInt8]? = nil) throws -> [UInt8] {
        reader.append(bytes)
        guard let hello = reader.next() else { throw Failure.noMessage }
        _ = try handshake?.read(hello)
        guard let message = try handshake?.write(try payload ?? HostReply().payload()) else {
            throw Failure.noChannel
        }
        channel = try handshake?.channel()
        handshake = nil
        return try NoiseMessageReader.framed(message)
    }

    /// Takes what the device sent on the channel.
    func receive(_ bytes: [UInt8]) throws {
        reader.append(bytes)
        while let message = reader.next() {
            guard let plain = try channel?.receiving.open(message) else { throw Failure.noChannel }
            events += table.receive(try StreamFrame(plain)).events
        }
    }

    /// `frame` on `stream`, as it goes on the wire.
    func send(_ frame: DaemonFrame, on stream: UInt32) throws -> [UInt8] {
        var bytes: [UInt8] = []
        for part in StreamFrame.data(splitting: frame.bytes, on: stream) {
            guard let sealed = try channel?.sending.seal(part.bytes) else { throw Failure.noChannel }
            bytes += try NoiseMessageReader.framed(sealed)
        }
        return bytes
    }
}
