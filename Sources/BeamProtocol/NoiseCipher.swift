import CryptoKit
import Foundation

/// One direction of a Noise channel: a key, and the count of the messages it
/// has sealed or opened, which is each one's nonce. ChaCha20-Poly1305.
///
/// Each end counts for itself and the count is never sent, so a message
/// opens once and only in its place. One that was dropped, sent twice or
/// moved is refused, and the channel is over: it runs on a stream, which
/// does none of those by itself.
///
/// It cannot be copied. Two copies would each seal their next message with
/// the same key and count, which gives away both messages and the key that
/// vouches for them.
public struct NoiseCipher: ~Copyable, Sendable {
    public enum Failure: Error, Equatable {
        /// Not sealed with this key at this count: forged, damaged, sent
        /// twice or out of place.
        case refused
        /// More than one Noise message holds.
        case tooLong
        /// The key has sealed every message it may.
        case exhausted
    }

    public static let tagSize = 16
    /// The most a sealed message may be, by Noise's rule: what bounds a read.
    public static let maximumMessage = 65535
    public static let maximumPlaintext = maximumMessage - tagSize

    private let key: SymmetricKey
    private var count: UInt64
    /// Set by the first message that does not open.
    private var isOver = false

    init(key: [UInt8], count: UInt64 = 0) {
        self.key = SymmetricKey(data: key)
        self.count = count
    }

    /// `plaintext` sealed, with its tag after it. `data` is not sent, and the
    /// other end must name the same to open it.
    public mutating func seal(_ plaintext: [UInt8], authenticating data: [UInt8] = []) throws(Failure) -> [UInt8] {
        guard plaintext.count <= Self.maximumPlaintext else { throw .tooLong }
        guard count < .max else { throw .exhausted }
        let box: ChaChaPoly.SealedBox
        do {
            box = try ChaChaPoly.seal(plaintext, using: key, nonce: nonce(), authenticating: data)
        } catch {
            throw .refused
        }
        count += 1
        return Array(box.ciphertext) + Array(box.tag)
    }

    /// What `message` was sealed from. After one that is refused nothing
    /// more opens: what follows it on the stream cannot be trusted either.
    public mutating func open(_ message: [UInt8], authenticating data: [UInt8] = []) throws(Failure) -> [UInt8] {
        guard !isOver else { throw .refused }
        guard count < .max else { throw .exhausted }
        guard let plaintext = plaintext(of: message, authenticating: data) else {
            isOver = true
            throw .refused
        }
        count += 1
        return plaintext
    }

    private func plaintext(of message: [UInt8], authenticating data: [UInt8]) -> [UInt8]? {
        guard (Self.tagSize...Self.maximumMessage).contains(message.count) else { return nil }
        let end = message.count - Self.tagSize
        guard let box = try? ChaChaPoly.SealedBox(nonce: nonce(), ciphertext: message[..<end], tag: message[end...]),
            let plaintext = try? ChaChaPoly.open(box, using: key, authenticating: data)
        else { return nil }
        return Array(plaintext)
    }

    /// Four zero bytes, then the count, little-endian: Noise's nonce for
    /// ChaChaPoly. The last count is kept back by Noise, and never reached.
    private func nonce() throws -> ChaChaPoly.Nonce {
        try ChaChaPoly.Nonce(data: [0, 0, 0, 0] + withUnsafeBytes(of: count.littleEndian, Array.init))
    }
}
