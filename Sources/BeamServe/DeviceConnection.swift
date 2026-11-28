import BeamProtocol
import Foundation
import Network

/// One device's connection to beam-serve: its socket, and the link that
/// makes sense of what arrives on it. It reads one piece at a time, and
/// asks for no more while over `readLimit` waits to be sent: `NWConnection`
/// queues without limit, and what a device asks for is answered. The read
/// already asked for still arrives, so a device that takes nothing has one
/// more read taken, and then none.
final class DeviceConnection {
    let link: DeviceLink
    private let connection: NWConnection
    private let readLimit: Int
    /// Bytes handed to the network that it has not yet passed on.
    private var unsentCount = 0
    /// Those of them sent on each stream.
    private var unsentOnStream: [UInt32: Int] = [:]
    /// Set while it does not read, until the device has taken enough.
    private var isHeldBack = false
    private var closesWhenSent = false
    private var isClosed = false
    private var deadline: (any DispatchSourceTimer)?
    /// Each piece that arrives.
    var onBytes: (([UInt8]) -> Void)?
    /// Once, however it ends.
    var onClose: (() -> Void)?

    init(_ connection: NWConnection, link: DeviceLink, readLimit: Int) {
        self.connection = connection
        self.link = link
        self.readLimit = readLimit
    }

    /// Starts reading. Its handlers run on the main queue.
    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                switch state {
                case .failed, .cancelled: self?.close()
                default: break
                }
            }
        }
        connection.start(queue: .main)
        read()
    }

    /// Closes the connection unless `clearDeadline` is called within
    /// `interval`: a connection is given only so long to show who it is.
    func setDeadline(_ interval: TimeInterval) {
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + interval)
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.close() }
        }
        timer.resume()
        deadline = timer
    }

    func clearDeadline() {
        deadline?.cancel()
        deadline = nil
    }

    func send(_ bytes: [UInt8]) {
        send(bytes, on: nil)
    }

    /// Sends `frame` on `stream`, if the stream is open.
    func send(_ frame: DaemonFrame, on stream: UInt32) {
        send(link.send(frame, on: stream), on: stream)
    }

    /// Sends `frame` on `stream`, unless more than `limit` already waits to
    /// be sent on it: the stream is then closed instead, and it is false. A
    /// frame is only ever held back whole, so a large one never closes a
    /// stream that has caught up.
    func send(_ frame: DaemonFrame, on stream: UInt32, unlessPast limit: Int) -> Bool {
        guard unsentOnStream[stream] ?? 0 <= limit else {
            close(stream)
            return false
        }
        send(frame, on: stream)
        return true
    }

    /// Closes `stream` and tells the device, if it is open.
    func close(_ stream: UInt32) {
        unsentOnStream[stream] = nil
        send(link.close(stream))
    }

    /// Closes once the device has been passed everything sent, so one that
    /// is refused hears why first.
    func closeAfterSending() {
        guard unsentCount > 0 else { return close() }
        closesWhenSent = true
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        clearDeadline()
        link.end()
        connection.stateUpdateHandler = nil
        connection.cancel()
        onBytes = nil
        let onClose = self.onClose
        self.onClose = nil
        onClose?()
    }

    private func send(_ bytes: [UInt8], on stream: UInt32?) {
        guard !isClosed, !bytes.isEmpty else { return }
        let count = bytes.count
        unsentCount += count
        if let stream { unsentOnStream[stream, default: 0] += count }
        connection.send(
            content: Data(bytes),
            completion: .contentProcessed { [weak self] error in
                MainActor.assumeIsolated { self?.sent(count, on: stream, failed: error != nil) }
            })
    }

    private func sent(_ count: Int, on stream: UInt32?, failed: Bool) {
        unsentCount -= count
        if let stream { unsentOnStream[stream]? -= count }
        guard !isClosed else { return }
        if failed || (closesWhenSent && unsentCount == 0) { return close() }
        if isHeldBack, unsentCount <= readLimit {
            isHeldBack = false
            read()
        }
    }

    private func read() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) {
            [weak self] content, _, isComplete, error in
            MainActor.assumeIsolated { self?.took(content, isOver: isComplete || error != nil) }
        }
    }

    private func took(_ content: Data?, isOver: Bool) {
        guard !isClosed else { return }
        if let content, !content.isEmpty { onBytes?(Array(content)) }
        guard !isClosed, !closesWhenSent else { return }
        if isOver { return close() }
        guard unsentCount <= readLimit else {
            isHeldBack = true
            return
        }
        read()
    }
}
