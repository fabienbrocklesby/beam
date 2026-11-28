import BeamProtocol
import Foundation
import Network

/// One device's connection to beam-serve: its socket, and the link that
/// makes sense of what arrives on it. It reads one piece at a time.
final class DeviceConnection {
    let link: DeviceLink
    private let connection: NWConnection
    /// Bytes handed to the network that it has not yet passed on.
    private var unsentCount = 0
    private var closesWhenSent = false
    private var isClosed = false
    private var deadline: (any DispatchSourceTimer)?
    /// Each piece that arrives.
    var onBytes: (([UInt8]) -> Void)?
    /// Once, however it ends.
    var onClose: (() -> Void)?

    init(_ connection: NWConnection, link: DeviceLink) {
        self.connection = connection
        self.link = link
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
        guard !isClosed, !bytes.isEmpty else { return }
        unsentCount += bytes.count
        let count = bytes.count
        connection.send(
            content: Data(bytes),
            completion: .contentProcessed { [weak self] error in
                MainActor.assumeIsolated { self?.sent(count, failed: error != nil) }
            })
    }

    /// Sends `frame` on `stream`, if the stream is open.
    func send(_ frame: DaemonFrame, on stream: UInt32) {
        send(link.send(frame, on: stream))
    }

    /// Closes `stream` and tells the device, if it is open.
    func close(_ stream: UInt32) {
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

    private func sent(_ count: Int, failed: Bool) {
        unsentCount -= count
        guard !isClosed else { return }
        if failed || (closesWhenSent && unsentCount == 0) { close() }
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
        read()
    }
}
