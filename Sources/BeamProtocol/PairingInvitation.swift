import Foundation

/// The code a host is showing, and how much longer it will hear it: for a few
/// minutes. A host shows one at a time and drops it at the first pairing
/// (`DeviceAccess`).
///
/// The limit is there so a code is not left good for whoever photographs a
/// screen and comes back later. Wrong codes are not counted. Nobody guesses
/// 128 bits, so a count would guard nothing, and whoever knows the host's
/// key could say a few wrong codes and close the invitation on the device
/// it was shown to.
///
/// The time is given, never read: its holder says what time it is.
public struct PairingInvitation: Sendable {
    /// Long enough to find the phone and point it at the screen.
    public static let lifetime: TimeInterval = 300

    public let code: PairingCode
    public let issued: Date

    /// A new code, shown from `now`.
    public init(now: Date) {
        code = .random()
        issued = now
    }

    public var expires: Date { issued.addingTimeInterval(Self.lifetime) }

    /// Whether the code is still heard at `now`. Not before it was issued
    /// either: a clock set back gives a code no more time.
    public func isOpen(now: Date) -> Bool {
        now >= issued && now < expires
    }

    /// Whether `code` is the one on show and still good.
    public func isMet(by code: PairingCode, now: Date) -> Bool {
        // Compared whether or not it is open, so the time taken to answer
        // does not depend on it.
        let isSame = code == self.code
        return isOpen(now: now) && isSame
    }
}
