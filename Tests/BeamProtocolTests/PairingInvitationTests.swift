import BeamProtocol
import Foundation
import Testing

/// The rules a host holds the code it is showing to.
struct PairingInvitationTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func after(_ seconds: TimeInterval) -> Date {
        start.addingTimeInterval(seconds)
    }

    /// A code that is not `code`, as near to it as one can be.
    private func miss(of code: PairingCode) throws -> PairingCode {
        let digits = code.rawValue
        return try #require(PairingCode(rawValue: digits.dropLast() + (digits.hasSuffix("0") ? "1" : "0")))
    }

    @Test func theCodeOnShowIsTakenAndNoOther() throws {
        var invitation = PairingInvitation(now: start)
        #expect(invitation.isOpen(now: start))
        #expect(invitation.take(invitation.code, now: start) == true)
        #expect(invitation.take(try miss(of: invitation.code), now: start) == false)
        #expect(invitation.isMet(by: invitation.code, now: start))
        #expect(!invitation.isMet(by: try miss(of: invitation.code), now: start))
    }

    @Test func everyInvitationHasACodeOfItsOwn() {
        #expect(PairingInvitation(now: start).code != PairingInvitation(now: start).code)
    }

    @Test func aCodeIsGoodForFiveMinutes() {
        var invitation = PairingInvitation(now: start)
        #expect(invitation.expires == after(300))
        #expect(invitation.take(invitation.code, now: after(299.999)) == true)
        #expect(invitation.isMet(by: invitation.code, now: after(299.999)))
        #expect(invitation.take(invitation.code, now: after(300)) == false)
        #expect(!invitation.isMet(by: invitation.code, now: after(300)))
        #expect(!invitation.isOpen(now: after(86400)))
        // Running out is not the end of it at an earlier hour: the time is
        // whatever its holder says it is.
        #expect(invitation.take(invitation.code, now: after(1)) == true)
    }

    // A clock put back an hour must not make a code good for an hour.
    @Test func aClockSetBackGivesACodeNoMoreTime() {
        var invitation = PairingInvitation(now: start)
        #expect(!invitation.isOpen(now: after(-1)))
        #expect(invitation.take(invitation.code, now: after(-1)) == false)
        #expect(!invitation.isMet(by: invitation.code, now: after(-3600)))
    }

    @Test func theLastWrongGuessClosesIt() throws {
        var invitation = PairingInvitation(now: start)
        let miss = try miss(of: invitation.code)
        #expect(invitation.guessesLeft == 5)
        for left in [4, 3, 2, 1] {
            #expect(invitation.take(miss, now: start) == false)
            #expect(invitation.guessesLeft == left)
            #expect(invitation.isOpen(now: start))
        }
        // One guess left, and the right code is still the right code.
        #expect(invitation.take(invitation.code, now: start) == true)
        #expect(invitation.take(miss, now: start) == false)
        #expect(invitation.guessesLeft == 0)
        #expect(!invitation.isOpen(now: start))
        #expect(invitation.take(invitation.code, now: start) == false)
        #expect(!invitation.isMet(by: invitation.code, now: start))
    }

    // Whoever copies a pairing device's hello says the right code as often
    // as it likes, and must not be able to close the invitation by it.
    @Test func theRightCodeIsNoGuess() {
        var invitation = PairingInvitation(now: start)
        for _ in 0..<50 {
            #expect(invitation.take(invitation.code, now: start) == true)
        }
        #expect(invitation.guessesLeft == 5)
    }

    @Test func aGuessAtAClosedInvitationIsNotCounted() throws {
        var invitation = PairingInvitation(now: start)
        let miss = try miss(of: invitation.code)
        #expect(invitation.take(miss, now: after(300)) == false)
        #expect(invitation.take(miss, now: after(-1)) == false)
        #expect(invitation.guessesLeft == 5)
        for _ in 0..<8 {
            #expect(invitation.take(miss, now: start) == false)
        }
        #expect(invitation.guessesLeft == 0)
    }

    @Test func askingWhetherACodeMeetsItCountsNothing() throws {
        let invitation = PairingInvitation(now: start)
        let miss = try miss(of: invitation.code)
        for _ in 0..<8 {
            #expect(!invitation.isMet(by: miss, now: start))
        }
        #expect(invitation.guessesLeft == 5)
        #expect(invitation.isMet(by: invitation.code, now: start))
    }
}
