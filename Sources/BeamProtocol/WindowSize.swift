/// A terminal's size in cells and pixels, as `TIOCGWINSZ` reports it. In an
/// attach header and a resize frame it is four little-endian `UInt16`s:
/// columns, rows, width, height. In a control message it is those four by
/// name.
public struct WindowSize: Codable, Equatable, Sendable {
    public enum Failure: Error, Equatable {
        case malformed
    }

    public static let byteCount = 8

    /// The largest grid a session takes: more than a wall of displays shows
    /// in the smallest type anyone reads. A terminal keeps eight bytes a
    /// cell, so this costs a host 16MB, where the largest size that can be
    /// written, 65535 by 65535, would cost it 34GB.
    public static let largestColumns: UInt16 = 2000
    public static let largestRows: UInt16 = 1000

    public var columns: UInt16
    public var rows: UInt16
    public var width: UInt16
    public var height: UInt16

    public init(columns: UInt16, rows: UInt16, width: UInt16, height: UInt16) {
        self.columns = columns
        self.rows = rows
        self.width = width
        self.height = height
    }

    public init(bytes: some Collection<UInt8>) throws(Failure) {
        guard bytes.count == Self.byteCount else { throw .malformed }
        let values = stride(from: 0, to: Self.byteCount, by: 2).map { offset in
            let low = bytes[bytes.index(bytes.startIndex, offsetBy: offset)]
            let high = bytes[bytes.index(bytes.startIndex, offsetBy: offset + 1)]
            return UInt16(low) | UInt16(high) << 8
        }
        self.init(columns: values[0], rows: values[1], width: values[2], height: values[3])
    }

    /// This size with no more columns and rows than a session takes. Its
    /// pixels are left as they are: they are only ever reported.
    public var bounded: WindowSize {
        WindowSize(
            columns: min(columns, Self.largestColumns), rows: min(rows, Self.largestRows), width: width,
            height: height)
    }

    public var bytes: [UInt8] {
        [columns, rows, width, height].flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }
    }
}
