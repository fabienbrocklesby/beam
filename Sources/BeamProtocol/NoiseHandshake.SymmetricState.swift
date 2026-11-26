import CryptoKit
import Foundation

extension NoiseHandshake {
    /// What a handshake carries from one step to the next, as Noise names
    /// it: a hash of everything both ends have said, which every sealed part
    /// is bound to, and a chaining key every agreed secret is mixed into.
    ///
    /// Usable from inline only so that its symbols are public: a program
    /// that drops a handshake destroys this in place, and an optimised build
    /// otherwise leaves its metadata out for a type nothing outside the
    /// module names, which fails at the link
    /// (https://github.com/swiftlang/swift/issues/78734 is the same failure).
    @usableFromInline
    struct SymmetricState: ~Copyable {
        private var chainingKey: [UInt8]
        private(set) var hash: [UInt8]
        /// Keyed afresh by each secret mixed in.
        private var cipher: NoiseCipher?

        init(prologue: [UInt8]) {
            // The protocol's name is as long as a hash, so by Noise's rule
            // it is the first hash as it stands.
            hash = Array("Noise_IK_25519_ChaChaPoly_SHA256".utf8)
            chainingKey = hash
            mixHash(prologue)
        }

        mutating func mixHash(_ data: [UInt8]) {
            hash = Array(SHA256.hash(data: hash + data))
        }

        mutating func mixKey(_ secret: [UInt8]) {
            let (next, key) = Self.derive(from: chainingKey, secret)
            chainingKey = next
            cipher = NoiseCipher(key: key)
        }

        /// `plaintext` sealed under the last secret and bound to all said so
        /// far. IK seals nothing before its first secret, so with none there
        /// is nothing right to do.
        mutating func seal(_ plaintext: [UInt8]) throws(Failure) -> [UInt8] {
            guard cipher != nil else { throw .outOfTurn }
            guard let sealed = try? cipher?.seal(plaintext, authenticating: hash) else { throw .refused }
            mixHash(sealed)
            return sealed
        }

        mutating func open(_ sealed: [UInt8]) throws(Failure) -> [UInt8] {
            guard cipher != nil else { throw .outOfTurn }
            guard let plaintext = try? cipher?.open(sealed, authenticating: hash) else { throw .refused }
            mixHash(sealed)
            return plaintext
        }

        /// The channel's two keys once the handshake is over: the
        /// initiator's to send with, then the responder's.
        func split() -> (initiator: [UInt8], responder: [UInt8]) {
            Self.derive(from: chainingKey, [])
        }

        /// Noise's HKDF with two outputs, which is RFC 5869's with the
        /// chaining key as its salt and nothing as its info.
        private static func derive(from chainingKey: [UInt8], _ input: [UInt8]) -> ([UInt8], [UInt8]) {
            let extracted = HMAC<SHA256>.authenticationCode(for: input, using: SymmetricKey(data: chainingKey))
            let key = SymmetricKey(data: extracted)
            let first = Array(HMAC<SHA256>.authenticationCode(for: [1] as [UInt8], using: key))
            let second = Array(HMAC<SHA256>.authenticationCode(for: first + [2], using: key))
            return (first, second)
        }
    }
}
