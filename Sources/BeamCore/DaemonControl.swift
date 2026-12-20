import BeamProtocol
import Dispatch

/// A control connection to beamd for one call of Beam's MCP tools: requests
/// sent, events kept as they arrive, and each wait for one bounded by a
/// deadline. On the main queue.
@MainActor
final class DaemonControl {
    enum Failure: Error, Equatable {
        /// beamd hung up, or sent what is no event.
        case hungUp
    }

    private let connection: DaemonConnection
    /// Events not yet looked at, oldest first.
    private var events: [ControlEvent] = []
    private var closed = false
    /// The wait under way, resumed by whatever may end it.
    private var waiter: CheckedContinuation<Void, Never>?

    /// Connects to the beamd listening at `path`.
    init(path: String) throws {
        connection = DaemonConnection(descriptor: try DaemonSocket.connect(to: path))
        connection.onFrame = { [weak self] frame in
            guard let self else { return }
            guard let event = try? frame.decode(ControlEvent.self) else { return connection.close() }
            events.append(event)
            wake()
        }
        connection.onClose = { [weak self] in
            self?.closed = true
            self?.wake()
        }
    }

    func send(_ request: ControlRequest) throws {
        connection.send(try DaemonFrame(.control, encoding: request).bytes)
    }

    /// Hangs up, which withdraws a question this connection put to the user.
    func close() {
        connection.close()
    }

    /// The first event, from those not yet looked at on, that `pick` makes
    /// something of; the ones it does not are passed over for good. Nil once
    /// `deadline` has passed. Throws when beamd hangs up, or the task is
    /// cancelled.
    func next<Value>(
        before deadline: ContinuousClock.Instant, _ pick: (ControlEvent) -> Value?
    ) async throws -> Value? {
        while true {
            while !events.isEmpty {
                if let value = pick(events.removeFirst()) { return value }
            }
            try Task.checkCancellation()
            if closed { throw Failure.hungUp }
            guard ContinuousClock.now < deadline else { return nil }
            await news(before: deadline)
        }
    }

    /// Returns once an event arrives, the connection closes, the task is
    /// cancelled or `deadline` passes, and now and then before: the caller
    /// looks again whatever woke it.
    private func news(before deadline: ContinuousClock.Instant) async {
        let alarm = Task { [weak self] in
            guard (try? await Task.sleep(until: deadline, clock: .continuous)) != nil else { return }
            self?.wake()
        }
        defer { alarm.cancel() }
        await withTaskCancellationHandler {
            await withCheckedContinuation { waiter = $0 }
        } onCancel: {
            // On whichever thread cancelled.
            Task { @MainActor [weak self] in self?.wake() }
        }
    }

    private func wake() {
        let waiter = self.waiter
        self.waiter = nil
        waiter?.resume()
    }
}
