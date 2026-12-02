import BeamCore
import Darwin
import Foundation
import Testing

/// beam-serve's socket, which Beam connects to the moment its file appears.
struct ServeSocketListenTests {
    // A socket's path has to fit in 104 bytes.
    let folder = FileManager.default.temporaryDirectory.appending(path: "ssl-\(UUID().uuidString.prefix(8))")

    /// The file appears already listening, in place of one a beam-serve
    /// that was stopped left behind, and nothing else is left beside it.
    @Test func replacesALeftoverSocketWithOneThatListens() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = ServeSocket.path(in: folder)
        close(try DaemonSocket.listen(at: path))

        let listener = try ServeSocket.listen(at: path)
        defer { close(listener) }
        close(try DaemonSocket.connect(to: path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["beam-serve-1.sock"])
    }
}
