import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins

// The pairing QR, drawn crisp: every module a whole number of pixels, dark
// on white whatever the appearance, which is what cameras read best.
extension NSImage {
    /// `text` as a QR code at most `side` points wide on a screen of `scale`
    /// pixels a point, to be shown at its own size. Nil when `text` is too
    /// long for one.
    static func qrCode(_ text: String, side: CGFloat, scale: CGFloat) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let code = filter.outputImage, code.extent.width > 0 else { return nil }
        let factor = max(1, (side * scale / code.extent.width).rounded(.down))
        let scaled = code.samplingNearest().transformed(by: CGAffineTransform(scaleX: factor, y: factor))
        guard let image = CIContext().createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(
            cgImage: image, size: NSSize(width: scaled.extent.width / scale, height: scaled.extent.height / scale))
    }
}
