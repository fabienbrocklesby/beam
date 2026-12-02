import BeamProtocol
import BeamRenderer
import CoreGraphics
import CoreText
import Testing

/// Box lines, blocks, shades and the Powerline arrows the renderer draws
/// itself: whole pixels, so neighbouring cells meet with no gap.
extension TerminalRendererTests {
    /// The edges of a cell a box drawing line reaches.
    private enum Edge {
        case top, right, bottom, left
    }

    /// A cell's size and the light line's thickness in whole pixels.
    private struct Pixels {
        var width: Int
        var height: Int
        var line: Int

        init(_ bitmap: Bitmap) {
            width = Int((bitmap.metrics.width * bitmap.scale).rounded())
            height = Int((bitmap.metrics.height * bitmap.scale).rounded())
            line = Int((bitmap.metrics.lineThickness * bitmap.scale).rounded())
        }
    }

    /// Nearer the foreground than the background: ink, even where an edge's
    /// antialiasing has softened it.
    private func isInk(_ color: Color?) -> Bool {
        guard let color else { return false }
        func distance(to other: Color) -> Int {
            abs(Int(color.red) - Int(other.red)) + abs(Int(color.green) - Int(other.green))
                + abs(Int(color.blue) - Int(other.blue))
        }
        return distance(to: Self.foreground) < distance(to: Self.background)
    }

    /// The pixel rows of a row of cells, counted from its top, that are ink
    /// at pixel column `x`.
    private func inkRows(_ bitmap: Bitmap, row: Int, x: Int) -> [Int] {
        let height = Pixels(bitmap).height
        return (0..<height).filter { isInk(bitmap.pixel(x: x, y: row * height + $0)) }
    }

    /// The pixel columns of a column of cells, counted from its left, that
    /// are ink at pixel row `y`.
    private func inkColumns(_ bitmap: Bitmap, column: Int, y: Int) -> [Int] {
        let width = Pixels(bitmap).width
        return (0..<width).filter { isInk(bitmap.pixel(x: column * width + $0, y: y)) }
    }

    /// How many of a cell's pixels are not exactly the foreground where
    /// `isFilled` says, given a pixel's position from the cell's top left,
    /// and the background elsewhere.
    private func misses(
        _ bitmap: Bitmap, column: Int, row: Int = 0, isFilled: (_ x: Int, _ y: Int) -> Bool
    ) -> Int {
        let size = Pixels(bitmap)
        var misses = 0
        for y in 0..<size.height {
            for x in 0..<size.width {
                let color = bitmap.pixel(x: column * size.width + x, y: row * size.height + y)
                if !isClose(color, isFilled(x, y) ? Self.foreground : Self.background) {
                    misses += 1
                }
            }
        }
        return misses
    }

    // MARK: Lines

    @Test(arguments: [1.0, 2.0, 3.0])
    func aRunOfLightLinesMeetsWithNoGap(scale: CGFloat) throws {
        let bitmap = try drawn(viewport("\(Self.noCursor)\u{2500}\u{2500}\u{2500}\u{2500}", columns: 4), scale: scale)
        let size = Pixels(bitmap)
        let band = inkRows(bitmap, row: 0, x: size.width / 2)
        let top = try #require(band.first)
        #expect(band == Array(top..<top + size.line))
        #expect(abs(2 * top + size.line - size.height) <= 1)
        let uneven = (0..<4 * size.width).filter { x in
            (0..<size.height).contains { y in
                !isClose(bitmap.pixel(x: x, y: y), band.contains(y) ? Self.foreground : Self.background)
            }
        }
        #expect(uneven.isEmpty)
    }

    @Test(arguments: [1.0, 2.0, 3.0])
    func aColumnOfLightLinesMeetsWithNoGap(scale: CGFloat) throws {
        let bitmap = try drawn(viewport("\(Self.noCursor)\u{2502}\r\n\u{2502}\r\n\u{2502}"), scale: scale)
        let size = Pixels(bitmap)
        let band = inkColumns(bitmap, column: 0, y: size.height / 2)
        let left = try #require(band.first)
        #expect(band == Array(left..<left + size.line))
        #expect(abs(2 * left + size.line - size.width) <= 1)
        let uneven = (0..<3 * size.height).filter { y in
            (0..<size.width).contains { x in
                !isClose(bitmap.pixel(x: x, y: y), band.contains(x) ? Self.foreground : Self.background)
            }
        }
        #expect(uneven.isEmpty)
    }

    /// Every cell of a box reaches exactly the edges its lines go to, at the
    /// same pixels as the straight lines beside it, and no other edge.
    @Test(arguments: [1.0, 2.0, 3.0])
    func aBoxsCornersAndJoinsMeetItsLines(scale: CGFloat) throws {
        let lines = [
            "\u{256D}\u{2500}\u{2500}\u{252C}\u{2500}\u{2500}\u{256E}",
            "\u{2502}  \u{2502}  \u{2502}",
            "\u{251C}\u{2500}\u{2500}\u{253C}\u{2500}\u{2500}\u{2524}",
            "\u{2570}\u{2500}\u{2500}\u{2534}\u{2500}\u{2500}\u{256F}",
        ]
        let edges: [Character: Set<Edge>] = [
            "\u{256D}": [.right, .bottom], "\u{256E}": [.left, .bottom], "\u{2570}": [.top, .right],
            "\u{256F}": [.top, .left], "\u{2500}": [.left, .right], "\u{2502}": [.top, .bottom],
            "\u{252C}": [.left, .right, .bottom], "\u{2534}": [.left, .right, .top],
            "\u{251C}": [.top, .bottom, .right], "\u{2524}": [.top, .bottom, .left],
            "\u{253C}": [.top, .right, .bottom, .left], " ": [],
        ]
        let bitmap = try drawn(
            viewport(Self.noCursor + lines.joined(separator: "\r\n"), columns: 7, rows: 4), scale: scale)
        let size = Pixels(bitmap)
        let across = inkRows(bitmap, row: 0, x: size.width + size.width / 2)
        let down = inkColumns(bitmap, column: 0, y: size.height + size.height / 2)
        #expect(across.count == size.line)
        #expect(down.count == size.line)
        var misses: [String] = []
        for (row, line) in lines.enumerated() {
            for (column, character) in line.enumerated() {
                let reaches = try #require(edges[character])
                let found: [(Edge, [Int], [Int])] = [
                    (.left, inkRows(bitmap, row: row, x: column * size.width), across),
                    (.right, inkRows(bitmap, row: row, x: (column + 1) * size.width - 1), across),
                    (.top, inkColumns(bitmap, column: column, y: row * size.height), down),
                    (.bottom, inkColumns(bitmap, column: column, y: (row + 1) * size.height - 1), down),
                ]
                for (edge, ink, line) in found where ink != (reaches.contains(edge) ? line : []) {
                    misses.append("\(character) \(edge) at \(column),\(row)")
                }
            }
        }
        #expect(misses.isEmpty)
    }

    /// Menlo's heavy, double and mixed lines join as they are, so they stay
    /// the font's glyphs.
    @Test func heavyAndDoubleLinesAreTheFonts() throws {
        let text = "\u{2501}\u{2503}\u{2550}\u{2551}\u{250F}\u{2554}\u{250D}"
        let bitmap = try drawn(viewport(Self.noCursor + text, columns: 7, rows: 1))
        let expected = try Bitmap(columns: 7, rows: 1, metrics: bitmap.metrics, scale: bitmap.scale)
        expected.fill(Self.background)
        var characters = Array(text.utf16)
        var glyphs = [CGGlyph](repeating: 0, count: characters.count)
        try #require(CTFontGetGlyphsForCharacters(font, &characters, &glyphs, characters.count))
        let positions = glyphs.indices.map {
            CGPoint(x: CGFloat($0) * bitmap.metrics.width, y: bitmap.metrics.baseline)
        }
        expected.context.setShouldSmoothFonts(false)
        expected.context.setFillColor(
            CGColor(
                srgbRed: CGFloat(Self.foreground.red) / 255, green: CGFloat(Self.foreground.green) / 255,
                blue: CGFloat(Self.foreground.blue) / 255, alpha: 1))
        CTFontDrawGlyphs(font, glyphs, positions, glyphs.count, expected.context)
        let differing = zip(bitmap.pixels, expected.pixels).filter { $0 != $1 }
        #expect(differing.isEmpty)
    }

    // MARK: Blocks

    @Test(arguments: [1.0, 2.0, 3.0])
    func aRunOfFullBlocksFillsItsCellsWithNoGap(scale: CGFloat) throws {
        let block = "\u{2588}\u{2588}\u{2588}"
        let bitmap = try drawn(viewport("\(Self.noCursor)\(block)\r\n\(block)", rows: 2), scale: scale)
        let unfilled = (0..<2).flatMap { row in
            (0..<3).filter { misses(bitmap, column: $0, row: row) { _, _ in true } > 0 }
        }
        #expect(unfilled.isEmpty)
    }

    /// Each block element fills its part of the cell from one edge, rounded
    /// to whole pixels, exactly.
    @Test(arguments: [1.0, 2.0, 3.0])
    func blockElementsFillTheirPartOfTheCell(scale: CGFloat) throws {
        let blocks: [(Character, Edge, CGFloat)] = [
            ("\u{2580}", .top, 1 / 2), ("\u{2581}", .bottom, 1 / 8), ("\u{2582}", .bottom, 2 / 8),
            ("\u{2583}", .bottom, 3 / 8), ("\u{2584}", .bottom, 4 / 8), ("\u{2585}", .bottom, 5 / 8),
            ("\u{2586}", .bottom, 6 / 8), ("\u{2587}", .bottom, 7 / 8), ("\u{2589}", .left, 7 / 8),
            ("\u{258A}", .left, 6 / 8), ("\u{258B}", .left, 5 / 8), ("\u{258C}", .left, 4 / 8),
            ("\u{258D}", .left, 3 / 8), ("\u{258E}", .left, 2 / 8), ("\u{258F}", .left, 1 / 8),
            ("\u{2590}", .right, 1 / 2), ("\u{2594}", .top, 1 / 8), ("\u{2595}", .right, 1 / 8),
        ]
        let bitmap = try drawn(
            viewport(Self.noCursor + String(blocks.map(\.0)), columns: blocks.count, rows: 1), scale: scale)
        let size = Pixels(bitmap)
        let wrong = blocks.enumerated().filter { column, block in
            let (_, edge, fraction) = block
            let across = Int((CGFloat(size.width) * fraction).rounded())
            let down = Int((CGFloat(size.height) * fraction).rounded())
            return misses(bitmap, column: column) { x, y in
                switch edge {
                case .top: y < down
                case .bottom: y >= size.height - down
                case .left: x < across
                case .right: x >= size.width - across
                }
            } > 0
        }
        #expect(wrong.map(\.element.0).isEmpty)
    }

    @Test(arguments: [1.0, 2.0, 3.0])
    func quadrantsFillTheirQuartersOfTheCell(scale: CGFloat) throws {
        // Top left, top right, bottom left, bottom right.
        let quadrants: [(Character, [Bool])] = [
            ("\u{2596}", [false, false, true, false]), ("\u{2597}", [false, false, false, true]),
            ("\u{2598}", [true, false, false, false]), ("\u{2599}", [true, false, true, true]),
            ("\u{259A}", [true, false, false, true]), ("\u{259B}", [true, true, true, false]),
            ("\u{259C}", [true, true, false, true]), ("\u{259D}", [false, true, false, false]),
            ("\u{259E}", [false, true, true, false]), ("\u{259F}", [false, true, true, true]),
        ]
        let bitmap = try drawn(
            viewport(Self.noCursor + String(quadrants.map(\.0)), columns: quadrants.count, rows: 1), scale: scale)
        let size = Pixels(bitmap)
        let halfAcross = Int((CGFloat(size.width) / 2).rounded())
        let halfDown = Int((CGFloat(size.height) / 2).rounded())
        let wrong = quadrants.enumerated().filter { column, quadrant in
            misses(bitmap, column: column) { x, y in
                let left = x < halfAcross
                let right = x >= size.width - halfAcross
                let top = y < halfDown
                let bottom = y >= size.height - halfDown
                return quadrant.1[0] && left && top || quadrant.1[1] && right && top
                    || quadrant.1[2] && left && bottom || quadrant.1[3] && right && bottom
            } > 0
        }
        #expect(wrong.map(\.element.0).isEmpty)
    }

    /// Light, medium and dark shades are the text's colour at a quarter,
    /// half and three quarters over the background, the same in every pixel.
    @Test(arguments: [1.0, 2.0, 3.0])
    func shadesFillTheirCellsEvenly(scale: CGFloat) throws {
        let shades = "\u{2591}\u{2592}\u{2593}"
        let bitmap = try drawn(viewport("\(Self.noCursor)\(shades)\r\n\(shades)", rows: 2), scale: scale)
        let size = Pixels(bitmap)
        for (column, opacity) in [64.0, 128.0, 192.0].map({ $0 / 255 }).enumerated() {
            func mixed(_ text: UInt8, _ background: UInt8) -> UInt8 {
                UInt8((Double(background) + (Double(text) - Double(background)) * opacity).rounded())
            }
            let shade = Color(
                red: mixed(Self.foreground.red, Self.background.red),
                green: mixed(Self.foreground.green, Self.background.green),
                blue: mixed(Self.foreground.blue, Self.background.blue))
            let uneven = (0..<2 * size.height).filter { y in
                (0..<size.width).contains { x in
                    !isClose(bitmap.pixel(x: column * size.width + x, y: y), shade)
                }
            }
            #expect(uneven.isEmpty, "shade \(column)")
        }
    }

    // MARK: Powerline

    /// Where a Powerline arrow's slanted edge crosses pixel row `y` of a
    /// cell, in pixels from its left: at the left edge at the top and bottom,
    /// at the right in the middle.
    private func slant(_ size: Pixels, y: Int) -> CGFloat {
        let half = CGFloat(size.height) / 2
        return CGFloat(size.width) * (1 - abs(CGFloat(y) + 0.5 - half) / half)
    }

    @Test(arguments: [1.0, 2.0, 3.0])
    func solidPowerlineArrowsFillTheirCellsTriangle(scale: CGFloat) throws {
        let viewport = try viewport("\(Self.noCursor)\u{E0B0} \u{E0B2}")
        #expect(viewport.rows[0].cells[0].width == .narrow)
        let bitmap = try drawn(viewport, scale: scale)
        let size = Pixels(bitmap)
        var wrong: [String] = []
        for y in 0..<size.height {
            let span = slant(size, y: y)
            let right = inkColumns(bitmap, column: 0, y: y)
            let left = inkColumns(bitmap, column: 2, y: y)
            if abs(CGFloat(right.count) - span) > 1 || right != Array(0..<right.count) {
                wrong.append("right-pointing, row \(y): \(right)")
            }
            if abs(CGFloat(left.count) - span) > 1 || left != Array(size.width - left.count..<size.width) {
                wrong.append("left-pointing, row \(y): \(left)")
            }
        }
        #expect(wrong.isEmpty)
    }

    @Test(arguments: [1.0, 2.0, 3.0])
    func thinPowerlineArrowsFollowTheTrianglesEdge(scale: CGFloat) throws {
        let bitmap = try drawn(viewport("\(Self.noCursor)\u{E0B1} \u{E0B3}"), scale: scale)
        let size = Pixels(bitmap)
        let reach = CGFloat(size.line) * 1.5 + 1.5
        var wrong: [String] = []
        for y in 0..<size.height {
            let span = slant(size, y: y)
            for (column, line) in [(0, span), (2, CGFloat(size.width) - span)] {
                let touched = (0..<size.width).filter { x in
                    !isClose(bitmap.pixel(x: column * size.width + x, y: y), Self.background, within: 8)
                }
                let near = touched.allSatisfy { abs(CGFloat($0) + 0.5 - line) <= reach }
                if touched.isEmpty || !near {
                    wrong.append("column \(column), row \(y): \(touched), line at \(line)")
                }
            }
        }
        #expect(wrong.isEmpty)
    }
}
