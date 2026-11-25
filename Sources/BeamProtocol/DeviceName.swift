/// What a host or a device calls itself, for a person to read: one line, of
/// at most `maximumLength` bytes of UTF-8, and possibly nothing. The protocol
/// knows each end by its key, never by this.
///
/// It is read where someone decides what to trust: beside the question of
/// pairing with a host, and in the list a device is revoked from. One end of
/// that is always somebody else's to choose, so text that is too long, runs
/// over a line, or turns the direction of the text it is shown in is no
/// name.
public struct DeviceName: RawRepresentable, Hashable, Codable, Sendable, CustomStringConvertible {
    public static let maximumLength = 64

    public let rawValue: String

    /// Nil unless `rawValue` is a name as it stands. What another end sent
    /// is taken or refused, never mended, and this is how one is decoded.
    public init?(rawValue: String) {
        guard rawValue.utf8.count <= Self.maximumLength,
            !rawValue.unicodeScalars.contains(where: Self.reachesPastAName)
        else { return nil }
        self.rawValue = rawValue
    }

    /// As much of `text` as a name holds, for what this end calls itself:
    /// whatever breaks a line or turns the text is left out, and the rest is
    /// cut to fit at the last character that fits whole.
    public init(_ text: String) {
        var kept = ""
        for character in text where !character.unicodeScalars.contains(where: Self.reachesPastAName) {
            guard kept.utf8.count + character.utf8.count <= Self.maximumLength else { break }
            kept.append(character)
        }
        rawValue = kept
    }

    public var description: String { rawValue }

    /// Whether `scalar` changes more than the name it is in: it ends the
    /// line, or it turns the direction of whatever is written after it. The
    /// joiners an emoji is made of do neither.
    private static func reachesPastAName(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .lineSeparator, .paragraphSeparator: true
        default: scalar.properties.isBidiControl
        }
    }
}
