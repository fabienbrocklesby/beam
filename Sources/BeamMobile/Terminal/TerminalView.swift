import BeamProtocol
import BeamRenderer
import BeamTerminal
import UIKit

/// A terminal's screen, drawn by Beam's renderer: as many cells as fit in the
/// safe area, centred across it from its top, and the background everywhere
/// else.
///
/// The terminal's size is its owner's to set (`resize(to:)`): a session's
/// is the host's, which says it in order with the output either side of it.
/// The view says what fits it through `onResize`.
///
/// UIKit hands `draw(_:)` the whole view whatever was invalidated, so a frame
/// draws every row, and one is asked for only when a read finds a row to
/// draw.
final class TerminalView: UIView {
    let terminal: Terminal
    /// Told the grid that fits each time the view's bounds give a new one.
    var onResize: ((WindowSize) -> Void)?
    /// Told what is typed, as the bytes a terminal is sent.
    var onInput: (([UInt8]) -> Void)?

    private let font: TerminalFont
    /// Made at the screen's scale once the view is on one.
    private var renderer: TerminalRenderer?
    private var scale: CGFloat = 0
    /// Nil until the view first knows whether it is in light or dark mode.
    private var theme: Theme?
    private var gridSize: WindowSize?
    /// What the terminal showed at its last read, which the next frame
    /// draws.
    private var viewport: Viewport?

    init(terminal: Terminal, font: TerminalFont) {
        self.terminal = terminal
        self.font = font
        super.init(frame: .zero)
        isOpaque = true
        clearsContextBeforeDrawing = false
        contentMode = .redraw
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitDisplayScale.self]) {
            (view: TerminalView, _: UITraitCollection) in
            view.setNeedsLayout()
        }
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(showKeyboard)))
        // A program's hold on the screen (synchronized output) that begins
        // before the terminal's first read is read live, so read at once.
        read()
    }

    required init?(coder: NSCoder) {
        nil
    }

    override var canBecomeFirstResponder: Bool { true }

    @objc private func showKeyboard() {
        becomeFirstResponder()
    }

    /// Shows a program's output.
    func write(_ bytes: UnsafeRawBufferPointer) {
        terminal.write(bytes)
        read()
    }

    /// Lays the terminal out at `size`, whether or not it fits the view.
    func resize(to size: WindowSize) {
        terminal.resize(size)
        read()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        applyTraits()
        resizeGrid()
        read()
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        setNeedsLayout()
        // The grid moves with the insets even when its size does not change.
        setNeedsDisplay()
    }

    /// A renderer at the screen's scale, and the theme of light or dark mode
    /// in it and the terminal.
    private func applyTraits() {
        let scale = traitCollection.displayScale
        guard scale > 0 else { return }
        if scale != self.scale {
            renderer = TerminalRenderer(font: font, scale: scale)
            self.scale = scale
            theme = nil
        }
        let theme: Theme = traitCollection.userInterfaceStyle == .dark ? .dark : .light
        if theme != self.theme {
            self.theme = theme
            terminal.setTheme(theme)
            renderer?.setTheme(theme)
        }
    }

    private func resizeGrid() {
        guard let metrics = renderer?.metrics else { return }
        let area = bounds.inset(by: safeAreaInsets)
        let columns = max(1, Int(area.width / metrics.width))
        let rows = max(1, Int(area.height / metrics.height))
        let size = WindowSize(
            columns: UInt16(clamping: columns), rows: UInt16(clamping: rows),
            width: UInt16(clamping: Int((CGFloat(columns) * metrics.width * scale).rounded())),
            height: UInt16(clamping: Int((CGFloat(rows) * metrics.height * scale).rounded())))
        guard size != gridSize else { return }
        gridSize = size
        onResize?(size)
    }

    /// Reads what the terminal shows, and asks for a frame when a row of it
    /// is to be drawn.
    private func read() {
        guard let viewport = terminal.readViewport() else { return }
        self.viewport = viewport
        if renderer?.changedRows(in: viewport).isEmpty == false {
            setNeedsDisplay()
        }
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext(), let renderer, let viewport else { return }
        let area = bounds.inset(by: safeAreaInsets)
        let width = CGFloat(viewport.rows.first?.cells.count ?? 0) * renderer.metrics.width
        // What the columns leave is split between the sides, as Ghostty
        // balances its padding. The rows stay at the top, so the text holds
        // still while the keyboard moves the bottom.
        let grid = CGRect(
            x: area.minX + max(0, (area.width - width) / 2), y: area.minY, width: width,
            height: CGFloat(viewport.rows.count) * renderer.metrics.height)
        // Everything but the grid, a pixel past the bounds and a pixel under
        // the grid's edges, so no pixel is left half covered: bounds that are
        // not whole pixels leave one at their edges, and the renderer moves
        // the grid onto whole pixels, up to half a pixel from here. The grid's
        // rows cover what this fills under them.
        let pixel = 1 / scale
        context.setFillColor(viewport.background.cgColor)
        context.addRect(bounds.insetBy(dx: -pixel, dy: -pixel))
        context.addRect(grid.insetBy(dx: pixel, dy: pixel))
        context.fillPath(using: .evenOdd)
        // The renderer's y runs up from the grid's bottom.
        context.translateBy(x: grid.minX, y: grid.maxY)
        context.scaleBy(x: 1, y: -1)
        renderer.draw(viewport, in: context)
    }
}
