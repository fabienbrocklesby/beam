import BeamProtocol
import BeamTerminal
import CoreGraphics
import CoreText

extension TerminalRenderer {
    /// Glyphs of one face and colour, drawn in one call.
    private struct Batch {
        var face: Int
        var color: TerminalColors.Color
        var glyphs: [CGGlyph] = []
        var positions: [CGPoint] = []
    }

    /// Beam's own glyphs as paths filling their cells; glyphs the font has
    /// in one call per face and colour, at their cells' positions; anything
    /// else (a cluster, a wide character, a glyph from another font) through
    /// a `CTLine` of its own.
    func drawText(of row: Viewport.Row, paints: [Paint], bottom: CGFloat, in context: CGContext) {
        var batches: [Batch] = []
        for (column, cell) in row.cells.enumerated() where isDrawn(cell) {
            let face = face(for: cell.style)
            let color = paints[column].text
            let x = CGFloat(column) * metrics.width
            if cell.width == .narrow, let sprite = sprite(for: cell.text) {
                draw(sprite, color: color, at: CGPoint(x: x, y: bottom), in: context)
                continue
            }
            guard cell.width == .narrow, let glyph = glyph(of: cell.text, in: faces[face]) else {
                drawLine(
                    cell.text, face: faces[face], color: color, x: x,
                    width: metrics.width * (cell.width == .wide ? 2 : 1), bottom: bottom, in: context)
                continue
            }
            let index =
                batches.firstIndex { $0.face == face && $0.color == color }
                ?? {
                    batches.append(Batch(face: face, color: color))
                    return batches.count - 1
                }()
            batches[index].glyphs.append(glyph)
            batches[index].positions.append(CGPoint(x: x, y: bottom + metrics.baseline))
        }
        for batch in batches {
            context.setFillColor(batch.color.cgColor)
            // A CTLine leaves the text matrix moved, and restoring the
            // graphics state does not put it back.
            context.textMatrix = .identity
            CTFontDrawGlyphs(faces[batch.face], batch.glyphs, batch.positions, batch.glyphs.count, context)
        }
    }

    /// The cell's text as one of Beam's own glyphs, if it is one.
    private func sprite(for text: String) -> Sprite? {
        let units = text.utf16
        guard units.count == 1, let unit = units.first, let scalar = Unicode.Scalar(unit), Sprite.mayDraw(scalar)
        else {
            return nil
        }
        if let sprite = sprites[scalar] {
            return sprite
        }
        let sprite = Sprite(scalar, metrics: metrics, scale: scale)
        sprites[scalar] = .some(sprite)
        return sprite
    }

    /// Fills a sprite's path in its cell, which nothing it draws leaves.
    private func draw(_ sprite: Sprite, color: TerminalColors.Color, at origin: CGPoint, in context: CGContext) {
        context.saveGState()
        context.clip(to: CGRect(origin: origin, size: CGSize(width: metrics.width, height: metrics.height)))
        context.translateBy(x: origin.x, y: origin.y)
        context.setFillColor(color.cgColor.copy(alpha: sprite.opacity) ?? color.cgColor)
        context.addPath(sprite.path)
        context.fillPath()
        context.restoreGState()
    }

    private func isDrawn(_ cell: Viewport.Cell) -> Bool {
        cell.width != .spacer && !cell.text.isEmpty && cell.text != " " && !cell.style.contains(.invisible)
    }

    /// The index into `faces` for a style's weight and slant.
    private func face(for style: Viewport.Cell.Style) -> Int {
        (style.contains(.bold) ? 1 : 0) + (style.contains(.italic) ? 2 : 0)
    }

    /// The face's own glyph for a single UTF-16 character, if it has one.
    private func glyph(of text: String, in face: CTFont) -> CGGlyph? {
        var characters = Array(text.utf16)
        guard characters.count == 1 else { return nil }
        var glyph: CGGlyph = 0
        return CTFontGetGlyphsForCharacters(face, &characters, &glyph, 1) && glyph != 0 ? glyph : nil
    }

    /// One cell's text, which CoreText shapes and finds a font for, centred
    /// in its cells, clipped to them and scaled down when wider.
    private func drawLine(
        _ text: String, face: CTFont, color: TerminalColors.Color, x: CGFloat, width: CGFloat, bottom: CGFloat,
        in context: CGContext
    ) {
        let attributes: [CFString: Any] = [kCTFontAttributeName: face, kCTForegroundColorAttributeName: color.cgColor]
        guard let string = CFAttributedStringCreate(nil, text as CFString, attributes as CFDictionary) else { return }
        let line = CTLineCreateWithAttributedString(string)
        let lineWidth = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let baseline = bottom + metrics.baseline
        context.saveGState()
        context.clip(to: CGRect(x: x, y: bottom, width: width, height: metrics.height))
        context.textMatrix = .identity
        if lineWidth > width {
            context.translateBy(x: x, y: baseline)
            context.scaleBy(x: width / lineWidth, y: width / lineWidth)
            context.textPosition = .zero
        } else {
            context.textPosition = CGPoint(x: x + (width - lineWidth) / 2, y: baseline)
        }
        CTLineDraw(line, context)
        context.restoreGState()
    }
}
