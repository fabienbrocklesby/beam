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

    @Test func theCodeOnShowMeetsItAndNoOther() throws {
        let invitation = PairingInvitation(now: start)
        #expect(invitation.isOpen(now: start))
        #expect(invitation.isMet(by: invitation.code, now: start))
        #expect(!invitation.isMet(by: try miss(of: invitation.code), now: start))
    }

    @Test func everyInvitationHasACodeOfItsOwn() {
        #expect(PairingInvitation(now: start).code != PairingInvitation(now: start).code)
    }

    @Test func aCodeIsGoodForFiveMinutes() {
        let invitation = PairingInvitation(now: start)
        #expect(invitation.expires == after(300))
        #expect(invitation.isMet(by: invitation.code, now: after(299.999)))
        #expect(!invitation.isMet(by: invitation.code, now: after(300)))
        #expect(!invitation.isOpen(now: after(86400)))
        // Running out is not the end of it at an earlier hour: the time is
        // whatever its holder says it is.
        #expect(invitation.isMet(by: invitation.code, now: after(1)))
    }

    // A clock put back an hour must not make a code good for an hour.
    @Test func aClockSetBackGivesACodeNoMoreTime() {
        let invitation = PairingInvitation(now: start)
        #expect(!invitation.isOpen(now: after(-1)))
        #expect(!invitation.isMet(by: invitation.code, now: after(-1)))
        #expect(!invitation.isMet(by: invitation.code, now: after(-3600)))
    }

    // Asking is all that happens to it: an invitation has nothing a wrong
    // code could use up.
    @Test func aWrongCodeLeavesTheRightOneGood() throws {
        let invitation = PairingInvitation(now: start)
        let miss = try miss(of: invitation.code)
        for _ in 0..<50 {
            #expect(!invitation.isMet(by: miss, now: start))
        }
        #expect(invitation.isMet(by: invitation.code, now: start))
    }
}
