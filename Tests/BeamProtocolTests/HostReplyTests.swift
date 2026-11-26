import BeamProtocol
import Foundation
import Testing

private let repliesThatAreNone: [String] = [
    "", " ", "[]", "null", "5", #""{}""#, "{", "{}}", "{} {}", #"{"refused":5}"#, #"{"refused":["code"]}"#,
    #"{"refused":{"why":"code"}}"#,
]

/// What a host says in the second message of a handshake, and what a device
/// makes of one.
struct HostReplyTests {
    private func reply(_ json: String) -> HostReply? {
        HostReply(payload: Array(json.utf8))
    }

    // A device that is let in is told nothing: the channel is the answer.
    @Test func aHostThatAdmitsADeviceSaysNothing() throws {
        #expect(reply("{}") == HostReply())
        #expect(reply("{}")?.refusal == nil)
        #expect(try HostReply().payload() == Array("{}".utf8))
    }

    // Held to its JSON: a host and a device are updated apart. A device told
    // why stops trying, where a hang up reads like a network that dropped.
    @Test func aHostThatRefusesADeviceSaysWhy() throws {
        #expect(reply(#"{"refused":"unpaired"}"#) == HostReply(refusing: .unpaired))
        #expect(reply(#"{"refused":"code"}"#) == HostReply(refusing: .code))
        #expect(try HostReply(refusing: .unpaired).payload() == Array(#"{"refused":"unpaired"}"#.utf8))
        #expect(try HostReply(refusing: .code).payload() == Array(#"{"refused":"code"}"#.utf8))
        #expect(HostReply(refusing: .unpaired).refusal == .unpaired)
        #expect(HostReply(refusing: .code).refusal == .code)
    }

    // A newer host can refuse for a reason this device has not heard of,
    // and it is still a refusal.
    @Test func aRefusalForAReasonNotHeardOfIsStillARefusal() {
        let later = reply(#"{"refused":"full"}"#)
        #expect(later?.refusal == HostReply.Refusal(rawValue: "full"))
        #expect(later?.refusal != nil)
        #expect(later?.refusal != .unpaired)
        #expect(later?.refusal != .code)
    }

    // A newer host can say more to every device.
    @Test func whatANewerHostAddsIsSkipped() {
        #expect(reply(#"{"name":"Mac","agents":["claude"],"v":2}"#) == HostReply())
        #expect(reply(#"{"refused":"code","retry":false}"#) == HostReply(refusing: .code))
    }

    @Test(arguments: repliesThatAreNone)
    func whatCannotBeReadIsNoReply(_ json: String) {
        #expect(reply(json) == nil)
    }

    @Test func aReplyIsBoundedBeforeItIsRead() {
        let empty = #"{"x":""}"#.utf8.count
        let most = #"{"x":"\#(String(repeating: "a", count: 1024 - empty))"}"#
        #expect(most.utf8.count == HostReply.maximumPayload)
        #expect(reply(most) == HostReply())
        #expect(reply(#"{"x":"\#(String(repeating: "a", count: 1025 - empty))"}"#) == nil)
        #expect(reply(String(repeating: "[", count: 60000)) == nil)
    }

    // The reply is the handshake's second message: sealed to the device
    // that said the hello, whoever it is.
    @Test func aRefusalTravelsAsTheHandshakesSecondMessage() throws {
        let host = NoiseHandshake.PrivateKey()
        var device = NoiseHandshake.initiator(
            key: NoiseHandshake.PrivateKey(), peer: host.publicKey, prologue: NoiseHandshake.prologue)
        var answering = NoiseHandshake.responder(key: host, prologue: NoiseHandshake.prologue)
        let hello = try device.write(try ClientHello().payload())
        #expect(ClientHello(payload: try answering.read(hello)) == ClientHello())
        let refusal = try answering.write(try HostReply(refusing: .unpaired).payload())
        #expect(HostReply(payload: try device.read(refusal)) == HostReply(refusing: .unpaired))
    }
}
