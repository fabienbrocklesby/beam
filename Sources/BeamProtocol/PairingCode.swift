/// The code a host shows once, in the QR a device pairs from, and the device
/// says back in its first hello. 128 bits from the system's generator: it is
/// never typed, so nothing is gained by one short enough to guess.
///
/// Its text is 32 hexadecimal digits. Two codes are compared in the same
/// time whatever they hold, so how long a host takes to refuse a guess says
/// nothing of how near the guess came.
public struct PairingCode: RawRepresentable, Equatable, Codable, Sendable {
    public static let size = 16

    private let bytes: [UInt8]

    /// A new one. Only a host makes them, as it starts to show one
    /// (`PairingInvitation`).
    static func random() -> PairingCode {
        PairingCode(bytes: (0..<size).map { _ in UInt8.random(in: .min ... .max) })
    }

    private init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    /// Nil unless `rawValue` is a code's text: a guess of the wrong length
    /// is not compared at all.
    public init?(rawValue: String) {
        guard rawValue.utf8.count == Self.size * 2, let bytes = [UInt8](hex: rawValue) else { return nil }
        self.bytes = bytes
    }

    public var rawValue: String { bytes.hex }

    public static func == (lhs: PairingCode, rhs: PairingCode) -> Bool {
        var difference: UInt8 = 0
        for index in 0..<size {
            difference |= lhs.bytes[index] ^ rhs.bytes[index]
        }
        return difference == 0
    }
}
