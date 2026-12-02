import BeamProtocol
import BeamRenderer
import BeamTerminal
import CoreGraphics
import CoreText
import Testing

/// Draws viewports a real terminal read from bytes, and probes the pixels at
/// cells: never whole images, which a system update's antialiasing changes.
@MainActor
struct TerminalRendererTests {
    typealias Color = TerminalColors.Color

    static let foreground = Color(red: 220, green: 220, blue: 220)
    static let background = Color(red: 16, green: 32, blue: 48)
    private static let red = Color(red: 255, green: 0, blue: 0)
    private static let green = Color(red: 10, green: 200, blue: 10)
    private static let marker = Color(red: 255, green: 0, blue: 255)

    /// Sets the cursor's colour (OSC 12) to `red`.
    private static let redCursor = "\u{1b}]12;rgb:ff/00/00\u{07}"
    /// Hides the cursor (DECTCEM), which would sit in the cell after the text.
    static let noCursor = "\u{1b}[?25l"
    /// A full block, which covers its cell's middle wherever the font puts
    /// its edges.
    private static let block = "\u{2588}"

    let font = CTFontCreateWithName("Menlo" as CFString, 13, nil)

    private func terminal(_ output: String, columns: Int = 8, rows: Int = 3) throws -> Terminal {
        let terminal = try Terminal(
            size: WindowSize(
                columns: UInt16(columns), rows: UInt16(rows), width: UInt16(columns * 10), height: UInt16(rows * 20)),
            scrollbackBytes: 10_000)
        terminal.setColors(foreground: Self.foreground, background: Self.background)
        feed(terminal, output)
        return terminal
    }

    private func feed(_ terminal: Terminal, _ text: String) {
        Array(text.utf8).withUnsafeBytes { terminal.write($0) }
    }

    func viewport(_ output: String, columns: Int = 8, rows: Int = 3) throws -> Viewport {
        try #require(try terminal(output, columns: columns, rows: rows).readViewport())
    }

    private func bitmap(for viewport: Viewport, metrics: CellMetrics, scale: CGFloat) throws -> Bitmap {
        try Bitmap(
            columns: viewport.rows.first?.cells.count ?? 0, rows: viewport.rows.count, metrics: metrics, scale: scale)
    }

    /// A fresh bitmap with every row of `viewport` drawn into it.
    func drawn(_ viewport: Viewport, scale: CGFloat = 2, by renderer: TerminalRenderer? = nil) throws -> Bitmap {
        let renderer = renderer ?? TerminalRenderer(font: font, scale: scale)
        let bitmap = try bitmap(for: viewport, metrics: renderer.metrics, scale: scale)
        renderer.draw(viewport, in: bitmap.context)
        return bitmap
    }

    func isClose(_ color: Color?, _ other: Color, within tolerance: Int = 2) -> Bool {
        Bitmap.isClose(color, other, within: tolerance)
    }

    // MARK: Backgrounds

    @Test(arguments: [1.0, 2.0, 3.0])
    func aCellsBackgroundFillsItToItsEdges(scale: CGFloat) throws {
        let bitmap = try drawn(viewport("\(Self.noCursor)\u{1b}[48;2;200;10;10m  \u{1b}[0m"), scale: scale)
        let color = Color(red: 200, green: 10, blue: 10)
        let width = Int((bitmap.metrics.width * scale).rounded())
        let height = Int((bitmap.metrics.height * scale).rounded())
        #expect(isClose(bitmap.pixel(x: 0, y: 0), color))
        #expect(isClose(bitmap.pixel(x: 2 * width - 1, y: height - 1), color))
        #expect(isClose(bitmap.pixel(x: 2 * width, y: 0), Self.background))
        #expect(isClose(bitmap.pixel(x: 0, y: height), Self.background))
    }

    /// A view whose height is not whole pixels puts the grid between them,
    /// and every edge between cells would blend into a seam.
    @Test(arguments: [1.0, 2.0, 3.0])
    func aGridBetweenPixelsIsDrawnOnWholePixels(scale: CGFloat) throws {
        let viewport = try viewport(
            "\(Self.noCursor)\u{1b}[48;2;255;0;0m \u{1b}[0m\r\n\u{1b}[48;2;10;200;10m \u{1b}[0m", columns: 2, rows: 2)
        let renderer = TerminalRenderer(font: font, scale: scale)
        let bitmap = try Bitmap(columns: 3, rows: 3, metrics: renderer.metrics, scale: scale)
        bitmap.fill(Self.marker)
        bitmap.context.translateBy(x: 0.5 / scale, y: 0.5 / scale)
        renderer.draw(viewport, in: bitmap.context)
        let x = Int(renderer.metrics.width * scale / 2)
        let down = (0..<bitmap.context.height).map { bitmap.pixel(x: x, y: $0) }
        let y = bitmap.context.height - Int(renderer.metrics.height * scale * 1.5)
        let across = (0..<bitmap.context.width).map { bitmap.pixel(x: $0, y: y) }
        for color in down + across {
            #expect(
                [Self.red, Self.green, Self.background, Self.marker].contains { isClose(color, $0) },
                "\(String(describing: color))")
        }
    }

    @Test func inverseSwapsACellsColours() throws {
        let bitmap = try drawn(
            viewport("\u{1b}[7m \u{1b}[38;2;255;0;0;48;2;10;200;10m \u{1b}[0m\u{1b}[7m\(Self.block)"))
        #expect(isClose(bitmap.color(column: 0, row: 0), Self.foreground))
        #expect(isClose(bitmap.color(column: 1, row: 0), Self.red))
        #expect(isClose(bitmap.color(column: 2, row: 0), Self.background))
    }

    // MARK: Text

    @Test(arguments: [1.0, 2.0, 3.0])
    func aGlyphsInkStaysInItsCell(scale: CGFloat) throws {
        let bitmap = try drawn(viewport("\(Self.noCursor) x"), scale: scale)
        #expect(bitmap.ink(column: 1, row: 0, against: Self.background) > 0)
        #expect(bitmap.ink(column: 0, row: 0, against: Self.background) == 0)
        #expect(bitmap.ink(column: 2, row: 0, against: Self.background) == 0)
    }

    @Test func textIsDrawnInItsOwnColour() throws {
        let bitmap = try drawn(viewport("\(Self.block)\u{1b}[38;2;10;200;10m\(Self.block)"))
        #expect(isClose(bitmap.color(column: 0, row: 0), Self.foreground))
        #expect(isClose(bitmap.color(column: 1, row: 0), Self.green))
    }

    @Test(arguments: [1.0, 2.0, 3.0])
    func aWideGlyphInksBothItsCellsAndNoMore(scale: CGFloat) throws {
        let viewport = try viewport("\(Self.noCursor)\u{6F22}")
        #expect(viewport.rows[0].cells[0].width == .wide)
        let bitmap = try drawn(viewport, scale: scale)
        #expect(bitmap.ink(column: 0, row: 0, against: Self.background) > 0)
        #expect(bitmap.ink(column: 1, row: 0, against: Self.background) > 0)
        #expect(bitmap.ink(column: 2, row: 0, against: Self.background) == 0)
    }

    // A glyph from another font, far wider than its one cell.
    @Test func aGlyphWiderThanItsCellIsKeptInIt() throws {
        let viewport = try viewport("\(Self.noCursor) \u{FDFD}")
        #expect(viewport.rows[0].cells[1].width == .narrow)
        let bitmap = try drawn(viewport)
        #expect(bitmap.ink(column: 1, row: 0, against: Self.background) > 0)
        #expect(bitmap.ink(column: 0, row: 0, against: Self.background) == 0)
        #expect(bitmap.ink(column: 2, row: 0, against: Self.background) == 0)
    }

    @Test func aClusterIsDrawnInItsOneCell() throws {
        let viewport = try viewport("\(Self.noCursor) e\u{301}")
        #expect(viewport.rows[0].cells[1].text == "e\u{301}")
        let bitmap = try drawn(viewport)
        #expect(bitmap.ink(column: 1, row: 0, against: Self.background) > 0)
        #expect(bitmap.ink(column: 2, row: 0, against: Self.background) == 0)
    }

    @Test func boldTextIsHeavier() throws {
        let regular = try drawn(viewport("x")).ink(column: 0, row: 0, against: Self.background)
        let bold = try drawn(viewport("\u{1b}[1mx")).ink(column: 0, row: 0, against: Self.background)
        #expect(bold > regular)
    }

    @Test func italicTextIsDrawnWithAnotherFace() throws {
        let upright = try drawn(viewport("l"))
        let italic = try drawn(viewport("\u{1b}[3ml"))
        #expect(italic.ink(column: 0, row: 0, against: Self.background) > 0)
        #expect(upright.pixels != italic.pixels)
    }

    @Test func faintTextIsHalfwayToItsBackground() throws {
        let bitmap = try drawn(viewport("\u{1b}[2m\(Self.block)"))
        let halfway = Color(red: 118, green: 126, blue: 134)
        #expect(isClose(bitmap.color(column: 0, row: 0), halfway, within: 3))
    }

    // As xterm and Ghostty do: neither the text nor its lines.
    @Test func invisibleTextLeavesNoInk() throws {
        let bitmap = try drawn(viewport("\u{1b}[8;4;9;53mx"))
        #expect(bitmap.ink(column: 0, row: 0, against: Self.background) == 0)
    }

    // MARK: Lines

    @Test(arguments: [1.0, 2.0, 3.0])
    func anUnderlineRunsUnderTheCell(scale: CGFloat) throws {
        let bitmap = try drawn(viewport("\(Self.noCursor)\u{1b}[4m  "), scale: scale)
        let metrics = bitmap.metrics
        let middle = metrics.height - metrics.underline - metrics.lineThickness / 2
        #expect(isClose(bitmap.color(column: 0, row: 0, at: CGPoint(x: 0, y: middle)), Self.foreground))
        #expect(
            isClose(bitmap.color(column: 1, row: 0, at: CGPoint(x: metrics.width - 0.01, y: middle)), Self.foreground))
        #expect(isClose(bitmap.color(column: 2, row: 0, at: CGPoint(x: 0, y: middle)), Self.background))
    }

    @Test(arguments: ["4", "21", "4:3", "4:4", "4:5"])
    func everyUnderlineKindInksOnlyBelowTheBaseline(sgr: String) throws {
        let bitmap = try drawn(viewport("\u{1b}[\(sgr)m   "))
        let baseline = bitmap.metrics.height - bitmap.metrics.baseline
        #expect(bitmap.ink(column: 1, row: 0, from: baseline, against: Self.background) > 0)
        #expect(bitmap.ink(column: 0, row: 0, columns: 3, to: baseline, against: Self.background) == 0)
    }

    @Test func aDoubleUnderlineIsTwoLines() throws {
        let bitmap = try drawn(viewport("\u{1b}[21m "))
        let metrics = bitmap.metrics
        var lines = 0
        var wasInked = false
        for pixel in Int((metrics.height - metrics.baseline) * 2)..<Int(metrics.height * 2) {
            let isInked = !isClose(bitmap.pixel(x: 1, y: pixel), Self.background, within: 8)
            if isInked && !wasInked { lines += 1 }
            wasInked = isInked
        }
        #expect(lines == 2)
    }

    // Dots that restart at each cell's edge would bunch up there.
    @Test(arguments: [1.0, 2.0, 3.0])
    func aDottedUnderlineKeepsOneRhythmAcrossCells(scale: CGFloat) throws {
        let bitmap = try drawn(viewport("\(Self.noCursor)\u{1b}[4:4m      "), scale: scale)
        let metrics = bitmap.metrics
        let y = Int(((metrics.height - metrics.underline - metrics.lineThickness / 2) * scale).rounded(.down))
        let thickness = Int((metrics.lineThickness * scale).rounded())
        var starts: [Int] = []
        var wasInked = false
        for x in 0..<Int((6 * metrics.width * scale).rounded()) {
            let isInked = !isClose(bitmap.pixel(x: x, y: y), Self.background, within: 8)
            if isInked && !wasInked { starts.append(x) }
            wasInked = isInked
        }
        #expect(starts.count > 6)
        #expect(zip(starts, starts.dropFirst()).allSatisfy { $1 - $0 == 2 * thickness })
    }

    @Test func anUnderlineKeepsItsOwnColour() throws {
        let bitmap = try drawn(viewport("\u{1b}[4;58:2::255:0:0m "))
        let metrics = bitmap.metrics
        let middle = metrics.height - metrics.underline - metrics.lineThickness / 2
        #expect(isClose(bitmap.color(column: 0, row: 0, at: CGPoint(x: 1, y: middle)), Self.red))
    }

    @Test func aStrikeCrossesTheCellAboveTheBaseline() throws {
        let bitmap = try drawn(viewport("\u{1b}[9m "))
        let metrics = bitmap.metrics
        let middle = metrics.height - metrics.strikethrough - metrics.lineThickness / 2
        #expect(isClose(bitmap.color(column: 0, row: 0, at: CGPoint(x: 1, y: middle)), Self.foreground))
        #expect(bitmap.ink(column: 0, row: 0, from: metrics.height - metrics.baseline, against: Self.background) == 0)
    }

    @Test func anOverlineRunsAlongTheTop() throws {
        let bitmap = try drawn(viewport("\u{1b}[53m "))
        let thickness = bitmap.metrics.lineThickness
        #expect(isClose(bitmap.color(column: 0, row: 0, at: CGPoint(x: 1, y: thickness / 2)), Self.foreground))
        #expect(isClose(bitmap.color(column: 0, row: 0), Self.background))
    }

    // MARK: Cursor

    @Test func theCursorIsTheForegroundUnlessAProgramSetItsColour() throws {
        #expect(isClose(try drawn(viewport("ab")).color(column: 2, row: 0), Self.foreground))
        #expect(isClose(try drawn(viewport("\(Self.redCursor)ab")).color(column: 2, row: 0), Self.red))
    }

    @Test func aBlockCursorDrawsItsCharacterInTheCellsBackgroundUnlessGivenACursorText() throws {
        let viewport = try viewport("\(Self.redCursor)\(Self.block)\u{1b}[1G")
        #expect(viewport.cursor?.column == 0)
        #expect(isClose(try drawn(viewport).color(column: 0, row: 0), Self.background))

        let renderer = TerminalRenderer(font: font, scale: 2)
        renderer.cursorText = Self.green
        #expect(isClose(try drawn(viewport, by: renderer).color(column: 0, row: 0), Self.green))
    }

    @Test func aHollowCursorIsAnOutline() throws {
        var viewport = try viewport("\(Self.redCursor)ab")
        viewport.cursor?.shape = .hollowBlock
        let bitmap = try drawn(viewport)
        let metrics = bitmap.metrics
        let edge = metrics.lineThickness / 2
        #expect(isClose(bitmap.color(column: 2, row: 0, at: CGPoint(x: edge, y: metrics.height / 2)), Self.red))
        #expect(isClose(bitmap.color(column: 2, row: 0, at: CGPoint(x: metrics.width / 2, y: edge)), Self.red))
        #expect(isClose(bitmap.color(column: 2, row: 0), Self.background))
    }

    @Test func aBarCursorIsAtTheCellsLeftEdge() throws {
        var viewport = try viewport("\(Self.redCursor)ab")
        viewport.cursor?.shape = .bar
        let bitmap = try drawn(viewport)
        let metrics = bitmap.metrics
        let edge = metrics.lineThickness / 2
        #expect(isClose(bitmap.color(column: 2, row: 0, at: CGPoint(x: edge, y: metrics.height / 2)), Self.red))
        #expect(isClose(bitmap.color(column: 2, row: 0), Self.background))
        #expect(isClose(bitmap.color(column: 1, row: 0, at: CGPoint(x: metrics.width - edge, y: 1)), Self.background))
    }

    @Test func anUnderlineCursorIsWhereAnUnderlineGoes() throws {
        var viewport = try viewport("\(Self.redCursor)ab")
        viewport.cursor?.shape = .underline
        let bitmap = try drawn(viewport)
        let metrics = bitmap.metrics
        let middle = metrics.height - metrics.underline - metrics.lineThickness / 2
        #expect(isClose(bitmap.color(column: 2, row: 0, at: CGPoint(x: metrics.width / 2, y: middle)), Self.red))
        #expect(isClose(bitmap.color(column: 2, row: 0), Self.background))
    }

    @Test func aCursorOnAWideCharactersTailCoversBothItsCells() throws {
        let viewport = try viewport("\(Self.redCursor)\u{6F22}\u{1b}[2G")
        #expect(viewport.cursor?.isOnWideTail == true)
        let bitmap = try drawn(viewport)
        let corner = CGPoint(x: 0.5, y: 0.5)
        #expect(isClose(bitmap.color(column: 0, row: 0, at: corner), Self.red))
        #expect(isClose(bitmap.color(column: 1, row: 0, at: corner), Self.red))
        #expect(isClose(bitmap.color(column: 2, row: 0, at: corner), Self.background))
    }

    // MARK: Selection

    @Test func aSelectionIsTheViewportsColoursSwappedUnlessGivenItsOwn() throws {
        let terminal = try terminal("\(Self.block)")
        terminal.select(from: (column: 0, row: 0), to: (column: 2, row: 0))
        let viewport = try #require(terminal.readViewport())
        let swapped = try drawn(viewport)
        #expect(isClose(swapped.color(column: 0, row: 0), Self.background))
        #expect(isClose(swapped.color(column: 2, row: 0), Self.foreground))
        #expect(isClose(swapped.color(column: 3, row: 0), Self.background))

        let renderer = TerminalRenderer(font: font, scale: 2)
        renderer.selectionForeground = Self.red
        renderer.selectionBackground = Self.green
        let own = try drawn(viewport, by: renderer)
        #expect(isClose(own.color(column: 0, row: 0), Self.red))
        #expect(isClose(own.color(column: 2, row: 0), Self.green))
    }

    // MARK: Changed rows

    private func blank(rows: Int = 4, changed: Set<Int> = [], cursor: Viewport.Cursor? = nil) -> Viewport {
        Viewport(
            foreground: Self.foreground, background: Self.background, cursorColor: nil,
            rows: (0..<rows).map { row in
                Viewport.Row(
                    cells: Array(repeating: Viewport.Cell(text: ""), count: 3), selection: nil,
                    isChanged: changed.contains(row))
            }, cursor: cursor)
    }

    private func cursor(row: Int, shape: Viewport.Cursor.Shape = .block) -> Viewport.Cursor {
        Viewport.Cursor(shape: shape, column: 1, row: row, isOnWideTail: false)
    }

    /// A renderer that has drawn `viewport` once.
    private func renderer(after viewport: Viewport) throws -> TerminalRenderer {
        let renderer = TerminalRenderer(font: font, scale: 1)
        _ = try drawn(viewport, scale: 1, by: renderer)
        return renderer
    }

    @Test func aRendererThatHasNotDrawnDrawsEveryRow() {
        #expect(TerminalRenderer(font: font, scale: 1).changedRows(in: blank()) == [0, 1, 2, 3])
    }

    @Test func theRowsThatChangedAreDrawn() throws {
        #expect(try renderer(after: blank()).changedRows(in: blank(changed: [1, 3])) == [1, 3])
        #expect(try renderer(after: blank()).changedRows(in: blank()).isEmpty)
    }

    @Test func aCursorThatMovedDrawsTheRowsItLeftAndReached() throws {
        let renderer = try renderer(after: blank(cursor: cursor(row: 0)))
        #expect(renderer.changedRows(in: blank(cursor: cursor(row: 2))) == [0, 2])
        #expect(renderer.changedRows(in: blank(cursor: cursor(row: 0))).isEmpty)
    }

    @Test func aCursorThatHidOrChangedShapeDrawsItsRow() throws {
        let renderer = try renderer(after: blank(cursor: cursor(row: 1)))
        #expect(renderer.changedRows(in: blank()) == [1])
        #expect(renderer.changedRows(in: blank(cursor: cursor(row: 1, shape: .bar))) == [1])
    }

    // Ghostty marks no row when only these change (OSC 10, 11 and 12).
    @Test func newDefaultColoursDrawEveryRowAndANewCursorColourItsRow() throws {
        let terminal = try terminal("\u{1b}[2;3H", rows: 4)
        let renderer = TerminalRenderer(font: font, scale: 1)
        _ = try drawn(try #require(terminal.readViewport()), scale: 1, by: renderer)
        feed(terminal, "\u{1b}]12;rgb:ff/00/00\u{07}")
        let cursorColour = try #require(terminal.readViewport())
        #expect(renderer.changedRows(in: cursorColour) == [1])
        _ = try drawn(cursorColour, scale: 1, by: renderer)
        feed(terminal, "\u{1b}]11;rgb:ff/ff/ff\u{07}")
        let background = try #require(terminal.readViewport())
        #expect(renderer.changedRows(in: background) == [0, 1, 2, 3])
        _ = try drawn(background, scale: 1, by: renderer)
        terminal.setColors(foreground: Self.red, background: Self.background)
        #expect(renderer.changedRows(in: try #require(terminal.readViewport())) == [0, 1, 2, 3])
    }

    @Test func newSelectionOrCursorTextColoursDrawEveryRow() throws {
        let renderer = try renderer(after: blank())
        renderer.selectionBackground = Self.green
        #expect(renderer.changedRows(in: blank()) == [0, 1, 2, 3])
        _ = try drawn(blank(), scale: 1, by: renderer)
        renderer.selectionForeground = Self.red
        #expect(renderer.changedRows(in: blank()) == [0, 1, 2, 3])
        _ = try drawn(blank(), scale: 1, by: renderer)
        renderer.cursorText = Self.red
        #expect(renderer.changedRows(in: blank()) == [0, 1, 2, 3])
    }

    // MARK: Themes

    @Test func aRendererGivenAThemeTakesItsSelectionAndCursorText() {
        let renderer = TerminalRenderer(font: font, scale: 1)
        renderer.setTheme(.light)
        #expect(renderer.selectionForeground == Theme.light.selectionForeground)
        #expect(renderer.selectionBackground == Theme.light.selectionBackground)
        #expect(renderer.cursorText == Theme.light.cursorText)
    }

    @Test func aNewThemeDrawsEveryRow() throws {
        let terminal = try terminal("\u{1b}[31mred", rows: 4)
        terminal.setTheme(.dark)
        let renderer = TerminalRenderer(font: font, scale: 1)
        renderer.setTheme(.dark)
        _ = try drawn(try #require(terminal.readViewport()), scale: 1, by: renderer)
        terminal.setTheme(.light)
        renderer.setTheme(.light)
        #expect(renderer.changedRows(in: try #require(terminal.readViewport())) == [0, 1, 2, 3])
    }

    @Test func aViewportOfAnotherHeightDrawsEveryRow() throws {
        #expect(try renderer(after: blank()).changedRows(in: blank(rows: 2)) == [0, 1])
    }

    @Test func aDrawOfOnlyTheChangedRowsLeavesTheOthersAlone() throws {
        let terminal = try terminal("\u{1b}[?25lone\r\ntwo\r\nthree\r\nfour", rows: 5)
        let renderer = TerminalRenderer(font: font, scale: 2)
        let bitmap = try drawn(try #require(terminal.readViewport()), by: renderer)
        bitmap.fill(Self.marker)
        feed(terminal, "\u{1b}[3;1H\u{1b}[48;2;10;200;10m  ")
        let viewport = try #require(terminal.readViewport())
        let changed = renderer.changedRows(in: viewport)
        #expect(changed.contains(2))
        #expect(!changed.contains(4))
        renderer.draw(viewport, in: bitmap.context, onlyChangedRows: true)
        for row in 0..<5 {
            #expect(isClose(bitmap.color(column: 7, row: row), Self.marker) == !changed.contains(row))
        }
        #expect(isClose(bitmap.color(column: 0, row: 2), Self.green))
    }

    // MARK: Images to read

    /// Draws a screen of most of what a terminal shows, dark and light, as
    /// PNGs in the temporary directory's BeamRendererTests folder.
    @Test(arguments: [("dark", Theme.dark), ("light", Theme.light)])
    func aSampleScreenIsDrawn(name: String, theme: Theme) throws {
        let terminal = try Terminal(
            size: WindowSize(columns: 40, rows: 12, width: 400, height: 240), scrollbackBytes: 10_000)
        terminal.setTheme(theme)
        let lines = [
            "\u{1b}[1;32mme@host\u{1b}[0m:\u{1b}[1;34m~/beam\u{1b}[0m$ ls -la",
            "\u{1b}[31mred \u{1b}[32mgreen \u{1b}[33myellow \u{1b}[34mblue \u{1b}[35mmagenta \u{1b}[36mcyan\u{1b}[0m",
            "\u{1b}[91mred \u{1b}[92mgreen \u{1b}[93myellow \u{1b}[94mblue \u{1b}[95mmagenta \u{1b}[96mcyan\u{1b}[0m",
            "\u{1b}[1mbold\u{1b}[0m \u{1b}[3mitalic\u{1b}[0m \u{1b}[2mfaint\u{1b}[0m \u{1b}[7minverse\u{1b}[0m "
                + "\u{1b}[9mstrike\u{1b}[0m \u{1b}[53mover\u{1b}[0m",
            "\u{1b}[4msingle\u{1b}[0m \u{1b}[21mdouble\u{1b}[0m \u{1b}[4:3;58:2::255:0:0mcurly\u{1b}[0m "
                + "\u{1b}[4:4mdotted\u{1b}[0m \u{1b}[4:5mdashed\u{1b}[0m",
            "wide \u{6F22}\u{5B57} emoji \u{1F642} \u{1F469}\u{200D}\u{1F4BB} \u{1F1F3}\u{1F1FF} e\u{301} \u{FDFD}",
            "\u{256D}\u{2500}\u{2500}\u{252C}\u{2500}\u{2500}\u{256E} \u{2588}\u{2593}\u{2592}\u{2591} "
                + "\u{2580}\u{2584}\u{258C}\u{2590} \u{259A}\u{259E}\u{2599}\u{259F} \u{2190}\u{2192} \u{2713}\u{2717}",
            "\u{2570}\u{2500}\u{2500}\u{2534}\u{2500}\u{2500}\u{256F} \u{2501}\u{2503}\u{2550}\u{2551} "
                + "\u{1b}[48;2;63;99;139m background run \u{1b}[0m",
            "\u{1b}[37;44m main \u{1b}[34;49m\u{E0B0}\u{1b}[0m \u{E0B1} \u{E0B3} "
                + "\u{1b}[34m\u{E0B2}\u{1b}[37;44m 12:00 \u{1b}[0m",
            "\u{1b}[38;5;208m256 orange\u{1b}[0m \u{1b}[38;2;120;200;255mtruecolor\u{1b}[0m",
            "$ selected words here",
        ]
        feed(terminal, lines.joined(separator: "\r\n") + "\r\n$ ")
        terminal.select(from: (column: 2, row: 10), to: (column: 15, row: 10))
        let viewport = try #require(terminal.readViewport())
        let renderer = TerminalRenderer(font: font, scale: 2)
        renderer.setTheme(theme)
        let bitmap = try drawn(viewport, by: renderer)
        try bitmap.writePNG(named: "sample-\(name)")
        for row in 0..<12 {
            #expect(bitmap.ink(column: 0, row: row, columns: 40, against: theme.background) > 0)
        }
    }
}
