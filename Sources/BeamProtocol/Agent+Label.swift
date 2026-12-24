extension Agent {
    /// What names a pane running this agent: "Codex, for Claude" when
    /// `caller` asked for it, else its name.
    public func name(askedBy caller: Agent?) -> String {
        caller.map { "\(name), for \($0.name)" } ?? name
    }
}

extension ControlEvent.Session {
    /// The agent running in it, as its hooks last said, or until they have,
    /// the one it was made to run.
    private var currentAgent: Agent? {
        guard let last = reports.last else { return agent }
        return last.event == .ended ? nil : last.agent
    }

    /// What names its agent in a list of `sessions`, with the agent it works
    /// for when that one still runs. Nil when it runs none.
    public func agentLabel(among sessions: [ControlEvent.Session]) -> String? {
        let caller = delegation.flatMap { delegation in sessions.first { $0.pane == delegation.caller } }
        return currentAgent?.name(askedBy: caller?.currentAgent)
    }
}
