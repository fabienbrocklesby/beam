import BeamProtocol
import Foundation

/// Where beam-serve keeps the key it proves itself with to devices: its 32
/// bytes, in a file only the user can read or write. Every paired device
/// holds the host to this key, so it is made once and never replaced.
///
/// A file and not the Keychain: an ad hoc signed build is a stranger to an
/// item the build before it made, and reading one waits on a prompt that a
/// helper launchd started may have nobody at the Mac to answer. Reads and
/// writes block, so callers keep them off the main thread.
public struct HostKeyFile: Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    /// `host-key` beside Beam's state file.
    public static var standard: HostKeyFile {
        HostKeyFile(url: StateFile.standard.url.deletingLastPathComponent().appending(path: "host-key"))
    }

    /// The key, made and written down the first time. Throws when the file
    /// is there and cannot be read: a new key in its place would unpair every
    /// device.
    public func loadOrCreate() throws -> NoiseHandshake.PrivateKey {
        if FileManager.default.fileExists(atPath: url.path) {
            return try NoiseHandshake.PrivateKey(rawRepresentation: Data(contentsOf: url))
        }
        let key = NoiseHandshake.PrivateKey()
        try key.rawRepresentation.writeForOwnerOnly(to: url)
        return key
    }
}
