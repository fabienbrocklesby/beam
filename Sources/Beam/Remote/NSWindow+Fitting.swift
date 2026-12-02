import AppKit

// Windows whose content changes height: Remote Access as a row comes and
// goes, and Pair a Device from the QR to a line of text.
extension NSWindow {
    /// Takes the smallest size its content fits, keeping its top edge where
    /// it is, as a sheet and a window in a stack of others both expect.
    func fitToContent() {
        guard let content = contentView else { return }
        content.layoutSubtreeIfNeeded()
        var frame = frameRect(forContentRect: NSRect(origin: .zero, size: content.fittingSize))
        frame.origin = NSPoint(x: self.frame.minX, y: self.frame.maxY - frame.height)
        setFrame(frame, display: true, animate: isVisible)
    }
}
