import BeamProtocol
import Foundation
import Testing

@testable import BeamCore

/// A tool call's control connection, against a beamd a test drives.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct DaemonControlTests {
    private let pane = Pane.ID()

    private func report(_ event: AgentReport.Event) -> ControlEvent {
        .report(AgentReport(pane: pane, agent: .codex, event: event))
    }

    @Test func itTakesTheFirstEventItWantsAndPassesOverTheRest() async throws {
        let beamd = try FakeBeamd()
        let control = try DaemonControl(path: beamd.path)
        try control.send(.list)
        let sessions = try await control.next(before: .now + .seconds(10)) { event -> [ControlEvent.Session]? in
            guard case .sessions(let sessions, _) = event else { return nil }
            return sessions
        }
        #expect(sessions == [])

        beamd.broadcast(report(.working))
        beamd.broadcast(report(.done(message: "Done.")))
        let done = try await control.next(before: .now + .seconds(10)) { event -> String? in
            guard case .report(let report) = event, case .done(let message) = report.event else { return nil }
            return message
        }
        #expect(done == "Done.")
    }

    @Test func nothingByTheDeadlineIsNil() async throws {
        let beamd = try FakeBeamd()
        let control = try DaemonControl(path: beamd.path)
        let started = ContinuousClock.now
        let event = try await control.next(before: started + .milliseconds(200)) { $0 }
        #expect(event == nil)
        #expect(ContinuousClock.now - started >= .milliseconds(200))
    }

    @Test func beamdHangingUpIsAFailure() async throws {
        var beamd: FakeBeamd? = try FakeBeamd()
        let control = try DaemonControl(path: try #require(beamd?.path))
        try control.send(.list)
        _ = try await control.next(before: .now + .seconds(10)) { $0 }
        beamd = nil
        await #expect(throws: DaemonControl.Failure.hungUp) {
            try await control.next(before: .now + .seconds(10)) { $0 }
        }
    }

    // Claude cancels a call when the user presses Esc, Codex when its time
    // is up: a wait stops at once.
    @Test func aCancelledWaitStopsAtOnce() async throws {
        let beamd = try FakeBeamd()
        let control = try DaemonControl(path: beamd.path)
        let waiting = Task { try await control.next(before: .now + .seconds(30)) { _ -> Int? in nil } }
        try control.send(.list)
        await beamd.changes.wait(for: "the request") { beamd.requests == [.list] }
        waiting.cancel()
        await #expect(throws: CancellationError.self) { try await waiting.value }
    }
}
