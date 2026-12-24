import BeamCore
import BeamProtocol
import Testing

struct DelegatesTests {
    let caller = Pane.ID()

    private func session(
        _ pane: Pane.ID = Pane.ID(), caller: Pane.ID, kind: Delegation.Kind = .ask, depth: Int = 1,
        takenOver: Bool? = nil
    ) -> ControlEvent.Session {
        ControlEvent.Session(
            pane: pane, reports: [], agent: .codex, delegation: Delegation(caller: caller, kind: kind, depth: depth),
            takenOver: takenOver)
    }

    @Test func aDelegateIsKnownByItsPaneUntilItEnds() {
        var delegates = Delegates()
        let asked = session(caller: caller)
        delegates.record(asked)
        #expect(delegates[asked.pane] == asked.delegation)
        #expect(delegates[caller] == nil)
        #expect(delegates.panes(askedBy: caller) == [asked.pane])
        #expect(delegates.panes(askedBy: asked.pane).isEmpty)
        delegates.forget(asked.pane)
        #expect(delegates[asked.pane] == nil)
        #expect(delegates.panes(askedBy: caller).isEmpty)
    }

    @Test func aSessionTheUserStartedIsNoDelegate() {
        var delegates = Delegates()
        let own = ControlEvent.Session(pane: caller, reports: [], agent: .claude)
        delegates.record(own)
        #expect(delegates == Delegates())
        #expect(!delegates.answersItsCaller(caller))
    }

    /// The caller of an ask reads the answer; a handoff's is the user's.
    @Test func onlyAnAskAnswersItsCaller() {
        var delegates = Delegates()
        let asked = session(caller: caller)
        let handed = session(caller: caller, kind: .handoff)
        delegates.record(asked)
        delegates.record(handed)
        #expect(delegates.answersItsCaller(asked.pane))
        #expect(!delegates.answersItsCaller(handed.pane))
    }

    @Test func aDelegateTheUserTookOverAnswersThem() {
        var delegates = Delegates()
        let pane = Pane.ID()
        delegates.record(session(pane, caller: caller))
        delegates.record(session(pane, caller: caller, takenOver: true))
        #expect(delegates[pane]?.caller == caller)
        #expect(!delegates.answersItsCaller(pane))
    }
}
