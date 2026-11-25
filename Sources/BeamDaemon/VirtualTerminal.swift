import BeamCore
import BeamProtocol
import GhosttyVt
import os

/// A session's screen, kept by libghostty-vt from everything the session
/// prints, so a pane that attaches later can be given it back. The only code
/// in beamd that calls `ghostty_*`.
final class VirtualTerminal {
    enum Failure: Error {
        case create
    }

    /// Ghostty's default `scrollback-limit`, so a reattached pane keeps as
    /// much history as one that never detached.
    private static let scrollbackBytes = 10_000_000
    /// Room for the escape sequence a read can end inside of, so the replay
    /// can finish it. Far above any real one but a kitty image, which beamd
    /// does not keep.
    private static let continuationBytes = 1 << 20

    private let terminal: GhosttyTerminal
    /// What the terminal tells a program that asks how big it is.
    private var size: WindowSize
    /// The terminal's answers to queries (device attributes, cursor
    /// position, size, colours) and the size reports a program asked for
    /// (mode 2048), meant for the program on the pty.
    var onAnswer: (([UInt8]) -> Void)?
    /// Each time a program sets the title, or a full reset takes it. From
    /// inside `write`: `title` is the new one once that has returned.
    var onTitleChange: (() -> Void)?
    /// Each time the shell says where it is, or a full reset takes that.
    /// From inside `write`, where `folderReport` is already the new one.
    var onFolderReport: (() -> Void)?

    init(size: WindowSize) throws {
        var terminal: GhosttyTerminal?
        guard ghostty_terminal_new(nil, &terminal, max(size.columns, 1), max(size.rows, 1)) == GHOSTTY_SUCCESS,
            let terminal
        else { throw Failure.create }
        self.terminal = terminal
        self.size = size
        var scrollback = Self.scrollbackBytes
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, &scrollback)
        var continuation = Self.continuationBytes
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_CONTINUATION_MAX_BYTES, &continuation)
        // Grapheme clustering (mode 2027) on, and on again after a full reset:
        // a pane's terminal has it by Ghostty's default
        // `grapheme-width-method`, and the two must agree on how wide an
        // emoji is, or the cursor a replay restores is in another column.
        var clustering = GhosttyTerminalModeConfig(mode: ghostty_mode_new(2027, false), value: true)
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_MODE_DEFAULT, &clustering)
        let answer: GhosttyTerminalWritePtyFn = { _, owner, bytes, count in
            guard let owner, let bytes else { return }
            // libghostty-vt calls this from inside `write` and `resize`, on
            // the main queue.
            MainActor.assumeIsolated {
                VirtualTerminal.at(owner).onAnswer?(Array(UnsafeBufferPointer(start: bytes, count: count)))
            }
        }
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_USERDATA, Unmanaged.passUnretained(self).toOpaque())
        _ = ghostty_terminal_set(
            terminal, GHOSTTY_TERMINAL_OPT_WRITE_PTY, unsafeBitCast(answer, to: UnsafeRawPointer.self))
        // Without this the size queries (CSI 14, 16 and 18 t) go unanswered,
        // and an agent asks for the cell size on every resize.
        let report: GhosttyTerminalSizeFn = { _, owner, report in
            guard let owner, let report else { return false }
            // From inside `write`, as above.
            return MainActor.assumeIsolated {
                let size = VirtualTerminal.at(owner).size
                let columns = max(size.columns, 1)
                let rows = max(size.rows, 1)
                report.pointee = GhosttySizeReportSize(
                    rows: rows, columns: columns, cell_width: UInt32(size.width / columns),
                    cell_height: UInt32(size.height / rows))
                return true
            }
        }
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SIZE, unsafeBitCast(report, to: UnsafeRawPointer.self))
        // The three below are called from inside `write` too.
        let titleChanged: GhosttyTerminalTitleChangedFn = { _, owner in
            guard let owner else { return }
            MainActor.assumeIsolated { VirtualTerminal.at(owner).onTitleChange?() }
        }
        _ = ghostty_terminal_set(
            terminal, GHOSTTY_TERMINAL_OPT_TITLE_CHANGED, unsafeBitCast(titleChanged, to: UnsafeRawPointer.self))
        let folderReported: GhosttyTerminalPwdChangedFn = { _, owner in
            guard let owner else { return }
            MainActor.assumeIsolated { VirtualTerminal.at(owner).onFolderReport?() }
        }
        _ = ghostty_terminal_set(
            terminal, GHOSTTY_TERMINAL_OPT_PWD_CHANGED, unsafeBitCast(folderReported, to: UnsafeRawPointer.self))
        // A full reset clears the title and the folder and calls neither of
        // the two above for it.
        let reset: GhosttyTerminalResetFn = { _, owner in
            guard let owner else { return }
            MainActor.assumeIsolated {
                let terminal = VirtualTerminal.at(owner)
                terminal.onTitleChange?()
                terminal.onFolderReport?()
            }
        }
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_RESET, unsafeBitCast(reset, to: UnsafeRawPointer.self))
    }

    /// The terminal a callback was given as its userdata.
    private static func at(_ owner: UnsafeMutableRawPointer) -> VirtualTerminal {
        Unmanaged<VirtualTerminal>.fromOpaque(owner).takeUnretainedValue()
    }

    isolated deinit {
        ghostty_terminal_free(terminal)
    }

    func write(_ bytes: UnsafeRawBufferPointer) {
        guard let base = bytes.baseAddress else { return }
        ghostty_terminal_vt_write(terminal, base.assumingMemoryBound(to: UInt8.self), bytes.count)
    }

    func resize(_ size: WindowSize) {
        self.size = size
        let columns = max(size.columns, 1)
        let rows = max(size.rows, 1)
        _ = ghostty_terminal_resize(
            terminal, columns, rows, UInt32(size.width / columns), UInt32(size.height / rows))
    }

    /// The text and background colours of whoever the session is shown to,
    /// which a program asks for with OSC 10 and 11. The terminal has none of
    /// its own, and until it is given some those questions go unanswered.
    func setColors(foreground: ReplaySequence.Color, background: ReplaySequence.Color) {
        var color = GhosttyColorRgb(r: foreground.red, g: foreground.green, b: foreground.blue)
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_COLOR_FOREGROUND, &color)
        color = GhosttyColorRgb(r: background.red, g: background.green, b: background.blue)
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_COLOR_BACKGROUND, &color)
    }

    /// Everything a fresh terminal needs to show what this one shows, and to
    /// carry on from where its input stopped (see `docs/sessions.md`), with
    /// at most `scrollback` rows from above the screen: all of them when nil.
    func replay(scrollback: Int? = nil) -> [UInt8] {
        ReplaySequence.reset + screenBehind(scrollback: scrollback)
            + Self.format(terminal, .terminal, scrollback: scrollback)
            + ReplaySequence.palette(palette(.current), defaults: palette(.defaults))
            + ReplaySequence.title(title ?? "") + ReplaySequence.inputStart(atPrompt: isCursorAtPrompt) + continuation()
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
        defer { ghostty_terminal_free(copy) }
        // ESC leaves whatever sequence or character a read ended inside of.
        // 1049 off also puts the cursor back where the program found it, and
        // 1049 on in the replay saves it there again, so a program that
        // leaves with 1049 finds it. One that leaves with 47 or 1047 takes
        // the alternate screen's cursor with it instead.
        ghostty_terminal_vt_write(copy, ReplaySequence.primaryScreen, ReplaySequence.primaryScreen.count)
        return Self.format(copy, .screen, scrollback: scrollback) + ReplaySequence.alternateScreen
    }

    /// A second terminal in this one's state, through a snapshot. The caller
    /// frees it.
    private func copy() -> GhosttyTerminal? {
        var bytes: UnsafeMutablePointer<UInt8>?
        var count = 0
        guard ghostty_snapshot_encode_alloc(terminal, nil, &bytes, &count) == GHOSTTY_SUCCESS, let bytes else {
            return nil
        }
        defer { ghostty_free(nil, bytes, count) }
        var decoder: GhosttySnapshotDecoder?
        guard ghostty_snapshot_decoder_new_buf(nil, &decoder, bytes, count) == GHOSTTY_SUCCESS else { return nil }
        defer { ghostty_snapshot_decoder_free(decoder) }
        var copy: GhosttyTerminal?
        guard ghostty_snapshot_decoder_decode(decoder, &copy) == GHOSTTY_SUCCESS else { return nil }
        return copy
    }

    /// The active screen and its scrollback as plain text, a line that
    /// wrapped as one line.
    var text: String {
        String(decoding: Self.format(terminal, .text), as: UTF8.self)
    }

    /// What one pass of the formatter writes of a terminal's active screen.
    private enum Formatting {
        /// The screen and scrollback with their styles and the cursor, and
        /// what belongs to the terminal as a whole: the modes that differ
        /// from the defaults, margins, tabstops, keyboard state, directory.
        case terminal
        /// The screen and scrollback with their styles and the cursor only,
        /// for a terminal still at its defaults.
        case screen
        /// Text alone, with wrapped lines joined.
        case text
    }

    /// With `scrollback`, the active screen and at most that many of the rows
    /// above it, which matters only on the primary screen: the alternate one
    /// keeps none.
    private static func format(
        _ terminal: GhosttyTerminal, _ formatting: Formatting, scrollback: Int? = nil
    ) -> [UInt8] {
        var options = GhosttyFormatterTerminalOptions()
        options.size = MemoryLayout<GhosttyFormatterTerminalOptions>.size
        options.emit = formatting == .text ? GHOSTTY_FORMATTER_FORMAT_PLAIN : GHOSTTY_FORMATTER_FORMAT_VT
        // A line that wrapped is written whole, so it wraps again in the
        // terminal that reads it and is still one line there: it reflows on
        // a resize as the session's does. The terminal's own modes go out
        // ahead of its rows, and with wrapping off a whole line would pile
        // up in the last column, so then each row goes out by itself.
        options.unwrap = formatting != .terminal || wraps(terminal)
        options.extra.size = MemoryLayout<GhosttyFormatterTerminalExtra>.size
        options.extra.modes = formatting == .terminal
        options.extra.scrolling_region = formatting == .terminal
        options.extra.tabstops = formatting == .terminal
        options.extra.pwd = formatting == .terminal
        options.extra.keyboard = formatting == .terminal
        options.extra.screen.size = MemoryLayout<GhosttyFormatterScreenExtra>.size
        options.extra.screen.cursor = formatting != .text
        options.extra.screen.style = formatting != .text
        options.extra.screen.hyperlink = formatting != .text
        options.extra.screen.protection = formatting != .text
        options.extra.screen.kitty_keyboard = formatting != .text
        options.extra.screen.charsets = formatting != .text
        guard var selection = scrollback.flatMap({ end(of: terminal, keeping: $0) }) else {
            return write(terminal, options)
        }
        return withUnsafePointer(to: &selection) { selection in
            options.selection = selection
            return write(terminal, options)
        }
    }

    private static func write(_ terminal: GhosttyTerminal, _ options: GhosttyFormatterTerminalOptions) -> [UInt8] {
        var formatter: GhosttyFormatter?
        guard ghostty_formatter_terminal_new(nil, &formatter, terminal, options) == GHOSTTY_SUCCESS else { return [] }
        defer { ghostty_formatter_free(formatter) }
        var bytes: UnsafeMutablePointer<UInt8>?
        var count = 0
        guard ghostty_formatter_format_alloc(formatter, nil, &bytes, &count) == GHOSTTY_SUCCESS, let bytes else {
            return []
        }
        defer { ghostty_free(nil, bytes, count) }
        return Array(UnsafeBufferPointer(start: bytes, count: count))
    }

    /// The active screen and the last `scrollback` rows above it. Nil when
    /// that is everything the terminal holds.
    private static func end(of terminal: GhosttyTerminal, keeping scrollback: Int) -> GhosttySelection? {
        var history = 0
        var columns: UInt16 = 0
        var rows: UInt16 = 0
        _ = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_SCROLLBACK_ROWS, &history)
        _ = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_COLS, &columns)
        _ = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_ROWS, &rows)
        let kept = max(scrollback, 0)
        guard kept < history, columns > 0, rows > 0,
            let start = cell(of: terminal, column: 0, row: history - kept),
            let end = cell(of: terminal, column: columns - 1, row: history + Int(rows) - 1)
        else { return nil }
        var selection = GhosttySelection()
        selection.size = MemoryLayout<GhosttySelection>.size
        selection.start = start
        selection.end = end
        return selection
    }

    /// A cell by its column and its row counted from the top of the
    /// scrollback, good until the terminal is next written to.
    private static func cell(of terminal: GhosttyTerminal, column: UInt16, row: Int) -> GhosttyGridRef? {
        var point = GhosttyPoint()
        point.tag = GHOSTTY_POINT_TAG_SCREEN
        point.value.coordinate = GhosttyPointCoordinate(x: column, y: UInt32(row))
        var cell = GhosttyGridRef()
        cell.size = MemoryLayout<GhosttyGridRef>.size
        guard ghostty_terminal_grid_ref(terminal, point, &cell) == GHOSTTY_SUCCESS else { return nil }
        return cell
    }

    /// Whether text that passes the last column carries on in the next row
    /// (mode 7, on unless a program turns it off).
    private static func wraps(_ terminal: GhosttyTerminal) -> Bool {
        var wraparound = GhosttyTerminalModeConfig(mode: ghostty_mode_new(7, false), value: true)
        _ = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_MODE, &wraparound)
        return wraparound.value
    }

    /// The unfinished escape sequence the last read ended inside of, if any.
    private func continuation() -> [UInt8] {
        var bytes: UnsafeMutablePointer<UInt8>?
        var count = 0
        guard ghostty_terminal_continuation_alloc(terminal, nil, &bytes, &count) == GHOSTTY_SUCCESS, let bytes else {
            return []
        }
        defer { ghostty_free(nil, bytes, count) }
        return Array(UnsafeBufferPointer(start: bytes, count: count))
    }

    /// Whether the shell's prompt marks put the cursor at its prompt, which
    /// is what Ghostty checks before closing a pane without asking.
    var isCursorAtPrompt: Bool {
        var atPrompt = false
        guard ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_CURSOR_AT_PROMPT, &atPrompt) == GHOSTTY_SUCCESS
        else { return false }
        return atPrompt
    }

    /// Where the cursor is on the active screen, from zero.
    var cursor: (column: Int, row: Int) {
        var column: UInt16 = 0
        var row: UInt16 = 0
        _ = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_CURSOR_X, &column)
        _ = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_CURSOR_Y, &row)
        return (Int(column), Int(row))
    }

    /// Whether a full screen program has the alternate screen in front.
    var isOnAlternateScreen: Bool {
        var screen = GHOSTTY_TERMINAL_SCREEN_PRIMARY
        _ = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN, &screen)
        return screen == GHOSTTY_TERMINAL_SCREEN_ALTERNATE
    }

    /// Rows that have scrolled off the top of the active screen.
    var scrollbackRows: Int {
        var rows = 0
        _ = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_SCROLLBACK_ROWS, &rows)
        return rows
    }

    /// The title a program gave it (OSC 0 or 2). Nil until one does.
    var title: String? {
        let title = string(GHOSTTY_TERMINAL_DATA_TITLE)
        return title.isEmpty ? nil : title
    }

    /// What the shell last wrote to say where it is, as it wrote it: an
    /// address or a path, which `FolderReport` reads. Empty until it does.
    var folderReport: String {
        string(GHOSTTY_TERMINAL_DATA_PWD)
    }

    private func string(_ key: GhosttyTerminalData) -> String {
        var string = GhosttyString()
        guard ghostty_terminal_get(terminal, key, &string) == GHOSTTY_SUCCESS, let bytes = string.ptr else { return "" }
        return String(decoding: UnsafeBufferPointer(start: bytes, count: string.len), as: UTF8.self)
    }

    private enum Palette {
        case current, defaults
    }

    private func palette(_ which: Palette) -> [ReplaySequence.Color] {
        var colors = [GhosttyColorRgb](repeating: GhosttyColorRgb(), count: 256)
        let key = which == .current ? GHOSTTY_TERMINAL_DATA_COLOR_PALETTE : GHOSTTY_TERMINAL_DATA_COLOR_PALETTE_DEFAULT
        guard ghostty_terminal_get(terminal, key, &colors) == GHOSTTY_SUCCESS else { return [] }
        return colors.map { ReplaySequence.Color(red: $0.r, green: $0.g, blue: $0.b) }
    }
}
