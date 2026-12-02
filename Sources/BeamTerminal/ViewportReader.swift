import BeamProtocol
import GhosttyVt

/// A terminal's render state and what was last read from it. A row the
/// render state says is the same row, unchanged, is handed back as it was,
/// so a read after one row's write costs one row. On the main actor with
/// the terminal it reads.
@MainActor
final class ViewportReader {
    private let state: GhosttyRenderState
    private let rowIterator: GhosttyRenderStateRowIterator
    private let rowCells: GhosttyRenderStateRowCells
    private var rows: [Viewport.Row] = []
    /// Each of `rows`' identity, which stays with a row as it moves.
    private var rowIDs: [GhosttyRenderStateRowId] = []
    /// The palette of the read under way, for the one colour render state
    /// leaves unresolved: an underline's.
    private var palette: [GhosttyColorRgb] = []

    /// Nil when libghostty-vt cannot allocate the render state.
    init?() {
        var state: GhosttyRenderState?
        var rowIterator: GhosttyRenderStateRowIterator?
        var rowCells: GhosttyRenderStateRowCells?
        guard ghostty_render_state_new(nil, &state) == GHOSTTY_SUCCESS,
            ghostty_render_state_row_iterator_new(nil, &rowIterator) == GHOSTTY_SUCCESS,
            ghostty_render_state_row_cells_new(nil, &rowCells) == GHOSTTY_SUCCESS,
            let state, let rowIterator, let rowCells
        else {
            ghostty_render_state_row_cells_free(rowCells)
            ghostty_render_state_row_iterator_free(rowIterator)
            ghostty_render_state_free(state)
            return nil
        }
        self.state = state
        self.rowIterator = rowIterator
        self.rowCells = rowCells
    }

    isolated deinit {
        ghostty_render_state_row_cells_free(rowCells)
        ghostty_render_state_row_iterator_free(rowIterator)
        ghostty_render_state_free(state)
    }

    /// Takes what `terminal` shows now into the render state, for the reads
    /// after it. False when it cannot.
    func capture(_ terminal: GhosttyTerminal) -> Bool {
        ghostty_render_state_update(state, terminal) == GHOSTTY_SUCCESS
    }

    /// What the last capture took. Marks it all seen, so the next read's rows
    /// say what changed since this one. Nil when render state cannot be read,
    /// which leaves it marked for the next read.
    func read() -> Viewport? {
        var colors = GhosttyRenderStateColors()
        colors.size = MemoryLayout<GhosttyRenderStateColors>.size
        var dirty = GHOSTTY_RENDER_STATE_DIRTY_FULL
        var count: UInt16 = 0
        var iterator: GhosttyRenderStateRowIterator? = rowIterator
        guard ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_COLORS, &colors) == GHOSTTY_SUCCESS,
            ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_DIRTY, &dirty) == GHOSTTY_SUCCESS,
            ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_ROWS, &count) == GHOSTTY_SUCCESS,
            ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_ROW_ITERATOR, &iterator) == GHOSTTY_SUCCESS
        else { return nil }
        palette = withUnsafeBytes(of: colors.palette) { Array($0.assumingMemoryBound(to: GhosttyColorRgb.self)) }
        // A full redraw comes with new colours, a resize, or a screen
        // switched: nothing kept from the last read still holds.
        let keeps = dirty != GHOSTTY_RENDER_STATE_DIRTY_FULL && rows.count == Int(count)
        let kept = keeps ? rows : []
        let keptIDs = keeps ? rowIDs : []
        var read: [Viewport.Row] = []
        var readIDs: [GhosttyRenderStateRowId] = []
        read.reserveCapacity(Int(count))
        readIDs.reserveCapacity(Int(count))
        while ghostty_render_state_row_iterator_next(rowIterator) {
            var rowDirty = true
            _ = ghostty_render_state_row_get(rowIterator, GHOSTTY_RENDER_STATE_ROW_DATA_DIRTY, &rowDirty)
            var id = GhosttyRenderStateRowId()
            _ = ghostty_render_state_row_get(rowIterator, GHOSTTY_RENDER_STATE_ROW_DATA_ID, &id)
            let selection = rowSelection()
            // Today a row that moves is marked as well, but render state
            // promises only that an unmarked row with the same id is the same.
            if !rowDirty, read.count < kept.count, Self.same(id, keptIDs[read.count]) {
                // A row's selection is part of how it looks, whatever the
                // render state marked.
                var row = kept[read.count]
                row.isChanged = row.selection != selection
                row.selection = selection
                read.append(row)
            } else {
                guard let cells = cells() else { return nil }
                read.append(Viewport.Row(cells: cells, selection: selection, isChanged: true))
            }
            readIDs.append(id)
        }
        // Cleaned only once read whole: a read that gave up leaves the rows
        // marked, and the next read takes them.
        _ = ghostty_render_state_clean(state)
        rows = read
        rowIDs = readIDs
        return Viewport(
            foreground: color(colors.foreground), background: color(colors.background),
            cursorColor: colors.cursor_has_value ? color(colors.cursor) : nil, rows: read, cursor: cursor())
    }

    /// Whether two ids name the same row. A zero id names none.
    private static func same(_ id: GhosttyRenderStateRowId, _ other: GhosttyRenderStateRowId) -> Bool {
        id.bits.0 == other.bits.0 && id.bits.1 == other.bits.1 && (id.bits.0 != 0 || id.bits.1 != 0)
    }

    private func color(_ color: GhosttyColorRgb) -> TerminalColors.Color {
        TerminalColors.Color(red: color.r, green: color.g, blue: color.b)
    }

    /// A colour as a style gives it, through this read's palette.
    private func color(_ color: GhosttyStyleColor) -> TerminalColors.Color? {
        switch color.tag {
        case GHOSTTY_STYLE_COLOR_RGB: self.color(color.value.rgb)
        case GHOSTTY_STYLE_COLOR_PALETTE where Int(color.value.palette) < palette.count:
            self.color(palette[Int(color.value.palette)])
        default: nil
        }
    }

    /// The selected columns of the iterator's row.
    private func rowSelection() -> ClosedRange<Int>? {
        var selection = GhosttyRenderStateRowSelection()
        selection.size = MemoryLayout<GhosttyRenderStateRowSelection>.size
        guard
            ghostty_render_state_row_get(rowIterator, GHOSTTY_RENDER_STATE_ROW_DATA_SELECTION, &selection)
                == GHOSTTY_SUCCESS
        else { return nil }
        let start = Int(selection.start_x)
        let end = Int(selection.end_x)
        return min(start, end)...max(start, end)
    }

    /// The cells of the iterator's row. Nil when they cannot be read: a row
    /// with no cells would be kept as it is until the row next changes.
    private func cells() -> [Viewport.Cell]? {
        var handle: GhosttyRenderStateRowCells? = rowCells
        guard ghostty_render_state_row_get(rowIterator, GHOSTTY_RENDER_STATE_ROW_DATA_CELLS, &handle) == GHOSTTY_SUCCESS
        else { return nil }
        var cells: [Viewport.Cell] = []
        while ghostty_render_state_row_cells_next(rowCells) {
            cells.append(cell())
        }
        return cells
    }

    /// The cell `rowCells` is on.
    private func cell() -> Viewport.Cell {
        var raw: GhosttyCell = 0
        _ = ghostty_render_state_row_cells_get(rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_RAW, &raw)
        var wide = GHOSTTY_CELL_WIDE_NARROW
        _ = ghostty_cell_get(raw, GHOSTTY_CELL_DATA_WIDE, &wide)
        var cell = Viewport.Cell(text: text(raw))
        switch wide {
        case GHOSTTY_CELL_WIDE_WIDE: cell.width = .wide
        case GHOSTTY_CELL_WIDE_SPACER_TAIL, GHOSTTY_CELL_WIDE_SPACER_HEAD: cell.width = .spacer
        default: cell.width = .narrow
        }
        var color = GhosttyColorRgb()
        if ghostty_render_state_row_cells_get(rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_FG_COLOR, &color)
            == GHOSTTY_SUCCESS
        {
            cell.foreground = self.color(color)
        }
        if ghostty_render_state_row_cells_get(rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_BG_COLOR, &color)
            == GHOSTTY_SUCCESS
        {
            cell.background = self.color(color)
        }
        var styled = false
        _ = ghostty_cell_get(raw, GHOSTTY_CELL_DATA_HAS_STYLING, &styled)
        if styled {
            var style = GhosttyStyle()
            style.size = MemoryLayout<GhosttyStyle>.size
            if ghostty_render_state_row_cells_get(rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_STYLE, &style)
                == GHOSTTY_SUCCESS
            {
                cell.style = Self.style(style)
                cell.underline = Self.underline(style.underline)
                cell.underlineColor = self.color(style.underline_color)
            }
        }
        return cell
    }

    /// The text of `raw`, the cell `rowCells` is on. Most cells hold one
    /// character, read from the cell itself; a cluster is asked for whole.
    private func text(_ raw: GhosttyCell) -> String {
        var content = GHOSTTY_CELL_CONTENT_CODEPOINT
        _ = ghostty_cell_get(raw, GHOSTTY_CELL_DATA_CONTENT_TAG, &content)
        if content == GHOSTTY_CELL_CONTENT_CODEPOINT_GRAPHEME, let cluster = cluster() {
            return cluster
        }
        var codepoint: UInt32 = 0
        _ = ghostty_cell_get(raw, GHOSTTY_CELL_DATA_CODEPOINT, &codepoint)
        guard codepoint != 0, let scalar = Unicode.Scalar(codepoint) else { return "" }
        return String(scalar)
    }

    /// The whole cluster in the cell `rowCells` is on. Nil when it cannot be
    /// read, which leaves the cell's first character to show.
    private func cluster() -> String? {
        var count: UInt32 = 0
        guard
            ghostty_render_state_row_cells_get(rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_LEN, &count)
                == GHOSTTY_SUCCESS, count > 0
        else { return nil }
        var codepoints = [UInt32](repeating: 0, count: Int(count))
        let result = codepoints.withUnsafeMutableBufferPointer {
            ghostty_render_state_row_cells_get(
                rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_BUF, $0.baseAddress)
        }
        guard result == GHOSTTY_SUCCESS else { return nil }
        var text = String.UnicodeScalarView()
        text.append(contentsOf: codepoints.compactMap { Unicode.Scalar($0) })
        return String(text)
    }

    private static func style(_ style: GhosttyStyle) -> Viewport.Cell.Style {
        var result: Viewport.Cell.Style = []
        if style.bold { result.insert(.bold) }
        if style.italic { result.insert(.italic) }
        if style.faint { result.insert(.faint) }
        if style.inverse { result.insert(.inverse) }
        if style.invisible { result.insert(.invisible) }
        if style.strikethrough { result.insert(.strikethrough) }
        if style.overline { result.insert(.overline) }
        return result
    }

    private static func underline(_ underline: Int32) -> Viewport.Cell.Underline {
        switch GhosttySgrUnderline(rawValue: underline) {
        case GHOSTTY_SGR_UNDERLINE_SINGLE: .single
        case GHOSTTY_SGR_UNDERLINE_DOUBLE: .double
        case GHOSTTY_SGR_UNDERLINE_CURLY: .curly
        case GHOSTTY_SGR_UNDERLINE_DOTTED: .dotted
        case GHOSTTY_SGR_UNDERLINE_DASHED: .dashed
        default: .none
        }
    }

    private func cursor() -> Viewport.Cursor? {
        var cursor = GhosttyRenderStateCursor()
        cursor.size = MemoryLayout<GhosttyRenderStateCursor>.size
        guard ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_CURSOR, &cursor) == GHOSTTY_SUCCESS,
            cursor.visible, cursor.viewport_has_value
        else { return nil }
        let shape: Viewport.Cursor.Shape =
            switch cursor.visual_style {
            case GHOSTTY_RENDER_STATE_CURSOR_VISUAL_STYLE_BAR: .bar
            case GHOSTTY_RENDER_STATE_CURSOR_VISUAL_STYLE_UNDERLINE: .underline
            case GHOSTTY_RENDER_STATE_CURSOR_VISUAL_STYLE_BLOCK_HOLLOW: .hollowBlock
            default: .block
            }
        return Viewport.Cursor(
            shape: shape, column: Int(cursor.viewport_x), row: Int(cursor.viewport_y),
            isOnWideTail: cursor.wide_tail)
    }
}
