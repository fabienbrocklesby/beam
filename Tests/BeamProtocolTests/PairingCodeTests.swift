import Foundation
import Testing

@testable import BeamProtocol

/// The one-time code a host shows in its QR and a device says back.
struct PairingCodeTests {
    private let bytes = [UInt8](repeating: 0x5a, count: 16)

    @Test func aCodeIsWrittenAsThirtyTwoDigitsAndReadBack() throws {
        let code = PairingCode.random()
        #expect(code.rawValue.utf8.count == 32)
        #expect(PairingCode(rawValue: code.rawValue) == code)
        #expect(try #require(PairingCode(rawValue: bytes.hex)).rawValue == String(repeating: "5a", count: 16))
    }

    // It rides in a QR and nobody types it, so nothing is saved by making
    // it short enough to guess.
    @Test func noTwoCodesAreAlike() {
        let codes = (0..<64).map { _ in PairingCode.random().rawValue }
        #expect(Set(codes).count == 64)
    }

    @Test func textOfAnyOtherLengthIsNoCode() {
        let digits = bytes.hex
        #expect(PairingCode(rawValue: digits) != nil)
        #expect(PairingCode(rawValue: String(digits.dropLast())) == nil)
        #expect(PairingCode(rawValue: String(digits.dropLast(2))) == nil)
        #expect(PairingCode(rawValue: digits + "5a") == nil)
        #expect(PairingCode(rawValue: "") == nil)
        #expect(PairingCode(rawValue: "5g" + digits.dropFirst(2)) == nil)
        #expect(PairingCode(rawValue: " " + digits.dropFirst()) == nil)
    }

    @Test func capitalsSpellTheSameCode() throws {
        let code = try #require(PairingCode(rawValue: bytes.hex))
        #expect(PairingCode(rawValue: bytes.hex.uppercased()) == code)
    }

    // A comparison that stopped at the first difference, or short of the
    // last byte, would say how near a guess came, or take a near miss.
    @Test func codesThatDifferInAnyOneBitAreDifferent() throws {
        let code = try #require(PairingCode(rawValue: bytes.hex))
        for bit in 0..<128 {
            var other = bytes
            other[bit / 8] ^= 1 << (bit % 8)
            #expect(PairingCode(rawValue: other.hex) != code, "bit \(bit)")
        }
    }

    @Test func aCodeGoesThroughJSONAsItsText() throws {
        let code = try #require(PairingCode(rawValue: bytes.hex))
        let json = Data(#"["\#(bytes.hex)"]"#.utf8)
        #expect(try JSONDecoder().decode([PairingCode].self, from: json) == [code])
        #expect(try JSONEncoder().encode([code]) == json)
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode([PairingCode].self, from: Data(#"["5a5a"]"#.utf8))
        }
    }
}
