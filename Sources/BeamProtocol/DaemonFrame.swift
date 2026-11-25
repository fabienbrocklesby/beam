/// One unit of beamd's protocol, written as the kind byte, the payload's length
/// as a little-endian `UInt32`, then the payload. beam-attach writes the same
/// bytes from C, so the layout and the kind numbers never change within a
/// protocol version (`docs/sessions.md`).
/// A connection's first frame says what it is for.
public struct DaemonFrame: Equatable, Sendable {
    public enum Kind: UInt8, Sendable {
        /// Opens a connection from beam-attach. The payload is an
        /// `AttachRequest`.
        case attach = 1
        /// Bytes typed into an attached pane, or by a viewer.
        case input = 2
        /// An attached pane's new `WindowSize`, or a viewer's own.
        case resize = 3
        /// Opens Beam's connection, and carries every message on it after:
        /// a `ControlRequest` from Beam or a `ControlEvent` from beamd, as
        /// JSON.
        case control = 4
        /// One `AgentReport` from `beam hook`, as JSON. The connection
        /// closes after it.
        case report = 5
        /// Opens a viewer's connection. The payload is a `ViewRequest`, as
        /// JSON. After it the viewer sends `input`, `resize` and `claim`,
        /// and beamd the three kinds of a `ViewEvent`.
        case view = 6
        /// A viewer takes the session's size: the pty becomes the viewer's
        /// own. No payload.
        case claim = 7
        /// What a session printed, to a viewer.
        case output = 8
        /// A session's size, and whether it is the viewer's to decide.
        case resized = 9
        /// A viewer's session has ended, or never ran.
        case ended = 10
    }

    public static let headerSize = 5
    /// Far above any real frame: input arrives a read at a time, and an attach
    /// request is mostly its environment.
    public static let maximumPayload = 1 << 20

    public var kind: Kind
    public var payload: [UInt8]

    public init(_ kind: Kind, payload: [UInt8] = []) {
        self.kind = kind
        self.payload = payload
    }

    /// How many bytes it is on its connection, header and all.
    public var byteCount: Int { Self.headerSize + payload.count }

    public var bytes: [UInt8] {
        let length = UInt32(payload.count).littleEndian
        return [kind.rawValue] + withUnsafeBytes(of: length, Array.init) + payload
    }
}
