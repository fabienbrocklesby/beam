import BeamRenderer
import CoreGraphics
import Foundation

extension TerminalFont {
    /// JetBrains Mono with the Symbols Nerd Font behind it, from the app's
    /// bundle: the Mac's panes' default. Nil when the bundle lacks them.
    static func bundled(size: CGFloat) -> TerminalFont? {
        let bundle = Bundle.main
        guard let upright = bundle.url(forResource: "JetBrainsMono", withExtension: "ttf"),
            let italic = bundle.url(forResource: "JetBrainsMono-Italic", withExtension: "ttf"),
            let symbols = bundle.url(forResource: "SymbolsNerdFont-Regular", withExtension: "ttf")
        else {
            return nil
        }
        return TerminalFont(upright: upright, italic: italic, fallback: symbols, size: size)
    }
}
