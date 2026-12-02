import BeamProtocol
import BeamRenderer
import BeamTerminal
import CoreGraphics
import CoreText
import Foundation
import Testing

/// Holds the phone's faces to Ghostty's default on the Mac, made from the
/// files the app bundles: JetBrains Mono's variable font, bold at weight 700,
/// its italic file, and the Symbols Nerd Font behind them.
@MainActor
struct TerminalFontTests {
    private static let fonts = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Sources/BeamMobile/Fonts")

    /// The variation axis `wght`, as CoreText numbers it.
    private static let weightAxis = 0x7767_6874
    /// A git branch from Octicons, which the Symbols Nerd Font has and
    /// JetBrains Mono does not: a prompt's icon.
    private static let icon = "\u{F418}"

    private func jetBrainsMono() throws -> TerminalFont {
        try #require(
            TerminalFont(
                upright: Self.fonts.appending(path: "JetBrainsMono.ttf"),
                italic: Self.fonts.appending(path: "JetBrainsMono-Italic.ttf"),
                fallback: Self.fonts.appending(path: "SymbolsNerdFont-Regular.ttf"), size: 13))
    }

    private func weight(of face: CTFont) -> Double? {
        let variation = CTFontCopyVariation(face) as? [Int: Double]
        return variation?[Self.weightAxis]
    }

    @Test func boldIsTheVariableFontAtWeight700AsGhosttyMakesIt() throws {
        let font = try jetBrainsMono()
        #expect(weight(of: font.bold) == 700)
        #expect(weight(of: font.boldItalic) == 700)
        #expect(weight(of: font.regular) ?? 400 == 400)
        #expect(weight(of: font.italic) ?? 400 == 400)
    }

    @Test func theItalicFacesAreTheItalicFile() throws {
        let font = try jetBrainsMono()
        for face in [font.italic, font.boldItalic] {
            #expect(CTFontGetSymbolicTraits(face).contains(.traitItalic))
        }
        for face in [font.regular, font.bold] {
            #expect(!CTFontGetSymbolicTraits(face).contains(.traitItalic))
        }
        #expect(CTFontGetSize(font.boldItalic) == 13)
    }

    @Test func anIconTheFontLacksComesFromTheSymbolsFontInEveryFace() throws {
        let font = try jetBrainsMono()
        for face in [font.regular, font.bold, font.italic, font.boldItalic] {
            var character = Array(Self.icon.utf16)
            var glyph: CGGlyph = 0
            #expect(!CTFontGetGlyphsForCharacters(face, &character, &glyph, 1))
            let found = CTFontCreateForString(face, Self.icon as CFString, CFRange(location: 0, length: 1))
            #expect(CTFontCopyFamilyName(found) as String == "Symbols Nerd Font")
        }
    }

    /// The pixels of a cell in the text's own colour: a heavier stroke shows
    /// there, past the antialiased edge every weight has.
    private func solidInk(in bitmap: Bitmap, column: Int) -> Int {
        let left = Int((CGFloat(column) * bitmap.metrics.width * bitmap.scale).rounded())
        let right = Int((CGFloat(column + 1) * bitmap.metrics.width * bitmap.scale).rounded())
        return (0..<bitmap.context.height).reduce(0) { count, y in
            count
                + (left..<right).filter {
                    Bitmap.isClose(bitmap.pixel(x: $0, y: y), TerminalRendererTests.foreground, within: 24)
                }.count
        }
    }

    @Test func boldInksHeavierThanRegular() throws {
        let renderer = TerminalRenderer(font: try jetBrainsMono(), scale: 2)
        let tests = TerminalRendererTests()
        let viewport = try tests.viewport(TerminalRendererTests.noCursor + "M\u{1b}[1mM", columns: 2, rows: 1)
        let bitmap = try tests.drawn(viewport, by: renderer)
        let regular = solidInk(in: bitmap, column: 0)
        #expect(Double(solidInk(in: bitmap, column: 1)) > Double(regular) * 1.3)
    }

    @Test func aFileThatIsNotAFontMakesNoFont() {
        let notAFont = URL(filePath: #filePath)
        #expect(TerminalFont(upright: notAFont, italic: notAFont, fallback: nil, size: 13) == nil)
    }
}
