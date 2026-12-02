import BeamProtocol
import Testing

@testable import BeamTerminal

@MainActor
struct TerminalTests {
    private let size = WindowSize(columns: 80, rows: 24, width: 800, height: 480)

    private func terminal(after output: String = "") throws -> Terminal {
        let terminal = try Terminal(size: size, scrollbackBytes: 1_000_000)
        feed(terminal, output)
        return terminal
    }

    private func feed(_ terminal: Terminal, _ text: String) {
        Array(text.utf8).withUnsafeBytes { terminal.write($0) }
    }

    // MARK: Graphemes

    // Ghostty's own terminal clusters graphemes (mode 2027, on by its default
    // `grapheme-width-method`), so a pane's cursor sits two cells after an
    // emoji made of several. A terminal that counted each part would wrap
    // lines elsewhere, and beamd's would replay the cursor into the wrong
    // column.
    @Test func aJoinedEmojiTakesTwoCellsAsItDoesInAPane() throws {
        let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}"
        #expect(try terminal(after: family).cursor.column == 2)
    }

    @Test func aFlagTakesTwoCells() throws {
        #expect(try terminal(after: "\u{1F1F3}\u{1F1FF}").cursor.column == 2)
    }

    // A program's full reset puts every mode back to its default, and a pane's
    // default is clustering on.
    @Test func graphemesStillClusterAfterAFullReset() throws {
        let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}"
        #expect(try terminal(after: "\u{1b}c" + family).cursor.column == 2)
    }

    // A program may still turn clustering off for itself, as it can in a pane.
    @Test func aProgramCanTurnClusteringOff() throws {
        let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}"
        #expect(try terminal(after: "\u{1b}[?2027l" + family).cursor.column == 6)
    }

    // MARK: Answers

    /// What `terminal` writes back to the program that sent `query`.
    private func answer(to query: String, from terminal: Terminal) -> String {
        var answer: [UInt8] = []
        terminal.onAnswer = { answer += $0 }
        feed(terminal, query)
        return String(decoding: answer, as: UTF8.self)
    }

    // A terminal with nobody else to answer for it is asked how big it is,
    // and an agent asks on every resize: in cells, in pixels, and the size of
    // one cell.
    @Test(arguments: [
        ("\u{1b}[18t", "\u{1b}[8;24;80t"),
        ("\u{1b}[14t", "\u{1b}[4;480;800t"),
        ("\u{1b}[16t", "\u{1b}[6;20;10t"),
    ])
    func itSaysHowBigItIs(query: String, expected: String) throws {
        #expect(try answer(to: query, from: terminal()) == expected)
    }

    @Test func theSizeItGivesFollowsAResize() throws {
        let terminal = try terminal()
        terminal.resize(WindowSize(columns: 51, rows: 30, width: 408, height: 510))
        #expect(answer(to: "\u{1b}[18t", from: terminal) == "\u{1b}[8;30;51t")
        #expect(answer(to: "\u{1b}[16t", from: terminal) == "\u{1b}[6;17;8t")
    }

    // A program that asks to be told of every resize (mode 2048) is told the
    // size at once, and again when it changes.
    @Test func aProgramThatAsksIsToldOfEachResize() throws {
        let terminal = try terminal()
        #expect(answer(to: "\u{1b}[?2048h", from: terminal) == "\u{1b}[48;24;80;480;800t")
        var report: [UInt8] = []
        terminal.onAnswer = { report += $0 }
        terminal.resize(WindowSize(columns: 51, rows: 30, width: 408, height: 510))
        #expect(String(decoding: report, as: UTF8.self) == "\u{1b}[48;30;51;510;408t")
    }

    private let foreground = TerminalColors.Color(red: 0xd0, green: 0xd1, blue: 0xd2)
    private let background = TerminalColors.Color(red: 0x1a, green: 0x1b, blue: 0x26)

    // An agent picks light or dark from the background colour (OSC 11), and
    // some ask for the text colour too (OSC 10).
    @Test func aTerminalGivenColoursAnswersWithThem() throws {
        let terminal = try terminal()
        terminal.setColors(foreground: foreground, background: background)
        #expect(answer(to: "\u{1b}]10;?\u{1b}\\", from: terminal) == "\u{1b}]10;rgb:d0d0/d1d1/d2d2\u{1b}\\")
        #expect(answer(to: "\u{1b}]11;?\u{1b}\\", from: terminal) == "\u{1b}]11;rgb:1a1a/1b1b/2626\u{1b}\\")
    }

    // A program's full reset must not leave the next one without an answer.
    @Test func theColoursOutliveAFullReset() throws {
        let terminal = try terminal()
        terminal.setColors(foreground: foreground, background: background)
        #expect(answer(to: "\u{1b}c\u{1b}]11;?\u{1b}\\", from: terminal) == "\u{1b}]11;rgb:1a1a/1b1b/2626\u{1b}\\")
    }

    // Better no answer than a wrong one: a program that hears nothing falls
    // back to its own default, as it does in any terminal without OSC 11.
    @Test func aTerminalGivenNoColoursLeavesTheQuestionUnanswered() throws {
        #expect(try answer(to: "\u{1b}]11;?\u{1b}\\", from: terminal()).isEmpty)
    }

    // MARK: Title and folder

    @Test func aTitleAProgramSetsIsKeptAndEachChangeIsSaid() throws {
        let terminal = try terminal()
        #expect(terminal.title == nil)
        var changes = 0
        terminal.onTitleChange = { changes += 1 }
        feed(terminal, "\u{1b}]2;claude\u{1b}\\")
        #expect(terminal.title == "claude")
        #expect(changes == 1)
        feed(terminal, "\u{1b}]0;zsh\u{07}hello")
        #expect(terminal.title == "zsh")
        #expect(changes == 2)
    }

    // Kept as the shell wrote it: reading it is `FolderReport`'s.
    @Test func whatAShellWritesToSayWhereItIsIsKeptAndEachReportIsSaid() throws {
        let terminal = try terminal()
        #expect(terminal.folderReport.isEmpty)
        var reports = 0
        terminal.onFolderReport = { reports += 1 }
        feed(terminal, "\u{1b}]7;kitty-shell-cwd://studio.local/Users/me/My Code\u{07}")
        #expect(terminal.folderReport == "kitty-shell-cwd://studio.local/Users/me/My Code")
        #expect(reports == 1)
        feed(terminal, "\u{1b}]7;\u{07}")
        #expect(terminal.folderReport.isEmpty)
        #expect(reports == 2)
    }

    // libghostty-vt clears both on a full reset and calls neither callback
    // for it, so a title or a folder would stay announced after it had gone.
    @Test func aFullResetTakesTheTitleAndTheFolderAndSaysSo() throws {
        let terminal = try terminal(after: "\u{1b}]2;claude\u{1b}\\\u{1b}]7;file://studio.local/tmp\u{07}")
        var titles = 0
        var reports = 0
        terminal.onTitleChange = { titles += 1 }
        terminal.onFolderReport = { reports += 1 }
        feed(terminal, "\u{1b}c")
        #expect(terminal.title == nil)
        #expect(terminal.folderReport.isEmpty)
        #expect(titles == 1)
        #expect(reports == 1)
    }

    // MARK: Copy

    // beamd reads the screen behind a full screen program from a copy, and
    // must leave the session's own terminal as the program left it.
    @Test func aCopyHasTheSameScreenAndGoesItsOwnWay() throws {
        let original = try terminal(after: "one\r\ntwo\u{1b}[?1049h\u{1b}[Hfull screen")
        let copy = try #require(original.copy())
        #expect(copy.isOnAlternateScreen)
        #expect(copy.text == original.text)
        #expect(copy.cursor.column == original.cursor.column)
        #expect(copy.cursor.row == original.cursor.row)

        feed(copy, "\u{1b}[?1049l")
        #expect(!copy.isOnAlternateScreen)
        #expect(copy.text.hasPrefix("one\ntwo"))
        #expect(original.isOnAlternateScreen)
        #expect(original.text.hasPrefix("full screen"))
    }

    // A snapshot carries the screens, not how the terminal was set up, and a
    // copy that is written to must go on as the original would.
    @Test func aCopyStillClustersGraphemesAfterAFullReset() throws {
        let copy = try #require(terminal(after: "hello").copy())
        feed(copy, "\u{1b}c\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}")
        #expect(copy.cursor.column == 2)
    }

    @Test func aCopyKeepsTheSequenceAWriteEndedInside() throws {
        let original = try terminal(after: "\u{1b}]2;half a ti")
        let copy = try #require(original.copy())
        #expect(!original.continuation.isEmpty)
        #expect(copy.continuation == original.continuation)
    }

    // MARK: Size

    // A terminal keeps eight bytes a cell, and the size can come from a
    // stranger: past the bound it would cost gigabytes.
    @Test func aSizePastTheBoundIsBounded() throws {
        let huge = WindowSize(columns: 65535, rows: 65535, width: 65535, height: 65535)
        let terminal = try Terminal(size: huge, scrollbackBytes: 0)
        #expect(answer(to: "\u{1b}[18t", from: terminal) == "\u{1b}[8;1000;2000t")
        terminal.resize(size)
        terminal.resize(huge)
        #expect(answer(to: "\u{1b}[18t", from: terminal) == "\u{1b}[8;1000;2000t")
    }

    // libghostty-vt takes the limit unsigned: -1 would be no limit at all.
    @Test func aNegativeScrollbackLimitKeepsNoMoreThanNone() throws {
        let output = Array((0..<5000).map { "line \($0)" }.joined(separator: "\r\n").utf8)
        let rows = try [-1, 0].map { limit in
            let terminal = try Terminal(size: size, scrollbackBytes: limit)
            output.withUnsafeBytes { terminal.write($0) }
            return terminal.scrollbackRows
        }
        #expect(rows[0] == rows[1])
        #expect(rows[0] < 5000 - 24)
    }

    // MARK: Formatting

    // Plain text joins a line that wrapped, so it reads as the program wrote
    // it.
    @Test func plainTextJoinsALineThatWrapped() throws {
        let line = String(repeating: "abcdefghij", count: 10)
        let terminal = try terminal(after: line + "\r\nnext")
        #expect(terminal.text.hasPrefix(line + "\nnext"))
    }

    @Test func aScrollbackBoundKeepsTheScreenAndThatManyRowsAboveIt() throws {
        let terminal = try terminal(after: (0..<40).map { "line \($0)" }.joined(separator: "\r\n"))
        #expect(terminal.scrollbackRows == 16)
        let bounded = String(decoding: terminal.format(.text, scrollback: 2), as: UTF8.self)
        #expect(bounded.hasPrefix("line 14\nline 15\nline 16\n"))
        #expect(bounded.hasSuffix("line 39"))
    }
}
