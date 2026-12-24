import BeamCore
import BeamProtocol
import Testing

struct AgentActivityTests {
    let first = Pane.ID()
    let second = Pane.ID()
    let third = Pane.ID()

    @Test func aPaneTakesTheStateItsAgentLastReported() {
        var activity = AgentActivity()
        activity.apply(.working, from: .claude, to: first)
        #expect(activity[first] == .working)
        activity.apply(.waiting(message: "Needs your permission to use Bash"), from: .claude, to: first)
        #expect(activity[first] == .waiting(message: "Needs your permission to use Bash"))
        activity.apply(.done(message: "All tests pass."), from: .claude, to: first)
        #expect(activity[first] == .done(message: "All tests pass."))
        #expect(activity[second] == nil)
    }

    /// That moment is when the user hears about it.
    @Test func applyingSaysWhenAPaneStartsNeedingTheUser() {
        var activity = AgentActivity()
        func apply(_ event: AgentReport.Event) -> Bool { activity.apply(event, from: .claude, to: first) }
        var reported = [
            apply(.working),
            apply(.waiting(message: "Needs your permission to use Bash")),
            apply(.waiting(message: "Claude needs your permission")),
            apply(.done(message: nil)),
            apply(.working),
            apply(.done(message: "Done.")),
        ]
        #expect(reported == [false, true, false, false, false, true])

        activity.acknowledge(first)
        reported = [apply(.idle), apply(.done(message: "Done again.")), apply(.started(session: nil))]
        #expect(reported == [false, true, false])
    }

    @Test func aNewOrEndedSessionHasNoState() {
        var activity = AgentActivity()
        activity.apply(.done(message: nil), from: .claude, to: first)
        activity.apply(.started(session: "abc"), from: .claude, to: first)
        #expect(activity[first] == nil)
        activity.apply(.working, from: .claude, to: first)
        activity.apply(.ended, from: .claude, to: first)
        #expect(activity[first] == nil)
    }

    @Test func goingIdleOnlyClearsATurnThatNeverReportedItsEnd() {
        var activity = AgentActivity()
        activity.apply(.working, from: .claude, to: first)
        activity.apply(.idle, from: .claude, to: first)
        #expect(activity[first] == nil)

        activity.apply(.done(message: "Done."), from: .claude, to: second)
        activity.apply(.idle, from: .claude, to: second)
        #expect(activity[second] == .done(message: "Done."))

        activity.apply(.waiting(message: "Question"), from: .claude, to: third)
        activity.apply(.idle, from: .claude, to: third)
        #expect(activity[third] == .waiting(message: "Question"))
    }

    @Test func seeingAPaneClearsAFinishedTurnButNotAWaitingOne() {
        var activity = AgentActivity()
        activity.apply(.done(message: nil), from: .claude, to: first)
        activity.apply(.waiting(message: "Question"), from: .claude, to: second)
        activity.apply(.working, from: .claude, to: third)
        for pane in [first, second, third] { activity.acknowledge(pane) }
        #expect(activity[first] == nil)
        #expect(activity[second] == .waiting(message: "Question"))
        #expect(activity[third] == .working)
    }

    @Test func forgettingAPaneDropsItsState() {
        var activity = AgentActivity()
        activity.apply(.working, from: .claude, to: first)
        activity.forget(first)
        #expect(activity[first] == nil)
    }

    @Test func aPaneKnowsWhichAgentLastReportedUntilItEnds() {
        var activity = AgentActivity()
        #expect(activity.agent(in: first) == nil)
        activity.apply(.started(session: "abc"), from: .codex, to: first)
        #expect(activity.agent(in: first) == .codex)
        activity.apply(.done(message: nil), from: .codex, to: first)
        activity.acknowledge(first)
        #expect(activity.agent(in: first) == .codex)
        activity.apply(.working, from: .claude, to: first)
        #expect(activity.agent(in: first) == .claude)
        activity.apply(.ended, from: .claude, to: first)
        #expect(activity.agent(in: first) == nil)
    }

    @Test func forgettingAPaneDropsItsAgent() {
        var activity = AgentActivity()
        activity.apply(.started(session: nil), from: .claude, to: first)
        activity.forget(first)
        #expect(activity.agent(in: first) == nil)
    }

    @Test func aWorkspaceShowsItsMostUrgentPane() {
        var activity = AgentActivity()
        #expect(activity.mostUrgent(of: [first, second, third]) == nil)
        activity.apply(.working, from: .claude, to: first)
        #expect(activity.mostUrgent(of: [first, second, third]) == first)
        activity.apply(.done(message: "Done."), from: .claude, to: second)
        #expect(activity.mostUrgent(of: [first, second, third]) == second)
        activity.apply(.waiting(message: "Question"), from: .claude, to: third)
        #expect(activity.mostUrgent(of: [first, second, third]) == third)
        #expect(activity.mostUrgent(of: [first]) == first)
    }

    /// An agent waiting on its delegate comes first in the workspace, and is
    /// the one the workspace speaks for while both work.
    @Test func theFirstOfEquallyUrgentPanesWins() {
        var activity = AgentActivity()
        activity.apply(.working, from: .codex, to: second)
        activity.apply(.working, from: .claude, to: first)
        #expect(activity.mostUrgent(of: [first, second]) == first)
    }

    @Test func theNextPaneNeedingYouComesAfterTheCurrentOneAndWrapsRound() {
        var activity = AgentActivity()
        let order = [first, second, third]
        #expect(activity.next(after: first, in: order) == nil)

        activity.apply(.working, from: .claude, to: second)
        #expect(activity.next(after: first, in: order) == nil)

        activity.apply(.done(message: nil), from: .claude, to: first)
        activity.apply(.waiting(message: "Question"), from: .claude, to: third)
        #expect(activity.next(after: first, in: order) == third)
        #expect(activity.next(after: third, in: order) == first)
        #expect(activity.next(after: second, in: order) == third)
        #expect(activity.next(after: nil, in: order) == first)
    }

    @Test func theOnlyPaneNeedingYouIsNextEvenWhenItIsCurrent() {
        var activity = AgentActivity()
        activity.apply(.waiting(message: "Question"), from: .claude, to: second)
        #expect(activity.next(after: second, in: [first, second, third]) == second)
    }

    @Test func aPaneOutsideTheOrderIsNeverNext() {
        var activity = AgentActivity()
        activity.apply(.done(message: nil), from: .claude, to: third)
        #expect(activity.next(after: nil, in: [first, second]) == nil)
    }
}
