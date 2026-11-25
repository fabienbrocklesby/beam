import Foundation

/// What a host shows a device so the two can pair: what it is called, the key
/// it will prove it holds, where it can be reached, and a code good once.
///
/// It travels as the text of a QR code, from the host's screen to the
/// device's camera, as one address:
/// `beam://pair?name=NAME&key=KEY&at=HOST:PORT&code=CODE`. The key and the
/// code are hexadecimal, `at` is said once for each place, and the code comes
/// last, so an offer cut short anywhere has lost it.
///
/// A device reads whatever it is shown, so the reader bounds every field and
/// refuses what it cannot make out. Fields it does not know are skipped: a
/// newer host can say more to every device. A change no older device could
/// read gets an address of its own, which they refuse as not an offer.
public struct PairingOffer: Sendable {
    public enum Failure: Error, Equatable {
        /// Not an offer: some other QR code, or a form of offer this Beam
        /// has not heard of.
        case unknownForm
        /// An offer that says too little, too much, or something that cannot
        /// be read.
        case malformed
    }

    private enum Field: String {
        case name, key, code, at
    }

    /// The most places a host offers, and the most a device takes.
    public static let maximumAddresses = 8
    /// Room for every field at its longest, and for what a newer host adds.
    static let maximumLength = 4096

    private static let form = "beam://pair?"

    /// What the host calls itself. Empty when it did not say.
    public let name: DeviceName
    /// The host's own key: what a device's handshake is made to, and what
    /// it holds the host to on every connection after.
    public let key: NoiseHandshake.PublicKey
    /// Where to dial, in the order the host would have them tried.
    public let addresses: [Address]
    public let code: PairingCode

    /// An offer to show. Addresses past the most a device takes are left
    /// off.
    public init(name: DeviceName, key: NoiseHandshake.PublicKey, addresses: [Address], code: PairingCode) {
        self.name = name
        self.key = key
        self.addresses = Array(addresses.prefix(Self.maximumAddresses))
        self.code = code
    }

    /// The offer `text` spells: what a camera read from a QR, which may be
    /// anybody's.
    public init(parsing text: String) throws(Failure) {
        guard text.utf8.starts(with: Self.form.utf8) else { throw .unknownForm }
        guard text.utf8.count <= Self.maximumLength else { throw .malformed }
        var name: DeviceName?
        var key: NoiseHandshake.PublicKey?
        var code: PairingCode?
        var addresses: [Address] = []
        for pair in Substring(text.utf8.dropFirst(Self.form.utf8.count)).split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let field = parts.first.flatMap({ Field(rawValue: String($0)) }) else { continue }
            guard parts.count == 2, let value = parts[1].removingPercentEncoding else { throw .malformed }
            // Each is said once: two would leave it to the reader which one
            // the host meant.
            switch field {
            case .name:
                guard name == nil, let read = DeviceName(rawValue: value) else { throw .malformed }
                name = read
            case .key:
                guard key == nil, let bytes = [UInt8](hex: value), bytes.count == Self.keySize,
                    let read = try? NoiseHandshake.PublicKey(rawRepresentation: bytes)
                else { throw .malformed }
                key = read
            case .code:
                guard code == nil, let read = PairingCode(rawValue: value) else { throw .malformed }
                code = read
            case .at:
                guard addresses.count < Self.maximumAddresses, let read = Address(value) else { throw .malformed }
                addresses.append(read)
            }
        }
        guard let key, let code else { throw .malformed }
        self.init(name: name ?? DeviceName(""), key: key, addresses: addresses, code: code)
    }

    /// The text of the QR.
    public var text: String {
        var fields = ["name=" + Self.escaped(name.rawValue), "key=" + Array(key.rawRepresentation).hex]
        fields += addresses.map { "at=" + Self.escaped($0.description) }
        fields.append("code=" + code.rawValue)
        return Self.form + fields.joined(separator: "&")
    }

    private static let keySize = 32

    /// `value` with every byte but a letter, a digit or one of `-._~:`
    /// written as `%` and two digits, so the text is ASCII whatever a host
    /// is called: not every reader of a QR agrees on what the rest means.
    private static func escaped(_ value: String) -> String {
        var text = ""
        for byte in value.utf8 {
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "_"),
                UInt8(ascii: "~"), UInt8(ascii: ":"):
                text.unicodeScalars.append(Unicode.Scalar(byte))
            default:
                text += (byte < 0x10 ? "%0" : "%") + String(byte, radix: 16, uppercase: true)
            }
        }
        return text
    }
}
