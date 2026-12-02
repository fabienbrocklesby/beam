import BeamProtocol
import BeamTerminal
import Foundation
import Testing

/// Holds Beam's two themes to the files the Mac's panes take them from, in
/// the Ghostty build the app bundles, so the phone shows what the Mac does.
struct ThemeTests {
    typealias Color = TerminalColors.Color

    private static let themes = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "vendor/ghostty/zig-out/share/ghostty/themes")

    /// A theme file's colours by key, a palette entry's as `palette N`.
    private func colors(inThemeNamed name: String) throws -> [String: Color] {
        let text = try String(contentsOf: Self.themes.appending(path: name), encoding: .utf8)
        var colors: [String: Color] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "=").map { $0.trimmingCharacters(in: .whitespaces) }
            let key = parts.dropLast().joined(separator: " ")
            let hex = try #require(parts.last.flatMap { UInt32($0.dropFirst(), radix: 16) }, "\(line)")
            colors[key] = Color(
                red: UInt8(hex >> 16 & 0xFF), green: UInt8(hex >> 8 & 0xFF), blue: UInt8(hex & 0xFF))
        }
        return colors
    }

    @Test(arguments: [("Apple System Colors", Theme.dark), ("Apple System Colors Light", Theme.light)])
    func eachThemeIsTheMacsOwn(name: String, theme: Theme) throws {
        let file = try colors(inThemeNamed: name)
        #expect(theme.palette == (0..<16).map { file["palette \($0)"] })
        #expect(theme.foreground == file["foreground"])
        #expect(theme.background == file["background"])
        #expect(theme.cursorColor == file["cursor-color"])
        #expect(theme.cursorText == file["cursor-text"])
        #expect(theme.selectionForeground == file["selection-foreground"])
        #expect(theme.selectionBackground == file["selection-background"])
        // Nothing in the file that the theme leaves out.
        #expect(file.count == 22)
    }
}
