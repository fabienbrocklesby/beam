import BeamCore
import BeamProtocol
import BeamTerminal
import os

/// A session's screen given back to a pane that attaches later, or to a
/// viewer.
extension Terminal {
    /// Ghostty's default `scrollback-limit`, so a reattached pane keeps as
    /// much history as one that never detached.
    static let sessionScrollbackBytes = 10_000_000

    /// A session's terminal, keeping as much history as a pane does.
    convenience init(session size: WindowSize) throws {
        try self.init(size: size, scrollbackBytes: Self.sessionScrollbackBytes)
    }

    /// Everything a fresh terminal needs to show what this one shows, and to
    /// carry on from where its input stopped (see `docs/sessions.md`), with
    /// at most `scrollback` rows from above the screen: all of them when nil.
    func replay(scrollback: Int? = nil) -> [UInt8] {
        ReplaySequence.reset + screenBehind(scrollback: scrollback)
            + format(.terminal, scrollback: scrollback)
            + ReplaySequence.palette(palette, defaults: defaultPalette)
            + ReplaySequence.title(title ?? "") + ReplaySequence.inputStart(atPrompt: isCursorAtPrompt) + continuation
    }

    /// While a full screen program has the alternate screen: the primary
    /// screen behind it, then the step onto the alternate one. Nothing
    /// otherwise.
    ///
    /// The formatter writes only the screen in front, so the one behind is
    /// read from a copy of the terminal taken off the alternate screen. It is
    /// written without the terminal's modes and margins, which are the
    /// program's: its rows are the shell's, laid out under the defaults, and
    /// the pass for the screen in front must start from a terminal whose
    /// margins are still unset.
    private func screenBehind(scrollback: Int?) -> [UInt8] {
        guard isOnAlternateScreen else { return [] }
        guard let copy = copy() else {
            Logger.daemon.error("a session's terminal could not be copied: its primary screen is not replayed")
            return []
        }
        // ESC leaves whatever sequence or character a read ended inside of.
        // 1049 off also puts the cursor back where the program found it, and
        // 1049 on in the replay saves it there again, so a program that
        // leaves with 1049 finds it. One that leaves with 47 or 1047 takes
        // the alternate screen's cursor with it instead.
        ReplaySequence.primaryScreen.withUnsafeBytes { copy.write($0) }
        return copy.format(.screen, scrollback: scrollback) + ReplaySequence.alternateScreen
    }
}
