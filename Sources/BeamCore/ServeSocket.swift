import Darwin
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

    /// A socket listening at `path`, as `DaemonSocket.listen(at:)` makes
    /// one, put there only once it listens. Beam connects as soon as the file
    /// appears, and a socket bound but not yet listening would refuse it with
    /// nothing after to say the file is worth another look. Replaces whatever
    /// is at `path`, such as the socket of a beam-serve that was stopped.
    public static func listen(at path: String) throws -> Int32 {
        let staging = path + ".new"
        let socket = try DaemonSocket.listen(at: staging)
        guard rename(staging, path) == 0 else {
            let error = errno
            close(socket)
            unlink(staging)
            throw DaemonSocket.Failure.system("rename", error)
        }
        return socket
    }
}
