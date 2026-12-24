import BeamProtocol

/// Which sessions one agent asked for on another's behalf, as beamd tells of
/// them. Not saved: beamd knows for as long as they run.
public struct Delegates: Equatable, Sendable {
    private var delegations: [Pane.ID: Delegation] = [:]
    /// The ones the user has sent a prompt of their own.
    private var takenOver: Set<Pane.ID> = []

    public init() {}

    /// Why the session in `pane` runs, when an agent asked for it.
    public subscript(pane: Pane.ID) -> Delegation? { delegations[pane] }

    /// The panes of the delegates the agent in `caller` asked for.
    public func panes(askedBy caller: Pane.ID) -> Set<Pane.ID> {
        Set(delegations.filter { $0.value.caller == caller }.keys)
    }

    /// Whether what the agent in `pane` says goes to the agent that asked
    /// for it, rather than to the user.
    public func answersItsCaller(_ pane: Pane.ID) -> Bool {
        delegations[pane]?.kind == .ask && !takenOver.contains(pane)
    }

    /// Takes in how beamd lists `session`.
    public mutating func record(_ session: ControlEvent.Session) {
        guard let delegation = session.delegation else { return }
        delegations[session.pane] = delegation
        if session.takenOver == true { takenOver.insert(session.pane) }
    }

    /// The session in `pane` has ended.
    public mutating func forget(_ pane: Pane.ID) {
        delegations[pane] = nil
        takenOver.remove(pane)
    }
}
