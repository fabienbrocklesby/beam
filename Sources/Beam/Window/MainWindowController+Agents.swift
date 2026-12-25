import AppKit
import BeamCore
import BeamProtocol

// What agents report through their hooks, and what the user has seen of it.
extension MainWindowController {
    /// Applies a report from the agent in `report.pane`. `notifies` is
    /// false for what beamd kept while Beam was not running, which the
    /// sidebar shows instead.
    func handle(_ report: AgentReport, notifies: Bool = true) {
        // The pane may have closed since its agent's hook ran.
        guard store.workspaceID(containing: report.pane) != nil else { return }
        if case .started(let session) = report.event {
            update(movesKeyboardFocus: false) { $0.agentStarted(report.agent, session: session, in: report.pane) }
        }
        if let lookup = turnFiles.record(report) { showPreviews(of: lookup, in: report.pane) }
        var needsUser = activity.apply(report.event, from: report.agent, to: report.pane)
        if case .done = report.event, answersAnotherAgent(report.pane) {
            activity.acknowledge(report.pane)
            needsUser = false
        }
        acknowledgeFocusedPane()
        showSidebar()
        // In front, the sidebar says it.
        if notifies, needsUser, !NSApp.isActive, let state = activity[report.pane],
            let workspace = store.workspaceID(containing: report.pane).flatMap(store.workspace)
        {
            notifier.post(state, from: report.agent, in: report.pane, of: workspace)
        }
    }

    /// Takes back the notifications of agents that no longer need the user,
    /// and of questions no longer asked.
    func withdrawNotifications() {
        notifier.withdraw { activity[$0]?.needsAttention == true || questions.shown?.pane == $0 }
    }

    /// What names the agent in `pane`: "Claude", or "Codex, for Claude" for
    /// one that Claude asked, while Claude still runs. Nil when it runs none.
    func agentLabel(of pane: Pane) -> String? {
        let agent = { [activity] (pane: Pane) in
            activity.agent(in: pane.id) ?? pane.command.flatMap(Agent.init(command:))
        }
        let caller = delegates[pane.id].flatMap { delegation in
            store.workspaces.lazy.compactMap { $0.tree.pane(delegation.caller) }.first
        }
        return agent(pane)?.name(askedBy: caller.flatMap(agent))
    }

    /// A finished turn in the pane the user is looking at needs nothing more
    /// from them.
    func acknowledgeFocusedPane() {
        guard NSApp.isActive, window?.isKeyWindow == true, let pane = store.selectedWorkspace?.focusedPane else {
            return
        }
        activity.acknowledge(pane)
    }

    /// The next pane in sidebar order after the focused one whose agent
    /// needs the user, coming back round to the focused pane last.
    var nextAgentNeedingUser: Pane.ID? {
        let order = store.sidebar.flatMap { $0.tree.panes.map(\.id) }
        return activity.next(after: store.selectedWorkspace?.focusedPane, in: order)
    }

    @objc func goToNextAgentNeedingUser(_ sender: Any?) {
        guard let pane = nextAgentNeedingUser else { return }
        reveal(pane)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        acknowledgeFocusedPane()
        showSidebar()
    }
}
