import Foundation

/// beam-serve's socket, beside beamd's, which Beam asks which build is
/// running, for a code to show, for the paired devices, and to revoke one.
/// Listened on and connected to as `DaemonSocket`'s is, and only this user
/// can: whoever connects is trusted as Beam is.
public enum ServeSocket {
    /// Changes whenever what is said on it does. A Beam that finds nothing
    /// answering at its own version's path starts beam-serve again, which
    /// is what it needs after an update in any case.
    public static let protocolVersion = 1

    /// In `directory`, the user's private temporary folder.
    public static func path(in directory: URL) -> String {
        directory.appending(path: "beam-serve-\(protocolVersion).sock").path
    }
}
