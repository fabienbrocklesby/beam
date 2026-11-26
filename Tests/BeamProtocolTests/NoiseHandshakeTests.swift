import CryptoKit
import Testing

@testable import BeamProtocol

/// The handshake a remote client and its host open every connection with.
struct NoiseHandshakeTests {
    typealias Key = Curve25519.KeyAgreement.PrivateKey

    let host = Key()
    let phone = Key()
    let prologue = Array("beam".utf8)

    private func initiator(to peer: Key? = nil, prologue: [UInt8]? = nil) -> NoiseHandshake {
        .initiator(key: phone, peer: (peer ?? host).publicKey, prologue: prologue ?? self.prologue)
    }

    private func responder() -> NoiseHandshake {
        .responder(key: host, prologue: prologue)
    }

    /// The two messages of a handshake that goes well.
    private func messages() throws -> (hello: [UInt8], reply: [UInt8]) {
        var phone = initiator()
        var host = responder()
        let hello = try phone.write(Array("code".utf8))
        _ = try host.read(hello)
        let reply = try host.write(Array("welcome".utf8))
        _ = try phone.read(reply)
        return (hello, reply)
    }

    /// A client past its handshake, its channel still to be handed over.
    private func finishedClient() throws -> NoiseHandshake {
        var phone = initiator()
        var host = responder()
        _ = try host.read(try phone.write())
        _ = try phone.read(try host.write())
        return phone
    }

    @Test func twoMessagesMakeAChannelThatCarriesBothWays() throws {
        var phone = initiator()
        var host = responder()
        let hello = try phone.write(Array("code".utf8))
        #expect(try host.read(hello) == Array("code".utf8))
        let reply = try host.write(Array("welcome".utf8))
        #expect(try phone.read(reply) == Array("welcome".utf8))

        var near = try phone.channel()
        var far = try host.channel()
        #expect(near.hash == far.hash)
        for text in ["ls\r", "", "exit\r"] {
            let typed = try near.sending.seal(Array(text.utf8))
            #expect(try far.receiving.open(typed) == Array(text.utf8))
            let printed = try far.sending.seal(Array(text.utf8))
            #expect(try near.receiving.open(printed) == Array(text.utf8))
        }
    }

    // What lets a host refuse a device it does not know before it says
    // anything, and a client know it reached the host it paired with.
    @Test func eachEndLearnsTheKeyTheOtherProvedItHolds() throws {
        var phone = initiator()
        var host = responder()
        #expect(host.peer == nil)
        _ = try host.read(try phone.write())
        #expect(host.peer?.rawRepresentation == self.phone.publicKey.rawRepresentation)
        _ = try phone.read(try host.write())
        #expect(try host.channel().peer.rawRepresentation == self.phone.publicKey.rawRepresentation)
        #expect(try phone.channel().peer.rawRepresentation == self.host.publicKey.rawRepresentation)
    }

    @Test func aHelloMadeForAnotherHostIsRefused() throws {
        var phone = initiator(to: Key())
        var host = responder()
        let hello = try phone.write()
        #expect(throws: NoiseHandshake.Failure.refused) { try host.read(hello) }
    }

    // The prologue names the protocol both ends think they speak.
    @Test func endsThatDisagreeOnThePrologueRefuseEachOther() throws {
        var phone = initiator(prologue: Array("beam 2".utf8))
        var host = responder()
        let hello = try phone.write()
        #expect(throws: NoiseHandshake.Failure.refused) { try host.read(hello) }
    }

    // Held to its bytes: a host and a device are updated apart, and the day
    // the two differ no device reaches its host.
    @Test func thePrologueBeamNamesNeverChanges() {
        #expect(NoiseHandshake.prologue == Array("beam".utf8))
    }

    @Test func aHelloDamagedAnywhereIsRefused() throws {
        let hello = try messages().hello
        for index in hello.indices {
            var damaged = hello
            damaged[index] ^= 0x40
            var host = responder()
            #expect(throws: NoiseHandshake.Failure.refused, "byte \(index)") { try host.read(damaged) }
        }
    }

    @Test func aReplyDamagedAnywhereIsRefused() throws {
        // A handshake reads one reply, so each byte gets a handshake of
        // its own.
        for index in try messages().reply.indices {
            var phone = initiator()
            var host = responder()
            _ = try host.read(try phone.write(Array("code".utf8)))
            var damaged = try host.write(Array("welcome".utf8))
            damaged[index] ^= 0x40
            #expect(throws: NoiseHandshake.Failure.refused, "byte \(index)") { try phone.read(damaged) }
        }
    }

    // Only the client that made the hello can read the answer to it.
    @Test func aReplyToAnotherHelloIsRefused() throws {
        let reply = try messages().reply
        var phone = initiator()
        _ = try phone.write()
        #expect(throws: NoiseHandshake.Failure.refused) { try phone.read(reply) }
    }

    @Test func aMessageCutShortIsNeverRead() throws {
        let (hello, reply) = try messages()
        for count in 0..<hello.count {
            var host = responder()
            #expect(throws: NoiseHandshake.Failure.self, "\(count) bytes") { try host.read(Array(hello[..<count])) }
        }
        for count in 0..<reply.count {
            var phone = initiator()
            _ = try phone.write()
            #expect(throws: NoiseHandshake.Failure.self, "\(count) bytes") { try phone.read(Array(reply[..<count])) }
        }
        var host = responder()
        #expect(throws: NoiseHandshake.Failure.malformed) { try host.read(Array(hello[..<95])) }
    }

    // A point of low order agrees on the same secret with every key, which
    // would prove nothing about who sent it.
    @Test func aKeyThatAgreesOnNothingIsRefused() throws {
        var host = responder()
        let hello = [UInt8](repeating: 0, count: 32) + [UInt8](repeating: 7, count: 64)
        #expect(throws: NoiseHandshake.Failure.refused) { try host.read(hello) }
    }

    // Whoever makes a hello chooses the key it claims, and can seal one of
    // low order as well as any other. That key agrees on zeros with the
    // host's, so the rest of the hello would open for anyone.
    @Test func aHelloThatClaimsAKeyOfLowOrderIsRefused() throws {
        let forger = Key()
        let zeros = [UInt8](repeating: 0, count: 32)
        var state = NoiseHandshake.SymmetricState(prologue: prologue)
        state.mixHash(Array(host.publicKey.rawRepresentation))
        var hello = Array(forger.publicKey.rawRepresentation)
        state.mixHash(hello)
        state.mixKey(try forger.sharedSecretFromKeyAgreement(with: host.publicKey).withUnsafeBytes { Array($0) })
        hello += try state.seal(zeros)
        state.mixKey(zeros)
        hello += try state.seal(Array("code".utf8))

        var host = responder()
        #expect(throws: NoiseHandshake.Failure.refused) { try host.read(hello) }
        #expect(host.peer == nil)
    }

    @Test func aReplyWithAKeyThatAgreesOnNothingIsRefused() throws {
        var phone = initiator()
        _ = try phone.write()
        let reply = [UInt8](repeating: 0, count: 32) + [UInt8](repeating: 7, count: 16)
        #expect(throws: NoiseHandshake.Failure.refused) { try phone.read(reply) }
    }

    // A host decides whether to answer by the key a hello proved, so one
    // that proved nothing must leave none behind.
    @Test func aRefusedHelloLeavesNoKeyBehind() throws {
        var phone = initiator(to: Key())
        var host = responder()
        let hello = try phone.write()
        #expect(throws: NoiseHandshake.Failure.refused) { try host.read(hello) }
        #expect(host.peer == nil)
        #expect(throws: NoiseHandshake.Failure.outOfTurn) { try host.write() }
        #expect(throws: NoiseHandshake.Failure.outOfTurn) { _ = try host.channel() }
    }

    @Test func aClientThatRefusedAReplyTakesNoOther() throws {
        var phone = initiator()
        var host = responder()
        _ = try host.read(try phone.write())
        let reply = try host.write()
        #expect(throws: NoiseHandshake.Failure.refused) { try phone.read(Array(reply.reversed())) }
        #expect(throws: NoiseHandshake.Failure.outOfTurn) { try phone.read(reply) }
        #expect(throws: NoiseHandshake.Failure.outOfTurn) { _ = try phone.channel() }
    }

    @Test func aMessageLongerThanNoiseAllowsIsNotRead() throws {
        var host = responder()
        let long = [UInt8](repeating: 0, count: NoiseCipher.maximumMessage + 1)
        #expect(throws: NoiseHandshake.Failure.malformed) { try host.read(long) }
        var phone = initiator()
        _ = try phone.write()
        #expect(throws: NoiseHandshake.Failure.malformed) { try phone.read(long) }
    }

    @Test func eachEndWritesAndReadsOnlyInItsTurn() throws {
        var phone = initiator()
        var host = responder()
        #expect(throws: NoiseHandshake.Failure.outOfTurn) { try phone.read([]) }
        #expect(throws: NoiseHandshake.Failure.outOfTurn) { try host.write() }
        #expect(throws: NoiseHandshake.Failure.outOfTurn) { _ = try phone.channel() }
        let hello = try phone.write()
        #expect(throws: NoiseHandshake.Failure.outOfTurn) { try phone.write() }
        #expect(throws: NoiseHandshake.Failure.outOfTurn) { _ = try phone.channel() }
        _ = try host.read(hello)
        #expect(throws: NoiseHandshake.Failure.outOfTurn) { try host.read(hello) }
        #expect(throws: NoiseHandshake.Failure.outOfTurn) { _ = try host.channel() }
        let reply = try host.write()
        _ = try phone.read(reply)
        #expect(throws: NoiseHandshake.Failure.outOfTurn) { try phone.write() }
        #expect(throws: NoiseHandshake.Failure.outOfTurn) { try host.read(hello) }
    }

    // A handshake that failed is over: what it has mixed in cannot be taken
    // back, so a second try on it could only fail differently.
    @Test func aHandshakeThatRefusedAMessageTakesNoOther() throws {
        var host = responder()
        var phone = initiator()
        let hello = try phone.write()
        #expect(throws: NoiseHandshake.Failure.refused) { try host.read(Array(hello.reversed())) }
        #expect(throws: NoiseHandshake.Failure.outOfTurn) { try host.read(hello) }
    }

    // Two copies of one channel would each seal its first message with the
    // same key and count, which gives both away.
    @Test func theChannelIsHandedOverOnce() throws {
        var phone = try finishedClient()
        _ = try phone.channel()
        #expect(throws: NoiseHandshake.Failure.outOfTurn) { _ = try phone.channel() }
    }

    @Test func noTwoHandshakesBetweenTheSameEndsAreAlike() throws {
        let first = try messages()
        let second = try messages()
        #expect(first.hello != second.hello)
        #expect(first.reply != second.reply)
        var one = try finishedClient()
        var other = try finishedClient()
        let hash = try one.channel().hash
        let otherHash = try other.channel().hash
        #expect(hash != otherHash)
    }

    @Test func aPayloadTooLongForOneMessageIsNotSent() throws {
        var phone = initiator()
        let room = NoiseCipher.maximumMessage - 96
        #expect(throws: NoiseHandshake.Failure.tooLong) { try phone.write([UInt8](repeating: 1, count: room + 1)) }
        var host = responder()
        let hello = try phone.write([UInt8](repeating: 1, count: room))
        #expect(hello.count == NoiseCipher.maximumMessage)
        #expect(try host.read(hello).count == room)

        let replyRoom = NoiseCipher.maximumMessage - 48
        #expect(throws: NoiseHandshake.Failure.tooLong) { try host.write([UInt8](repeating: 1, count: replyRoom + 1)) }
        let reply = try host.write([UInt8](repeating: 1, count: replyRoom))
        #expect(reply.count == NoiseCipher.maximumMessage)
        #expect(try phone.read(reply).count == replyRoom)
    }
}
