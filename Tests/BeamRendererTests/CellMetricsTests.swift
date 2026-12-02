import BeamRenderer
import CoreGraphics
import CoreText
import Testing

struct CellMetricsTests {
    private let font = CTFontCreateWithName("Menlo" as CFString, 13, nil)

    private func isWholePixels(_ points: CGFloat, at scale: CGFloat) -> Bool {
        let pixels = points * scale
        return abs(pixels - pixels.rounded()) < 0.0001
    }

    @Test(arguments: [1.0, 2.0, 3.0])
    func everyMeasureIsWholePixels(scale: CGFloat) {
        let metrics = CellMetrics(font: font, scale: scale)
        for measure in [
            metrics.width, metrics.height, metrics.baseline, metrics.lineThickness, metrics.underline,
            metrics.strikethrough,
        ] {
            #expect(isWholePixels(measure, at: scale))
        }
    }

    @Test(arguments: [1.0, 2.0, 3.0])
    func aCellIsTheFontsAdvanceWide(scale: CGFloat) {
        var character: UniChar = 0x4D
        var glyph: CGGlyph = 0
        var advance = CGSize.zero
        #expect(CTFontGetGlyphsForCharacters(font, &character, &glyph, 1))
        CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, &advance, 1)
        #expect(abs(CellMetrics(font: font, scale: scale).width - advance.width) <= 0.5 / scale)
    }

    // Apple Color Emoji has no "M".
    @Test func aFontWithoutAnMHasCellsAsWideAsItsSpace() {
        let emoji = CTFontCreateWithName("AppleColorEmoji" as CFString, 13, nil)
        var character: UniChar = 0x20
        var glyph: CGGlyph = 0
        var advance = CGSize.zero
        #expect(CTFontGetGlyphsForCharacters(emoji, &character, &glyph, 1))
        CTFontGetAdvancesForGlyphs(emoji, .horizontal, &glyph, &advance, 1)
        #expect(advance.width > 1)
        #expect(abs(CellMetrics(font: emoji, scale: 2).width - advance.width) <= 0.25)
    }

    @Test(arguments: [1.0, 2.0, 3.0])
    func aCellIsJustTallEnoughForALine(scale: CGFloat) {
        let line = CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)
        let height = CellMetrics(font: font, scale: scale).height
        #expect(height >= line)
        #expect(height < line + 1 / scale)
    }

    @Test(arguments: [1.0, 2.0, 3.0])
    func linesSitInsideTheCellOnTheirSideOfTheBaseline(scale: CGFloat) {
        let metrics = CellMetrics(font: font, scale: scale)
        #expect(metrics.lineThickness >= 1 / scale)
        #expect(metrics.underline >= 0)
        #expect(metrics.underline + metrics.lineThickness <= metrics.baseline)
        #expect(metrics.strikethrough > metrics.baseline)
        #expect(metrics.strikethrough + metrics.lineThickness <= metrics.height)
    }
}
