import BeamProtocol

/// The colours a terminal is shown in: Ghostty's theme files, as values the
/// phone can hold without them. A terminal takes its palette, text,
/// background and cursor; a renderer its selection and cursor text.
public struct Theme: Equatable, Sendable {
    /// The first 16 of the 256 colours, which programs name by number. The
    /// others are libghostty's own in every theme, as in the Mac's panes.
    public let palette: [TerminalColors.Color]
    public let foreground: TerminalColors.Color
    public let background: TerminalColors.Color
    public let cursorColor: TerminalColors.Color
    /// The character under a block cursor.
    public let cursorText: TerminalColors.Color
    public let selectionForeground: TerminalColors.Color
    public let selectionBackground: TerminalColors.Color

    /// `Apple System Colors`, the Mac's panes in Dark Mode.
    public static let dark = Theme(
        palette: [
            0x1a1a1a, 0xcc372e, 0x26a439, 0xcdac08, 0x0869cb, 0x9647bf, 0x479ec2, 0x98989d,
            0x464646, 0xff453a, 0x32d74b, 0xffd60a, 0x0a84ff, 0xbf5af2, 0x76d6ff, 0xffffff,
        ].map(rgb),
        foreground: rgb(0xffffff), background: rgb(0x1e1e1e), cursorColor: rgb(0x98989d),
        cursorText: rgb(0xffffff), selectionForeground: rgb(0xffffff), selectionBackground: rgb(0x3f638b))

    /// `Apple System Colors Light`, the Mac's panes in Light Mode.
    public static let light = Theme(
        palette: [
            0x1a1a1a, 0xcc372e, 0x26a439, 0xcdac08, 0x0869cb, 0x9647bf, 0x479ec2, 0x98989d,
            0x464646, 0xff453a, 0x32d74b, 0xe5bc00, 0x0a84ff, 0xbf5af2, 0x69c9f2, 0xffffff,
        ].map(rgb),
        foreground: rgb(0x000000), background: rgb(0xfeffff), cursorColor: rgb(0x98989d),
        cursorText: rgb(0xffffff), selectionForeground: rgb(0x000000), selectionBackground: rgb(0xabd8ff))

    /// A colour written as the theme files write it.
    private static func rgb(_ hex: UInt32) -> TerminalColors.Color {
        TerminalColors.Color(red: UInt8(hex >> 16 & 0xFF), green: UInt8(hex >> 8 & 0xFF), blue: UInt8(hex & 0xFF))
    }
}
