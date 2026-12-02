import BeamProtocol
import Testing

@testable import BeamTerminal

@MainActor
struct ViewportTests {
    typealias Cell = Viewport.Cell
    typealias Color = TerminalColors.Color

    private let size = WindowSize(columns: 20, rows: 6, width: 200, height: 120)

    private func terminal(after output: String = "") throws -> Terminal {
        let terminal = try Terminal(size: size, scrollbackBytes: 100_000)
        feed(terminal, output)
        return terminal
    }

    private func feed(_ terminal: Terminal, _ text: String) {
        Array(text.utf8).withUnsafeBytes { terminal.write($0) }
    }

    private func viewport(after output: String) throws -> Viewport {
        try #require(try terminal(after: output).readViewport())
    }

    /// The first cell a program wrote after `output`.
    private func firstCell(after output: String) throws -> Cell {
        try #require(try viewport(after: output).rows.first?.cells.first)
    }

    // MARK: Cells

    @Test func itHasACellForEachColumnOfEachRow() throws {
        let viewport = try viewport(after: "")
        #expect(viewport.rows.count == 6)
        #expect(viewport.rows.allSatisfy { $0.cells.count == 20 })
    }

    @Test func plainTextHasNoColoursOrStyleOfItsOwn() throws {
        let row = try #require(try viewport(after: "hi").rows.first)
        #expect(row.cells[0] == Cell(text: "h"))
        #expect(row.cells[1] == Cell(text: "i"))
        #expect(row.cells[2] == Cell(text: ""))
    }

    @Test(arguments: [
        ("1", Cell.Style.bold),
        ("3", .italic),
        ("2", .faint),
        ("7", .inverse),
        ("8", .invisible),
        ("9", .strikethrough),
        ("53", .overline),
        ("1;3;9", Cell.Style([.bold, .italic, .strikethrough])),
    ])
    func aStyleCarriesThrough(sgr: String, style: Cell.Style) throws {
        #expect(try firstCell(after: "\u{1b}[\(sgr)mx").style == style)
    }

    @Test(arguments: [
        ("4", Cell.Underline.single),
        ("4:1", .single),
        ("21", .double),
        ("4:2", .double),
        ("4:3", .curly),
        ("4:4", .dotted),
        ("4:5", .dashed),
    ])
    func eachUnderlineIsToldApart(sgr: String, underline: Cell.Underline) throws {
        #expect(try firstCell(after: "\u{1b}[\(sgr)mx").underline == underline)
    }

    // Editors mark a problem with a coloured curl under it.
    @Test func anUnderlineKeepsItsOwnColour() throws {
        let cell = try firstCell(after: "\u{1b}[4:3;58:2::255:0:0mx")
        #expect(cell.underline == .curly)
        #expect(cell.underlineColor == Color(red: 255, green: 0, blue: 0))
    }

    @Test func anUnderlineColourFromThePaletteComesAsItsValue() throws {
        let terminal = try terminal(after: "\u{1b}[4;58;5;196mx")
        let palette = terminal.palette
        let cell = try #require(terminal.readViewport()?.rows.first?.cells.first)
        #expect(cell.underlineColor == palette[196])
    }

    @Test func anUnderlineWithNoColourOfItsOwnHasNone() throws {
        #expect(try firstCell(after: "\u{1b}[31;4mx").underlineColor == nil)
    }

    @Test func aResetEndsTheStyle() throws {
        let row = try #require(try viewport(after: "\u{1b}[1;4mA\u{1b}[0mB").rows.first)
        #expect(row.cells[0].style == .bold)
        #expect(row.cells[1] == Cell(text: "B"))
    }

    // Palette colours come resolved, so the renderer never needs the palette.
    @Test func aColourFromThePaletteComesAsItsValue() throws {
        let terminal = try terminal(after: "\u{1b}[38;5;196;48;5;21mx")
        let palette = terminal.palette
        let cell = try #require(terminal.readViewport()?.rows.first?.cells.first)
        #expect(cell.foreground == palette[196])
        #expect(cell.background == palette[21])
    }

    @Test func aColourAProgramChangedInThePaletteComesChanged() throws {
        let cell = try firstCell(after: "\u{1b}]4;1;rgb:12/34/56\u{7}\u{1b}[31mx")
        #expect(cell.foreground == Color(red: 0x12, green: 0x34, blue: 0x56))
    }

    @Test func aTrueColourComesAsItWasGiven() throws {
        let cell = try firstCell(after: "\u{1b}[38;2;10;20;30;48;2;200;100;50mx")
        #expect(cell.foreground == Color(red: 10, green: 20, blue: 30))
        #expect(cell.background == Color(red: 200, green: 100, blue: 50))
    }

    // Erasing with a background set leaves cells with no text but its colour,
    // which is how a program paints a bar across the screen.
    @Test func aRowErasedWithABackgroundKeepsTheColour() throws {
        let terminal = try terminal(after: "\u{1b}[48;2;1;2;3m\u{1b}[K")
        let row = try #require(terminal.readViewport()?.rows.first)
        #expect(row.cells.allSatisfy { $0.text.isEmpty && $0.background == Color(red: 1, green: 2, blue: 3) })
    }

    @Test func aWideCharacterTakesItsCellAndASpacer() throws {
        let row = try #require(try viewport(after: "\u{4E2D}a").rows.first)
        #expect(row.cells[0] == Cell(text: "\u{4E2D}", width: .wide))
        #expect(row.cells[1].width == .spacer)
        #expect(row.cells[2] == Cell(text: "a"))
    }

    @Test func aJoinedEmojiIsOneWideCell() throws {
        let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}"
        let row = try #require(try viewport(after: family).rows.first)
        #expect(row.cells[0] == Cell(text: family, width: .wide))
        #expect(row.cells[1].width == .spacer)
    }

    @Test func aCombiningMarkStaysWithItsLetter() throws {
        let row = try #require(try viewport(after: "e\u{301}x").rows.first)
        #expect(row.cells[0].text == "e\u{301}")
        #expect(row.cells[1].text == "x")
    }

    // A wide character that does not fit at the end of a row goes on to the
    // next, leaving a spacer where it would have started.
    @Test func aWideCharacterThatDoesNotFitLeavesASpacer() throws {
        let viewport = try viewport(after: String(repeating: "a", count: 19) + "\u{4E2D}")
        #expect(viewport.rows[0].cells[19].width == .spacer)
        #expect(viewport.rows[1].cells[0] == Cell(text: "\u{4E2D}", width: .wide))
    }

    // MARK: Colours

    @Test func itHasTheColoursTheTerminalWasGiven() throws {
        let terminal = try terminal()
        let foreground = Color(red: 1, green: 2, blue: 3)
        let background = Color(red: 250, green: 251, blue: 252)
        terminal.setColors(foreground: foreground, background: background)
        let viewport = try #require(terminal.readViewport())
        #expect(viewport.foreground == foreground)
        #expect(viewport.background == background)
    }

    @Test func aCursorColourIsTheProgramsToSet() throws {
        #expect(try viewport(after: "").cursorColor == nil)
        #expect(try viewport(after: "\u{1b}]12;rgb:ff/00/80\u{7}").cursorColor == Color(red: 255, green: 0, blue: 128))
    }

    /// Text in each of the 16 colours a program names (SGR 30 to 37 and 90 to
    /// 97), then one of the 256 past them.
    private static let numberedColours =
        (30...37).map { "\u{1b}[\($0)mx" }.joined() + (90...97).map { "\u{1b}[\($0)mx" }.joined()
        + "\u{1b}[38;5;208mx"

    @Test(arguments: [Theme.dark, Theme.light])
    func aTerminalGivenAThemeShowsItsColours(theme: Theme) throws {
        let builtIn = try terminal().palette
        let terminal = try terminal()
        terminal.setTheme(theme)
        feed(terminal, Self.numberedColours)
        let viewport = try #require(terminal.readViewport())
        #expect(viewport.foreground == theme.foreground)
        #expect(viewport.background == theme.background)
        #expect(viewport.cursorColor == theme.cursorColor)
        let cells = viewport.rows[0].cells
        #expect(cells[0..<16].map(\.foreground) == theme.palette)
        #expect(cells[16].foreground == builtIn[208])
    }

    // Ghostty marks every row when its colours change, so text already on the
    // screen takes the new theme's colour at the next read.
    @Test func aNewThemeRecoloursWhatIsOnTheScreen() throws {
        let terminal = try terminal()
        terminal.setTheme(.dark)
        feed(terminal, "\u{1b}[93mx")
        _ = terminal.readViewport()
        terminal.setTheme(.light)
        let row = try #require(terminal.readViewport()?.rows[0])
        #expect(row.isChanged)
        #expect(row.cells[0].foreground == Theme.light.palette[11])
    }

    @Test func coloursAProgramSetOutliveANewTheme() throws {
        let terminal = try terminal()
        let red = Color(red: 255, green: 0, blue: 0)
        feed(terminal, "\u{1b}]11;rgb:ff/00/00\u{7}\u{1b}]4;1;rgb:ff/00/00\u{7}\u{1b}[31mx")
        terminal.setTheme(.light)
        let viewport = try #require(terminal.readViewport())
        #expect(viewport.background == red)
        #expect(viewport.rows[0].cells[0].foreground == red)
        #expect(viewport.foreground == Theme.light.foreground)
    }

    // MARK: Cursor

    @Test func theCursorIsWhereTheTextEnds() throws {
        let cursor = try #require(try viewport(after: "abc\r\nde").cursor)
        #expect(cursor == Viewport.Cursor(shape: .block, column: 2, row: 1, isOnWideTail: false))
    }

    @Test(arguments: [
        ("0", Viewport.Cursor.Shape.block),
        ("1", .block),
        ("2", .block),
        ("3", .underline),
        ("4", .underline),
        ("5", .bar),
        ("6", .bar),
    ])
    func aProgramSetsTheCursorsShape(parameter: String, shape: Viewport.Cursor.Shape) throws {
        #expect(try viewport(after: "\u{1b}[5 q\u{1b}[\(parameter) q").cursor?.shape == shape)
    }

    @Test func aHiddenCursorIsNotThere() throws {
        #expect(try viewport(after: "\u{1b}[?25l").cursor == nil)
        #expect(try viewport(after: "\u{1b}[?25l\u{1b}[?25h").cursor != nil)
    }

    @Test func theCursorKnowsWhenItIsOnTheSecondHalfOfAWideCharacter() throws {
        let cursor = try #require(try viewport(after: "\u{4E2D}\u{1b}[1;2H").cursor)
        #expect(cursor.column == 1)
        #expect(cursor.isOnWideTail)
    }

    // MARK: Selection

    @Test func aSelectionAcrossRowsTakesTheRowsBetweenWhole() throws {
        let terminal = try terminal(after: "one\r\ntwo\r\nthree\r\nfour")
        terminal.select(from: (column: 2, row: 0), to: (column: 3, row: 2))
        let rows = try #require(terminal.readViewport()?.rows)
        #expect(rows[0].selection == 2...19)
        #expect(rows[1].selection == 0...19)
        #expect(rows[2].selection == 0...3)
        #expect(rows[3].selection == nil)
    }

    @Test func aSelectionDraggedBackwardsIsTheSame() throws {
        let terminal = try terminal(after: "one\r\ntwo")
        terminal.select(from: (column: 1, row: 1), to: (column: 2, row: 0))
        let rows = try #require(terminal.readViewport()?.rows)
        #expect(rows[0].selection == 2...19)
        #expect(rows[1].selection == 0...1)
    }

    @Test func aSelectionWithinARowIsJustThoseColumns() throws {
        let terminal = try terminal(after: "hello")
        terminal.select(from: (column: 1, row: 0), to: (column: 3, row: 0))
        #expect(try #require(terminal.readViewport()).rows[0].selection == 1...3)
    }

    @Test func aSelectionMovesWithItsTextAsTheScreenScrolls() throws {
        let terminal = try terminal(after: "a\r\nb\r\nc\r\nd\r\ne\r\nf")
        terminal.select(from: (column: 0, row: 2), to: (column: 0, row: 2))
        feed(terminal, "\r\ng")
        let rows = try #require(terminal.readViewport()?.rows)
        #expect(rows[1].cells[0].text == "c")
        #expect(rows.map(\.selection) == [nil, 0...0, nil, nil, nil, nil])
    }

    @Test func aSelectionOffTheScreenSelectsNothing() throws {
        let terminal = try terminal(after: "hello")
        terminal.select(from: (column: 0, row: 0), to: (column: 40, row: 9))
        #expect(try #require(terminal.readViewport()).rows.allSatisfy { $0.selection == nil })
    }

    // The render state redraws everything when the selection changes; what
    // matters is that the rows it was on are drawn again.
    @Test func clearingTheSelectionChangesTheRowsItWasOn() throws {
        let terminal = try terminal(after: "one\r\ntwo\r\nthree")
        terminal.select(from: (column: 0, row: 1), to: (column: 2, row: 2))
        _ = terminal.readViewport()
        terminal.clearSelection()
        let rows = try #require(terminal.readViewport()?.rows)
        #expect(rows.allSatisfy { $0.selection == nil })
        #expect(rows[1].isChanged && rows[2].isChanged)
    }

    @Test func selectingChangesTheRowsItIsOn() throws {
        let terminal = try terminal(after: "one\r\ntwo\r\nthree")
        _ = terminal.readViewport()
        terminal.select(from: (column: 1, row: 0), to: (column: 1, row: 1))
        let rows = try #require(terminal.readViewport()?.rows)
        #expect(rows[0].isChanged && rows[1].isChanged)
    }

    // MARK: What changed

    @Test func theFirstReadChangesEveryRow() throws {
        #expect(try viewport(after: "x").rows.allSatisfy(\.isChanged))
    }

    @Test func aReadWithNothingWrittenChangesNoRow() throws {
        let terminal = try terminal(after: "x")
        _ = terminal.readViewport()
        #expect(try #require(terminal.readViewport()).rows.allSatisfy { !$0.isChanged })
    }

    // The cursor already on the row: a cursor that leaves a row marks it too,
    // which costs a row and is the render state's to decide.
    @Test func writingToOneRowChangesOnlyThatRow() throws {
        let terminal = try terminal(after: "one\r\ntwo\r\n")
        _ = terminal.readViewport()
        feed(terminal, "three")
        let rows = try #require(terminal.readViewport()?.rows)
        #expect(rows.map(\.isChanged) == [false, false, true, false, false, false])
        #expect(rows[2].cells[0].text == "t")
        #expect(rows[0].cells[0].text == "o")
    }

    @Test func aRowLeftAloneKeepsWhatItHad() throws {
        let terminal = try terminal(after: "\u{1b}[1mone\r\ntwo")
        let first = try #require(terminal.readViewport())
        feed(terminal, "\u{1b}[2;1HTWO")
        let second = try #require(terminal.readViewport())
        #expect(second.rows[0].cells == first.rows[0].cells)
        #expect(second.rows[1].cells[0].text == "T")
    }

    @Test func aResizeChangesEveryRow() throws {
        let terminal = try terminal(after: "x")
        _ = terminal.readViewport()
        terminal.resize(WindowSize(columns: 30, rows: 4, width: 300, height: 80))
        let viewport = try #require(terminal.readViewport())
        #expect(viewport.rows.count == 4)
        #expect(viewport.rows.allSatisfy { $0.isChanged && $0.cells.count == 30 })
    }

    @Test func newColoursChangeEveryRow() throws {
        let terminal = try terminal(after: "x")
        _ = terminal.readViewport()
        terminal.setColors(foreground: Color(red: 1, green: 1, blue: 1), background: Color(red: 9, green: 9, blue: 9))
        #expect(try #require(terminal.readViewport()).rows.allSatisfy(\.isChanged))
    }

    // MARK: Synchronized output

    /// Row 0's text, as a read now shows it.
    private func firstRowText(of terminal: Terminal) throws -> String {
        try #require(terminal.readViewport()?.rows.first).cells.map(\.text).joined()
    }

    // An agent redraws inside mode 2026: it clears, then paints. A read in
    // between would show the screen half drawn.
    @Test func aReadDuringAHoldShowsTheFrameTheHoldBeganOn() throws {
        let terminal = try terminal(after: "one")
        _ = terminal.readViewport()
        feed(terminal, "\u{1b}[?2026h\u{1b}[2J\u{1b}[Htw")
        #expect(try firstRowText(of: terminal) == "one")
        feed(terminal, "o\u{1b}[?2026l")
        #expect(try firstRowText(of: terminal) == "two")
    }

    // A hold that ends and another that begins between two reads: what
    // shows is the frame finished in between, not the next one's start.
    @Test func aReadShowsTheFrameFinishedBetweenTwoHolds() throws {
        let terminal = try terminal(after: "one")
        _ = terminal.readViewport()
        feed(terminal, "\u{1b}[?2026h\u{1b}[2J\u{1b}[Htwo\u{1b}[?2026l\u{1b}[?2026h\u{1b}[2J\u{1b}[Hth")
        #expect(try firstRowText(of: terminal) == "two")
    }

    @Test func aReadDuringAHoldChangesNoRow() throws {
        let terminal = try terminal(after: "one")
        _ = terminal.readViewport()
        feed(terminal, "\u{1b}[?2026h\u{1b}[2J\u{1b}[Htwo")
        #expect(try #require(terminal.readViewport()).rows.allSatisfy { !$0.isChanged })
    }

    // A program that never ends its hold would freeze the screen.
    @Test func aHoldPastItsLimitIsEndedAtTheNextRead() throws {
        let terminal = try terminal(after: "one")
        terminal.renderHoldLimit = .zero
        var answers: [UInt8] = []
        terminal.onAnswer = { answers += $0 }
        _ = terminal.readViewport()
        feed(terminal, "\u{1b}[?2026h\u{1b}[2J\u{1b}[Hhalf")
        #expect(try firstRowText(of: terminal) == "half")
        // Ended, not ignored: the program asking (DECRQM) is told it is off.
        feed(terminal, "\u{1b}[?2026$p")
        #expect(String(decoding: answers, as: UTF8.self) == "\u{1b}[?2026;2$y")
    }
}
