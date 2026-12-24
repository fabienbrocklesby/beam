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
    /// The agent that asks; nil when its hooks have not said.
    public var asker: Agent?
    /// Where the delegate will run.
    public var folder: String
    /// What the delegate will be asked, or the brief it is handed.
    public var prompt: String
    /// Whether the user's rules have Beam ask only before the first delegate
    /// in a workspace, so that allowing this one allows the ones after it.
    public var firstInWorkspace: Bool

    public init(
        pane: PaneID, agent: Agent, delegation: Delegation, asker: Agent? = nil, folder: String, prompt: String,
        firstInWorkspace: Bool = false
    ) {
        self.pane = pane
        self.agent = agent
        self.delegation = delegation
        self.asker = asker
        self.folder = folder
        self.prompt = prompt
        self.firstInWorkspace = firstInWorkspace
    }
}
