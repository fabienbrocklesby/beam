import BeamCore
import Darwin
import Foundation
import Testing

/// Beam's one-off question to beam-serve, against sockets that do not
/// answer. beam-serve's answers are tested with it, in BeamServeTests.
struct ServeSocketAskTests {
    // A socket's path has to fit in 104 bytes.
    let path = FileManager.default.temporaryDirectory.appending(path: "ask-\(UUID().uuidString.prefix(8))").path

    @Test func nothingListeningIsNoAnswer() {
        #expect(throws: (any Error).self) { try ServeSocket.ask(.build, at: path, timeout: 1) }
    }

    /// A beam-serve that is stuck must not hold Beam's check for ever.
    @Test func aSocketThatNeverAnswersIsGivenUpOn() throws {
        let listener = try DaemonSocket.listen(at: path)
        defer {
            close(listener)
            unlink(path)
        }
        #expect(throws: (any Error).self) { try ServeSocket.ask(.build, at: path, timeout: 0.1) }
    }

    @Test func aSocketThatHangsUpIsNoAnswer() throws {
        let listener = try DaemonSocket.listen(at: path)
        defer {
            close(listener)
            unlink(path)
        }
        // Takes the question first, so it is written before the hangup, on
        // a socket that waits for it: an accepted one inherits O_NONBLOCK.
        _ = fcntl(listener, F_SETFL, 0)
        let hangsUp = Thread {
            let descriptor = accept(listener, nil, nil)
            var question = [UInt8](repeating: 0, count: 64)
            _ = read(descriptor, &question, question.count)
            close(descriptor)
        }
        hangsUp.start()
        #expect(throws: ServeSocket.Failure.noAnswer) { try ServeSocket.ask(.build, at: path, timeout: 5) }
    }
}
