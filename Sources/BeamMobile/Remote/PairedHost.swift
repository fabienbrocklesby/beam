import BeamProtocol
import Foundation

/// The Mac this iPhone paired with: what its QR said, less the code, which
/// was good once. Kept in the app's defaults, since none of it is secret:
/// the key is the Mac's public one.
struct PairedHost: Codable {
    private static let defaultsKey = "pairedHost"

    var name: String
    /// The Mac's public key, in hexadecimal.
    var key: String
    /// Where to dial, as `host:port`, in the order the Mac gave them.
    var addresses: [String]

    init(offer: PairingOffer) {
        name = offer.name.rawValue
        key = offer.key.hex
        addresses = offer.addresses.map(\.description)
    }

    var publicKey: NoiseHandshake.PublicKey? {
        NoiseHandshake.PublicKey(hex: key)
    }

    var endpoints: [PairingOffer.Address] {
        addresses.compactMap(PairingOffer.Address.init)
    }

    /// What the Mac calls itself, or a name for one that did not say.
    var displayName: String {
        name.isEmpty ? "your Mac" : name
    }

    /// The one kept, if any.
    static var saved: PairedHost? {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey) else { return nil }
        return try? JSONDecoder().decode(PairedHost.self, from: data)
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        UserDefaults.standard.set(data, forKey: Self.defaultsKey)
    }

    static func forget() {
        UserDefaults.standard.removeObject(forKey: defaultsKey)
    }
}
