import CryptoKit
import Testing

@testable import BeamProtocol

private let keyDigits = String(repeating: "07", count: 32)
private let codeDigits = String(repeating: "5a", count: 16)

private func repeated(_ text: String, _ count: Int) -> String {
    String(repeating: text, count: count)
}

private let keysThatAreNone: [String] = [
    "key=", "key", "key=07", "key=\(repeated("07", 31))", "key=\(repeated("07", 33))", "key=\(repeated("07", 31))0",
    "key=\(repeated("0g", 32))", "key=\(repeated("07", 31))%zz",
]

private let codesThatAreNone: [String] = [
    "code=", "code", "code=5a", "code=\(repeated("5a", 15))", "code=\(repeated("5a", 17))",
    "code=\(repeated("5g", 16))",
]

private let namesThatAreNone: [String] = [
    "name=\(repeated("a", 65))", "name=\(repeated("%C3%A9", 33))", "name=Mac%0Amini", "name=Mac%00", "name=%FF",
    "name=50%", "name=%2", "name",
]

/// What a host's QR says, and what a device makes of a QR it is shown: its
/// own host's, another program's, or one made to be misread.
struct PairingOfferTests {
    private let key: NoiseHandshake.PublicKey
    private let code: PairingCode

    init() throws {
        key = try NoiseHandshake.PublicKey(rawRepresentation: [UInt8](repeating: 7, count: 32))
        code = try #require(PairingCode(rawValue: codeDigits))
    }

    /// An offer's text written out by hand, so the reader is held to the
    /// form and not to the writer.
    private func text(
        name: String? = "name=Mac", key: String? = "key=\(keyDigits)", at: [String] = ["at=192.168.1.20:7420"],
        code: String? = "code=\(codeDigits)", more: [String] = []
    ) -> String {
        let fields = [name, key].compactMap(\.self) + at + [code].compactMap(\.self) + more
        return "beam://pair?" + fields.joined(separator: "&")
    }

    private func address(_ host: String, _ port: UInt16) throws -> PairingOffer.Address {
        try #require(PairingOffer.Address(host: host, port: port))
    }

    // MARK: What a host writes

    // A QR an older host shows must still be read, so the form is held to
    // its text. The code comes last: an offer cut short has lost it.
    @Test func anOfferIsWrittenAsOneLineOfText() throws {
        let addresses = [
            try address("192.168.1.20", 7420), try address("mac.tail1234.ts.net", 7420),
            try address("fd7a:115c:a1e0::1", 7421),
        ]
        let offer = PairingOffer(name: DeviceName("Sam's Mac"), key: key, addresses: addresses, code: code)
        #expect(
            offer.text
                == "beam://pair?name=Sam%27s%20Mac&key=\(keyDigits)&at=192.168.1.20:7420"
                + "&at=mac.tail1234.ts.net:7420&at=%5Bfd7a:115c:a1e0::1%5D:7421&code=\(codeDigits)")
    }

    @Test(arguments: ["Sam's Mac", "", "a&b=c%20d+e?f#g/h", "Büro 🖥", "名前", repeated("é", 32)])
    func whatAHostWritesADeviceReads(_ name: String) throws {
        let host = NoiseHandshake.PrivateKey().publicKey
        let code = PairingCode.random()
        let addresses = [try address("10.0.0.2", 1), try address("fd7a::1", 65535), try address("mac.local", 7420)]
        let text = PairingOffer(name: DeviceName(name), key: host, addresses: addresses, code: code).text
        let read = try PairingOffer(parsing: text)
        #expect(read.name.rawValue == name)
        #expect(read.key.rawRepresentation == host.rawRepresentation)
        #expect(read.addresses == addresses)
        #expect(read.code == code)
        #expect(read.text == text)
    }

    // Not every reader of a QR agrees on what bytes above ASCII mean.
    @Test func theTextIsPlainASCIIWhateverTheNameIs() {
        let offer = PairingOffer(name: DeviceName("Büro 🖥 名前"), key: key, addresses: [], code: code)
        #expect(offer.text.utf8.allSatisfy { (0x21...0x7e).contains($0) })
    }

    @Test func aHostOffersNoMoreAddressesThanADeviceTakes() throws {
        let many = try (1...12).map { try address("10.0.0.\($0)", 7420) }
        let offer = PairingOffer(name: DeviceName("Mac"), key: key, addresses: many, code: code)
        #expect(offer.addresses == Array(many.prefix(8)))
        #expect(try PairingOffer(parsing: offer.text).addresses == Array(many.prefix(8)))
    }

    // MARK: What a device reads

    @Test func anOfferIsReadFromItsText() throws {
        let offer = try PairingOffer(
            parsing: text(name: "name=Sam%27s%20Mac", at: ["at=192.168.1.20:7420", "at=%5Bfd7a::1%5D:7421"]))
        #expect(offer.name == DeviceName("Sam's Mac"))
        #expect(offer.key.rawRepresentation == key.rawRepresentation)
        #expect(try offer.addresses == [address("192.168.1.20", 7420), address("fd7a::1", 7421)])
        #expect(offer.code == code)
    }

    // A camera pointed at a QR finds every code in sight. One that is not
    // an offer is told apart from one that is and cannot be read.
    @Test(arguments: [
        "", "beam", "beam://pair", "beam://pair/?key=07", "beam://join?key=07", "https://pair?key=07",
        "BEAM://PAIR?key=07", " beam://pair?key=07", "WIFI:S:home;T:WPA;P:secret;;",
    ])
    func whatIsNotAnOfferIsNotRead(_ text: String) {
        #expect(throws: PairingOffer.Failure.unknownForm) { try PairingOffer(parsing: text) }
    }

    @Test func anOfferNeedsItsKeyAndItsCode() throws {
        #expect(throws: PairingOffer.Failure.malformed) { try PairingOffer(parsing: text(key: nil)) }
        #expect(throws: PairingOffer.Failure.malformed) { try PairingOffer(parsing: text(code: nil)) }
        #expect(throws: PairingOffer.Failure.malformed) { try PairingOffer(parsing: "beam://pair?") }
        // A host that did not name itself is still a host, and one with
        // nowhere to dial is found out by dialling.
        let bare = try PairingOffer(parsing: text(name: nil, at: []))
        #expect(bare.name == DeviceName(""))
        #expect(bare.addresses.isEmpty)
    }

    @Test(arguments: keysThatAreNone)
    func aKeyOfTheWrongLengthIsRefused(_ key: String) {
        #expect(throws: PairingOffer.Failure.malformed) { try PairingOffer(parsing: text(key: key)) }
    }

    @Test(arguments: codesThatAreNone)
    func aCodeOfTheWrongLengthIsRefused(_ code: String) {
        #expect(throws: PairingOffer.Failure.malformed) { try PairingOffer(parsing: text(code: code)) }
    }

    @Test(arguments: namesThatAreNone)
    func aNameThatIsNoNameIsRefused(_ name: String) {
        #expect(throws: PairingOffer.Failure.malformed) { try PairingOffer(parsing: text(name: name)) }
    }

    // Two of a field would leave it to the reader which one the host meant.
    @Test func aFieldSaidTwiceIsRefused() throws {
        for field in ["name=Mac", "key=\(keyDigits)", "code=\(codeDigits)"] {
            #expect(throws: PairingOffer.Failure.malformed, "\(field)") {
                try PairingOffer(parsing: text(more: [field]))
            }
        }
    }

    // A newer host can say more to every device.
    @Test func whatANewerHostAddsIsSkipped() throws {
        let more = ["relay=wss%3A%2F%2Frelay.example", "flag", "", "x=%zz", "="]
        let offer = try PairingOffer(parsing: text(more: more))
        #expect(try offer.addresses == [address("192.168.1.20", 7420)])
        #expect(offer.code == code)
    }

    @Test func eightAddressesAreReadAndNineRefused() throws {
        let eight = (1...8).map { "at=10.0.0.\($0):7420" }
        #expect(try PairingOffer(parsing: text(at: eight)).addresses.count == 8)
        #expect(throws: PairingOffer.Failure.malformed) {
            try PairingOffer(parsing: text(at: eight + ["at=10.0.0.9:7420"]))
        }
    }

    // What a reader is asked to hold is bounded before it reads any of it.
    @Test func anOfferTooLongToBeOneIsRefused() throws {
        let padding = "x=" + String(repeating: "a", count: 4096)
        #expect(throws: PairingOffer.Failure.malformed) { try PairingOffer(parsing: text(more: [padding])) }
        let fits = text(more: ["x="])
        let most = fits + String(repeating: "a", count: 4096 - fits.utf8.count)
        #expect(most.utf8.count == 4096)
        #expect(try PairingOffer(parsing: most).code == code)
        #expect(throws: PairingOffer.Failure.malformed) { try PairingOffer(parsing: most + "a") }
    }

    @Test func anOfferCutShortAnywhereIsRefused() throws {
        let addresses = [try address("192.168.1.20", 7420), try address("fd7a::1", 7421)]
        let whole = PairingOffer(name: DeviceName("Sam's Mac"), key: key, addresses: addresses, code: code).text
        for count in 0..<whole.utf8.count {
            #expect(throws: PairingOffer.Failure.self, "\(count) characters") {
                try PairingOffer(parsing: String(whole.prefix(count)))
            }
        }
    }

    // MARK: Addresses

    @Test func anAddressIsANameOrANumberAndAPort() throws {
        #expect(try PairingOffer.Address("192.168.1.20:7420") == address("192.168.1.20", 7420))
        #expect(try PairingOffer.Address("mac.tail1234.ts.net:1") == address("mac.tail1234.ts.net", 1))
        #expect(try PairingOffer.Address("Macs-Mini.local:65535") == address("Macs-Mini.local", 65535))
        #expect(try PairingOffer.Address("[fd7a:115c::1]:7420") == address("fd7a:115c::1", 7420))
        #expect(try address("192.168.1.20", 7420).description == "192.168.1.20:7420")
        #expect(try address("fd7a:115c::1", 7420).description == "[fd7a:115c::1]:7420")
    }

    @Test(arguments: [
        "", ":", "mac.local", "mac.local:", ":7420", "mac.local:0", "mac.local:65536", "mac.local:+80", "mac.local:080",
        "mac.local:80 ", "mac.local:8o", "mac.local:123456", "mac local:7420", "mac_mini:7420", "mac/mini:7420",
        "mäc.local:7420", "fd7a::1:7420", "[fd7a::1]", "[fd7a::1]7420", "[fd7a::1:7420", "fd7a::1]:7420",
        "[mac.local]:7420", "[]:7420", "[fe80::1%en0]:7420", "[[fd7a::1]]:7420", "mac.local:7420\n",
    ])
    func whatIsNotAnAddressIsRefused(_ address: String) {
        #expect(PairingOffer.Address(address) == nil)
        #expect(throws: PairingOffer.Failure.malformed) { try PairingOffer(parsing: text(at: ["at=" + address])) }
    }

    @Test func aHostNameIsBounded() {
        let longest = String(repeating: "a", count: 253)
        #expect(PairingOffer.Address(host: longest, port: 7420) != nil)
        #expect(PairingOffer.Address("\(longest):7420") != nil)
        #expect(PairingOffer.Address(host: longest + "a", port: 7420) == nil)
        #expect(PairingOffer.Address("\(longest)a:7420") == nil)
        #expect(PairingOffer.Address(host: "", port: 7420) == nil)
        #expect(PairingOffer.Address(host: "mac.local", port: 0) == nil)
    }
}
