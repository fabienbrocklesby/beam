import BeamProtocol
import BeamTerminal
import CoreGraphics

extension TerminalRenderer {
    /// Underlines, strikes and overlines, in the text's colour unless an
    /// underline has its own.
    func drawLines(of row: Viewport.Row, paints: [Paint], bottom: CGFloat, in context: CGContext) {
        let thickness = metrics.lineThickness
        // Only the cells with a line: each colour set makes a new CGColor,
        // and setting one for every cell tripled a frame's time.
        for (column, cell) in row.cells.enumerated()
        where cell.width != .spacer && !cell.style.contains(.invisible)
            && (cell.underline != .none || !cell.style.isDisjoint(with: [.strikethrough, .overline]))
        {
            let bounds = CGRect(
                x: CGFloat(column) * metrics.width, y: bottom, width: metrics.width * (cell.width == .wide ? 2 : 1),
                height: metrics.height)
            let color = paints[column].text
            if cell.underline != .none {
                drawUnderline(cell.underline, under: bounds, color: cell.underlineColor ?? color, in: context)
            }
            context.setFillColor(color.cgColor)
            if cell.style.contains(.strikethrough) {
                context.fill(
                    CGRect(x: bounds.minX, y: bottom + metrics.strikethrough, width: bounds.width, height: thickness))
            }
            if cell.style.contains(.overline) {
                context.fill(CGRect(x: bounds.minX, y: bounds.maxY - thickness, width: bounds.width, height: thickness))
            }
        }
    }

    private func drawUnderline(
        _ kind: Viewport.Cell.Underline, under cell: CGRect, color: TerminalColors.Color, in context: CGContext
    ) {
        let thickness = metrics.lineThickness
        let y = cell.minY + metrics.underline
        context.setFillColor(color.cgColor)
        switch kind {
        case .none:
            return
        case .single:
            context.fill(CGRect(x: cell.minX, y: y, width: cell.width, height: thickness))
        case .double:
            // A line apart, and under the baseline whatever the font says.
            let lower = max(cell.minY, min(y - thickness, cell.minY + metrics.baseline - 3 * thickness))
            context.fill([
                CGRect(x: cell.minX, y: lower, width: cell.width, height: thickness),
                CGRect(x: cell.minX, y: lower + 2 * thickness, width: cell.width, height: thickness),
            ])
        case .dotted:
            // Counted from the row's start, in whole pixels, so a run's dots
            // stay even across its cells; a run's last dot may end a pixel
            // or two past it.
            let period = Int((2 * thickness * scale).rounded())
            let start = Int((cell.minX * scale).rounded())
            let first = CGFloat((start + period - 1) / period * period) / scale
            context.fill(
                stride(from: first, to: cell.maxX, by: 2 * thickness).map {
                    CGRect(x: $0, y: y, width: thickness, height: thickness)
                })
        case .dashed:
            // A dash half a cell long in the middle of each cell, so a run's
            // dashes keep one rhythm.
            let dash = max(thickness, (metrics.width * scale / 2).rounded() / scale)
            let inset = ((metrics.width - dash) * scale / 2).rounded(.down) / scale
            context.fill(
                stride(from: cell.minX, to: cell.maxX, by: metrics.width).map {
                    CGRect(x: $0 + inset, y: y, width: dash, height: thickness)
                })
        case .curly:
            // A wave a cell long, so the waves of a run meet.
            let amplitude = thickness
            let crest = amplitude + thickness / 2
            let middle = max(cell.minY + crest, min(y + thickness / 2, cell.minY + metrics.baseline - crest))
            let half = metrics.width / 2
            let path = CGMutablePath()
            path.move(to: CGPoint(x: cell.minX, y: middle))
            for (step, x) in stride(from: cell.minX, to: cell.maxX, by: half).enumerated() {
                path.addQuadCurve(
                    to: CGPoint(x: x + half, y: middle),
                    control: CGPoint(x: x + half / 2, y: middle + (step.isMultiple(of: 2) ? 2 : -2) * amplitude))
            }
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(thickness)
            context.addPath(path)
            context.strokePath()
        }
    }

    /// The cursor's shapes that go over the text. A block is drawn as its
    /// cells' colours instead, so the text under it shows.
    func drawCursor(
        _ shape: Viewport.Cursor.Shape, over columns: ClosedRange<Int>, color: TerminalColors.Color, bottom: CGFloat,
        in context: CGContext
    ) {
        let thickness = metrics.lineThickness
        let bounds = CGRect(
            x: CGFloat(columns.lowerBound) * metrics.width, y: bottom, width: CGFloat(columns.count) * metrics.width,
            height: metrics.height)
        context.setFillColor(color.cgColor)
        switch shape {
        case .block:
            return
        case .hollowBlock:
            context.setStrokeColor(color.cgColor)
            context.stroke(bounds.insetBy(dx: thickness / 2, dy: thickness / 2), width: thickness)
        case .bar:
            context.fill(CGRect(x: bounds.minX, y: bounds.minY, width: thickness, height: bounds.height))
        case .underline:
            context.fill(
                CGRect(x: bounds.minX, y: bottom + metrics.underline, width: bounds.width, height: thickness))
        }
    }
}
