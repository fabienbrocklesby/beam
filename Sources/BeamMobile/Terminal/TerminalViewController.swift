import BeamProtocol
import BeamRenderer
import BeamTerminal
import CoreText
import UIKit
import os

/// A session on the Mac, streamed into a terminal filling the screen down to
/// the keyboard. Its view of the session opens once the view knows what
/// fits, and closes as it goes.
final class TerminalViewController: UIViewController {
    /// The Mac's panes' default size.
    private static let fontSize: CGFloat = 13
    /// What the phone keeps of a session above its screen.
    private static let scrollbackBytes = 2_000_000
    /// The rows of scrollback a view asks for: enough to read back a little,
    /// well under what beam-serve lets a stream hold in flight.
    private static let scrollbackRows = 500

    private let pane: PaneID
    private let connection: HostConnection
    private var terminalView: TerminalView?
    private var takeOver: UIBarButtonItem?
    private var isViewing = false
    /// Set once the session's shell has exited: what it last showed stays.
    private var hasEnded = false

    init(pane: PaneID, title: String, connection: HostConnection) {
        self.pane = pane
        self.connection = connection
        super.init(nibName: nil, bundle: nil)
        self.title = title
        navigationItem.largeTitleDisplayMode = .never
    }

    required init?(coder: NSCoder) {
        nil
    }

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
        // Shown while another viewer or a Mac pane decides the size.
        takeOver = UIBarButtonItem(
            title: "Take Over", primaryAction: UIAction { [weak self] _ in self?.connection.claim() })
        terminalView.onResize = { [weak self] size in self?.fit(size) }
        terminalView.onInput = { [weak self] input in self?.connection.type(input) }
        connection.onView = { [weak self] event in self?.heard(event) }
        self.terminalView = terminalView
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard isMovingFromParent || isBeingDismissed else { return }
        connection.onView = nil
        connection.closeView()
    }

    /// The view's new grid: the size of a view to open, or the phone's new
    /// one for the view that is.
    private func fit(_ size: WindowSize) {
        guard isViewing else {
            isViewing = true
            connection.view(pane, size: size, colors: colors, scrollback: Self.scrollbackRows)
            return
        }
        connection.resize(to: size)
    }

    /// The theme's own text and background, which a program that asks is
    /// told while the phone owns the size.
    private var colors: TerminalColors {
        let theme: Theme = traitCollection.userInterfaceStyle == .dark ? .dark : .light
        return TerminalColors(foreground: theme.foreground, background: theme.background)
    }

    private func heard(_ event: HostLink.Event) {
        switch event {
        case .view(.output(let bytes)):
            bytes.withUnsafeBytes { terminalView?.write($0) }
        case .view(.resized(let size, let isOwner)):
            terminalView?.resize(to: size)
            navigationItem.rightBarButtonItem = isOwner ? nil : takeOver
        case .view(.ended):
            hasEnded = true
            title = "Ended"
            navigationItem.rightBarButtonItem = nil
        case .viewClosed:
            // Cut off rather than over: back to the list, which says why.
            guard !hasEnded else { return }
            navigationController?.popViewController(animated: true)
        case .sessions, .refused:
            break
        }
    }
}
