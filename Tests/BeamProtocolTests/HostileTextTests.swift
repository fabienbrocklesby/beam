import CryptoKit
import Foundation
import Testing

@testable import BeamProtocol

/// The text one end reads from another, fed what nobody meant: a QR's offer
/// and the addresses in it, a key or a code in hexadecimal, and the JSON of a
/// hello, a control message, a view request and the list of devices. Each is
/// read within its bounds or refused, and none traps.
struct HostileTextTests {
    typealias Key = NoiseHandshake.PrivateKey

    private static let keyDigits = String(repeating: "07", count: 32)
    private static let codeDigits = String(repeating: "5a", count: 16)
    /// What an offer is written in, and what JSON is: damage drawn from
    /// these stays near enough to the form to be read some of the way.
    private static let offerAlphabet = Array("&=%:[].-_~?#/ 0123456789abcdefABCDEFnkyt".utf8)
    private static let jsonAlphabet = Array("0123456789-+.eE\"\\{}[],: ntfu".utf8)

    private func offer() throws -> PairingOffer {
        let key = NoiseHandshake.PublicKey(hex: Self.keyDigits)
        let code = PairingCode(rawValue: Self.codeDigits)
        let addresses = ["studio.local:7420", "[fd7a::1]:7420"].compactMap { PairingOffer.Address($0) }
        try #require(addresses.count == 2)
        return PairingOffer(
            name: DeviceName("B\u{FC}ro Mac"), key: try #require(key), addresses: addresses, code: try #require(code))
    }

    /// What every offer that is read is held to, whoever wrote it.
    private func hold(_ offer: PairingOffer) throws {
        try #require(offer.addresses.count <= PairingOffer.maximumAddresses)
        try #require(offer.name.rawValue.utf8.count <= DeviceName.maximumLength)
        for address in offer.addresses {
            try #require((1...PairingOffer.Address.maximumHostLength).contains(address.host.utf8.count))
            try #require(address.port != 0)
        }
        // And it can be shown again as what it was read to be.
        try #require(try PairingOffer(parsing: offer.text).text == offer.text)
    }

    /// An offer as a careless or a hostile host might write it: its own
    /// form, then fields a reader knows and fields it does not, said with
    /// values that are right, nearly right and nothing like.
    private func offerLike(using random: inout SplitMix64) -> String {
        let key = Self.keyDigits
        let code = Self.codeDigits
        let names = ["name", "key", "code", "at", "at", "at", "x", "", "Name", "%6Bey"]
        let hosts = [
            "studio.local:7420", "%5Bfd7a::1%5D:7420", "[fd7a::1]:7420", "10.0.0.2:65535", "a:0", "a:65536", "a:07",
            ":1", "a%25en0:1", String(repeating: "a", count: 253) + ":1", String(repeating: "a", count: 254) + ":1",
        ]
        let digits = [key, code, key.uppercased(), String(key.dropLast()), code + "5a", "0g" + code.dropFirst(2)]
        let texts = [
            "Studio", "B%C3%BCro", "%F0%9F%96%A5", "%", "%zz", "%0A", "%00", "%FF", "", "=", "a=b",
            String(repeating: "n", count: 65),
        ]
        let values = hosts + digits + texts
        // Half of them start as an offer that would be read, so what comes
        // after decides.
        var text = "beam://pair?"
        if random.oneIn(2) {
            text += "key=\(key)&code=\(code)&"
        }
        for _ in 0..<random.upTo(10) {
            text += random.pick(names)
            text += random.pick(["=", "=", "=", "=", "", "=="])
            text += random.pick(values)
            text += random.pick(["&", "&", "&", "&", "&&", "", "?", "#"])
        }
        return text
    }

    @Test(arguments: SplitMix64.seeds)
    func anOfferIsReadWithinItsBoundsOrRefused(seed: UInt64) throws {
        var random = SplitMix64(seed: seed)
        let good = Array(try offer().text.utf8)
        var texts: [String] = []
        for _ in 0..<300 {
            texts.append(String(decoding: random.damaged(good, drawing: Self.offerAlphabet), as: UTF8.self))
            texts.append(String(decoding: random.damaged(good), as: UTF8.self))
            texts.append(offerLike(using: &random))
            let length = random.upTo(80)
            texts.append("beam://pair?" + String(decoding: random.bytes(length), as: UTF8.self))
        }
        var read = 0
        var refused = 0
        for text in texts {
            do {
                try hold(try PairingOffer(parsing: text))
                read += 1
            } catch is PairingOffer.Failure {
                refused += 1
            }
        }
        // Enough of each that both the bounds and the refusals were tried.
        #expect(read > 50)
        #expect(refused > 100)

        // Noise is some other QR, never ours gone wrong.
        for _ in 0..<100 {
            let length = random.upTo(200)
            let noise = String(decoding: random.bytes(length), as: UTF8.self)
            #expect(throws: PairingOffer.Failure.unknownForm) { try PairingOffer(parsing: noise) }
        }
    }

    // Each address is written one way, so whatever is read as one is exactly
    // what was written.
    @Test(arguments: SplitMix64.seeds)
    func anAddressIsReadAsItIsWrittenOrNotAtAll(seed: UInt64) {
        var random = SplitMix64(seed: seed)
        let letters = Array("ab0.-:")
        let ports = ["1", "7420", "65535", "65536", "0", "07", "", "-1", "+1", "99999", "7 "]
        var read = 0
        for _ in 0..<2000 {
            var host = String((0...random.upTo(6)).map { _ in random.pick(letters) })
            if random.oneIn(2) {
                host = "[\(host)]"
            }
            var text = host + ":" + random.pick(ports)
            if random.oneIn(3) {
                text = String(decoding: random.damaged(Array(text.utf8), drawing: Self.offerAlphabet), as: UTF8.self)
            }
            guard let address = PairingOffer.Address(text) else { continue }
            read += 1
            #expect(address.description == text)
            #expect(address.port != 0 && (1...PairingOffer.Address.maximumHostLength).contains(address.host.utf8.count))
        }
        #expect(read > 50)
    }

    // Hexadecimal has one length for each count of bytes, so what is read
    // back is what was written, in capitals or not.
    @Test(arguments: SplitMix64.seeds)
    func aKeyOrACodeIsReadOnlyFromItsOwnDigits(seed: UInt64) {
        var random = SplitMix64(seed: seed)
        let digits = Array("0123456789abcdefABCDEF")
        let others = Array("g -x%\u{E9}")
        var read = (bytes: 0, keys: 0, codes: 0)
        for _ in 0..<1500 {
            let length = random.pick([0, 1, 2, 31, 32, 33, 63, 64, 65, 66, random.upTo(70)])
            var text = String((0..<length).map { _ in random.pick(digits) })
            if random.oneIn(3) {
                text.append(random.pick(others))
                text = String(text.shuffled(using: &random).prefix(length))
            }
            if let bytes = [UInt8](hex: text) {
                read.bytes += 1
                #expect(bytes.hex == text.lowercased() && bytes.count * 2 == text.utf8.count)
            }
            if let key = NoiseHandshake.PublicKey(hex: text) {
                read.keys += 1
                #expect(text.utf8.count == 64 && key.hex == text.lowercased())
            }
            if let code = PairingCode(rawValue: text) {
                read.codes += 1
                #expect(text.utf8.count == 32 && code.rawValue == text.lowercased())
            }
        }
        #expect(read.bytes > 100 && read.keys > 20 && read.codes > 20)
    }

    /// A message's JSON, and whether its reader reads what it is handed.
    private struct Sample {
        let json: [UInt8]
        let isRead: ([UInt8]) -> Bool
    }

    private func sample<Message: Codable>(_ message: Message) throws -> Sample {
        Sample(json: try DaemonFrame(.control, encoding: message).payload) { bytes in
            (try? DaemonFrame(.control, payload: bytes).decode(Message.self)) != nil
        }
    }

    /// One of everything that is read as JSON, each saying all it can.
    private func samples() throws -> [Sample] {
        let pane = PaneID()
        let size = WindowSize(columns: 51, rows: 30, width: 408, height: 510)
        let colors = TerminalColors(
            foreground: .init(red: 1, green: 2, blue: 3), background: .init(red: 250, green: 251, blue: 252))
        let create = ControlRequest.Create(
            pane: pane, folder: "/Users/me/code", environment: ["TERM=xterm-ghostty", "LANG=en_NZ.UTF-8"], size: size,
            initialInput: "claude\r", agent: .claude)
        let report = AgentReport(
            pane: pane, agent: .codex, event: .waiting(message: "Allow?"),
            files: .init(directory: "/Users/me", names: ["a.swift"]))
        let started = AgentReport(pane: pane, agent: .claude, event: .started(session: "abc"))
        let session = ControlEvent.Session(
            pane: pane, reports: [started, report], folder: "/Users/me", title: "zsh", agent: .claude, size: size,
            sizeOwner: .viewer, madeRemotely: true)
        var devices = PairedDevices()
        for (name, seen) in [("Phone", 800_000_000.5), ("Tablet \u{1F4F1}", 800_000_500)] {
            let added = Date(timeIntervalSinceReferenceDate: 790_000_000)
            let lastSeen = Date(timeIntervalSinceReferenceDate: seen)
            devices.add(PairedDevice(key: Key().publicKey, name: DeviceName(name), added: added, lastSeen: lastSeen))
        }
        let hello = ClientHello(code: PairingCode(rawValue: Self.codeDigits), name: DeviceName("Phone"))

        let requests: [ControlRequest] = [
            .list, .end(pane: pane), .endAll, .watch, .create(create), .claim(pane: pane), .colors(colors),
        ]
        let events: [ControlEvent] = [
            .sessions([session], supports: [.watch, .view]), .report(report), .started(session), .changed(session),
            .ended(pane: pane),
        ]
        var all = try requests.map { try sample($0) } + (try events.map { try sample($0) })
        all.append(
            try sample(
                ViewRequest(pane: pane, size: size, colors: colors, scrollback: 200, observes: true, offset: 5000)))
        all.append(try sample(devices))
        all.append(Sample(json: try hello.payload()) { ClientHello(payload: $0) != nil })
        all.append(Sample(json: try HostReply(refusing: .code).payload()) { HostReply(payload: $0) != nil })
        return all
    }

    @Test func jsonCutShortAnywhereIsRefused() throws {
        for sample in try samples() {
            #expect(sample.isRead(sample.json))
            for count in 0..<sample.json.count {
                let isRead = sample.isRead(Array(sample.json.prefix(count)))
                #expect(!isRead, "\(count) bytes of \(String(decoding: sample.json, as: UTF8.self))")
            }
        }
    }

    // Read or refused, and either is an answer: what is held to here is
    // that there is one.
    @Test(arguments: SplitMix64.seeds)
    func jsonWithSomethingWrongInItIsReadOrRefused(seed: UInt64) throws {
        var random = SplitMix64(seed: seed)
        var read = 0
        var refused = 0
        for sample in try samples() {
            for _ in 0..<60 {
                let length = random.upTo(60)
                let inputs = [
                    random.damaged(sample.json, drawing: Self.jsonAlphabet), random.damaged(sample.json),
                    random.bytes(length),
                ]
                for input in inputs {
                    if sample.isRead(input) {
                        read += 1
                    } else {
                        refused += 1
                    }
                }
            }
        }
        #expect(read > 50)
        #expect(refused > 100)
    }

    // A megabyte of brackets is a megabyte of nesting to a reader that
    // follows each one down.
    @Test func jsonNestedBeyondAnyMessageIsRefused() throws {
        for opening in ["[", "{\"a\":"] {
            let count = DaemonFrame.maximumPayload / opening.utf8.count
            let nested = Array(String(repeating: opening, count: count).utf8)
            for sample in try samples() {
                #expect(!sample.isRead(nested))
                #expect(!sample.isRead(Array(nested.prefix(ClientHello.maximumPayload))))
            }
        }
    }
}
