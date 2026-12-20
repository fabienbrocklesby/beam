/// Why a session runs: an agent in another pane asked for it, through Beam's
/// MCP server, to answer a question or to take the work over.
public struct Delegation: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// The caller waits for the answer, and may send follow ups.
        case ask
        /// The caller handed the work over and stopped.
        case handoff
    }

    /// The pane whose agent asked.
    public var caller: PaneID
    public var kind: Kind
    /// How far from an agent the user started: 1 for one it asked, 2 for one
    /// that one asked. Beam refuses to go past the rules file's limit.
    public var depth: Int

    public init(caller: PaneID, kind: Kind, depth: Int) {
        self.caller = caller
        self.kind = kind
        self.depth = depth
    }
}
