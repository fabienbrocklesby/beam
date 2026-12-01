import BeamProtocol
import Darwin
import Foundation

// Beam's one-off questions, such as which build answers.
extension ServeSocket {
    public enum Failure: Error, Equatable {
        /// beam-serve hung up without answering.
        case noAnswer
    }

    /// Asks the beam-serve at `path` one thing and gives back what it says
    /// first, waiting no longer than `timeout` for each read or write: a
    /// beam-serve that is stuck is as good as none. Blocks, so callers keep
    /// it off the main thread.
    public static func ask(_ request: ServeRequest, at path: String, timeout: TimeInterval) throws -> ServeEvent {
        let socket = try DaemonSocket.connect(to: path)
        defer { close(socket) }
        let seconds = timeout.rounded(.down)
        var limit = timeval(tv_sec: Int(seconds), tv_usec: Int32((timeout - seconds) * 1_000_000))
        for option in [SO_RCVTIMEO, SO_SNDTIMEO] {
            setsockopt(socket, SOL_SOCKET, option, &limit, socklen_t(MemoryLayout<timeval>.size))
        }
        try DaemonSocket.write(DaemonFrame(.control, encoding: request).bytes, to: socket)
        var reader = DaemonFrameReader()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            if let frame = try reader.next() { return try frame.decode(ServeEvent.self) }
            let count = read(socket, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { throw DaemonSocket.Failure.system("read", errno) }
            guard count > 0 else { throw Failure.noAnswer }
            reader.append(buffer[..<count])
        }
    }
}
