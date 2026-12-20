import BeamCore
import Testing

struct BracketedPasteTests {
    private let start: [UInt8] = [0x1B] + Array("[200~".utf8)
    private let end: [UInt8] = [0x1B] + Array("[201~\r".utf8)

    @Test func theTextIsWrappedAsAPasteAndSent() {
        #expect(BracketedPaste.bytes(of: "Review the diff.") == start + Array("Review the diff.".utf8) + end)
    }

    // A prompt of many lines arrives as one, indented as it was written.
    @Test func newlinesAndTabsStay() {
        let text = "Two things:\n\t1. the tests\n\t2. the docs"
        #expect(BracketedPaste.bytes(of: text) == start + Array(text.utf8) + end)
    }

    // An escape would let the text end the paste and type keys after it;
    // a carriage return alone would send what came before it.
    @Test func everyOtherControlCharacterIsDropped() {
        let text = "a\u{1B}[201~b\rc\r\nd\u{7}e\u{7F}f\u{9B}g\u{0}h"
        #expect(BracketedPaste.bytes(of: text) == start + Array("a[201~bc\nde".utf8) + Array("fgh".utf8) + end)
    }

    @Test func textBeyondASCIIStays() {
        let text = "Kia ora, café 👋🏽"
        #expect(BracketedPaste.bytes(of: text) == start + Array(text.utf8) + end)
    }
}
