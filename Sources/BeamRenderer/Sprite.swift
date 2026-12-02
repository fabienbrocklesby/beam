import CoreGraphics

/// A character Beam draws itself instead of taking it from the font: the
/// box drawing characters, block elements, quadrants, shades and the
/// Powerline arrows. A font draws these to its own metrics,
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

    /// Nil for a character the font draws.
    init?(_ scalar: Unicode.Scalar, metrics: CellMetrics, scale: CGFloat) {
        let cell = Cell(
            width: Int((metrics.width * scale).rounded()), height: Int((metrics.height * scale).rounded()),
            line: max(1, Int((metrics.lineThickness * scale).rounded())))
        let codepoint = scalar.value
        var opacity: CGFloat = 1
        let shape: CGPath
        switch codepoint {
        case 0x2500...0x257F:
            guard let box = cell.boxDrawing(codepoint) else { return nil }
            shape = box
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

    /// Whether Beam draws a character, cheaply, so that a renderer looks up
    /// only those.
    static func mayDraw(_ scalar: Unicode.Scalar) -> Bool {
        (0x2500...0x259F).contains(scalar.value) || (0xE0B0...0xE0B3).contains(scalar.value)
    }

    /// Edges of the cell.
    struct Edges: OptionSet {
        let rawValue: UInt8
        static let up = Self(rawValue: 1 << 0)
        static let right = Self(rawValue: 1 << 1)
        static let down = Self(rawValue: 1 << 2)
        static let left = Self(rawValue: 1 << 3)
    }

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
    struct Cell {
        var width: Int
        var height: Int
        var line: Int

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
