import BeamProtocol
import Foundation
import Testing

/// What a host or a device calls itself, where a person reads it.
struct DeviceNameTests {
    @Test func aNameThatFitsIsKeptAsItIs() {
        #expect(DeviceName("Sam's Mac").rawValue == "Sam's Mac")
        #expect(DeviceName("").rawValue == "")
        #expect("\(DeviceName("Phone"))" == "Phone")
        let longest = String(repeating: "a", count: 64)
        #expect(DeviceName(longest).rawValue == longest)
    }

    @Test func aLongNameIsCutToFit() {
        #expect(DeviceName(String(repeating: "a", count: 200)).rawValue == String(repeating: "a", count: 64))
    }

    // Half a character is no character: the cut falls before one that
    // would not fit whole.
    @Test func theCutFallsBetweenCharacters() {
        let name = DeviceName(String(repeating: "a", count: 63) + "é!")
        #expect(name.rawValue == String(repeating: "a", count: 63))
        // One family, seven scalars, 25 bytes.
        let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466}"
        #expect(DeviceName(String(repeating: "a", count: 40) + family).rawValue == String(repeating: "a", count: 40))
    }

    // A name is one line wherever it is shown: beside a question about
    // pairing, in the list a device is revoked from.
    @Test func whatBreaksALineIsLeftOut() {
        #expect(DeviceName("Mac\nmini\r\n\u{2028}\u{2029}\u{0}\u{7F}\u{85}!").rawValue == "Macmini!")
        #expect(DeviceName("\tMac").rawValue == "Mac")
    }

    // A name is shown inside a sentence of the host's own: "Paired with
    // NAME". One that turns the direction of text and never turns it back
    // would rewrite the rest of the sentence for whoever reads it. Joiners
    // are not that, and an emoji is made of them.
    @Test func aNameCannotTurnTheTextAroundIt() {
        let turns = ["\u{202E}", "\u{202A}", "\u{202C}", "\u{2066}", "\u{2069}", "\u{200F}", "\u{061C}"]
        for turn in turns {
            #expect(DeviceName(rawValue: "Mac" + turn + "mini") == nil, "\(turn.unicodeScalars.map(\.value))")
            #expect(DeviceName("Mac" + turn + "mini").rawValue == "Macmini")
        }
        let technologist = "\u{1F468}\u{200D}\u{1F4BB}"
        #expect(DeviceName(rawValue: "Mac " + technologist)?.rawValue == "Mac " + technologist)
        #expect(DeviceName("Mac " + technologist).rawValue == "Mac " + technologist)
    }

    // What another end sent is taken or refused, never mended: a name that
    // had to be cut was not written by anything that speaks this protocol.
    @Test func anotherEndsNameIsTakenWholeOrRefused() {
        #expect(DeviceName(rawValue: "Sam's Mac")?.rawValue == "Sam's Mac")
        #expect(DeviceName(rawValue: "") != nil)
        #expect(DeviceName(rawValue: String(repeating: "a", count: 64)) != nil)
        #expect(DeviceName(rawValue: String(repeating: "a", count: 65)) == nil)
        // Counted in bytes: 33 of these are 66.
        #expect(DeviceName(rawValue: String(repeating: "é", count: 32)) != nil)
        #expect(DeviceName(rawValue: String(repeating: "é", count: 33)) == nil)
        #expect(DeviceName(rawValue: "Mac\nmini") == nil)
        #expect(DeviceName(rawValue: "Mac\u{2028}mini") == nil)
        #expect(DeviceName(rawValue: "Mac\u{0}") == nil)
    }

    @Test func aNameGoesThroughJSONAsItsText() throws {
        let json = Data(#"["Sam's Mac"]"#.utf8)
        #expect(try JSONDecoder().decode([DeviceName].self, from: json) == [DeviceName("Sam's Mac")])
        #expect(try JSONEncoder().encode([DeviceName("Sam's Mac")]) == json)
        let long = Data(#"["\#(String(repeating: "a", count: 65))"]"#.utf8)
        #expect(throws: (any Error).self) { try JSONDecoder().decode([DeviceName].self, from: long) }
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode([DeviceName].self, from: Data(#"["Mac\nmini"]"#.utf8))
        }
    }
}
