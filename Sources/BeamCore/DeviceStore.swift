import BeamProtocol
import Foundation

/// Where beam-serve keeps the devices it has paired with, as JSON only the
/// user can read or write: a key in it is all it takes to be let in as that
/// device. Reads and writes block, so callers keep them off the main thread.
public struct DeviceStore: Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    /// `devices.json` beside Beam's state file.
    public static var standard: DeviceStore {
        DeviceStore(url: StateFile.standard.url.deletingLastPathComponent().appending(path: "devices.json"))
    }

    /// The devices, none when nothing has been saved yet. Throws when the
    /// file cannot be read, and the caller then saves nothing: a list written
    /// over one that did not read would unpair every device in it.
    public func load() throws -> PairedDevices {
        guard FileManager.default.fileExists(atPath: url.path) else { return PairedDevices() }
        return try JSONDecoder().decode(PairedDevices.self, from: Data(contentsOf: url))
    }

    /// Replaces the file in one step, so a crash mid-write leaves the last
    /// complete list.
    public func save(_ devices: PairedDevices) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(devices).writeForOwnerOnly(to: url)
    }
}
