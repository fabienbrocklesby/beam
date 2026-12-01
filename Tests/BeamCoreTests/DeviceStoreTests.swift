import BeamCore
import BeamProtocol
import Foundation
import Testing

struct DeviceStoreTests {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: DeviceStore { DeviceStore(url: folder.appendingPathComponent("Beam/devices.json")) }

    func makeDevices(_ names: String...) -> PairedDevices {
        var devices = PairedDevices()
        for (index, name) in names.enumerated() {
            let date = Date(timeIntervalSinceReferenceDate: 800_000_000 + Double(index))
            devices.add(
                PairedDevice(
                    key: NoiseHandshake.PrivateKey().publicKey, name: DeviceName(name), added: date, lastSeen: date))
        }
        return devices
    }

    func permissions(of url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try #require(attributes[.posixPermissions] as? Int)
    }

    @Test func noFileIsNoDevices() throws {
        #expect(try store.load() == PairedDevices())
    }

    @Test func savedDevicesLoadBackIntoAFolderItCreated() throws {
        let devices = makeDevices("phone", "tablet")
        try store.save(devices)
        #expect(try store.load() == devices)

        let fewer = makeDevices("phone")
        try store.save(fewer)
        #expect(try store.load() == fewer)
    }

    /// A paired device's key is all it takes to be let in as that device,
    /// so nobody else on the Mac may swap one in, nor read who is paired.
    @Test func theFileIsTheUsersAloneEvenOverALeftoverOneThatWasNot() throws {
        let leftover = store.url.appendingPathExtension("new")
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent("Beam"), withIntermediateDirectories: true)
        try Data("old".utf8).write(to: leftover)
        try FileManager.default.setAttributes([.posixPermissions: 0o666], ofItemAtPath: leftover.path)

        try store.save(makeDevices("phone"))
        #expect(try permissions(of: store.url) == 0o600)
        #expect(!FileManager.default.fileExists(atPath: leftover.path))
    }

    @Test func anUnreadableFileThrowsAndIsLeftAsItWas() throws {
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent("Beam"), withIntermediateDirectories: true)
        let garbage = Data("{ not json".utf8)
        try garbage.write(to: store.url)
        #expect(throws: (any Error).self) { try store.load() }
        #expect(try Data(contentsOf: store.url) == garbage)
    }
}
