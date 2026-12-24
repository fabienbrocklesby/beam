import BeamProtocol
import Testing

struct AgentLabelTests {
    private func session(_ pane: PaneID, _ agent: Agent?, _ event: AgentReport.Event? = nil, for caller: PaneID? = nil)
        -> ControlEvent.Session
    {
        ControlEvent.Session(
            pane: pane, reports: event.map { [AgentReport(pane: pane, agent: agent ?? .claude, event: $0)] } ?? [],
            agent: caller == nil ? nil : agent, delegation: caller.map { Delegation(caller: $0, kind: .ask, depth: 1) })
    }

    @Test func aDelegateIsNamedWithTheAgentItWorksFor() {
        #expect(Agent.codex.name(askedBy: .claude) == "Codex, for Claude")
        #expect(Agent.codex.name(askedBy: nil) == "Codex")
    }

    @Test func aListedDelegateFindsItsCallerInTheList() {
        let (caller, delegate) = (PaneID(), PaneID())
        let sessions = [session(caller, .claude, .working), session(delegate, .codex, for: caller)]
        #expect(sessions[1].agentLabel(among: sessions) == "Codex, for Claude")
        #expect(sessions[0].agentLabel(among: sessions) == "Claude")
    }

    @Test func aDelegateWhoseCallerHasGoneIsNamedAlone() {
        let (caller, delegate) = (PaneID(), PaneID())
        let alone = [session(delegate, .codex, for: caller)]
        #expect(alone[0].agentLabel(among: alone) == "Codex")
        let ended = [session(caller, .claude, .ended), session(delegate, .codex, for: caller)]
        #expect(ended[1].agentLabel(among: ended) == "Codex")
    }

    @Test func aSessionRunningNoAgentHasNoLabel() {
        let shell = session(PaneID(), nil)
        #expect(shell.agentLabel(among: [shell]) == nil)
    }
}
