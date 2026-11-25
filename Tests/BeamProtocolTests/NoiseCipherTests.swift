import Testing

@testable import BeamProtocol

/// One direction of a channel: what seals at one end and opens at the other.
struct NoiseCipherTests {
    let key = [UInt8](repeating: 0x2a, count: 32)

    @Test func aSealedMessageIsItsLengthPlusATagAndOpensToWhatItWas() throws {
        var near = NoiseCipher(key: key)
        var far = NoiseCipher(key: key)
        let sealed = try near.seal(Array("ls\r".utf8))
        #expect(sealed.count == 3 + NoiseCipher.tagSize)
        #expect(!sealed.starts(with: Array("ls\r".utf8)))
        #expect(try far.open(sealed) == Array("ls\r".utf8))
    }

    @Test func theSameBytesSealDifferentlyEachTime() throws {
        var near = NoiseCipher(key: key)
        #expect(try near.seal([1, 2, 3]) != near.seal([1, 2, 3]))
    }

    // A recorded message sent again would otherwise be typed again.
    @Test func aMessageOpensOnce() throws {
        var near = NoiseCipher(key: key)
        var far = NoiseCipher(key: key)
        let first = try near.seal([1])
        #expect(try far.open(first) == [1])
        #expect(throws: NoiseCipher.Failure.refused) { try far.open(first) }
    }

    @Test func aMessageOpensOnlyInItsPlace() throws {
        var near = NoiseCipher(key: key)
        var far = NoiseCipher(key: key)
        _ = try near.seal([1])
        let second = try near.seal([2])
        #expect(throws: NoiseCipher.Failure.refused) { try far.open(second) }
    }

    // On a stream nothing is lost or moved by accident, so a message that
    // does not open means the stream is not what it was, and whatever
    // follows it cannot be trusted either.
    @Test func aChannelThatRefusedAMessageOpensNoOther() throws {
        var near = NoiseCipher(key: key)
        var far = NoiseCipher(key: key)
        let first = try near.seal([1])
        var damaged = first
        damaged[0] ^= 1
        #expect(throws: NoiseCipher.Failure.refused) { try far.open(damaged) }
        #expect(throws: NoiseCipher.Failure.refused) { try far.open(first) }
    }

    @Test func aMessageDamagedAnywhereIsRefused() throws {
        var near = NoiseCipher(key: key)
        let sealed = try near.seal(Array("exit\r".utf8))
        for index in sealed.indices {
            var damaged = sealed
            damaged[index] ^= 1
            var far = NoiseCipher(key: key)
            #expect(throws: NoiseCipher.Failure.refused, "byte \(index)") { try far.open(damaged) }
        }
    }

    @Test func aMessageSealedWithAnotherKeyIsRefused() throws {
        var near = NoiseCipher(key: key)
        var far = NoiseCipher(key: [UInt8](repeating: 0x2b, count: 32))
        #expect(throws: NoiseCipher.Failure.refused) { try far.open(try near.seal([1])) }
    }

    @Test func whatIsAuthenticatedWithAMessageMustMatchToOpenIt() throws {
        var near = NoiseCipher(key: key)
        let sealed = try near.seal([1], authenticating: [9])
        var far = NoiseCipher(key: key)
        #expect(try far.open(sealed, authenticating: [9]) == [1])
        var other = NoiseCipher(key: key)
        #expect(throws: NoiseCipher.Failure.refused) { try other.open(sealed, authenticating: [8]) }
    }

    @Test func nothingShorterThanATagIsOpened() throws {
        for count in 0..<NoiseCipher.tagSize {
            var far = NoiseCipher(key: key)
            #expect(throws: NoiseCipher.Failure.refused) { try far.open([UInt8](repeating: 0, count: count)) }
        }
    }

    // Noise caps a message at 65535 bytes, which is what bounds a read.
    @Test func aMessageIsNeverLongerThanNoiseAllows() throws {
        var near = NoiseCipher(key: key)
        var far = NoiseCipher(key: key)
        let most = [UInt8](repeating: 7, count: NoiseCipher.maximumPlaintext)
        let sealed = try near.seal(most)
        #expect(sealed.count == NoiseCipher.maximumMessage)
        #expect(try far.open(sealed) == most)
        #expect(throws: NoiseCipher.Failure.tooLong) { try near.seal(most + [7]) }
        #expect(throws: NoiseCipher.Failure.refused) { try far.open(sealed + [0]) }
    }

    // The last count is kept back by Noise, and a count that wrapped would
    // seal two messages alike.
    @Test func aKeyThatHasSealedAllItMayRefusesRatherThanStartAgain() throws {
        var near = NoiseCipher(key: key, count: .max - 1)
        var far = NoiseCipher(key: key, count: .max - 1)
        let last = try near.seal([1])
        #expect(try far.open(last) == [1])
        #expect(throws: NoiseCipher.Failure.exhausted) { try near.seal([2]) }
        #expect(throws: NoiseCipher.Failure.exhausted) { try far.open(last) }
    }
}
