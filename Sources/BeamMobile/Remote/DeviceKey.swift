import BeamProtocol
import Foundation
import Security

/// This iPhone's own key, which every Mac it pairs with knows it by: made the
/// first time it is asked for, and kept in the Keychain on this device only,
/// so neither a backup nor another device ever holds it.
enum DeviceKey {
    enum Failure: Error {
        case keychain(OSStatus)
    }

    /// Where the key is kept.
    private nonisolated static var item: [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: "dev.beam.terminal.device-key",
            kSecAttrAccount: "device",
        ]
    }

    /// The key, made and kept if there is none. The Keychain is a round trip
    /// to another process: called off the main thread.
    nonisolated static func load() throws -> NoiseHandshake.PrivateKey {
        var query = item
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var found: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        if status == errSecSuccess, let data = found as? Data {
            return try NoiseHandshake.PrivateKey(rawRepresentation: data)
        }
        guard status == errSecItemNotFound else { throw Failure.keychain(status) }
        let key = NoiseHandshake.PrivateKey()
        var adding = item
        adding[kSecValueData] = key.rawRepresentation
        // Readable while the phone is locked after its first unlock, so a
        // connection can be made from the background later.
        adding[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let added = SecItemAdd(adding as CFDictionary, nil)
        guard added == errSecSuccess else { throw Failure.keychain(added) }
        return key
    }
}
