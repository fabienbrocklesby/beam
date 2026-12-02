import BeamProtocol
import GhosttyVt

/// A terminal kept by libghostty-vt from everything a program prints:
/// beamd's copy of each session's screen, and the phone's terminal. The only
/// code outside the Mac app's `Ghostty/` folder that calls `ghostty_*`.
@MainActor
public final class Terminal {
    public enum Failure: Error {
        case create
    }

    /// What one pass of the formatter writes of the active screen.
    public enum Formatting: Sendable {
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

    /// Room for the escape sequence a read can end inside of, so
    /// `continuation` can hand it back. Far above any real one but a kitty
    /// image, which neither beamd nor the phone keeps.
    private static let continuationBytes = 1 << 20

    private let terminal: GhosttyTerminal
    private let scrollbackBytes: Int
    /// Made on the first read: beamd keeps a terminal for every session and
    /// never draws one.
    private var viewportReader: ViewportReader?
    /// A program's hold on the screen while it draws a frame: when it began,
    /// and whether the reader took the frame it began on.
    private var renderHold: (start: ContinuousClock.Instant, isCaptured: Bool)?
    /// How long a program may hold the screen before a read ends the hold,
    /// so one that never lets go cannot freeze it.
    var renderHoldLimit = Duration.seconds(1)
    /// What the terminal tells a program that asks how big it is, within
    /// `WindowSize`'s bound.
    public private(set) var size: WindowSize
    /// The terminal's answers to queries (device attributes, cursor
    /// position, size, colours) and the size reports a program asked for
    /// (mode 2048), meant for the program on the pty.
    public var onAnswer: (([UInt8]) -> Void)?
    /// Each time a program sets the title, or a full reset takes it. From
    /// inside `write`: `title` is the new one once that has returned.
    public var onTitleChange: (() -> Void)?
    /// Each time the shell says where it is, or a full reset takes that.
    /// From inside `write`, where `folderReport` is already the new one.
    public var onFolderReport: (() -> Void)?

    /// A terminal that keeps at most `scrollbackBytes` of rows above its
    /// screen, and none for a negative count. A size past `WindowSize`'s bound is bounded: the terminal
    /// keeps every cell, and a size can come from anyone.
    public convenience init(size: WindowSize, scrollbackBytes: Int) throws {
        let size = size.bounded
        var terminal: GhosttyTerminal?
        guard ghostty_terminal_new(nil, &terminal, max(size.columns, 1), max(size.rows, 1)) == GHOSTTY_SUCCESS,
            let terminal
        else { throw Failure.create }
        var continuation = Self.continuationBytes
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_CONTINUATION_MAX_BYTES, &continuation)
        // Grapheme clustering (mode 2027) on, and on again after a full reset:
        // a pane's terminal has it by Ghostty's default
        // `grapheme-width-method`, and every terminal showing a session must
        // agree on how wide an emoji is, or cursors and wrapping part ways.
        var clustering = GhosttyTerminalModeConfig(mode: ghostty_mode_new(2027, false), value: true)
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_MODE_DEFAULT, &clustering)
        self.init(adopting: terminal, size: size, scrollbackBytes: scrollbackBytes)
    }

    /// Takes `terminal` over, freeing it when done, and listens to it. The
    /// scrollback limit is set here because a snapshot does not carry it.
    private init(adopting terminal: GhosttyTerminal, size: WindowSize, scrollbackBytes: Int) {
        self.terminal = terminal
        self.size = size
        // libghostty-vt takes it unsigned, where a negative limit is none.
        self.scrollbackBytes = max(0, scrollbackBytes)
        var scrollback = self.scrollbackBytes
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, &scrollback)
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_USERDATA, Unmanaged.passUnretained(self).toOpaque())
        let answer: GhosttyTerminalWritePtyFn = { _, owner, bytes, count in
            guard let owner, let bytes else { return }
            // libghostty-vt calls this from inside `write` and `resize`, on
            // the main thread.
            MainActor.assumeIsolated {
                Terminal.at(owner).onAnswer?(Array(UnsafeBufferPointer(start: bytes, count: count)))
            }
        }
        _ = ghostty_terminal_set(
            terminal, GHOSTTY_TERMINAL_OPT_WRITE_PTY, unsafeBitCast(answer, to: UnsafeRawPointer.self))
        // Without this the size queries (CSI 14, 16 and 18 t) go unanswered,
        // and an agent asks for the cell size on every resize.
        let report: GhosttyTerminalSizeFn = { _, owner, report in
            guard let owner, let report else { return false }
            // From inside `write`, as above.
            return MainActor.assumeIsolated {
                let size = Terminal.at(owner).size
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
            MainActor.assumeIsolated { Terminal.at(owner).onTitleChange?() }
        }
        _ = ghostty_terminal_set(
            terminal, GHOSTTY_TERMINAL_OPT_TITLE_CHANGED, unsafeBitCast(titleChanged, to: UnsafeRawPointer.self))
        let folderReported: GhosttyTerminalPwdChangedFn = { _, owner in
            guard let owner else { return }
            MainActor.assumeIsolated { Terminal.at(owner).onFolderReport?() }
        }
        _ = ghostty_terminal_set(
            terminal, GHOSTTY_TERMINAL_OPT_PWD_CHANGED, unsafeBitCast(folderReported, to: UnsafeRawPointer.self))
        // A full reset clears the title and the folder and calls neither of
        // the two above for it.
        let reset: GhosttyTerminalResetFn = { _, owner in
            guard let owner else { return }
            MainActor.assumeIsolated {
                let terminal = Terminal.at(owner)
                terminal.onTitleChange?()
                terminal.onFolderReport?()
            }
        }
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_RESET, unsafeBitCast(reset, to: UnsafeRawPointer.self))
        // Synchronized output (mode 2026) beginning or ending, from inside
        // `write`, `resize` and a full reset. When a hold begins nothing after
        // it has been parsed, so the screen is the frame the program wants
        // shown until it ends.
        let renderHeld: GhosttyTerminalRenderHoldFn = { _, owner, held in
            guard let owner else { return }
            MainActor.assumeIsolated {
                let terminal = Terminal.at(owner)
                terminal.renderHold =
                    held ? (.now, terminal.viewportReader?.capture(terminal.terminal) == true) : nil
            }
        }
        _ = ghostty_terminal_set(
            terminal, GHOSTTY_TERMINAL_OPT_RENDER_HOLD, unsafeBitCast(renderHeld, to: UnsafeRawPointer.self))
    }

    /// The terminal a callback was given as its userdata.
    private static func at(_ owner: UnsafeMutableRawPointer) -> Terminal {
        Unmanaged<Terminal>.fromOpaque(owner).takeUnretainedValue()
    }

    isolated deinit {
        ghostty_terminal_free(terminal)
    }

    public func write(_ bytes: UnsafeRawBufferPointer) {
        guard let base = bytes.baseAddress else { return }
        ghostty_terminal_vt_write(terminal, base.assumingMemoryBound(to: UInt8.self), bytes.count)
    }

    public func resize(_ size: WindowSize) {
        let size = size.bounded
        self.size = size
        let columns = max(size.columns, 1)
        let rows = max(size.rows, 1)
        _ = ghostty_terminal_resize(
            terminal, columns, rows, UInt32(size.width / columns), UInt32(size.height / rows))
    }

    /// The text and background colours a program is told of when it asks
    /// (OSC 10 and 11). The terminal has none of its own, and until it is
    /// given some those questions go unanswered.
    public func setColors(foreground: TerminalColors.Color, background: TerminalColors.Color) {
        var color = GhosttyColorRgb(r: foreground.red, g: foreground.green, b: foreground.blue)
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_COLOR_FOREGROUND, &color)
        color = GhosttyColorRgb(r: background.red, g: background.green, b: background.blue)
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_COLOR_BACKGROUND, &color)
    }

    /// Shows the screen in `theme`'s colours: its text and background, its
    /// cursor, and its 16 numbered colours (the rest of the palette stays
    /// libghostty's), which a program is also told of when it asks. Colours a
    /// program set itself stay over them.
    public func setTheme(_ theme: Theme) {
        setColors(foreground: theme.foreground, background: theme.background)
        var cursor = GhosttyColorRgb(r: theme.cursorColor.red, g: theme.cursorColor.green, b: theme.cursorColor.blue)
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_COLOR_CURSOR, &cursor)
        // Only the first 16 are ever replaced, so the defaults past them are
        // still libghostty's own.
        var palette = [GhosttyColorRgb](repeating: GhosttyColorRgb(), count: 256)
        guard ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_COLOR_PALETTE_DEFAULT, &palette) == GHOSTTY_SUCCESS
        else { return }
        for (index, color) in theme.palette.prefix(16).enumerated() {
            palette[index] = GhosttyColorRgb(r: color.red, g: color.green, b: color.blue)
        }
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_COLOR_PALETTE, &palette)
    }

    /// A second terminal in this one's state, through a snapshot: the same
    /// screens, modes, cursor, limits and unfinished sequence, and none of
    /// this one's listeners. Nil when the snapshot cannot be taken or read.
    public func copy() -> Terminal? {
        var bytes: UnsafeMutablePointer<UInt8>?
        var count = 0
        guard ghostty_snapshot_encode_alloc(terminal, nil, &bytes, &count) == GHOSTTY_SUCCESS, let bytes else {
            return nil
        }
        defer { ghostty_free(nil, bytes, count) }
        var decoder: GhosttySnapshotDecoder?
        guard ghostty_snapshot_decoder_new_buf(nil, &decoder, bytes, count) == GHOSTTY_SUCCESS else { return nil }
        defer { ghostty_snapshot_decoder_free(decoder) }
        // Without these the copy's parser is still inside the sequence, but
        // `continuation` cannot hand it back.
        var continuation = Self.continuationBytes
        _ = ghostty_snapshot_decoder_set(decoder, GHOSTTY_SNAPSHOT_DECODER_OPT_MAX_CONTINUATION_BYTES, &continuation)
        var retain = true
        _ = ghostty_snapshot_decoder_set(decoder, GHOSTTY_SNAPSHOT_DECODER_OPT_RETAIN_CONTINUATION, &retain)
        var copy: GhosttyTerminal?
        guard ghostty_snapshot_decoder_decode(decoder, &copy) == GHOSTTY_SUCCESS, let copy else { return nil }
        return Terminal(adopting: copy, size: size, scrollbackBytes: scrollbackBytes)
    }

    /// The active screen and its scrollback as plain text, a line that
    /// wrapped as one line.
    public var text: String {
        String(decoding: format(.text), as: UTF8.self)
    }

    /// What one pass of the formatter writes of the active screen. With
    /// `scrollback`, the screen and at most that many of the rows above it,
    /// which matters only on the primary screen: the alternate one keeps
    /// none.
    public func format(_ formatting: Formatting, scrollback: Int? = nil) -> [UInt8] {
        var options = GhosttyFormatterTerminalOptions()
        options.size = MemoryLayout<GhosttyFormatterTerminalOptions>.size
        options.emit = formatting == .text ? GHOSTTY_FORMATTER_FORMAT_PLAIN : GHOSTTY_FORMATTER_FORMAT_VT
        // A line that wrapped is written whole, so it wraps again in the
        // terminal that reads it and is still one line there: it reflows on
        // a resize as the original does. The terminal's own modes go out
        // ahead of its rows, and with wrapping off a whole line would pile
        // up in the last column, so then each row goes out by itself.
        options.unwrap = formatting != .terminal || wraps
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
        guard var selection = scrollback.flatMap({ end(keeping: $0) }) else {
            return write(options)
        }
        return withUnsafePointer(to: &selection) { selection in
            options.selection = selection
            return write(options)
        }
    }

    private func write(_ options: GhosttyFormatterTerminalOptions) -> [UInt8] {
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
    private func end(keeping scrollback: Int) -> GhosttySelection? {
        var columns: UInt16 = 0
        var rows: UInt16 = 0
        _ = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_COLS, &columns)
        _ = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_ROWS, &rows)
        let history = scrollbackRows
        let kept = max(scrollback, 0)
        guard kept < history, columns > 0, rows > 0,
            let start = cell(GHOSTTY_POINT_TAG_SCREEN, column: 0, row: history - kept),
            let end = cell(GHOSTTY_POINT_TAG_SCREEN, column: columns - 1, row: history + Int(rows) - 1)
        else { return nil }
        var selection = GhosttySelection()
        selection.size = MemoryLayout<GhosttySelection>.size
        selection.start = start
        selection.end = end
        return selection
    }

    /// A cell by its column and its row counted from the top of what `area`
    /// names, good until the terminal is next written to. Nil when the
    /// terminal has no such cell.
    private func cell(_ area: GhosttyPointTag, column: UInt16, row: Int) -> GhosttyGridRef? {
        guard let row = UInt32(exactly: row) else { return nil }
        var point = GhosttyPoint()
        point.tag = area
        point.value.coordinate = GhosttyPointCoordinate(x: column, y: row)
        var cell = GhosttyGridRef()
        cell.size = MemoryLayout<GhosttyGridRef>.size
        guard ghostty_terminal_grid_ref(terminal, point, &cell) == GHOSTTY_SUCCESS else { return nil }
        return cell
    }

    /// What the terminal shows now, as values to draw. Marks it all seen, so
    /// the next read's rows say what changed since this one. Nil when the
    /// terminal cannot make room to read into.
    ///
    /// While a program holds the screen to draw a frame (synchronized
    /// output), what it showed when the hold began, so a frame is never read
    /// half drawn. A hold past `renderHoldLimit` is ended here. A hold that
    /// began before the first read, with nothing yet to keep its frame in,
    /// is read as it stands.
    public func readViewport() -> Viewport? {
        if viewportReader == nil {
            viewportReader = ViewportReader()
        }
        guard let viewportReader else { return nil }
        if let renderHold, ContinuousClock.now - renderHold.start >= renderHoldLimit {
            // Setting the mode calls no callback.
            var off = GhosttyTerminalModeConfig(mode: ghostty_mode_new(2026, false), value: false)
            _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_MODE, &off)
            self.renderHold = nil
        }
        if renderHold?.isCaptured != true {
            guard viewportReader.capture(terminal) else { return nil }
        }
        return viewportReader.read()
    }

    /// Selects from one cell of the viewport to another, both included, as a
    /// drag across text does: the rows between are selected whole. The
    /// selection stays with its text as it scrolls. A cell off the screen
    /// selects nothing and leaves the selection as it was.
    public func select(from start: (column: Int, row: Int), to end: (column: Int, row: Int)) {
        guard let startColumn = UInt16(exactly: start.column), let endColumn = UInt16(exactly: end.column),
            let start = cell(GHOSTTY_POINT_TAG_VIEWPORT, column: startColumn, row: start.row),
            let end = cell(GHOSTTY_POINT_TAG_VIEWPORT, column: endColumn, row: end.row)
        else { return }
        var selection = GhosttySelection()
        selection.size = MemoryLayout<GhosttySelection>.size
        selection.start = start
        selection.end = end
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SELECTION, &selection)
    }

    public func clearSelection() {
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SELECTION, nil)
    }

    /// Whether text that passes the last column carries on in the next row
    /// (mode 7, on unless a program turns it off).
    private var wraps: Bool {
        var wraparound = GhosttyTerminalModeConfig(mode: ghostty_mode_new(7, false), value: true)
        _ = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_MODE, &wraparound)
        return wraparound.value
    }

    /// The unfinished escape sequence or character the last write ended
    /// inside of, if any.
    public var continuation: [UInt8] {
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
    public var isCursorAtPrompt: Bool {
        var atPrompt = false
        guard ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_CURSOR_AT_PROMPT, &atPrompt) == GHOSTTY_SUCCESS
        else { return false }
        return atPrompt
    }

    /// Where the cursor is on the active screen, from zero.
    public var cursor: (column: Int, row: Int) {
        var column: UInt16 = 0
        var row: UInt16 = 0
        _ = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_CURSOR_X, &column)
        _ = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_CURSOR_Y, &row)
        return (Int(column), Int(row))
    }

    /// Whether a full screen program has the alternate screen in front.
    public var isOnAlternateScreen: Bool {
        var screen = GHOSTTY_TERMINAL_SCREEN_PRIMARY
        _ = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN, &screen)
        return screen == GHOSTTY_TERMINAL_SCREEN_ALTERNATE
    }

    /// Rows that have scrolled off the top of the active screen.
    public var scrollbackRows: Int {
        var rows = 0
        _ = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_SCROLLBACK_ROWS, &rows)
        return rows
    }

    /// The title a program gave it (OSC 0 or 2). Nil until one does.
    public var title: String? {
        let title = string(GHOSTTY_TERMINAL_DATA_TITLE)
        return title.isEmpty ? nil : title
    }

    /// What the shell last wrote to say where it is, as it wrote it: an
    /// address or a path, which `FolderReport` reads. Empty until it does.
    public var folderReport: String {
        string(GHOSTTY_TERMINAL_DATA_PWD)
    }

    private func string(_ key: GhosttyTerminalData) -> String {
        var string = GhosttyString()
        guard ghostty_terminal_get(terminal, key, &string) == GHOSTTY_SUCCESS, let bytes = string.ptr else { return "" }
        return String(decoding: UnsafeBufferPointer(start: bytes, count: string.len), as: UTF8.self)
    }

    /// The 256 colours as programs have set them.
    public var palette: [TerminalColors.Color] {
        palette(GHOSTTY_TERMINAL_DATA_COLOR_PALETTE)
    }

    /// The 256 colours the terminal started with, which a program's change
    /// is told apart from.
    public var defaultPalette: [TerminalColors.Color] {
        palette(GHOSTTY_TERMINAL_DATA_COLOR_PALETTE_DEFAULT)
    }

    private func palette(_ key: GhosttyTerminalData) -> [TerminalColors.Color] {
        var colors = [GhosttyColorRgb](repeating: GhosttyColorRgb(), count: 256)
        guard ghostty_terminal_get(terminal, key, &colors) == GHOSTTY_SUCCESS else { return [] }
        return colors.map { TerminalColors.Color(red: $0.r, green: $0.g, blue: $0.b) }
    }
}
