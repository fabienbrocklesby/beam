import BeamProtocol

/// What a terminal shows at one moment, as plain values a renderer draws
/// from: no libghostty in it, so it can be kept, compared and drawn later.
public struct Viewport: Equatable, Sendable {
    /// The text and background colours of a cell that has none of its own.
    public var foreground: TerminalColors.Color
    public var background: TerminalColors.Color
    /// The cursor's colour: a program's (OSC 12), or else the theme's. Nil
    /// when neither gave one.
    public var cursorColor: TerminalColors.Color?
    /// Top to bottom, as many as the terminal has rows.
    public var rows: [Row]
    /// Nil when a program hid the cursor, or it is scrolled out of view. No
    /// row's change covers it: a renderer compares it with the last read's
    /// and redraws where it drew it.
    public var cursor: Cursor?

    public init(
        foreground: TerminalColors.Color, background: TerminalColors.Color, cursorColor: TerminalColors.Color?,
        rows: [Row], cursor: Cursor?
    ) {
        self.foreground = foreground
        self.background = background
        self.cursorColor = cursorColor
        self.rows = rows
        self.cursor = cursor
    }

    public struct Row: Equatable, Sendable {
        /// Left to right, as many as the terminal has columns.
        public var cells: [Cell]
        /// The columns of this row that are selected, first to last.
        public var selection: ClosedRange<Int>?
        /// Whether the row's cells or selection may differ from the last
        /// read, which a renderer that keeps what it drew needs to draw
        /// again. The first read after creation or a resize changes every
        /// row. The cursor is apart: moving it may mark the rows it left and
        /// reached, but hiding it or changing its shape marks none.
        public var isChanged: Bool

        public init(cells: [Cell], selection: ClosedRange<Int>?, isChanged: Bool) {
            self.cells = cells
            self.selection = selection
            self.isChanged = isChanged
        }
    }

    public struct Cell: Equatable, Sendable {
        public enum Width: Equatable, Sendable {
            case narrow
            /// The first of two cells a character takes.
            case wide
            /// Drawn by the wide cell before it, or the end of a row whose
            /// wide character did not fit and went on to the next row.
            case spacer
        }

        public enum Underline: Equatable, Sendable {
            case none, single, double, curly, dotted, dashed
        }

        public struct Style: OptionSet, Equatable, Sendable {
            public let rawValue: UInt8

            public init(rawValue: UInt8) {
                self.rawValue = rawValue
            }

            public static let bold = Style(rawValue: 1 << 0)
            public static let italic = Style(rawValue: 1 << 1)
            public static let faint = Style(rawValue: 1 << 2)
            /// Foreground and background swapped, which the renderer does:
            /// either may be the default.
            public static let inverse = Style(rawValue: 1 << 3)
            public static let invisible = Style(rawValue: 1 << 4)
            public static let strikethrough = Style(rawValue: 1 << 5)
            public static let overline = Style(rawValue: 1 << 6)
        }

        /// One grapheme cluster, or empty.
        public var text: String
        public var width: Width
        /// Nil for the viewport's own colour. Palette colours come resolved.
        public var foreground: TerminalColors.Color?
        public var background: TerminalColors.Color?
        /// No blink: Ghostty draws blinking text steady, and so does Beam.
        public var style: Style
        public var underline: Underline
        /// Nil to underline in the text's colour.
        public var underlineColor: TerminalColors.Color?

        public init(
            text: String, width: Width = .narrow, foreground: TerminalColors.Color? = nil,
            background: TerminalColors.Color? = nil, style: Style = [], underline: Underline = .none,
            underlineColor: TerminalColors.Color? = nil
        ) {
            self.text = text
            self.width = width
            self.foreground = foreground
            self.background = background
            self.style = style
            self.underline = underline
            self.underlineColor = underlineColor
        }
    }

    public struct Cursor: Equatable, Sendable {
        public enum Shape: Equatable, Sendable {
            case block, hollowBlock, bar, underline
        }

        public var shape: Shape
        public var column: Int
        public var row: Int
        /// Whether the cursor is on the second cell of a wide character,
        /// which a block cursor covers from the first.
        public var isOnWideTail: Bool

        public init(shape: Shape, column: Int, row: Int, isOnWideTail: Bool) {
            self.shape = shape
            self.column = column
            self.row = row
            self.isOnWideTail = isOnWideTail
        }
    }
}
