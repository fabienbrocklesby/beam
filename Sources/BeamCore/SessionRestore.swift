import BeamProtocol

/// How a relaunched Beam meets the sessions beamd kept running while it was
/// not.
public struct SessionRestore: Equatable, Sendable {
    /// Panes whose session beamd still runs, or started since without them.
    public private(set) var live: Set<Pane.ID>
    /// What the agents still running reported while Beam was not, to apply
    /// in order. An agent that has ended left nothing to show, and beamd
    /// keeps its start, which is no longer one to resume.
    public let reports: [AgentReport]

    public init(live: some Sequence<Pane.ID>) {
        self.live = Set(live)
        reports = []
    }

    public init(sessions: [ControlEvent.Session]) {
        live = Set(sessions.map(\.pane))
        reports = sessions.filter { $0.reports.last?.event != .ended }.flatMap(\.reports)
    }

    /// beamd has started a session for `pane` with nobody attached, which
    /// its terminal will attach to.
    public mutating func add(_ pane: Pane.ID) {
        live.insert(pane)
    }

    /// What `pane` types into its terminal as it starts. A live session is
    /// attached as it is, whatever runs in it, so it gets nothing, and a
    /// document has no terminal. Any other pane starts a fresh session and
    /// types its command, which `WorkspaceStore.prepareForLaunch` made the
    /// agent's resume form.
    public func initialCommand(for pane: Pane) -> String? {
        live.contains(pane.id) || pane.document != nil ? nil : pane.command
    }

    /// Live sessions no pane in `store` will attach to, which would otherwise
    /// run on unseen. Only a store read from a state file says which panes
    /// exist; without one, nothing counts as an orphan. A document pane
    /// attaches to nothing, so a session under its ID is one.
    public func orphans(in store: WorkspaceStore, stateLoaded: Bool) -> [Pane.ID] {
        guard stateLoaded else { return [] }
        let panes = Set(store.workspaces.flatMap(\.tree.panes).filter { $0.document == nil }.map(\.id))
        return live.subtracting(panes).sorted { $0.description < $1.description }
    }
}
