import Foundation

/// Names a pane and the session that runs in it. Stable for the pane's
/// lifetime and across relaunches. Exported to the pane's processes as
/// `BEAM_PANE_ID`.
public struct PaneID: Hashable, Codable, Sendable, CustomStringConvertible {
    public let uuid: UUID

    public init(uuid: UUID = UUID()) {
        self.uuid = uuid
    }

    public init(from decoder: any Decoder) throws {
        uuid = try decoder.singleValueContainer().decode(UUID.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(uuid)
    }

    public var description: String { uuid.uuidString }
}
