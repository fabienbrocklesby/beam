import BeamProtocol

/// One terminal or one document in a workspace: what Beam needs to show it
/// again. A document pane has no session, so nothing is attached, typed or
/// reported for it.
public struct Pane: Codable, Equatable, Identifiable, Sendable {
    public typealias ID = PaneID

    public let id: ID
    /// Where the shell starts, kept current as the shell reports `cd`. Nil
    /// for a document.
    public var workingDirectory: String?
    /// Typed into the pane's shell as it starts, so it runs with everything
    /// the user's rc files set up, or the agent the user typed there since
    /// (see `WorkspaceStore.agentStarted`). Cleared once it finishes, so a
    /// relaunch only starts again what was still running.
    public var command: String?
    /// The session `command`'s agent reported, so a relaunch resumes that
    /// conversation rather than the folder's most recent one.
    public var agentSession: String?
    /// The absolute path of the file the pane shows, nil for a terminal.
    /// Absent from files Beam 0.1 wrote.
    public var document: String?

    public init(id: ID = ID(), workingDirectory: String? = nil, command: String? = nil, agentSession: String? = nil) {
        self.id = id
        self.workingDirectory = workingDirectory
        self.command = command
        self.agentSession = agentSession
    }

    /// A pane showing the file at `path`.
    public init(id: ID = ID(), document path: String) {
        self.id = id
        document = path
    }
}
