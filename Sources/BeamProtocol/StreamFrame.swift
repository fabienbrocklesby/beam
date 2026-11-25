/// One message on a channel, sealed as one Noise message: it opens a stream,
/// carries some of a stream's bytes, or closes one. Written as the kind
/// byte, the stream's number as a little-endian `UInt32`, then the payload,
/// which runs to the end of the message.
///
/// A stream is one of the local connection kinds (`docs/sessions.md`)
/// carried between a device and a host: its bytes are that connection's
/// frames, a `DaemonFrame` each, and its first frame says which kind it is.
/// A frame of a megabyte is many of these, and frames of other streams may
/// come between them (`StreamTable`).
///
/// `open` and `close` carry nothing today. Whatever one does carry is
/// skipped, and so is a frame of a kind this end has not heard of: a newer
/// end can say more.
public struct StreamFrame: Equatable, Sendable {
    public struct Kind: RawRepresentable, Hashable, Sendable {
        public var rawValue: UInt8

        public init(rawValue: UInt8) {
            self.rawValue = rawValue
        }

        /// The client starts a stream, under a number it has not used on
        /// this channel before.
        public static let open = Kind(rawValue: 1)
        /// The stream's next bytes, from either end.
        public static let data = Kind(rawValue: 2)
        /// Either end is done with the stream: it sends no more on it, and
        /// drops what still arrives.
        public static let close = Kind(rawValue: 3)
    }

    public enum Failure: Error, Equatable {
        /// Too short to say which stream it is for.
        case malformed
    }

    public static let headerSize = 5
    /// The most one frame carries, which fills one Noise message.
    public static let maximumPayload = NoiseCipher.maximumPlaintext - headerSize

    public var kind: Kind
    public var stream: UInt32
    public var payload: [UInt8]

    public init(_ kind: Kind, stream: UInt32, payload: [UInt8] = []) {
        self.kind = kind
        self.stream = stream
        self.payload = payload
    }

    /// The frame a Noise message opened to.
    public init(_ bytes: [UInt8]) throws(Failure) {
        guard bytes.count >= Self.headerSize else { throw .malformed }
        kind = Kind(rawValue: bytes[0])
        stream = (1...4).reduce(0) { $0 | UInt32(bytes[$1]) << (8 * ($1 - 1)) }
        payload = Array(bytes[Self.headerSize...])
    }

    /// What is sealed.
    public var bytes: [UInt8] {
        [kind.rawValue] + withUnsafeBytes(of: stream.littleEndian, Array.init) + payload
    }

    /// `bytes` as `data` frames for `stream`, none longer than one message
    /// holds. They are sent in this order, and frames of other streams may
    /// go between them.
    public static func data(splitting bytes: [UInt8], on stream: UInt32) -> [StreamFrame] {
        Swift.stride(from: 0, to: bytes.count, by: maximumPayload).map { start in
            StreamFrame(.data, stream: stream, payload: Array(bytes[start..<min(start + maximumPayload, bytes.count)]))
        }
    }
}
