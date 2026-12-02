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

    @Test func aBeamServeThatAnswersSaysWhetherThisBuildIsRegistered() {
        let this = ServeBuild(path: "/Applications/Beam.app/Contents/Helpers/beam-serve", hash: "b")
        let older = ServeBuild(path: this.path, hash: "a")
        #expect(this.isRegistered(answering: this, lastRegistered: older))
        #expect(!this.isRegistered(answering: older, lastRegistered: this))
    }

    /// A registration pinned to a build that was replaced leaves launchd
    /// unable to start anything, but so does a beam-serve still starting, as
    /// at login: only the first is registered again.
    @Test func withNoAnswerThisBuildIsRegisteredWhenItWasLast() {
        let this = ServeBuild(path: "/Applications/Beam.app/Contents/Helpers/beam-serve", hash: "b")
        let moved = ServeBuild(path: "/Users/me/Downloads/Beam.app/Contents/Helpers/beam-serve", hash: "b")
        #expect(this.isRegistered(answering: nil, lastRegistered: this))
        #expect(!this.isRegistered(answering: nil, lastRegistered: moved))
        #expect(!this.isRegistered(answering: nil, lastRegistered: nil))
    }
}
