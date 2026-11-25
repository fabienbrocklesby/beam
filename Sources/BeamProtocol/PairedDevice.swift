import Foundation

/// A device a host has paired with: the key that is the device, as far as
/// the host can tell, and what the host shows of it.
public struct PairedDevice: Codable, Equatable, Sendable {
    /// The device's own key. Whoever proves it holds this is let in as the
    /// device, and nothing else about a connection says which device it is.
    public let key: NoiseHandshake.PublicKey
    /// What the device called itself, last time it said.
    public var name: DeviceName
    /// When it paired.
    public let added: Date
    /// When it last opened a channel, which a copy of an old hello cannot.
    public var lastSeen: Date

    private enum CodingKeys: String, CodingKey {
        case key, name, added, lastSeen
    }

    public init(key: NoiseHandshake.PublicKey, name: DeviceName, added: Date, lastSeen: Date) {
        self.key = key
        self.name = name
        self.added = added
        self.lastSeen = lastSeen
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard let key = NoiseHandshake.PublicKey(hex: try container.decode(String.self, forKey: .key)) else {
            throw DecodingError.dataCorruptedError(forKey: .key, in: container, debugDescription: "Not a key.")
        }
        self.key = key
        name = try container.decode(DeviceName.self, forKey: .name)
        added = try container.decode(Date.self, forKey: .added)
        lastSeen = try container.decode(Date.self, forKey: .lastSeen)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(key.hex, forKey: .key)
        try container.encode(name, forKey: .name)
        try container.encode(added, forKey: .added)
        try container.encode(lastSeen, forKey: .lastSeen)
    }

    public static func == (lhs: PairedDevice, rhs: PairedDevice) -> Bool {
        lhs.key.rawRepresentation == rhs.key.rawRepresentation && lhs.name == rhs.name && lhs.added == rhs.added
            && lhs.lastSeen == rhs.lastSeen
    }
}
