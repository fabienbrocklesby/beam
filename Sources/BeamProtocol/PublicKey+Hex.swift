import CryptoKit

// A key as it is written down: in a pairing QR, and in a host's list of
// devices.
extension Curve25519.KeyAgreement.PublicKey {
    static let hexLength = 64

    public var hex: String { Array(rawRepresentation).hex }

    /// Nil unless `hex` is a key's 64 digits.
    public init?(hex: some StringProtocol) {
        guard hex.utf8.count == Self.hexLength, let bytes = [UInt8](hex: hex),
            let key = try? Self(rawRepresentation: bytes)
        else { return nil }
        self = key
    }
}
