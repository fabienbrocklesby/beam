import BeamCore
import Foundation
import Testing

struct ServeBuildTests {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    func helper(_ contents: String, at name: String) throws -> URL {
        let url = folder.appending(path: name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
        return url
    }

    @Test func theSameFileIsTheSameBuildAndARebuiltOneIsNot() throws {
        let helper = try helper("one", at: "beam-serve")
        let running = try ServeBuild(executable: helper)
        #expect(try ServeBuild(executable: helper) == running)
        #expect(running.hash.count == 64)

        try Data("two".utf8).write(to: helper)
        let rebuilt = try ServeBuild(executable: helper)
        #expect(rebuilt.path == running.path)
        #expect(rebuilt != running)
    }

    /// launchd runs the file a link names, so the link is not the place.
    @Test func aLinkIsTheBuildItNames() throws {
        let helper = try helper("one", at: "beam-serve")
        let link = folder.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: helper)
        #expect(try ServeBuild(executable: link) == ServeBuild(executable: helper))
    }
}
