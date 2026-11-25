/// Cuts a byte stream into Noise messages, however reads happened to split
/// it: a handshake's two, then the channel's. Each is sent behind its length
/// as a `UInt16`, little-endian as every number in Beam's protocol is.
///
/// Sixteen bits say at most 65535, which is the longest message Noise has.
/// So there is no length to refuse, and whatever is written to it, the
/// reader never waits on more than one message's worth: what bounds a read
/// from a stranger is the width of the length itself.
///
/// That bounds what it waits on, not what it is handed: `append` keeps all it
/// is given. Its owner takes every message `next` has after each read, and
/// reads no more of a connection while it is still deciding what to do with
/// the last one.
public struct NoiseMessageReader: Sendable {
    public static let lengthSize = 2

    private var buffer: [UInt8] = []
    /// Where the next message's length starts in `buffer`. Read bytes are
    /// dropped in bulk, so a run of small messages does not copy the buffer
    /// once for each.
    private var start = 0

    public init() {}

    /// `message` as it is sent: its length, then itself.
    public static func framed(_ message: [UInt8]) throws(NoiseCipher.Failure) -> [UInt8] {
        guard let length = UInt16(exactly: message.count) else { throw .tooLong }
        return [UInt8(length & 0xff), UInt8(length >> 8)] + message
    }

    public mutating func append(_ bytes: some Sequence<UInt8>) {
        if start > 0, start * 2 >= buffer.count {
            buffer.removeFirst(start)
            start = 0
        }
        buffer.append(contentsOf: bytes)
    }

    /// The next whole message, or nil until more bytes arrive. Whether it
    /// is a message anyone sealed is for the handshake or the cipher to say.
    public mutating func next() -> [UInt8]? {
        guard buffer.count - start >= Self.lengthSize else { return nil }
        let length = Int(buffer[start]) | Int(buffer[start + 1]) << 8
        let messageStart = start + Self.lengthSize
        guard buffer.count - messageStart >= length else { return nil }
        start = messageStart + length
        return Array(buffer[messageStart..<start])
    }
}
