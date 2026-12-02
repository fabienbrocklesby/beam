import BeamCore
import BeamProtocol
import BeamTerminal
import Testing

@testable import BeamDaemon

@MainActor
struct TerminalReplayTests {
    private let size = WindowSize(columns: 80, rows: 24, width: 800, height: 480)

    /// A pane fed the replay, as beam-attach feeds Ghostty's terminal.
    private func reattached(after output: String) throws -> Terminal {
        let session = try Terminal(session: size)
        Array(output.utf8).withUnsafeBytes { session.write($0) }
        let pane = try Terminal(session: size)
        session.replay().withUnsafeBytes { pane.write($0) }
        return pane
    }

    // Ghostty asks before closing a pane whose cursor is not at a prompt, so
    // an idle shell that lost its prompt marks would ask as if busy.
    @Test func anIdleShellIsStillAtItsPromptAfterTheReplay() throws {
        let pane = try reattached(after: "\u{1b}]133;A\u{07}~ % \u{1b}]133;B\u{07}")
        #expect(pane.isCursorAtPrompt)
    }

    @Test func aRunningCommandIsNotAtAPromptAfterTheReplay() throws {
        let pane = try reattached(after: "\u{1b}]133;A\u{07}~ % \u{1b}]133;B\u{07}sleep 9\r\n\u{1b}]133;C\u{07}")
        #expect(!pane.isCursorAtPrompt)
    }

    @Test func outputWithoutMarksIsNotAPrompt() throws {
        let pane = try reattached(after: "hello\r\n")
        #expect(!pane.isCursorAtPrompt)
    }

    private func session(after output: String) throws -> Terminal {
        let session = try Terminal(session: size)
        Array(output.utf8).withUnsafeBytes { session.write($0) }
        return session
    }

    /// Sixty styled commands and their output, so most of it is scrollback,
    /// ending on a command that has been typed and entered.
    private let shellHistory =
        (0..<60).map { "\u{1b}[1;34m~/Code\u{1b}[0m \u{1b}[32m>\u{1b}[0m echo line \($0)\r\nline \($0)\r\n" }.joined()
        + "\u{1b}[1;34m~/Code\u{1b}[0m \u{1b}[32m>\u{1b}[0m vim\r\n"

    /// What a full screen program draws once it has the alternate screen.
    private let fullScreen =
        "\u{1b}[2J\u{1b}[H\u{1b}[?2004h\u{1b}[3;5H\u{1b}[1mFULL SCREEN\u{1b}[0m\u{1b}[10;1Hbody one\r\nbody two"
        + "\u{1b}[23;1H> typing here"

    private func feed(_ terminal: Terminal, _ bytes: [UInt8]) {
        bytes.withUnsafeBytes { terminal.write($0) }
    }

    private func feed(_ terminal: Terminal, _ text: String) {
        feed(terminal, Array(text.utf8))
    }

    /// A pane fed `session`'s replay, as beam-attach feeds Ghostty's terminal.
    private func pane(attachedTo session: Terminal) throws -> Terminal {
        let pane = try Terminal(session: size)
        feed(pane, session.replay())
        return pane
    }

    private func expectSameScreen(_ pane: Terminal, _ session: Terminal) {
        #expect(pane.isOnAlternateScreen == session.isOnAlternateScreen)
        #expect(pane.text == session.text)
        #expect(pane.scrollbackRows == session.scrollbackRows)
        #expect(pane.cursor.column == session.cursor.column)
        #expect(pane.cursor.row == session.cursor.row)
    }

    @Test func aShellsRowsScrollbackAndCursorComeBack() throws {
        let session = try session(after: shellHistory)
        #expect(session.scrollbackRows > 0)
        expectSameScreen(try pane(attachedTo: session), session)
    }

    // A full screen program draws on the alternate screen while the shell's
    // rows wait behind it on the primary. A pane given only the screen in
    // front comes back to an empty one when the program quits. Each of the
    // three modes that reach the alternate screen leaves it its own way.
    @Test(arguments: [47, 1047, 1049])
    func aFullScreenProgramKeepsTheShellBehindIt(mode: Int) throws {
        let session = try session(after: shellHistory + "\u{1b}[?\(mode)h" + fullScreen)
        let pane = try pane(attachedTo: session)
        #expect(pane.isOnAlternateScreen)
        expectSameScreen(pane, session)

        feed(session, "\u{1b}[?\(mode)l")
        feed(pane, "\u{1b}[?\(mode)l")
        #expect(!pane.isOnAlternateScreen)
        #expect(session.text.contains("line 0\n"))
        #expect(session.scrollbackRows > 0)
        expectSameScreen(pane, session)
    }

    // The program is still drawing on the session's terminal: reading the
    // screen behind it must not move the session off the one in front.
    @Test func takingTheReplayLeavesTheSessionAsItWas() throws {
        let session = try session(after: shellHistory + "\u{1b}[?1049h" + fullScreen)
        let text = session.text
        let cursor = session.cursor
        _ = session.replay()
        #expect(session.isOnAlternateScreen)
        #expect(session.text == text)
        #expect(session.cursor.column == cursor.column)
        #expect(session.cursor.row == cursor.row)
    }

    // A read can end inside an escape sequence or a character. The replay
    // ends with that unfinished part, and the screen behind must still be
    // found: the copy it is read from is left inside the same sequence.
    @Test(arguments: [
        (Array("\u{1b}]2;half a ti".utf8), Array("tle\u{07}".utf8)),
        (Array("\u{1b}[3".utf8), Array("1mred".utf8)),
        ([0xF0, 0x9F] as [UInt8], [0x98, 0x80] as [UInt8]),
    ])
    func aReadThatEndsMidSequenceStillCarriesBothScreens(head: [UInt8], tail: [UInt8]) throws {
        let session = try session(after: shellHistory + "\u{1b}[?1049h" + fullScreen)
        feed(session, head)
        let pane = try pane(attachedTo: session)
        feed(session, tail)
        feed(pane, tail)
        expectSameScreen(pane, session)

        feed(session, "\u{1b}[?1049l")
        feed(pane, "\u{1b}[?1049l")
        #expect(session.text.contains("line 0\n"))
        expectSameScreen(pane, session)
    }

    // Margins and origin mode belong to the terminal, not to a screen, and
    // the formatter writes a screen's rows expecting none: under the
    // program's margins a line feed at the bottom one scrolls the rows above
    // it away. So they must be set once, after both screens' rows.
    @Test func aProgramsMarginsDisturbNeitherScreen() throws {
        let rows = (1...24).map { "\u{1b}[\($0);1Hrow \($0)" }.joined()
        let session = try session(
            after: shellHistory + "\u{1b}[?1049h\u{1b}[2J" + rows + "\u{1b}[5;20r\u{1b}[?6h\u{1b}[3;4H")
        let pane = try pane(attachedTo: session)
        #expect(session.text.contains("row 24"))
        expectSameScreen(pane, session)

        feed(session, "\u{1b}[?1049l")
        feed(pane, "\u{1b}[?1049l")
        #expect(session.text.contains("line 0\n"))
        expectSameScreen(pane, session)
    }

    /// Longer than three rows of the pane.
    private let wrapped = String(repeating: "a long line, ", count: 20) + "wrapped"

    // A screen's rows can each be written with a new line after it, which is
    // how the screen looks but not what it holds: a line that wrapped comes
    // back as separate lines, and stays broken where it was when the pane, or
    // a viewer told of a resize, changes width.
    @Test func aLineThatWrappedReflowsAsOneAfterTheReplay() throws {
        let session = try session(after: shellHistory + wrapped + "\r\n")
        let pane = try pane(attachedTo: session)
        #expect(session.text.contains(wrapped))
        expectSameScreen(pane, session)

        let wider = WindowSize(columns: 120, rows: 24, width: 1200, height: 480)
        session.resize(wider)
        pane.resize(wider)
        expectSameScreen(pane, session)
    }

    // The shell's rows are written under the defaults, so a program in front
    // that turned wrapping off does not stop a line behind it wrapping again.
    @Test func aLineThatWrappedBehindAProgramIsStillOne() throws {
        let session = try session(after: shellHistory + wrapped + "\r\n\u{1b}[?1049h" + fullScreen + "\u{1b}[?7l")
        let pane = try pane(attachedTo: session)
        expectSameScreen(pane, session)

        feed(session, "\u{1b}[?1049l")
        feed(pane, "\u{1b}[?1049l")
        #expect(session.text.contains(wrapped))
        expectSameScreen(pane, session)
    }

    // The screen in front is written under its own modes. With wrapping off a
    // line written whole would pile up in the last column, so its rows go
    // out one by one: no longer one line, but all there.
    @Test func rowsThatWrappedSurviveWrappingTurnedOff() throws {
        let session = try session(after: wrapped + "\r\n\u{1b}[?7l")
        let pane = try pane(attachedTo: session)
        #expect(pane.text.filter { !$0.isNewline } == session.text.filter { !$0.isNewline })
        #expect(pane.cursor.column == session.cursor.column)
        #expect(pane.cursor.row == session.cursor.row)
    }

    /// A viewer fed `session`'s replay with at most `scrollback` rows above
    /// the screen.
    private func viewer(of session: Terminal, scrollback: Int) throws -> Terminal {
        let viewer = try Terminal(session: size)
        feed(viewer, session.replay(scrollback: scrollback))
        return viewer
    }

    /// The viewer shows the end of what the session holds, and its cursor.
    private func expectSameScreenWithLessAboveIt(_ viewer: Terminal, _ session: Terminal) {
        #expect(viewer.isOnAlternateScreen == session.isOnAlternateScreen)
        #expect(session.text.hasSuffix(viewer.text))
        #expect(viewer.cursor.column == session.cursor.column)
        #expect(viewer.cursor.row == session.cursor.row)
    }

    // A session keeps megabytes of scrollback, and a phone on a mobile
    // connection attaches again every time it wakes: it asks for the screen
    // and the little above it that it will show.
    @Test func aBoundedReplayCarriesTheScreenAndThatMuchScrollback() throws {
        let session = try session(after: shellHistory)
        #expect(session.scrollbackRows > 10)
        let viewer = try viewer(of: session, scrollback: 10)
        #expect(viewer.scrollbackRows == 10)
        expectSameScreenWithLessAboveIt(viewer, session)
        #expect(session.replay(scrollback: 10).count < session.replay().count)
    }

    @Test func aBoundOfNoRowsCarriesTheScreenAlone() throws {
        let session = try session(after: shellHistory)
        let viewer = try viewer(of: session, scrollback: 0)
        #expect(viewer.scrollbackRows == 0)
        #expect(!viewer.text.isEmpty)
        expectSameScreenWithLessAboveIt(viewer, session)
    }

    @Test func aBoundPastTheScrollbackCarriesAllOfIt() throws {
        let session = try session(after: shellHistory)
        #expect(session.replay(scrollback: session.scrollbackRows) == session.replay())
        #expect(session.replay(scrollback: 1_000_000) == session.replay())
        #expect(session.replay(scrollback: nil) == session.replay())
    }

    // The scrollback is the shell's, on the screen behind the program.
    @Test func theBoundCutsTheScrollbackBehindAFullScreenProgram() throws {
        let session = try session(after: shellHistory + "\u{1b}[?1049h" + fullScreen)
        let viewer = try viewer(of: session, scrollback: 5)
        #expect(viewer.text == session.text)
        expectSameScreenWithLessAboveIt(viewer, session)

        feed(session, "\u{1b}[?1049l")
        feed(viewer, "\u{1b}[?1049l")
        #expect(viewer.scrollbackRows == 5)
        expectSameScreenWithLessAboveIt(viewer, session)
    }

    // The bound counts rows, and may fall inside a line that wrapped over
    // several: what is left of it is still one line.
    @Test func aLineTheBoundCutsThroughKeepsItsEnd() throws {
        let session = try session(after: String(repeating: "abcdefghij", count: 399))
        #expect(session.scrollbackRows == 26)
        let viewer = try viewer(of: session, scrollback: 3)
        #expect(viewer.scrollbackRows == 3)
        #expect(viewer.text.count == 26 * 80 + 70)
        #expect(!viewer.text.contains("\n"))
        expectSameScreenWithLessAboveIt(viewer, session)
    }

    private let foreground = ReplaySequence.Color(red: 0xd0, green: 0xd1, blue: 0xd2)
    private let background = ReplaySequence.Color(red: 0x1a, green: 0x1b, blue: 0x26)

    // They are for answering with, not for showing: a pane keeps its theme.
    @Test func theColoursAreNoPartOfTheReplay() throws {
        let plain = try session(after: shellHistory)
        let coloured = try session(after: shellHistory)
        coloured.setColors(foreground: foreground, background: background)
        #expect(coloured.replay() == plain.replay())
    }
}
