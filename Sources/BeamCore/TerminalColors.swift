/// The text and background colours of whoever a session is shown to, which a
/// program asks its terminal for with OSC 10 and 11.
public struct TerminalColors: Codable, Equatable, Sendable {
    public var foreground: ReplaySequence.Color
    public var background: ReplaySequence.Color

    public init(foreground: ReplaySequence.Color, background: ReplaySequence.Color) {
        self.foreground = foreground
        self.background = background
    }
}
