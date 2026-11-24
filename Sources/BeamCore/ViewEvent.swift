/// What beamd sends a viewer, a frame each.
///
/// A pane's terminal is fed its session's bytes as they are. A viewer cannot
/// be: it draws at the session's size, so it has to hear of a resize in order
/// with the output either side of it, and of the end apart from a connection
/// that merely dropped.
public enum ViewEvent: Equatable, Sendable {
    public enum Failure: Error, Equatable {
        case malformed
    }

    /// What the session printed, or the screen it is replayed from.
    case output([UInt8])
    /// The session's size, and whether it follows this viewer's. The first
    /// thing a viewer is sent, then again whenever either changes.
    case resized(WindowSize, isOwner: Bool)
    /// The session's shell has exited, or the pane has no session. The
    /// connection closes after it, and there is nothing to come back to.
    case ended

    /// Reads what beamd sent. Bytes after those read today are skipped: a
    /// viewer hangs up on a frame it cannot read, so that is where a later
    /// beamd says more to an older viewer.
    public init(_ frame: DaemonFrame) throws(Failure) {
        switch frame.kind {
        case .output:
            self = .output(frame.payload)
        case .resized:
            guard frame.payload.count > WindowSize.byteCount,
                let size = try? WindowSize(bytes: frame.payload[..<WindowSize.byteCount])
            else { throw .malformed }
            self = .resized(size, isOwner: frame.payload[WindowSize.byteCount] != 0)
        case .ended:
            self = .ended
        case .attach, .input, .resize, .control, .report, .view, .claim:
            throw .malformed
        }
    }

    public var frame: DaemonFrame {
        switch self {
        case .output(let bytes): DaemonFrame(.output, payload: bytes)
        case .resized(let size, let isOwner): DaemonFrame(.resized, payload: size.bytes + [isOwner ? 1 : 0])
        case .ended: DaemonFrame(.ended)
        }
    }

    /// `bytes` as output no frame of which is longer than a frame may be,
    /// which a replay can be.
    public static func output(splitting bytes: [UInt8]) -> [ViewEvent] {
        stride(from: 0, to: bytes.count, by: DaemonFrame.maximumPayload).map { start in
            .output(Array(bytes[start..<min(start + DaemonFrame.maximumPayload, bytes.count)]))
        }
    }
}
