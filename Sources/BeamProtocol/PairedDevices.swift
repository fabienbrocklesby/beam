/// The devices a host has paired with, in the order they paired. A value:
/// whoever keeps it writes it down when it changes, and reads it back as a
/// file that may have been written by an older host or a newer one.
public struct PairedDevices: Codable, Equatable, Sendable {
    public private(set) var all: [PairedDevice] = []

    private enum CodingKeys: String, CodingKey {
        case all = "devices"
    }

    public init() {}

    /// The device that holds `key`, if the host has paired with it.
    public subscript(key: NoiseHandshake.PublicKey) -> PairedDevice? {
        index(of: key).map { all[$0] }
    }

    /// Adds `device`, or puts it in the place of the one with its key: one
    /// key is one device.
    public mutating func add(_ device: PairedDevice) {
        if let index = index(of: device.key) {
            all[index] = device
        } else {
            all.append(device)
        }
    }

    /// Forgets the device that holds `key`, and gives back what was kept of
    /// it. Its next handshake is a stranger's. A channel it has open is
    /// unaffected: closing that is for whoever holds the connection.
    @discardableResult
    public mutating func revoke(_ key: NoiseHandshake.PublicKey) -> PairedDevice? {
        let device = self[key]
        // Every record of it: a file read back may name a key twice.
        all.removeAll { $0.key.rawRepresentation == key.rawRepresentation }
        return device
    }

    private func index(of key: NoiseHandshake.PublicKey) -> Int? {
        all.firstIndex { $0.key.rawRepresentation == key.rawRepresentation }
    }
}
