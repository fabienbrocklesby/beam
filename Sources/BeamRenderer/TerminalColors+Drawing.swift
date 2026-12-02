import BeamProtocol
import CoreGraphics

extension TerminalColors.Color {
    public var cgColor: CGColor {
        CGColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1)
    }

    /// Halfway to `other`: faint text on its background, as Ghostty draws it
    /// at its default opacity.
    func halfway(to other: Self) -> Self {
        Self(
            red: UInt8((Int(red) + Int(other.red)) / 2), green: UInt8((Int(green) + Int(other.green)) / 2),
            blue: UInt8((Int(blue) + Int(other.blue)) / 2))
    }
}
