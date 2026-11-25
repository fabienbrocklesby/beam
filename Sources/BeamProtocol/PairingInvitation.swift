import Foundation

/// The code a host is showing, and how much longer it will hear it: for a few
/// minutes, and for a few wrong guesses. A host shows one at a time and
/// drops it at the first pairing (`DeviceAccess`).
///
/// Nobody could guess 128 bits in a few tries or in a few years. The limits
/// are there so a code is not left good for whoever photographs a screen and
/// comes back later, and so that the rule does not rest on the code staying
/// that long.
///
/// The time is given, never read: its holder says what time it is.
public struct PairingInvitation: Sendable {
    /// Long enough to find the phone and point it at the screen.
    public static let lifetime: TimeInterval = 300
    /// A device reads the code from a QR and cannot get it wrong, so these
    /// are for a stale QR scanned by mistake, not for typing.
    public static let guesses = 5

    public let code: PairingCode
    public let issued: Date
    /// The wrong codes it will still hear. The right one costs nothing:
    /// whoever copies a pairing device's hello can say it as often as it
    /// likes, and must not be able to close the invitation by it.
    public private(set) var guessesLeft = Self.guesses

    /// A new code, shown from `now`.
    public init(now: Date) {
        code = .random()
        issued = now
    }

    public var expires: Date { issued.addingTimeInterval(Self.lifetime) }

    /// Whether any code is still heard at `now`. Not before it was issued
    /// either: a clock set back gives a code no more time.
    public func isOpen(now: Date) -> Bool {
        guessesLeft > 0 && now >= issued && now < expires
    }

    /// Whether `code` is the one on show and still good. Counts nothing: for
    /// asking again about a code that has been taken once.
    public func isMet(by code: PairingCode, now: Date) -> Bool {
        // Compared whether or not it is open, so the time taken to answer
        // does not depend on it.
        let isSame = code == self.code
        return isOpen(now: now) && isSame
    }

    /// Whether `guess`, from a device the host does not know, is the code
    /// on show and still good. A wrong guess while it is open is counted,
    /// and the last one allowed closes it.
    public mutating func take(_ guess: PairingCode, now: Date) -> Bool {
        let isSame = guess == code
        guard isOpen(now: now) else { return false }
        if !isSame {
            guessesLeft -= 1
        }
        return isSame
    }
}
