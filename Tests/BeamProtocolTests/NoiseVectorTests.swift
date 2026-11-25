import CryptoKit
import Testing

@testable import BeamProtocol

/// The handshake and its channel against vectors other implementations of
/// Noise publish: the same keys in must give the same bytes out.
struct NoiseVectorTests {
    @Test(arguments: [NoiseVector.cacophony, NoiseVector.snow])
    func everyMessageIsThePublishedOne(_ vector: NoiseVector) throws {
        let initiatorKey = try NoiseHandshake.PrivateKey(rawRepresentation: vector.initiatorStatic)
        let responderKey = try NoiseHandshake.PrivateKey(rawRepresentation: vector.responderStatic)
        #expect(Array(responderKey.publicKey.rawRepresentation) == vector.responderPublic)
        var initiator = NoiseHandshake(
            initiatorWith: initiatorKey, peer: try NoiseHandshake.PublicKey(rawRepresentation: vector.responderPublic),
            prologue: vector.prologue,
            ephemeral: try NoiseHandshake.PrivateKey(rawRepresentation: vector.initiatorEphemeral))
        var responder = NoiseHandshake(
            responderWith: responderKey, prologue: vector.prologue,
            ephemeral: try NoiseHandshake.PrivateKey(rawRepresentation: vector.responderEphemeral))
        try #require(vector.messages.count > 2)

        let hello = try initiator.write(vector.messages[0].payload)
        #expect(hello == vector.messages[0].ciphertext)
        #expect(try responder.read(vector.messages[0].ciphertext) == vector.messages[0].payload)
        let reply = try responder.write(vector.messages[1].payload)
        #expect(reply == vector.messages[1].ciphertext)
        #expect(try initiator.read(vector.messages[1].ciphertext) == vector.messages[1].payload)

        var near = try initiator.channel()
        var far = try responder.channel()
        if let hash = vector.handshakeHash {
            #expect(near.hash == hash)
            #expect(far.hash == hash)
        }
        for (turn, message) in vector.messages.dropFirst(2).enumerated() {
            if turn.isMultiple(of: 2) {
                #expect(try near.sending.seal(message.payload) == message.ciphertext, "message \(turn + 2)")
                #expect(try far.receiving.open(message.ciphertext) == message.payload, "message \(turn + 2)")
            } else {
                #expect(try far.sending.seal(message.payload) == message.ciphertext, "message \(turn + 2)")
                #expect(try near.receiving.open(message.ciphertext) == message.payload, "message \(turn + 2)")
            }
        }
    }
}
