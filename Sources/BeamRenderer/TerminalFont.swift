import CoreGraphics
import CoreText
import Foundation

/// The four faces a terminal's text is drawn in.
public struct TerminalFont {
    /// The variation axis a variable font's weight is on, `wght`.
    private static let weightAxis = 0x7767_6874

    public let regular: CTFont
    public let bold: CTFont
    public let italic: CTFont
    public let boldItalic: CTFont

    /// `font` and the bold and italic faces its family has, as CoreText's
    /// traits find them: right for an installed family such as Menlo. A face
    /// the family lacks is `font` itself.
    public init(_ font: CTFont) {
        func face(_ traits: CTFontSymbolicTraits) -> CTFont {
            CTFontCreateCopyWithSymbolicTraits(font, 0, nil, traits, [.traitBold, .traitItalic]) ?? font
        }
        regular = font
        bold = face(.traitBold)
        italic = face(.traitItalic)
        boldItalic = face([.traitBold, .traitItalic])
    }

    /// The faces of a variable font with a weight axis, from its upright and
    /// italic files, as Ghostty makes its default (JetBrains Mono): each file
    /// at weight 400, and at 700 for bold. `fallback` is a font tried before
    /// the system's for a character neither has, as Ghostty puts the Symbols
    /// Nerd Font behind its default. Nil when a file holds no font.
    ///
    /// Weights are set on the axis rather than found by traits, which know
    /// only installed fonts, and a file's first face is its lightest
    /// instance.
    public init?(upright: URL, italic: URL, fallback: URL?, size: CGFloat) {
        func descriptor(in file: URL) -> CTFontDescriptor? {
            (CTFontManagerCreateFontDescriptorsFromURL(file as CFURL) as? [CTFontDescriptor])?.first
        }
        guard let upright = descriptor(in: upright), let italic = descriptor(in: italic) else { return nil }
        var cascade: [CFString: Any] = [:]
        if let fallback {
            guard let fallback = descriptor(in: fallback) else { return nil }
            cascade[kCTFontCascadeListAttribute] = [fallback]
        }
        func face(_ descriptor: CTFontDescriptor, weight: CGFloat) -> CTFont {
            let weighted = CTFontDescriptorCreateCopyWithVariation(descriptor, Self.weightAxis as CFNumber, weight)
            return CTFontCreateWithFontDescriptor(
                CTFontDescriptorCreateCopyWithAttributes(weighted, cascade as CFDictionary), size, nil)
        }
        regular = face(upright, weight: 400)
        bold = face(upright, weight: 700)
        self.italic = face(italic, weight: 400)
        boldItalic = face(italic, weight: 700)
    }
}
