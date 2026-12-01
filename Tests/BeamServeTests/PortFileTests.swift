import Foundation
import Testing

@testable import BeamServe

struct PortFileTests {
    let file = PortFile(
        url: FileManager.default.temporaryDirectory.appending(path: "\(UUID())/Beam/serve-port"))

    @Test func noPortIsSavedAtFirst() {
        #expect(file.load() == nil)
    }

    @Test func aSavedPortLoadsBackUntilItIsForgotten() throws {
        try file.save(52_011)
        #expect(file.load() == 52_011)
        file.forget()
        #expect(file.load() == nil)
    }

    @Test func aFileThatIsNoPortIsNone() throws {
        for text in ["", "0", "65536", "port", "-1"] {
            try FileManager.default.createDirectory(
                at: file.url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file.url)
            #expect(file.load() == nil, "\(text)")
        }
    }
}
