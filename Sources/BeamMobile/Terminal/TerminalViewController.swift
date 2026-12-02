import BeamProtocol
import BeamRenderer
import BeamTerminal
import CoreText
import UIKit
import os

/// The terminal, filling the screen down to the keyboard.
final class TerminalViewController: UIViewController {
    /// The Mac's panes' default size.
    private static let fontSize: CGFloat = 13
    /// What the phone keeps of a session above its screen.
    private static let scrollbackBytes = 2_000_000

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let font =
            TerminalFont.bundled(size: Self.fontSize)
            ?? {
                Logger.app.error("The bundled fonts are missing: drawing in Menlo")
                return TerminalFont(CTFontCreateWithName("Menlo" as CFString, Self.fontSize, nil))
            }()
        let terminal: Terminal
        do {
            terminal = try Terminal(
                size: WindowSize(columns: 80, rows: 24, width: 0, height: 0), scrollbackBytes: Self.scrollbackBytes)
        } catch {
            Logger.app.error("No terminal: \(error)")
            return
        }
        let terminalView = TerminalView(terminal: terminal, font: font)
        terminalView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(terminalView)
        // The view reaches the screen's bottom edge when no keyboard shows,
        // and keeps its grid inside the safe area itself.
        view.keyboardLayoutGuide.usesBottomSafeArea = false
        NSLayoutConstraint.activate([
            terminalView.topAnchor.constraint(equalTo: view.topAnchor),
            terminalView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            terminalView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            terminalView.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
        ])
    }
}
