import BeamCore
import BeamProtocol
import Darwin
import Dispatch
import Testing

@testable import BeamDaemon

/// The far end of a connection to beamd, as beam-attach, a viewer or Beam
/// holds it: what it has been sent, and a way to wait for more.
@MainActor
final class Peer {
    enum Failure: Error {
        case socketpair(Int32)
    }

    /// Everything it has read of what it was sent.
    private(set) var received: [UInt8] = []
    /// Set once the connection has closed and all sent before that is read.
    private(set) var isClosed = false
    private let descriptor: WatchedDescriptor
    private let source: any DispatchSourceRead
    private let writer: Writer
    private var reading = false
    private let changes = Changes()

    /// Takes over `descriptor`, its end of a connection.
    init(descriptor: Int32) {
        // Kept out of every shell a session starts from here on, as beamd
        // keeps its own: a shell that held a copy would hold the connection
        // open after this end had closed.
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
        _ = fcntl(descriptor, F_SETFL, O_NONBLOCK)
        var on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        self.descriptor = WatchedDescriptor(descriptor)
        writer = Writer(descriptor: self.descriptor)
        source = self.descriptor.makeReadSource()
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.read() }
        }
        resume()
    }

    /// A peer of a beamd listening at `path`.
    convenience init(connectingTo path: String) throws {
        self.init(descriptor: try DaemonSocket.connect(to: path))
    }

    /// A peer and the connection beamd would have accepted from it, joined
    /// by a socket pair, for a session with no beamd around it.
    static func pair() throws -> (peer: Peer, connection: DaemonConnection) {
        var descriptors: [Int32] = [0, 0]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &descriptors) == 0 else { throw Failure.socketpair(errno) }
        return (Peer(descriptor: descriptors[1]), DaemonConnection(descriptor: descriptors[0]))
    }

    isolated deinit {
        close()
    }

    /// Stops reading, so what it is sent piles up on the other side.
    func pause() {
        guard reading, !source.isCancelled else { return }
        reading = false
        source.suspend()
    }

    func resume() {
        guard !reading, !source.isCancelled else { return }
        reading = true
        source.resume()
    }

    /// Hangs up, as a pane that closes or a phone that goes away does.
    func close() {
        writer.cancel()
        guard !source.isCancelled else { return }
        if !reading { source.resume() }
        source.cancel()
    }

    func send(_ frame: DaemonFrame) {
        writer.write(frame.bytes)
    }

    /// Types `text` into the session.
    func type(_ text: String) {
        send(DaemonFrame(.input, payload: Array(text.utf8)))
    }

    /// Asks as Beam does on its control connection.
    func send(_ request: ControlRequest) throws {
        send(try DaemonFrame(.control, encoding: request))
    }

    /// What it was sent, as a pane's terminal is fed it.
    var text: String {
        String(decoding: received, as: UTF8.self)
    }

    /// What it was sent, read as a viewer reads it. A frame still arriving
    /// is left out.
    var events: [ViewEvent] {
        var reader = DaemonFrameReader()
        reader.append(received)
        var events: [ViewEvent] = []
        while let frame = try? reader.next(), let event = try? ViewEvent(frame) { events.append(event) }
        return events
    }

    /// What it was sent, read as Beam reads its control connection.
    var controlEvents: [ControlEvent] {
        var reader = DaemonFrameReader()
        reader.append(received)
        var events: [ControlEvent] = []
        while let frame = try? reader.next(), let event = try? frame.decode(ControlEvent.self) { events.append(event) }
        return events
    }

    /// The output among `events`, joined.
    var output: [UInt8] {
        events.flatMap { event -> [UInt8] in
            guard case .output(let bytes) = event else { return [] }
            return bytes
        }
    }

    /// The session's output as a viewer's terminal is fed it.
    var viewed: String {
        String(decoding: output, as: UTF8.self)
    }

    /// Whether `condition` came to hold of what it was sent. Gives up once
    /// the connection has closed without it.
    @discardableResult
    func wait(
        for what: String, sourceLocation: SourceLocation = #_sourceLocation, until condition: () -> Bool
    ) async -> Bool {
        await changes.wait(for: what, unless: { isClosed }, sourceLocation: sourceLocation, until: condition)
    }

    private func read() {
        var buffer = [UInt8](repeating: 0, count: 65536)
        let count = Darwin.read(descriptor.value, &buffer, buffer.count)
        if count < 0, errno == EAGAIN || errno == EINTR { return }
        if count > 0 {
            received += buffer[..<count]
        } else {
            isClosed = true
            source.cancel()
        }
        changes.mark()
    }
}
