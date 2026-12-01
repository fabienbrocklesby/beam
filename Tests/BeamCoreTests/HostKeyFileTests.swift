import BeamCore
import BeamProtocol
import Foundation
import Testing

struct HostKeyFileTests {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var file: HostKeyFile { HostKeyFile(url: folder.appendingPathComponent("Beam/host-key")) }

    @Test func theFirstLoadMakesTheKeyForTheUserAloneAndEveryLoadAfterGivesItBack() throws {
        let made = try file.loadOrCreate()
        let attributes = try FileManager.default.attributesOfItem(atPath: file.url.path)
        #expect(attributes[.posixPermissions] as? Int == 0o600)
        #expect(try file.loadOrCreate().rawRepresentation == made.rawRepresentation)
    }

    /// Every paired device holds the host to its key, so a new one in place
    /// of a file that did not read would unpair them all.
    @Test func aKeyThatCannotBeReadThrowsAndIsNeverReplaced() throws {
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent("Beam"), withIntermediateDirectories: true)
        let cut = Data([1, 2, 3])
        try cut.write(to: file.url)
        #expect(throws: (any Error).self) { try file.loadOrCreate() }
        #expect(try Data(contentsOf: file.url) == cut)
    }
}
