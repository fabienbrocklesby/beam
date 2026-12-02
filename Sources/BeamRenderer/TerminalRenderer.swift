import BeamProtocol
import BeamTerminal
import CoreGraphics
import CoreText
import Foundation

/// Draws a terminal's `Viewport` with CoreText into a `CGContext`: every row,
/// or only those that changed since its last draw into the same pixels.
///
/// It draws in CoreGraphics' own space, origin bottom left and y up, in
/// points, with the scale in the context's transform. The grid fills the
/// rectangle from the origin to `metrics` times its columns and rows, row 0
/// at the top, so a view whose y runs down flips its context about the
/// grid's height first. Nothing outside it is drawn: when the grid shrinks,
/// what it no longer covers is the caller's to clear.
public final class TerminalRenderer {
    /// A cell's colours once inverse, the selection, a block cursor and faint
    /// have had their say.
    struct Paint {
        var text: TerminalColors.Color
        var background: TerminalColors.Color
    }

    /// What the last draw left in the pixels, beyond its rows' cells.
    private struct Drawn {
        var rows: Int
        var foreground: TerminalColors.Color
        var background: TerminalColors.Color
        var cursorColor: TerminalColors.Color?
        var cursor: Viewport.Cursor?
    }

    public let metrics: CellMetrics
    /// The selection's colours. Nil draws it as Ghostty does without a theme:
    /// the viewport's background on its foreground. Changing either redraws
    /// every row.
    public var selectionForeground: TerminalColors.Color? {
        didSet { drawn = nil }
    }
    public var selectionBackground: TerminalColors.Color? {
        didSet { drawn = nil }
    }
    /// The character under a block cursor. Nil draws it in its cell's
    /// background, as Ghostty does without a theme. Changing it redraws
    /// every row.
    public var cursorText: TerminalColors.Color? {
        didSet { drawn = nil }
    }

    let scale: CGFloat
    /// Regular, bold, italic and bold italic, as `face(for:)` counts them.
    let faces: [CTFont]
    /// Nil before the first draw, and after anything that redraws every row.
    private var drawn: Drawn?
    /// Beam's own glyphs, made once each at this renderer's cell size: nil
    /// for a character in their ranges that the font draws.
    var sprites: [Unicode.Scalar: Sprite?] = [:]

    /// `font`'s faces are monospaced, its cells measured from the regular
    /// one. `scale` is the context's pixels to a point, which the cells are
    /// rounded to.
    public init(font: TerminalFont, scale: CGFloat) {
        metrics = CellMetrics(font: font.regular, scale: scale)
        self.scale = scale
        faces = [font.regular, font.bold, font.italic, font.boldItalic]
    }

    /// `font` is any monospaced font, its bold and italic found by CoreText's
    /// traits.
    public convenience init(font: CTFont, scale: CGFloat) {
        self.init(font: TerminalFont(font), scale: scale)
    }

    /// Takes `theme`'s selection and cursor text. Its other colours come in
    /// the viewport, from a terminal given the same theme.
    public func setTheme(_ theme: Theme) {
        selectionForeground = theme.selectionForeground
        selectionBackground = theme.selectionBackground
        cursorText = theme.cursorText
    }

    /// The rows a draw of only what changed draws: those the viewport says
    /// changed, and those the cursor left or reached or recoloured since the
    /// last draw, which no row's change covers. Every row before the first
    /// draw, and when the viewport's height or default colours changed.
    public func changedRows(in viewport: Viewport) -> IndexSet {
        guard let drawn, drawn.rows == viewport.rows.count, drawn.foreground == viewport.foreground,
            drawn.background == viewport.background
        else {
            return IndexSet(integersIn: viewport.rows.indices)
        }
        var rows = IndexSet(viewport.rows.indices.filter { viewport.rows[$0].isChanged })
        if viewport.cursor != drawn.cursor || viewport.cursorColor != drawn.cursorColor {
            for cursor in [drawn.cursor, viewport.cursor].compactMap(\.self)
            where viewport.rows.indices.contains(cursor.row) {
                rows.insert(cursor.row)
            }
        }
        return rows
    }

    /// Draws every row of `viewport`, or only `changedRows(in:)` into pixels
    /// that still hold the last draw. Each row is drawn whole, its own
    /// background first, and nothing it draws reaches another row.
    ///
    /// A row's change is since the terminal's last read, so drawing only the
    /// changed rows is right when this renderer drew that read too: after a
    /// read that was not drawn, draw every row.
    public func draw(_ viewport: Viewport, in context: CGContext, onlyChangedRows: Bool = false) {
        let rows = onlyChangedRows ? changedRows(in: viewport) : IndexSet(integersIn: viewport.rows.indices)
        context.saveGState()
        // Cells are whole pixels from the grid's origin, so the origin goes on
        // the nearest pixel: a view whose height is not whole pixels puts it
        // between two, and every edge between cells would blend into a seam.
        let origin = context.convertToDeviceSpace(CGPoint.zero)
        let pixel = context.convertToUserSpace(CGPoint(x: origin.x.rounded(), y: origin.y.rounded()))
        context.translateBy(x: pixel.x, y: pixel.y)
        // A phone never smooths glyphs; a Mac's bitmap would, and look bolder.
        context.setShouldSmoothFonts(false)
        for row in rows {
            draw(row: row, of: viewport, in: context)
        }
        context.restoreGState()
        drawn = Drawn(
            rows: viewport.rows.count, foreground: viewport.foreground, background: viewport.background,
            cursorColor: viewport.cursorColor, cursor: viewport.cursor)
    }

    private func draw(row index: Int, of viewport: Viewport, in context: CGContext) {
        let row = viewport.rows[index]
        let bottom = CGFloat(viewport.rows.count - 1 - index) * metrics.height
        let cursor = viewport.cursor.flatMap { $0.row == index ? $0 : nil }
        let cursorColumns = cursor.flatMap { columns(under: $0, in: row) }
        let block = cursor?.shape == .block ? cursorColumns : nil
        let paints = row.cells.indices.map { paint(column: $0, of: row, in: viewport, block: block) }
        context.saveGState()
        context.clip(
            to: CGRect(x: 0, y: bottom, width: CGFloat(row.cells.count) * metrics.width, height: metrics.height))
        fillBackgrounds(paints, of: viewport, bottom: bottom, in: context)
        drawText(of: row, paints: paints, bottom: bottom, in: context)
        drawLines(of: row, paints: paints, bottom: bottom, in: context)
        if let cursor, let cursorColumns {
            drawCursor(
                cursor.shape, over: cursorColumns, color: viewport.cursorColor ?? viewport.foreground, bottom: bottom,
                in: context)
        }
        context.restoreGState()
    }

    /// The columns a cursor covers: both cells of a wide character, from its
    /// first.
    private func columns(under cursor: Viewport.Cursor, in row: Viewport.Row) -> ClosedRange<Int>? {
        let first = cursor.isOnWideTail ? cursor.column - 1 : cursor.column
        guard row.cells.indices.contains(first) else { return nil }
        return first...(row.cells[first].width == .wide ? min(first + 1, row.cells.count - 1) : first)
    }

    private func paint(column: Int, of row: Viewport.Row, in viewport: Viewport, block: ClosedRange<Int>?) -> Paint {
        let cell = row.cells[column]
        var paint = Paint(
            text: cell.foreground ?? viewport.foreground, background: cell.background ?? viewport.background)
        if cell.style.contains(.inverse) {
            swap(&paint.text, &paint.background)
        }
        if row.selection?.contains(column) == true {
            paint = Paint(
                text: selectionForeground ?? viewport.background,
                background: selectionBackground ?? viewport.foreground)
        }
        if block?.contains(column) == true {
            paint = Paint(text: cursorText ?? paint.background, background: viewport.cursorColor ?? viewport.foreground)
        }
        if cell.style.contains(.faint) {
            paint.text = paint.text.halfway(to: paint.background)
        }
        return paint
    }

    /// The row's own background, then each run of cells that has another.
    private func fillBackgrounds(_ paints: [Paint], of viewport: Viewport, bottom: CGFloat, in context: CGContext) {
        context.setFillColor(viewport.background.cgColor)
        context.fill(CGRect(x: 0, y: bottom, width: CGFloat(paints.count) * metrics.width, height: metrics.height))
        var start = 0
        while start < paints.count {
            let color = paints[start].background
            var end = start + 1
            while end < paints.count, paints[end].background == color {
                end += 1
            }
            if color != viewport.background {
                context.setFillColor(color.cgColor)
                context.fill(
                    CGRect(
                        x: CGFloat(start) * metrics.width, y: bottom, width: CGFloat(end - start) * metrics.width,
                        height: metrics.height))
            }
            start = end
        }
    }
}
