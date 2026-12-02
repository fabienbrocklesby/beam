import CoreGraphics
import CoreText

/// The size of a terminal's cell in a font, and where its lines go, in points
/// that land on whole pixels at a scale: cells meet without a seam, and fills
/// and lines stay sharp.
public struct CellMetrics: Equatable, Sendable {
    public var width: CGFloat
    public var height: CGFloat
    /// From the bottom of a cell up to the baseline of its text.
    public var baseline: CGFloat
    /// How thick an underline, a strike, an overline and the thin cursors
    /// are: a pixel at least.
    public var lineThickness: CGFloat
    /// From the bottom of a cell up to the bottom of an underline.
    public var underline: CGFloat
    /// From the bottom of a cell up to the bottom of a strike.
    public var strikethrough: CGFloat

    /// `font` is any monospaced font, its cells as wide as its "M", or its
    /// space when it has no "M".
    public init(font: CTFont, scale: CGFloat) {
        func pixels(_ points: CGFloat, _ rule: FloatingPointRoundingRule = .toNearestOrAwayFromZero) -> CGFloat {
            (points * scale).rounded(rule) / scale
        }
        let pixel = 1 / scale
        var advance = CGSize.zero
        for var character: UniChar in [0x4D, 0x20] {
            var glyph: CGGlyph = 0
            if CTFontGetGlyphsForCharacters(font, &character, &glyph, 1) {
                CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, &advance, 1)
                break
            }
        }
        let ascent = CTFontGetAscent(font)
        let descent = CTFontGetDescent(font)
        width = max(pixel, pixels(advance.width))
        height = max(pixel, pixels(ascent + descent + CTFontGetLeading(font), .up))
        baseline = pixels((height - ascent - descent) / 2 + descent)
        let thickness = max(pixel, pixels(CTFontGetUnderlineThickness(font)))
        lineThickness = thickness
        // The font's underline position is the top of its line, below the
        // baseline when negative. Kept between the cell's bottom and the
        // baseline, so no font puts it in the next row or through the text.
        underline = max(0, min(pixels(baseline + CTFontGetUnderlinePosition(font) - thickness), baseline - thickness))
        strikethrough = min(pixels(baseline + CTFontGetXHeight(font) / 2 - thickness / 2), height - thickness)
    }
}
