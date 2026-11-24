/// What beamd tells Beam on its control connection, one per `control` frame.
public enum ControlEvent: Codable, Equatable, Sendable {
    /// A session beamd runs.
    ///
    /// Everything after `reports` is absent from a beamd older than it. An
    /// older Beam skips what it does not know, so beamd says it to all.
    public struct Session: Codable, Equatable, Sendable {
        /// Which of a session's clients its size follows.
        public enum SizeOwner: String, Codable, Sendable {
            /// The pane's own terminal in Beam.
            case pane
            /// A viewer, which is told the size and draws that.
            case viewer
        }

        public var pane: Pane.ID
        /// What its agent reported that still holds, to apply in order (see
        /// `AgentReports`).
        public var reports: [AgentReport]
        /// Where its shell is, as the shell last reported, else where it
        /// started.
        public var folder: String?
        public var title: String?
        /// The agent it was made to run, when it was made with one.
        public var agent: Agent?
        /// The size of its pty.
        public var size: WindowSize?
        /// Nil when nobody owns the size: it stays as its last owner left it
        /// until a client attaches or claims it.
        public var sizeOwner: SizeOwner?
        /// True when a `create` request made it rather than a pane, so a
        /// Beam with no pane for it takes it in instead of ending it.
        public var madeRemotely: Bool?

        public init(
            pane: Pane.ID, reports: [AgentReport], folder: String? = nil, title: String? = nil, agent: Agent? = nil,
            size: WindowSize? = nil, sizeOwner: SizeOwner? = nil, madeRemotely: Bool? = nil
        ) {
            self.pane = pane
            self.reports = reports
            self.folder = folder
            self.title = title
            self.agent = agent
            self.size = size
            self.sizeOwner = sizeOwner
            self.madeRemotely = madeRemotely
        }
    }

    /// The answer to `ControlRequest.list`: every session, and the requests
    /// this beamd takes beyond the first three. An older beamd names none.
    case sessions([Session], supports: Set<ControlRequest.Feature>? = nil)
    /// A report an agent's hook just sent, passed on as it arrives.
    case report(AgentReport)
    /// A session started. This and the two below go only to a connection
    /// that asked to `watch`: an older Beam hangs up on an event it cannot
    /// decode.
    case started(Session)
    /// A session's folder, title, size or size owner changed.
    case changed(Session)
    /// A session ended.
    case ended(pane: Pane.ID)
}
