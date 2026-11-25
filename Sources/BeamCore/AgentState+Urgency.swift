import BeamProtocol

extension AgentState {
    /// A workspace shows its most urgent pane: one that is blocked beats one
    /// that has finished, which beats one still working.
    var urgency: Int {
        switch self {
        case .working: 0
        case .done: 1
        case .waiting: 2
        }
    }
}
