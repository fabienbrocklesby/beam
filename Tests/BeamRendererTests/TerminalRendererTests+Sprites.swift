import BeamProtocol
import BeamRenderer
import CoreGraphics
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

    /// The pixels a straight line covers across its width, from its first: a
    /// light line's thickness, a heavy line's twice that, a double line's two
    /// light lines a light line apart.
    private func profile(of line: String, thickness: Int) -> [Int] {
        switch line {
        case "\u{2501}", "\u{2503}": Array(0..<2 * thickness)
        case "\u{2550}", "\u{2551}": Array(0..<thickness) + Array(2 * thickness..<3 * thickness)
        default: Array(0..<thickness)
        }
    }

    @Test(arguments: [1.0, 2.0, 3.0], ["\u{2500}", "\u{2501}", "\u{2550}"])
    func aRunOfLinesMeetsWithNoGap(scale: CGFloat, line: String) throws {
        let bitmap = try drawn(viewport(Self.noCursor + String(repeating: line, count: 4), columns: 4), scale: scale)
        let size = Pixels(bitmap)
        let band = inkRows(bitmap, row: 0, x: size.width / 2)
        let top = try #require(band.first)
        let bottom = try #require(band.last)
        #expect(band.map { $0 - top } == profile(of: line, thickness: size.line))
        #expect(abs(top + bottom + 1 - size.height) <= 1)
        let uneven = (0..<4 * size.width).filter { x in
            (0..<size.height).contains { y in
                !isClose(bitmap.pixel(x: x, y: y), band.contains(y) ? Self.foreground : Self.background)
            }
        }
        #expect(uneven.isEmpty)
    }

    @Test(arguments: [1.0, 2.0, 3.0], ["\u{2502}", "\u{2503}", "\u{2551}"])
    func aColumnOfLinesMeetsWithNoGap(scale: CGFloat, line: String) throws {
        let bitmap = try drawn(viewport("\(Self.noCursor)\(line)\r\n\(line)\r\n\(line)"), scale: scale)
        let size = Pixels(bitmap)
        let band = inkColumns(bitmap, column: 0, y: size.height / 2)
        let left = try #require(band.first)
        let right = try #require(band.last)
        #expect(band.map { $0 - left } == profile(of: line, thickness: size.line))
        #expect(abs(left + right + 1 - size.width) <= 1)
        let uneven = (0..<3 * size.height).filter { y in
            (0..<size.width).contains { x in
                !isClose(bitmap.pixel(x: x, y: y), band.contains(x) ? Self.foreground : Self.background)
            }
        }
        #expect(uneven.isEmpty)
    }

    /// Boxes as programs draw them, and the style of line each character
    /// takes to its top, right, bottom and left edges: "." none, "l" light,
    /// "h" heavy, "d" double.
    private static let boxes: [(lines: [String], edges: [Character: String])] = [
        (
            [
                "\u{256D}\u{2500}\u{2500}\u{252C}\u{2500}\u{2500}\u{256E}", "\u{2502}  \u{2502}  \u{2502}",
                "\u{251C}\u{2500}\u{2500}\u{253C}\u{2500}\u{2500}\u{2524}",
                "\u{2570}\u{2500}\u{2500}\u{2534}\u{2500}\u{2500}\u{256F}",
            ],
            [
                "\u{256D}": ".ll.", "\u{256E}": "..ll", "\u{2570}": "ll..", "\u{256F}": "l..l", "\u{2500}": ".l.l",
                "\u{2502}": "l.l.", "\u{252C}": ".lll", "\u{2534}": "ll.l", "\u{251C}": "lll.", "\u{2524}": "l.ll",
                "\u{253C}": "llll", " ": "....",
            ]
        ),
        // A table with a heavy head, the default of Python's Rich.
        (
            [
                "\u{250F}\u{2501}\u{2501}\u{2533}\u{2501}\u{2501}\u{2513}", "\u{2503}  \u{2503}  \u{2503}",
                "\u{2521}\u{2501}\u{2501}\u{2547}\u{2501}\u{2501}\u{2529}", "\u{2502}  \u{2502}  \u{2502}",
                "\u{2514}\u{2500}\u{2500}\u{2534}\u{2500}\u{2500}\u{2518}",
            ],
            [
                "\u{250F}": ".hh.", "\u{2501}": ".h.h", "\u{2533}": ".hhh", "\u{2513}": "..hh", "\u{2503}": "h.h.",
                "\u{2521}": "hhl.", "\u{2547}": "hhlh", "\u{2529}": "h.lh", "\u{2502}": "l.l.", "\u{2514}": "ll..",
                "\u{2500}": ".l.l", "\u{2534}": "ll.l", "\u{2518}": "l..l", " ": "....",
            ]
        ),
        (
            [
                "\u{2554}\u{2550}\u{2550}\u{2566}\u{2550}\u{2550}\u{2557}", "\u{2551}  \u{2551}  \u{2551}",
                "\u{255F}\u{2500}\u{2500}\u{256B}\u{2500}\u{2500}\u{2562}", "\u{2551}  \u{2551}  \u{2551}",
                "\u{255A}\u{2550}\u{2550}\u{2569}\u{2550}\u{2550}\u{255D}",
            ],
            [
                "\u{2554}": ".dd.", "\u{2550}": ".d.d", "\u{2566}": ".ddd", "\u{2557}": "..dd", "\u{2551}": "d.d.",
                "\u{255F}": "dld.", "\u{2500}": ".l.l", "\u{256B}": "dldl", "\u{2562}": "d.dl", "\u{255A}": "dd..",
                "\u{2569}": "dd.d", "\u{255D}": "d..d", " ": "....",
            ]
        ),
    ]

    /// Every cell of a box reaches exactly the edges its lines go to, at the
    /// same pixels as a straight line of the same style, and no other edge.
    /// Each box is also written as a PNG to read by eye.
    @Test(arguments: [1.0, 2.0, 3.0], 0..<3)
    func aBoxsCornersAndJoinsMeetItsLines(scale: CGFloat, box index: Int) throws {
        let straight = try drawn(
            viewport("\(Self.noCursor)\u{2500}\u{2501}\u{2550}\r\n\u{2502}\u{2503}\u{2551}", columns: 3, rows: 2),
            scale: scale)
        let size = Pixels(straight)
        var across: [Character: [Int]] = [".": []]
        var down: [Character: [Int]] = [".": []]
        for (column, style) in Array("lhd").enumerated() {
            across[style] = inkRows(straight, row: 0, x: column * size.width + size.width / 2)
            down[style] = inkColumns(straight, column: column, y: size.height + size.height / 2)
        }
        let box = Self.boxes[index]
        let bitmap = try drawn(
            viewport(Self.noCursor + box.lines.joined(separator: "\r\n"), columns: 7, rows: box.lines.count),
            scale: scale)
        try bitmap.writePNG(named: "box-\(index)-\(Int(scale))x")
        var misses: [String] = []
        for (row, line) in box.lines.enumerated() {
            for (column, character) in line.enumerated() {
                let styles = Array(try #require(box.edges[character]))
                let found: [(String, [Int], [Int]?)] = [
                    ("top", inkColumns(bitmap, column: column, y: row * size.height), down[styles[0]]),
                    ("right", inkRows(bitmap, row: row, x: (column + 1) * size.width - 1), across[styles[1]]),
                    ("bottom", inkColumns(bitmap, column: column, y: (row + 1) * size.height - 1), down[styles[2]]),
                    ("left", inkRows(bitmap, row: row, x: column * size.width), across[styles[3]]),
                ]
                for (edge, ink, expected) in found where ink != expected {
                    misses.append("\(character) \(edge) at \(column),\(row): \(ink)")
                }
            }
        }
        #expect(misses.isEmpty)
    }

    /// Where ink runs along a cell's first inked pixel row, or down its first
    /// inked pixel column.
    private func dashes(_ bitmap: Bitmap, column: Int, row: Int, isVertical: Bool) -> Int {
        let size = Pixels(bitmap)
        let along = isVertical ? size.height : size.width
        let lines = (0..<(isVertical ? size.width : size.height)).filter { line in
            (0..<along).contains { isInk(pixel(bitmap, column: column, row: row, along: $0, line: line, isVertical)) }
        }
        guard let line = lines.first else { return 0 }
        let ink = (0..<along).map { isInk(pixel(bitmap, column: column, row: row, along: $0, line: line, isVertical)) }
        return zip([false] + ink, ink).filter { !$0 && $1 }.count
    }

    private func pixel(
        _ bitmap: Bitmap, column: Int, row: Int, along: Int, line: Int, _ isVertical: Bool
    ) -> Color? {
        let size = Pixels(bitmap)
        return bitmap.pixel(
            x: column * size.width + (isVertical ? line : along), y: row * size.height + (isVertical ? along : line))
    }

    /// Dashed lines have their number of dashes and repeat exactly from cell
    /// to cell, so a run keeps one rhythm.
    @Test(arguments: [1.0, 2.0, 3.0], [false, true])
    func dashedLinesRepeatFromCellToCell(scale: CGFloat, isVertical: Bool) throws {
        let lines =
            isVertical
            ? [("\u{2506}", 3), ("\u{2507}", 3), ("\u{250A}", 4), ("\u{250B}", 4), ("\u{254E}", 2), ("\u{254F}", 2)]
            : [("\u{2504}", 3), ("\u{2505}", 3), ("\u{2508}", 4), ("\u{2509}", 4), ("\u{254C}", 2), ("\u{254D}", 2)]
        // Across: a row of three of each. Down: a column of three of each.
        let output =
            isVertical
            ? Array(repeating: lines.map(\.0).joined(), count: 3).joined(separator: "\r\n")
            : lines.map { String(repeating: $0.0, count: 3) }.joined(separator: "\r\n")
        let bitmap = try drawn(
            viewport(Self.noCursor + output, columns: isVertical ? 6 : 3, rows: isVertical ? 3 : 6), scale: scale)
        let size = Pixels(bitmap)
        var wrong: [String] = []
        for (index, (line, count)) in lines.enumerated() {
            let first = isVertical ? (column: index, row: 0) : (column: 0, row: index)
            if dashes(bitmap, column: first.column, row: first.row, isVertical: isVertical) != count {
                wrong.append("\(line) has not \(count) dashes")
            }
            for step in 1..<3 {
                let next = isVertical ? (column: index, row: step) : (column: step, row: index)
                let differs = (0..<size.height).contains { y in
                    (0..<size.width).contains { x in
                        bitmap.pixel(x: first.column * size.width + x, y: first.row * size.height + y)
                            != bitmap.pixel(x: next.column * size.width + x, y: next.row * size.height + y)
                    }
                }
                if differs {
                    wrong.append("\(line) differs in its cell \(step)")
                }
            }
        }
        #expect(wrong.isEmpty)
    }

    /// Diagonals run corner to corner, so a run of them meets.
    @Test(arguments: [1.0, 2.0, 3.0])
    func diagonalsRunCornerToCorner(scale: CGFloat) throws {
        let bitmap = try drawn(viewport("\(Self.noCursor)\u{2572} \u{2571} \u{2573}"), scale: scale)
        let size = Pixels(bitmap)
        let corners = [(0, 0), (size.width - 1, 0), (0, size.height - 1), (size.width - 1, size.height - 1)]
        // Top left, top right, bottom left, bottom right.
        for (column, touches) in [
            (0, [true, false, false, true]), (2, [false, true, true, false]), (4, [true, true, true, true]),
        ] {
            let found = corners.map { x, y in
                !isClose(bitmap.pixel(x: column * size.width + x, y: y), Self.background, within: 8)
            }
            #expect(found == touches, "column \(column)")
        }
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
