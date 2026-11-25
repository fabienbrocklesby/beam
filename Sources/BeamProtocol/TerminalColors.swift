/// The text and background colours of whoever a session is shown to, which a
/// program asks its terminal for with OSC 10 and 11.
public struct TerminalColors: Codable, Equatable, Sendable {
    public struct Color: Codable, Equatable, Sendable {
        public var red: UInt8
        public var green: UInt8
        public var blue: UInt8

        public init(red: UInt8, green: UInt8, blue: UInt8) {
            self.red = red
            self.green = green
            self.blue = blue
        }
    }

    public var foreground: Color
    public var background: Color

    public init(foreground: Color, background: Color) {
        self.foreground = foreground
        self.background = background
    }
}
