/// What Beam asks the user before an agent starts another: which agent, for
/// whom, and what it will be asked. beamd carries the question from the
/// agent's helper to Beam, and the answer back.
public struct DelegateQuestion: Codable, Equatable, Sendable {
    /// The user's answer, or why there is none.
    public enum Answer: String, Codable, Sendable {
        case allowed
        case declined
        /// Nobody can ask the user: Beam is not running, or is too old to.
        case unavailable
        /// The agent stopped asking before the user answered.
        case withdrawn
    }

    /// The pane the delegate will run in.
    public var pane: PaneID
    public var agent: Agent
    public var delegation: Delegation
    /// What the delegate will be asked, or the brief it is handed.
    public var prompt: String

    public init(pane: PaneID, agent: Agent, delegation: Delegation, prompt: String) {
        self.pane = pane
        self.agent = agent
        self.delegation = delegation
        self.prompt = prompt
    }
}
