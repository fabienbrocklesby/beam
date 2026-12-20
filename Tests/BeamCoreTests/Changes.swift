import Testing

/// What a test waits on: marked each time there may be news, and waited on
/// until a condition holds. A wait that cannot end fails after ten seconds
/// rather than hanging the run.
@MainActor
final class Changes {
    private let stream: AsyncStream<Void>
    private let continuation: AsyncStream<Void>.Continuation

    init() {
        (stream, continuation) = AsyncStream.makeStream(of: Void.self)
    }

    func mark() {
        continuation.yield()
    }

    /// Whether `condition` came to hold before the time was up.
    @discardableResult
    func wait(
        for what: String, sourceLocation: SourceLocation = #_sourceLocation, until condition: () -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(10)
        let alarm = Task { [continuation] in
            guard (try? await Task.sleep(until: deadline)) != nil else { return }
            continuation.yield()
        }
        defer { alarm.cancel() }
        var marks = stream.makeAsyncIterator()
        while !condition() {
            guard ContinuousClock.now < deadline, await marks.next() != nil else {
                Issue.record("never saw \(what)", sourceLocation: sourceLocation)
                return false
            }
        }
        return true
    }
}
