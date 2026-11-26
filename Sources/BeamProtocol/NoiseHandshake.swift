import CryptoKit
import Foundation

/// One end of a Noise IK handshake (`Noise_IK_25519_ChaChaPoly_SHA256`),
/// which opens every connection between a host and a client that is not on
/// the host's own machine.
///
/// The client knows the host's key before it connects, from pairing. So its
/// first message already says who it is, to that host alone, and carries a
/// payload only that host can read. The host's answer proves the host. Two
/// messages in, each end holds a channel only the other can read or write,
/// and knows the key the other proved it holds.
///
/// A first message says nothing of when it was made: a copy of an old one
/// reads the same. Whoever sent a copy cannot read the answer or seal
/// anything after it, so a host learns that its client is there now from
/// the first message on the channel, not from the handshake. What a first
/// message's payload asks for must be safe to be asked twice.
///
/// A handshake cannot be copied, nor can the channel it hands over: a copy
/// would seal its next message under the same key and count as the original.
public struct NoiseHandshake: ~Copyable {
    public typealias PrivateKey = Curve25519.KeyAgreement.PrivateKey
    public typealias PublicKey = Curve25519.KeyAgreement.PublicKey

    public enum Failure: Error, Equatable {
        /// Too short to hold what its place in the handshake says it does.
        case malformed
        /// Not made for this key, prologue and handshake, or damaged.
        case refused
        /// A payload with no room left for it in one message.
        case tooLong
        /// Asked to write, read or hand over the channel out of turn, or
        /// after a message was refused: a handshake that failed is over. So
        /// is one that has handed over its channel.
        case outOfTurn
    }

    /// What each end holds once the handshake is over.
    public struct Channel: ~Copyable, Sendable {
        public var sending: NoiseCipher
        public var receiving: NoiseCipher
        /// The other end's own key, which it has proved it holds.
        public let peer: PublicKey
        /// A hash of the whole handshake: the same at both ends, and of no
        /// other connection.
        public let hash: [UInt8]
    }

    private enum Step {
        case hello, reply, done, over, failed
    }

    /// The prologue both ends of a Beam connection name, so a handshake made
    /// for anything else is refused. It never changes: what a newer end has
    /// to say goes in the hello and its reply, where an older one skips it.
    public static let prologue: [UInt8] = Array("beam".utf8)

    private static let keySize = 32
    /// A key sealed: itself and a tag.
    private static let sealedKeySize = keySize + NoiseCipher.tagSize
    /// The first message with an empty payload: the initiator's handshake
    /// key, its own key sealed, and the payload's tag.
    private static let helloSize = keySize + sealedKeySize + NoiseCipher.tagSize
    /// The second with an empty payload: the responder's handshake key and
    /// the payload's tag.
    private static let replySize = keySize + NoiseCipher.tagSize

    private let isInitiator: Bool
    private let key: PrivateKey
    /// This handshake's own key, never used for another.
    private let ephemeral: PrivateKey
    private var state: SymmetricState
    private var step = Step.hello
    /// The other end's own key: known to an initiator from the start, and to
    /// a responder once it has read the first message.
    public private(set) var peer: PublicKey?
    private var peerEphemeral: PublicKey?

    /// The end that connects, to the host whose key is `peer`. Both ends
    /// name the same `prologue`, or refuse each other.
    public static func initiator(key: PrivateKey, peer: PublicKey, prologue: [UInt8]) -> NoiseHandshake {
        NoiseHandshake(initiatorWith: key, peer: peer, prologue: prologue, ephemeral: PrivateKey())
    }

    /// The end that is connected to.
    public static func responder(key: PrivateKey, prologue: [UInt8]) -> NoiseHandshake {
        NoiseHandshake(responderWith: key, prologue: prologue, ephemeral: PrivateKey())
    }

    /// `ephemeral` is given only to reach a published answer in a test.
    init(initiatorWith key: PrivateKey, peer: PublicKey, prologue: [UInt8], ephemeral: PrivateKey) {
        isInitiator = true
        self.key = key
        self.ephemeral = ephemeral
        self.peer = peer
        state = SymmetricState(prologue: prologue)
        state.mixHash(Array(peer.rawRepresentation))
    }

    init(responderWith key: PrivateKey, prologue: [UInt8], ephemeral: PrivateKey) {
        isInitiator = false
        self.key = key
        self.ephemeral = ephemeral
        state = SymmetricState(prologue: prologue)
        state.mixHash(Array(key.publicKey.rawRepresentation))
    }

    /// This end's next message, carrying `payload` sealed.
    public mutating func write(_ payload: [UInt8] = []) throws(Failure) -> [UInt8] {
        guard step == (isInitiator ? .hello : .reply) else { throw .outOfTurn }
        // Before anything is mixed in, so a shorter one can still be sent.
        let room = NoiseCipher.maximumMessage - (isInitiator ? Self.helloSize : Self.replySize)
        guard payload.count <= room else { throw .tooLong }
        step = .failed
        let message = try isInitiator ? writeHello(payload) : writeReply(payload)
        step = isInitiator ? .reply : .done
        return message
    }

    /// The payload of the other end's next message.
    public mutating func read(_ message: [UInt8]) throws(Failure) -> [UInt8] {
        guard step == (isInitiator ? .reply : .hello) else { throw .outOfTurn }
        step = .failed
        let payload = try isInitiator ? readReply(message) : readHello(message)
        step = isInitiator ? .done : .reply
        return payload
    }

    /// The channel, once both messages have passed, and once only: a second
    /// would seal its messages with the keys and counts of the first.
    public mutating func channel() throws(Failure) -> Channel {
        guard step == .done, let peer else { throw .outOfTurn }
        step = .over
        let keys = state.split()
        return Channel(
            sending: NoiseCipher(key: isInitiator ? keys.initiator : keys.responder),
            receiving: NoiseCipher(key: isInitiator ? keys.responder : keys.initiator), peer: peer, hash: state.hash)
    }

    // Noise writes IK as `-> e, es, s, ss` then `<- e, ee, se`: each end's
    // handshake key in the clear, then the secrets every pair of keys
    // agrees on, mixed in as they become possible.

    private mutating func writeHello(_ payload: [UInt8]) throws(Failure) -> [UInt8] {
        guard let peer else { throw .outOfTurn }
        var message = Array(ephemeral.publicKey.rawRepresentation)
        state.mixHash(message)
        state.mixKey(try Self.agree(ephemeral, peer))
        message += try state.seal(Array(key.publicKey.rawRepresentation))
        state.mixKey(try Self.agree(key, peer))
        message += try state.seal(payload)
        return message
    }

    private mutating func readHello(_ message: [UInt8]) throws(Failure) -> [UInt8] {
        guard (Self.helloSize...NoiseCipher.maximumMessage).contains(message.count) else { throw .malformed }
        let sealedKeyEnd = Self.keySize + Self.sealedKeySize
        let theirs = try Self.publicKey(message[..<Self.keySize])
        state.mixHash(Array(message[..<Self.keySize]))
        state.mixKey(try Self.agree(key, theirs))
        let identity = try Self.publicKey(try state.open(Array(message[Self.keySize..<sealedKeyEnd]))[...])
        state.mixKey(try Self.agree(key, identity))
        let payload = try state.open(Array(message[sealedKeyEnd...]))
        peerEphemeral = theirs
        peer = identity
        return payload
    }

    private mutating func writeReply(_ payload: [UInt8]) throws(Failure) -> [UInt8] {
        guard let peer, let peerEphemeral else { throw .outOfTurn }
        var message = Array(ephemeral.publicKey.rawRepresentation)
        state.mixHash(message)
        state.mixKey(try Self.agree(ephemeral, peerEphemeral))
        state.mixKey(try Self.agree(ephemeral, peer))
        message += try state.seal(payload)
        return message
    }

    private mutating func readReply(_ message: [UInt8]) throws(Failure) -> [UInt8] {
        guard (Self.replySize...NoiseCipher.maximumMessage).contains(message.count) else { throw .malformed }
        let theirs = try Self.publicKey(message[..<Self.keySize])
        state.mixHash(Array(message[..<Self.keySize]))
        state.mixKey(try Self.agree(ephemeral, theirs))
        state.mixKey(try Self.agree(key, theirs))
        return try state.open(Array(message[Self.keySize...]))
    }

    private static func publicKey(_ bytes: ArraySlice<UInt8>) throws(Failure) -> PublicKey {
        guard let key = try? PublicKey(rawRepresentation: bytes) else { throw .refused }
        return key
    }

    /// The secret `key` and `peer` agree on. A point of low order agrees on
    /// zeros with every key, which would prove nothing of who sent it.
    private static func agree(_ key: PrivateKey, _ peer: PublicKey) throws(Failure) -> [UInt8] {
        guard let secret = try? key.sharedSecretFromKeyAgreement(with: peer) else { throw .refused }
        let bytes = secret.withUnsafeBytes { Array($0) }
        guard bytes.reduce(0, |) != 0 else { throw .refused }
        return bytes
    }
}
