import CryptoKit
import Foundation

/// Which beam-serve this is: the executable it started from and a hash of
/// that file. Beam reads its own bundle's copy the same way, and a running
/// beam-serve that differs is an older build, or one from a bundle that has
/// moved, which launchd can no longer start again: the registration pins
/// both, and says nothing of either.
public struct ServeBuild: Codable, Equatable, Sendable {
    public let path: String
    /// SHA-256 of the executable, in hexadecimal.
    public let hash: String

    public init(path: String, hash: String) {
        self.path = path
        self.hash = hash
    }

    /// The build at `executable`, with links resolved. Reads the whole file,
    /// so callers keep it off the main thread.
    public init(executable: URL) throws {
        let resolved = executable.resolvingSymlinksInPath()
        path = resolved.path
        hash = SHA256.hash(data: try Data(contentsOf: resolved)).map { String(format: "%02x", $0) }.joined()
    }
}
