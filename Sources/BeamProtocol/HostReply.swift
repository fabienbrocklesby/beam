import Foundation

/// What a host says in the second message of a handshake, as that message's
/// payload: JSON, sealed so that only the device it answers reads it.
///
/// A device that is let in is told nothing here: the channel that follows is
/// the answer. A device that is refused is told why, and the connection is
/// closed behind the reply. A hang up alone reads to a device like a network
/// that dropped, and one that had been revoked would try again for ever.
///
/// The reply says nothing a stranger could not find out: whoever can make a
/// hello this host reads already holds its key, and an open port says a host
/// is there.
///
/// Every field is optional and an unknown one is skipped, so a host and a
/// device updated apart still read each other.
public struct HostReply: Codable, Equatable, Sendable {
    /// Why a host will not have a device. A device reads a reason it has
    /// not heard of as a refusal all the same.
    public struct Refusal: RawRepresentable, Hashable, Codable, Sendable {
        public var rawValue: String

        public init(rawValue: String) {
            self.rawValue = rawValue
        }

        /// The host has not paired with this device, or has revoked it.
        public static let unpaired = Refusal(rawValue: "unpaired")
        /// The code the device said is not the one on show, or is good no
        /// longer: it needs a new QR.
        public static let code = Refusal(rawValue: "code")
    }

    /// As bounded as a hello, though a device reads it from the host it
    /// chose.
    public static let maximumPayload = 1024

    /// Nil when the device is let in.
    public var refusal: Refusal?

    private enum CodingKeys: String, CodingKey {
        case refusal = "refused"
    }

    public init() {}

    /// The reply to a hello the host's rules turned away.
    public init(refusing refusal: DeviceAccess.Refusal) {
        switch refusal {
        case .unpaired: self.refusal = .unpaired
        case .code: self.refusal = .code
        }
    }

    /// The reply a handshake's second payload holds. Nil for what is too
    /// long to be one, is not JSON, or says something that cannot be read.
    public init?(payload: [UInt8]) {
        guard payload.count <= Self.maximumPayload,
            let reply = try? JSONDecoder().decode(HostReply.self, from: Data(payload))
        else { return nil }
        self = reply
    }

    /// The payload to hand `NoiseHandshake.write`.
    public func payload() throws -> [UInt8] {
        Array(try JSONEncoder().encode(self))
    }
}
