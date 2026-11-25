import BeamProtocol
import Foundation
import Testing

private let codeDigits = String(repeating: "5a", count: 16)

private let hellosThatAreNone: [String] = [
    "", " ", "[]", "null", "5", #""{}""#, "{", "{}}", "{} {}", #"{"code":5}"#, #"{"code":"5a"}"#,
    #"{"code":"\#(codeDigits)5a"}"#, #"{"code":["\#(codeDigits)"]}"#, #"{"name":5}"#, #"{"name":{"text":"Phone"}}"#,
    #"{"name":"\#(String(repeating: "a", count: 65))"}"#, #"{"name":"Sam's\nPhone"}"#, #"{"name":"Phone\u0000"}"#,
]

/// What a client says in the first message of its handshake, and what a
/// host makes of one, which may be anybody's.
struct ClientHelloTests {
    private func hello(_ json: String) -> ClientHello? {
        ClientHello(payload: Array(json.utf8))
    }

    // Held to its JSON: a host and a device are updated apart.
    @Test func aFirstHelloSaysTheCodeAndWhatTheDeviceIsCalled() throws {
        let code = try #require(PairingCode(rawValue: codeDigits))
        let hello = ClientHello(code: code, name: DeviceName("Sam's Phone"))
        #expect(self.hello(#"{"code":"\#(codeDigits)","name":"Sam's Phone"}"#) == hello)
        #expect(ClientHello(payload: try hello.payload()) == hello)
    }

    // A device the host has paired with proves itself by its key, and the
    // handshake has done that before the hello is read.
    @Test func aLaterHelloNeedSayNothing() throws {
        #expect(hello("{}") == ClientHello())
        #expect(hello("{}")?.code == nil)
        #expect(hello("{}")?.name == nil)
        #expect(try ClientHello().payload() == Array("{}".utf8))
        #expect(hello(#"{"name":"Phone"}"#) == ClientHello(name: DeviceName("Phone")))
    }

    // A newer client can say more to every host.
    @Test func whatANewerClientAddsIsSkipped() {
        let json = #"{"name":"Phone","resume":{"stream":3,"offset":4096},"colors":[1,2],"v":2}"#
        #expect(hello(json) == ClientHello(name: DeviceName("Phone")))
    }

    @Test(arguments: hellosThatAreNone)
    func whatCannotBeReadIsNoHello(_ json: String) {
        #expect(hello(json) == nil)
    }

    @Test func bytesThatAreNotTextAreNoHello() {
        #expect(ClientHello(payload: [0xff, 0xfe, 0x00]) == nil)
        #expect(ClientHello(payload: Array(#"{"name":""#.utf8) + [0xc3, 0x28] + Array(#""}"#.utf8)) == nil)
        #expect(ClientHello(payload: [UInt8](repeating: 0, count: 64)) == nil)
    }

    // A hello's payload has most of a Noise message to fill, and a host
    // reads it before it knows who sent it.
    @Test func aHelloIsBoundedBeforeItIsRead() throws {
        let empty = #"{"x":""}"#.utf8.count
        let most = #"{"x":"\#(String(repeating: "a", count: 1024 - empty))"}"#
        #expect(most.utf8.count == 1024)
        #expect(hello(most) == ClientHello())
        #expect(hello(#"{"x":"\#(String(repeating: "a", count: 1025 - empty))"}"#) == nil)
        // Deep enough to trouble a reader, were it read.
        #expect(hello(String(repeating: "[", count: 60000)) == nil)

        // The longest a client writes fits with room to spare.
        let code = try #require(PairingCode(rawValue: codeDigits))
        let longest = ClientHello(code: code, name: DeviceName(String(repeating: "\"", count: 64)))
        #expect(try longest.payload().count < 256)
        #expect(ClientHello(payload: try longest.payload()) == longest)
    }
}
