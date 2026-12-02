import Darwin
import Foundation
import Testing
import os

@testable import BeamCore

struct DaemonSocketStartTests {
    /// Beam and beam-serve each start beamd when none answers, and can find
    /// none at the same moment. A second start would unlink the first one's
    /// socket and leave the sessions made through it where nobody can reach
    /// them.
    @Test func startersAtOnceStartOneBeamd() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "bs-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // Stands in for beamd: holds the socket it is handed until it is ended.
        let beamd = folder.appending(path: "beamd")
        try "#!/bin/sh\nexec /bin/sleep 60\n".write(to: beamd, atomically: true, encoding: .utf8)
        try #require(chmod(beamd.path, 0o755) == 0)
        let path = folder.appending(path: "beamd-1.sock").path

        let outcome = OSAllocatedUnfairLock(initialState: (failed: 0, started: [pid_t]()))
        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            guard let (socket, process) = try? DaemonSocket.connect(to: path, starting: beamd.path) else {
                return outcome.withLock { $0.failed += 1 }
            }
            close(socket)
            if let process { outcome.withLock { $0.started.append(process) } }
        }
        let (failed, started) = outcome.withLock { $0 }
        for process in started {
            kill(process, SIGKILL)
            waitpid(process, nil, 0)
        }
        #expect(failed == 0)
        #expect(started.count == 1)
    }
}
