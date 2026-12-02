import BeamProtocol
import BeamRenderer
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

/// A grid's worth of pixels at a scale, which a renderer draws into and a
/// test reads back at cells.
struct Bitmap {
    typealias Color = TerminalColors.Color

    let context: CGContext
    let metrics: CellMetrics
    let scale: CGFloat

    init(columns: Int, rows: Int, metrics: CellMetrics, scale: CGFloat) throws {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        context = try #require(
            CGContext(
                data: nil, width: Int((CGFloat(columns) * metrics.width * scale).rounded()),
                height: Int((CGFloat(rows) * metrics.height * scale).rounded()), bitsPerComponent: 8, bytesPerRow: 0,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
        context.scaleBy(x: scale, y: scale)
        self.metrics = metrics
        self.scale = scale
    }

    /// The colour of a pixel, counted from the top left. Every pixel a
    /// renderer drew is opaque, so no unpremultiplying.
    func pixel(x: Int, y: Int) -> Color? {
        guard let data = context.data, (0..<context.width).contains(x), (0..<context.height).contains(y) else {
            return nil
        }
        let offset = y * context.bytesPerRow + x * 4
        return Color(
            red: data.load(fromByteOffset: offset + 2, as: UInt8.self),
            green: data.load(fromByteOffset: offset + 1, as: UInt8.self),
            blue: data.load(fromByteOffset: offset, as: UInt8.self))
    }

    /// Every pixel, top row first.
    var pixels: [Color?] {
        (0..<context.height).flatMap { y in (0..<context.width).map { x in pixel(x: x, y: y) } }
    }

    /// The colour at `point`, in points from the top left of a cell, or at
    /// the cell's middle.
    func color(column: Int, row: Int, at point: CGPoint? = nil) -> Color? {
        let point = point ?? CGPoint(x: metrics.width / 2, y: metrics.height / 2)
        return pixel(
            x: Int(((CGFloat(column) * metrics.width + point.x) * scale).rounded(.down)),
            y: Int(((CGFloat(row) * metrics.height + point.y) * scale).rounded(.down)))
    }

    /// The pixels of `columns` cells from `column` whose colour is not
    /// `background`'s, in the band `from` to `to` points below the cells'
    /// top (the whole cell by default).
    func ink(
        column: Int, row: Int, columns: Int = 1, from top: CGFloat = 0, to bottom: CGFloat? = nil,
        against background: Color
    ) -> Int {
        let left = Int((CGFloat(column) * metrics.width * scale).rounded())
        let right = Int((CGFloat(column + columns) * metrics.width * scale).rounded())
        let first = Int(((CGFloat(row) * metrics.height + top) * scale).rounded())
        let last = Int(((CGFloat(row) * metrics.height + (bottom ?? metrics.height)) * scale).rounded())
        var count = 0
        for y in first..<last {
            for x in left..<right where !Self.isClose(pixel(x: x, y: y), background, within: 8) {
                count += 1
            }
        }
        return count
    }

    /// Paints every pixel, so a test can tell the rows a draw touched.
    func fill(_ color: Color) {
        context.setFillColor(
            CGColor(
                srgbRed: CGFloat(color.red) / 255, green: CGFloat(color.green) / 255, blue: CGFloat(color.blue) / 255,
                alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: CGFloat(context.width) / scale, height: CGFloat(context.height) / scale))
    }

    /// Writes the pixels as a PNG in a folder of the system's temporary
    /// directory, to read by eye.
    @discardableResult
    func writePNG(named name: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(
            path: "BeamRendererTests", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "\(name).png")
        let image = try #require(context.makeImage())
        let destination = try #require(
            CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
        return url
    }

    static func isClose(_ color: Color?, _ other: Color, within tolerance: Int = 2) -> Bool {
        guard let color else { return false }
        return abs(Int(color.red) - Int(other.red)) <= tolerance
            && abs(Int(color.green) - Int(other.green)) <= tolerance
            && abs(Int(color.blue) - Int(other.blue)) <= tolerance
    }
}
