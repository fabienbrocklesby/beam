import CoreGraphics

extension Sprite {
    /// How a box drawing character's lines run from the cell's middle to
    /// each edge.
    struct Lines {
        enum Style {
            case none, light, heavy, double
        }

        var up = Style.none
        var right = Style.none
        var down = Style.none
        var left = Style.none
    }

    /// The box drawing characters made of straight lines from the middle, as
    /// Ghostty lists them.
    static let boxLines: [UInt32: Lines] = [
        0x2500: Lines(right: .light, left: .light),
        0x2501: Lines(right: .heavy, left: .heavy),
        0x2502: Lines(up: .light, down: .light),
        0x2503: Lines(up: .heavy, down: .heavy),
        0x250C: Lines(right: .light, down: .light),
        0x250D: Lines(right: .heavy, down: .light),
        0x250E: Lines(right: .light, down: .heavy),
        0x250F: Lines(right: .heavy, down: .heavy),
        0x2510: Lines(down: .light, left: .light),
        0x2511: Lines(down: .light, left: .heavy),
        0x2512: Lines(down: .heavy, left: .light),
        0x2513: Lines(down: .heavy, left: .heavy),
        0x2514: Lines(up: .light, right: .light),
        0x2515: Lines(up: .light, right: .heavy),
        0x2516: Lines(up: .heavy, right: .light),
        0x2517: Lines(up: .heavy, right: .heavy),
        0x2518: Lines(up: .light, left: .light),
        0x2519: Lines(up: .light, left: .heavy),
        0x251A: Lines(up: .heavy, left: .light),
        0x251B: Lines(up: .heavy, left: .heavy),
        0x251C: Lines(up: .light, right: .light, down: .light),
        0x251D: Lines(up: .light, right: .heavy, down: .light),
        0x251E: Lines(up: .heavy, right: .light, down: .light),
        0x251F: Lines(up: .light, right: .light, down: .heavy),
        0x2520: Lines(up: .heavy, right: .light, down: .heavy),
        0x2521: Lines(up: .heavy, right: .heavy, down: .light),
        0x2522: Lines(up: .light, right: .heavy, down: .heavy),
        0x2523: Lines(up: .heavy, right: .heavy, down: .heavy),
        0x2524: Lines(up: .light, down: .light, left: .light),
        0x2525: Lines(up: .light, down: .light, left: .heavy),
        0x2526: Lines(up: .heavy, down: .light, left: .light),
        0x2527: Lines(up: .light, down: .heavy, left: .light),
        0x2528: Lines(up: .heavy, down: .heavy, left: .light),
        0x2529: Lines(up: .heavy, down: .light, left: .heavy),
        0x252A: Lines(up: .light, down: .heavy, left: .heavy),
        0x252B: Lines(up: .heavy, down: .heavy, left: .heavy),
        0x252C: Lines(right: .light, down: .light, left: .light),
        0x252D: Lines(right: .light, down: .light, left: .heavy),
        0x252E: Lines(right: .heavy, down: .light, left: .light),
        0x252F: Lines(right: .heavy, down: .light, left: .heavy),
        0x2530: Lines(right: .light, down: .heavy, left: .light),
        0x2531: Lines(right: .light, down: .heavy, left: .heavy),
        0x2532: Lines(right: .heavy, down: .heavy, left: .light),
        0x2533: Lines(right: .heavy, down: .heavy, left: .heavy),
        0x2534: Lines(up: .light, right: .light, left: .light),
        0x2535: Lines(up: .light, right: .light, left: .heavy),
        0x2536: Lines(up: .light, right: .heavy, left: .light),
        0x2537: Lines(up: .light, right: .heavy, left: .heavy),
        0x2538: Lines(up: .heavy, right: .light, left: .light),
        0x2539: Lines(up: .heavy, right: .light, left: .heavy),
        0x253A: Lines(up: .heavy, right: .heavy, left: .light),
        0x253B: Lines(up: .heavy, right: .heavy, left: .heavy),
        0x253C: Lines(up: .light, right: .light, down: .light, left: .light),
        0x253D: Lines(up: .light, right: .light, down: .light, left: .heavy),
        0x253E: Lines(up: .light, right: .heavy, down: .light, left: .light),
        0x253F: Lines(up: .light, right: .heavy, down: .light, left: .heavy),
        0x2540: Lines(up: .heavy, right: .light, down: .light, left: .light),
        0x2541: Lines(up: .light, right: .light, down: .heavy, left: .light),
        0x2542: Lines(up: .heavy, right: .light, down: .heavy, left: .light),
        0x2543: Lines(up: .heavy, right: .light, down: .light, left: .heavy),
        0x2544: Lines(up: .heavy, right: .heavy, down: .light, left: .light),
        0x2545: Lines(up: .light, right: .light, down: .heavy, left: .heavy),
        0x2546: Lines(up: .light, right: .heavy, down: .heavy, left: .light),
        0x2547: Lines(up: .heavy, right: .heavy, down: .light, left: .heavy),
        0x2548: Lines(up: .light, right: .heavy, down: .heavy, left: .heavy),
        0x2549: Lines(up: .heavy, right: .light, down: .heavy, left: .heavy),
        0x254A: Lines(up: .heavy, right: .heavy, down: .heavy, left: .light),
        0x254B: Lines(up: .heavy, right: .heavy, down: .heavy, left: .heavy),
        0x2550: Lines(right: .double, left: .double),
        0x2551: Lines(up: .double, down: .double),
        0x2552: Lines(right: .double, down: .light),
        0x2553: Lines(right: .light, down: .double),
        0x2554: Lines(right: .double, down: .double),
        0x2555: Lines(down: .light, left: .double),
        0x2556: Lines(down: .double, left: .light),
        0x2557: Lines(down: .double, left: .double),
        0x2558: Lines(up: .light, right: .double),
        0x2559: Lines(up: .double, right: .light),
        0x255A: Lines(up: .double, right: .double),
        0x255B: Lines(up: .light, left: .double),
        0x255C: Lines(up: .double, left: .light),
        0x255D: Lines(up: .double, left: .double),
        0x255E: Lines(up: .light, right: .double, down: .light),
        0x255F: Lines(up: .double, right: .light, down: .double),
        0x2560: Lines(up: .double, right: .double, down: .double),
        0x2561: Lines(up: .light, down: .light, left: .double),
        0x2562: Lines(up: .double, down: .double, left: .light),
        0x2563: Lines(up: .double, down: .double, left: .double),
        0x2564: Lines(right: .double, down: .light, left: .double),
        0x2565: Lines(right: .light, down: .double, left: .light),
        0x2566: Lines(right: .double, down: .double, left: .double),
        0x2567: Lines(up: .light, right: .double, left: .double),
        0x2568: Lines(up: .double, right: .light, left: .light),
        0x2569: Lines(up: .double, right: .double, left: .double),
        0x256A: Lines(up: .light, right: .double, down: .light, left: .double),
        0x256B: Lines(up: .double, right: .light, down: .double, left: .light),
        0x256C: Lines(up: .double, right: .double, down: .double, left: .double),
        0x2574: Lines(left: .light),
        0x2575: Lines(up: .light),
        0x2576: Lines(right: .light),
        0x2577: Lines(down: .light),
        0x2578: Lines(left: .heavy),
        0x2579: Lines(up: .heavy),
        0x257A: Lines(right: .heavy),
        0x257B: Lines(down: .heavy),
        0x257C: Lines(right: .heavy, left: .light),
        0x257D: Lines(up: .light, down: .heavy),
        0x257E: Lines(right: .light, left: .heavy),
        0x257F: Lines(up: .heavy, down: .light),
    ]
}

extension Sprite.Cell {
    /// A box drawing character, U+2500 to U+257F.
    func boxDrawing(_ codepoint: UInt32) -> CGPath? {
        switch codepoint {
        case 0x2504...0x250B:
            // Three dashes, then four: across, down, each light, then heavy.
            let index = Int(codepoint - 0x2504)
            return dashes(
                index < 4 ? 3 : 4, isVertical: index % 4 >= 2, thickness: index.isMultiple(of: 2) ? line : 2 * line,
                gap: max(4, line))
        case 0x254C...0x254F:
            // Two dashes: across, down, each light, then heavy.
            let index = Int(codepoint - 0x254C)
            return dashes(
                2, isVertical: index >= 2, thickness: index.isMultiple(of: 2) ? line : 2 * line,
                gap: index == 0 ? line : 2 * line)
        case 0x256D...0x2570:
            let corners: [Sprite.Edges] = [[.down, .right], [.down, .left], [.up, .left], [.up, .right]]
            return arc(to: corners[Int(codepoint - 0x256D)])
        case 0x2571:
            return diagonal(isRising: true)
        case 0x2572:
            return diagonal(isRising: false)
        case 0x2573:
            return diagonal(isRising: true).union(diagonal(isRising: false))
        default:
            return Sprite.boxLines[codepoint].map(lines)
        }
    }

    /// The top of a light line across the cell's middle, and the left of one
    /// down it.
    private var across: Int { max(0, height - line) / 2 }
    private var down: Int { max(0, width - line) / 2 }

    /// Each line from its edge to where it meets the others in the middle:
    /// light, heavy at twice the thickness, or double, two light lines a
    /// light line apart.
    private func lines(_ lines: Sprite.Lines) -> CGPath {
        let heavy = 2 * line
        let lightTop = across
        let lightBottom = lightTop + line
        let heavyTop = max(0, height - heavy) / 2
        let heavyBottom = heavyTop + heavy
        let doubleTop = max(0, lightTop - line)
        let doubleBottom = lightBottom + line
        let lightLeft = down
        let lightRight = lightLeft + line
        let heavyLeft = max(0, width - heavy) / 2
        let heavyRight = heavyLeft + heavy
        let doubleLeft = max(0, lightLeft - line)
        let doubleRight = lightRight + line

        let upBottom = stop(
            crossing: lines.left, lines.right, from: lines.up, facing: lines.down,
            past: (heavyBottom, doubleBottom, lightBottom), short: lightTop)
        let downTop = stop(
            crossing: lines.left, lines.right, from: lines.down, facing: lines.up,
            past: (heavyTop, doubleTop, lightTop), short: lightBottom)
        let leftRight = stop(
            crossing: lines.up, lines.down, from: lines.left, facing: lines.right,
            past: (heavyRight, doubleRight, lightRight), short: lightLeft)
        let rightLeft = stop(
            crossing: lines.up, lines.down, from: lines.right, facing: lines.left,
            past: (heavyLeft, doubleLeft, lightLeft), short: lightRight)

        let path = CGMutablePath()
        func box(_ left: Int, _ top: Int, _ right: Int, _ bottom: Int) {
            if right > left, bottom > top {
                path.addRect(CGRect(x: left, y: top, width: right - left, height: bottom - top))
            }
        }
        switch lines.up {
        case .none: break
        case .light: box(lightLeft, 0, lightRight, upBottom)
        case .heavy: box(heavyLeft, 0, heavyRight, upBottom)
        case .double:
            box(doubleLeft, 0, lightLeft, lines.left == .double ? lightTop : upBottom)
            box(lightRight, 0, doubleRight, lines.right == .double ? lightTop : upBottom)
        }
        switch lines.right {
        case .none: break
        case .light: box(rightLeft, lightTop, width, lightBottom)
        case .heavy: box(rightLeft, heavyTop, width, heavyBottom)
        case .double:
            box(lines.up == .double ? lightRight : rightLeft, doubleTop, width, lightTop)
            box(lines.down == .double ? lightRight : rightLeft, lightBottom, width, doubleBottom)
        }
        switch lines.down {
        case .none: break
        case .light: box(lightLeft, downTop, lightRight, height)
        case .heavy: box(heavyLeft, downTop, heavyRight, height)
        case .double:
            box(doubleLeft, lines.left == .double ? lightBottom : downTop, lightLeft, height)
            box(lightRight, lines.right == .double ? lightBottom : downTop, doubleRight, height)
        }
        switch lines.left {
        case .none: break
        case .light: box(0, lightTop, leftRight, lightBottom)
        case .heavy: box(0, heavyTop, leftRight, heavyBottom)
        case .double:
            box(0, doubleTop, lines.up == .double ? lightLeft : leftRight, lightTop)
            box(0, lightBottom, lines.down == .double ? lightLeft : leftRight, doubleBottom)
        }
        return path
    }

    /// Where a line from one edge stops in the middle, given the two lines
    /// it meets there and the line opposite it: past a heavy line, past the
    /// lines when they differ or it runs on through, short of two equal lines
    /// it ends against.
    private func stop(
        crossing first: Sprite.Lines.Style, _ second: Sprite.Lines.Style, from style: Sprite.Lines.Style,
        facing opposite: Sprite.Lines.Style, past: (heavy: Int, double: Int, light: Int), short: Int
    ) -> Int {
        if first == .heavy || second == .heavy {
            return past.heavy
        }
        if first != second || opposite == style {
            return first == .double || second == .double ? past.double : past.light
        }
        return first == .none ? past.light : short
    }

    /// A light line from one edge's middle to another's, curving through
    /// a quarter of the cell's middle, its ends where a straight line's
    /// would be. The curve stops at the cell's edge where the radius
    /// would take it past, so the path never turns back on itself.
    private func arc(to edges: Sprite.Edges) -> CGPath {
        let middle = CGPoint(x: CGFloat(down) + CGFloat(line) / 2, y: CGFloat(across) + CGFloat(line) / 2)
        let radius = CGFloat(min(width, height)) / 2
        let pull: CGFloat = 0.25
        let vertical: CGFloat = edges.contains(.up) ? -1 : 1
        let horizontal: CGFloat = edges.contains(.left) ? -1 : 1
        let path = CGMutablePath()
        path.move(to: CGPoint(x: middle.x, y: edges.contains(.up) ? 0 : CGFloat(height)))
        path.addLine(to: CGPoint(x: middle.x, y: min(max(0, middle.y + vertical * radius), CGFloat(height))))
        path.addCurve(
            to: CGPoint(x: min(max(0, middle.x + horizontal * radius), CGFloat(width)), y: middle.y),
            control1: CGPoint(x: middle.x, y: middle.y + vertical * pull * radius),
            control2: CGPoint(x: middle.x + horizontal * pull * radius, y: middle.y))
        path.addLine(to: CGPoint(x: edges.contains(.left) ? 0 : CGFloat(width), y: middle.y))
        return path.copy(strokingWithWidth: CGFloat(line), lineCap: .butt, lineJoin: .miter, miterLimit: 10)
    }

    /// `count` dashes of a line across the cell's middle or down it, spaced
    /// so that a run of them keeps one rhythm: across, with half a gap at
    /// each end; down, with a whole gap at the bottom, which meets a solid
    /// line below better. The gaps take half the cell at most, and the pixels
    /// left over go to the dashes. A cell too small for them gets a solid
    /// light line.
    private func dashes(_ count: Int, isVertical: Bool, thickness: Int, gap: Int) -> CGPath {
        let length = isVertical ? height : width
        guard length >= 2 * count else {
            return lines(
                isVertical ? Sprite.Lines(up: .light, down: .light) : Sprite.Lines(right: .light, left: .light))
        }
        let gap = min(gap, length / (2 * count))
        let dashes = length - count * gap
        let middle = isVertical ? max(0, width - thickness) / 2 : max(0, height - thickness) / 2
        var extra = dashes % count
        var start = isVertical ? 0 : gap / 2
        let path = CGMutablePath()
        for _ in 0..<count {
            var end = start + dashes / count
            if extra > 0 {
                extra -= 1
                end += 1
            }
            path.addRect(
                isVertical
                    ? CGRect(x: middle, y: start, width: thickness, height: end - start)
                    : CGRect(x: start, y: middle, width: end - start, height: thickness))
            start = end + gap
        }
        return path
    }

    /// A light line from corner to corner, rising to the right or falling,
    /// run on past the corners a little along its own slope so that a run
    /// of them meets.
    private func diagonal(isRising: Bool) -> CGPath {
        let width = CGFloat(width)
        let height = CGFloat(height)
        let slope = CGSize(width: min(1, width / height) / 2, height: min(1, height / width) / 2)
        let top = CGPoint(x: isRising ? width + slope.width : -slope.width, y: -slope.height)
        let bottom = CGPoint(x: isRising ? -slope.width : width + slope.width, y: height + slope.height)
        let path = CGMutablePath()
        path.addLines(between: [top, bottom])
        return path.copy(strokingWithWidth: CGFloat(line), lineCap: .butt, lineJoin: .miter, miterLimit: 10)
    }
}
