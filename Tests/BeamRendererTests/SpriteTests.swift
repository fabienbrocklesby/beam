import CoreGraphics
import CoreText
import Testing

@testable import BeamRenderer

struct SpriteTests {
    private let font = CTFontCreateWithName("Menlo" as CFString, 13, nil)

    /// Nothing leaves its cell, so the clip a sprite is drawn in hides
    /// nothing. The diagonals and the thin Powerline arrows are left out:
    /// they are stroked along and past the cell's edges, as Ghostty draws
    /// them.
    @Test(arguments: [1.0, 2.0, 3.0])
    func aSpriteStaysInItsCell(scale: CGFloat) throws {
        let metrics = CellMetrics(font: font, scale: scale)
        let cell = CGRect(x: 0, y: 0, width: metrics.width, height: metrics.height)
        let codepoints = Array(0x2500...0x2570) + Array(0x2574...0x259F) + [0xE0B0, 0xE0B2]
        let outside = try codepoints.filter { codepoint in
            let scalar = try #require(Unicode.Scalar(UInt32(codepoint)))
            guard let sprite = Sprite(scalar, metrics: metrics, scale: scale) else { return false }
            return !cell.insetBy(dx: -0.001, dy: -0.001).contains(sprite.path.boundingBoxOfPath)
        }
        #expect(outside.map { String($0, radix: 16) }.isEmpty)
    }
}
