import BeamCore
import Testing

@testable import BeamDaemon

@MainActor
struct VirtualTerminalTests {
    private let size = WindowSize(columns: 80, rows: 24, width: 800, height: 480)

    /// A pane fed the replay, as beam-attach feeds Ghostty's terminal.
    private func reattached(after output: String) throws -> VirtualTerminal {
        let session = try VirtualTerminal(size: size)
        Array(output.utf8).withUnsafeBytes { session.write($0) }
        let pane = try VirtualTerminal(size: size)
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

    private func session(after output: String) throws -> VirtualTerminal {
        let session = try VirtualTerminal(size: size)
        Array(output.utf8).withUnsafeBytes { session.write($0) }
        return session
    }

    // Ghostty's own terminal clusters graphemes (mode 2027, on by its default
    // `grapheme-width-method`), so a pane's cursor sits two cells after an
    // emoji made of several. A session that counted each part would wrap
    // lines elsewhere and replay the cursor into the wrong column.
    @Test func aJoinedEmojiTakesTwoCellsAsItDoesInAPane() throws {
        let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}"
        #expect(try session(after: family).cursor.column == 2)
    }

    @Test func aFlagTakesTwoCells() throws {
        #expect(try session(after: "\u{1F1F3}\u{1F1FF}").cursor.column == 2)
    }

    // A program's full reset puts every mode back to its default, and a pane's
    // default is clustering on.
    @Test func graphemesStillClusterAfterAFullReset() throws {
        let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}"
        #expect(try session(after: "\u{1b}c" + family).cursor.column == 2)
    }

    // A program may still turn clustering off for itself, as it can in a pane.
    @Test func aProgramCanTurnClusteringOff() throws {
        let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}"
        #expect(try session(after: "\u{1b}[?2027l" + family).cursor.column == 6)
    }
}
