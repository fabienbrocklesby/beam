import Foundation

/// Where a shell says it is, read from what it wrote to its terminal: an
/// address in OSC 7, or the bare path of OSC 9;9 and OSC 1337 CurrentDir.
/// libghostty-vt keeps what was written as it is.
///
/// An address is read as Ghostty's own terminal reads one, so beamd and a
/// pane name the same folder for one session: it must name its machine, and
/// that machine must be this one.
public enum FolderReport: Equatable, Sendable {
    /// The shell is in this folder of this machine.
    case folder(String)
    /// The shell took back what it said, with an empty report.
    case cleared
    /// Nothing to go by, so wherever the shell was last known to be stands:
    /// a folder of another machine, from a shell reached over ssh, or not a
    /// folder's address at all.
    case unusable

    /// Reads `text` on the machine `gethostname` calls `host`, which is the
    /// name a shell writes.
    public init(_ text: String, host: String) {
        if text.isEmpty {
            self = .cleared
        } else if text.hasPrefix("/") {
            self = .folder(text)
        } else if let path = Self.path(in: text, after: "kitty-shell-cwd://", host: host) {
            // Written as it is: a percent sign in it starts no escape.
            self = .folder(path)
        } else if let path = Self.path(in: text, after: "file://", host: host) {
            // Many shells write the path unencoded, where a percent sign may
            // start nothing that decodes.
            self = .folder(path.removingPercentEncoding ?? path)
        } else {
            self = .unusable
        }
    }

    /// The path of an address that starts with `scheme` and names this
    /// machine.
    private static func path(in address: String, after scheme: String, host: String) -> String? {
        guard address.hasPrefix(scheme) else { return nil }
        let rest = address.dropFirst(scheme.count)
        guard let slash = rest.firstIndex(of: "/") else { return nil }
        let machine = rest[..<slash]
        guard !machine.isEmpty, machine == "localhost" || machine == host else { return nil }
        return String(rest[slash...])
    }
}
