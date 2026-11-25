import Foundation

/// What a client says in the first message of its handshake, as that
/// message's payload: JSON, sealed so that only the host reads it.
///
/// A device the host has paired with need say nothing: the handshake proves
/// its key, and the key is what the host knows it by. A device that is
/// pairing says the code from the host's QR.
///
/// Every field is optional and an unknown one is skipped, so a host and a
/// device updated apart still read each other.
///
/// A hello can be a copy of an old one (see `NoiseHandshake`), so nothing it
/// says is acted on until the first message on the channel has opened
/// (`DeviceAccess`).
public struct ClientHello: Codable, Equatable, Sendable {
    /// Several times what a hello says today. A host reads one before it
    /// knows who sent it, and a Noise message could hold sixty times this.
    public static let maximumPayload = 1024

    /// The code from the host's QR, on the connection that pairs.
    public var code: PairingCode?
    /// What the device calls itself, for the host's list of devices. Said
    /// when pairing, and again whenever it has changed.
    public var name: DeviceName?

    public init(code: PairingCode? = nil, name: DeviceName? = nil) {
        self.code = code
        self.name = name
    }

    /// The hello a handshake's first payload holds. Nil for what is too
    /// long to be one, is not JSON, or says something that cannot be read:
    /// a code or a name that is none.
    public init?(payload: [UInt8]) {
        guard payload.count <= Self.maximumPayload,
            let hello = try? JSONDecoder().decode(ClientHello.self, from: Data(payload))
        else { return nil }
        self = hello
    }

    /// The payload to hand `NoiseHandshake.write`.
    public func payload() throws -> [UInt8] {
        Array(try JSONEncoder().encode(self))
    }
}
