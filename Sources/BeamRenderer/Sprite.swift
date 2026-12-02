import CoreGraphics

/// A character Beam draws itself instead of taking it from the font: the
/// light box lines and their rounded corners, block elements, quadrants,
/// shades and the Powerline arrows. A font draws these to its own metrics,
/// so a run of them leaves seams or sits off the grid; built on the cell's
/// whole pixels, neighbouring cells meet exactly.
///
/// The geometry is Ghostty's sprite font (MIT, see NOTICE), worked out as it
/// does in whole pixels from the cell's top left, y down.
struct Sprite {
    /// What to fill, in points from the cell's bottom left, y up.
    let path: CGPath
    /// How much of the text's colour it fills with: less than one for a shade.
    let opacity: CGFloat

    /// Nil for a character the font draws. Heavy, double and mixed lines are
    /// among them: Menlo's join as they are.
    init?(_ scalar: Unicode.Scalar, metrics: CellMetrics, scale: CGFloat) {
        let cell = Cell(
            width: Int((metrics.width * scale).rounded()), height: Int((metrics.height * scale).rounded()),
            line: max(1, Int((metrics.lineThickness * scale).rounded())))
        let codepoint = scalar.value
        var opacity: CGFloat = 1
        let shape: CGPath
        switch codepoint {
        case 0x2500...0x257F:
            if let edges = Self.lightLines[codepoint] {
                shape = cell.lines(to: edges)
            } else if let edges = Self.arcs[codepoint] {
                shape = cell.arc(to: edges)
            } else {
                return nil
            }
        case 0x2580:
            shape = cell.block(from: .up, 1 / 2)
        case 0x2581...0x2587:
            shape = cell.block(from: .down, Double(codepoint - 0x2580) / 8)
        case 0x2588:
            shape = cell.block(from: .up, 1)
        case 0x2589...0x258F:
            shape = cell.block(from: .left, Double(0x2590 - codepoint) / 8)
        case 0x2590:
            shape = cell.block(from: .right, 1 / 2)
        case 0x2591...0x2593:
            // Ghostty's light, medium and dark shades: 0x40, 0x80 and 0xC0.
            shape = cell.block(from: .up, 1)
            opacity = CGFloat(codepoint - 0x2590) * 0x40 / 0xFF
        case 0x2594:
            shape = cell.block(from: .up, 1 / 8)
        case 0x2595:
            shape = cell.block(from: .right, 1 / 8)
        case 0x2596...0x259F:
            shape = cell.quadrants(Self.quadrants[Int(codepoint - 0x2596)])
        case 0xE0B0...0xE0B3:
            shape = cell.arrow(pointingRight: codepoint < 0xE0B2, isSolid: codepoint.isMultiple(of: 2))
        default:
            return nil
        }
        var flip = CGAffineTransform(a: 1 / scale, b: 0, c: 0, d: -1 / scale, tx: 0, ty: CGFloat(cell.height) / scale)
        guard let path = shape.copy(using: &flip) else { return nil }
        self.path = path
        self.opacity = opacity
    }

    /// Whether a character is in the ranges Beam draws some of, so that a
    /// renderer looks up only those.
    static func mayDraw(_ scalar: Unicode.Scalar) -> Bool {
        (0x2500...0x259F).contains(scalar.value) || (0xE0B0...0xE0B3).contains(scalar.value)
    }

    /// The edges of the cell a line runs to from its middle.
    struct Edges: OptionSet {
        let rawValue: UInt8
        static let up = Self(rawValue: 1 << 0)
        static let right = Self(rawValue: 1 << 1)
        static let down = Self(rawValue: 1 << 2)
        static let left = Self(rawValue: 1 << 3)
    }

    /// The box drawing characters made only of light lines.
    private static let lightLines: [UInt32: Edges] = [
        0x2500: [.left, .right], 0x2502: [.up, .down], 0x250C: [.down, .right], 0x2510: [.down, .left],
        0x2514: [.up, .right], 0x2518: [.up, .left], 0x251C: [.up, .down, .right], 0x2524: [.up, .down, .left],
        0x252C: [.down, .left, .right], 0x2534: [.up, .left, .right], 0x253C: [.up, .down, .left, .right],
        0x2574: .left, 0x2575: .up, 0x2576: .right, 0x2577: .down,
    ]

    /// The rounded corners, by the two edges each joins.
    private static let arcs: [UInt32: Edges] = [
        0x256D: [.down, .right], 0x256E: [.down, .left], 0x256F: [.up, .left], 0x2570: [.up, .right],
    ]

    /// U+2596 to U+259F's quarters: top left, top right, bottom left, bottom
    /// right.
    private static let quadrants: [[Bool]] = [
        [false, false, true, false], [false, false, false, true], [true, false, false, false],
        [true, false, true, true], [true, false, false, true], [true, true, true, false],
        [true, true, false, true], [false, true, false, false], [false, true, true, false],
        [false, true, true, true],
    ]

    /// A cell and its light line's thickness in whole pixels, which the
    /// shapes are built on, y down from the top left.
    private struct Cell {
        var width: Int
        var height: Int
        var line: Int

        /// The top of a line across the cell's middle, and the left of one
        /// down it.
        private var across: Int { max(0, height - line) / 2 }
        private var down: Int { max(0, width - line) / 2 }

        /// Each line from its edge to the far side of the middle, where the
        /// others cross it.
        func lines(to edges: Edges) -> CGPath {
            let path = CGMutablePath()
            if edges.contains(.up) {
                path.addRect(CGRect(x: down, y: 0, width: line, height: across + line))
            }
            if edges.contains(.down) {
                path.addRect(CGRect(x: down, y: across, width: line, height: height - across))
            }
            if edges.contains(.left) {
                path.addRect(CGRect(x: 0, y: across, width: down + line, height: line))
            }
            if edges.contains(.right) {
                path.addRect(CGRect(x: down, y: across, width: width - down, height: line))
            }
            return path
        }

        /// A light line from one edge's middle to another's, curving through
        /// a quarter of the cell's middle, its ends where a straight line's
        /// would be. The curve stops at the cell's edge where the radius
        /// would take it past, so the path never turns back on itself.
        func arc(to edges: Edges) -> CGPath {
            let middle = CGPoint(
                x: CGFloat(down) + CGFloat(line) / 2, y: CGFloat(across) + CGFloat(line) / 2)
            let radius = CGFloat(min(width, height)) / 2
            let pull: CGFloat = 0.25
            let vertical: CGFloat = edges.contains(.up) ? -1 : 1
            let horizontal: CGFloat = edges.contains(.left) ? -1 : 1
            let path = CGMutablePath()
            path.move(to: CGPoint(x: middle.x, y: edges.contains(.up) ? 0 : CGFloat(height)))
            path.addLine(to: CGPoint(x: middle.x, y: min(max(0, middle.y + vertical * radius), CGFloat(height))))
            path.addCurve(
                to: CGPoint(x: min(max(0, middle.x + horizontal * radius), CGFloat(width)), y: middle.y),
                control1: CGPoint(x: middle.x, y: middle.y + vertical * pull * radius),
                control2: CGPoint(x: middle.x + horizontal * pull * radius, y: middle.y))
            path.addLine(to: CGPoint(x: edges.contains(.left) ? 0 : CGFloat(width), y: middle.y))
            return path.copy(strokingWithWidth: CGFloat(line), lineCap: .butt, lineJoin: .miter, miterLimit: 10)
        }

        /// The part of the cell `fraction` of the way in from `edge`, rounded
        /// to whole pixels.
        func block(from edge: Edges, _ fraction: Double) -> CGPath {
            let across = Int((Double(width) * fraction).rounded())
            let down = Int((Double(height) * fraction).rounded())
            let rect: CGRect =
                switch edge {
                case .down: CGRect(x: 0, y: height - down, width: width, height: down)
                case .left: CGRect(x: 0, y: 0, width: across, height: height)
                case .right: CGRect(x: width - across, y: 0, width: across, height: height)
                default: CGRect(x: 0, y: 0, width: width, height: down)
                }
            return CGPath(rect: rect, transform: nil)
        }

        /// The quarters of the cell that are on, in the order top left, top
        /// right, bottom left, bottom right. On an odd side the halves share
        /// the middle pixel, as Ghostty's do.
        func quadrants(_ on: [Bool]) -> CGPath {
            let left = 0..<Int((Double(width) / 2).rounded())
            let right = (width - left.count)..<width
            let top = 0..<Int((Double(height) / 2).rounded())
            let bottom = (height - top.count)..<height
            let path = CGMutablePath()
            for (index, (columns, rows)) in [(left, top), (right, top), (left, bottom), (right, bottom)].enumerated()
            where on[index] {
                path.addRect(
                    CGRect(x: columns.lowerBound, y: rows.lowerBound, width: columns.count, height: rows.count))
            }
            return path
        }

        /// A Powerline arrow: a triangle from one edge to a point at the
        /// other's middle, filled, or its two slanted sides as light lines.
        func arrow(pointingRight: Bool, isSolid: Bool) -> CGPath {
            let base: CGFloat = pointingRight ? 0 : CGFloat(width)
            let path = CGMutablePath()
            path.addLines(between: [
                CGPoint(x: base, y: 0), CGPoint(x: CGFloat(width) - base, y: CGFloat(height) / 2),
                CGPoint(x: base, y: CGFloat(height)),
            ])
            guard !isSolid else {
                path.closeSubpath()
                return path
            }
            return path.copy(strokingWithWidth: CGFloat(line), lineCap: .butt, lineJoin: .miter, miterLimit: 10)
        }
    }
}
