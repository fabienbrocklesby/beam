/// What Beam asks of beam-serve on its socket, one per `control` frame.
public enum ServeRequest: Codable, Equatable, Sendable {
    /// Which build answers: `ServeEvent.build`.
    case build
    /// A new code on show, and the one before it good no longer:
    /// `ServeEvent.offer`, the offer to show as a QR.
    case invite
    /// The code off show, as when the QR is closed.
    case withdraw
    /// The paired devices, now and each time they or the code on show may
    /// have changed: `ServeEvent.devices`.
    case watch
    /// Forgets the device whose key this is, in hexadecimal, and hangs up on
    /// it.
    case revoke(key: String)
}
