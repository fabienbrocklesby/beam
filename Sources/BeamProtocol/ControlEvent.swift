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

        public var pane: PaneID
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
        /// Set when an agent asked for it, so a client can show whose it is.
        public var delegation: Delegation?
        /// True once a delegate has started a turn its caller did not ask
        /// for: the user has taken it over, and its caller sends it no more.
        public var takenOver: Bool?

        public init(
            pane: PaneID, reports: [AgentReport], folder: String? = nil, title: String? = nil, agent: Agent? = nil,
            size: WindowSize? = nil, sizeOwner: SizeOwner? = nil, madeRemotely: Bool? = nil,
            delegation: Delegation? = nil, takenOver: Bool? = nil
        ) {
            self.pane = pane
            self.reports = reports
            self.folder = folder
            self.title = title
            self.agent = agent
            self.size = size
            self.sizeOwner = sizeOwner
            self.madeRemotely = madeRemotely
            self.delegation = delegation
            self.takenOver = takenOver
        }
    }

    /// A workspace in Beam, as a folder to start a session in.
    public struct Folder: Codable, Equatable, Sendable {
        public var name: String
        /// An absolute path.
        public var path: String

        public init(name: String, path: String) {
            self.name = name
            self.path = path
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
    case ended(pane: PaneID)
    /// The answer to `ControlRequest.host`: the Mac's name, Beam's version,
    /// and the user's home, where a device starts looking for a folder.
    case host(name: String, version: String, home: String)
    /// The answer to `ControlRequest.agents`, in `Agent`'s order.
    case agents([Agent])
    /// The answer to `ControlRequest.folders`, in Beam's sidebar order,
    /// archived workspaces left out.
    case folders([Folder])
    /// The answer to `ControlRequest.listing`: the names of the folders in
    /// `folder`, sorted, hidden ones left out, and cut short past a
    /// thousand. Nil when it could not be read.
    case listing(folder: String, subfolders: [String]?)
    /// The answer to `ControlRequest.screen`. Nil when the pane has no
    /// session.
    case screen(pane: PaneID, text: String?)
    /// To the connection that `confirms`: ask the user.
    case confirm(DelegateQuestion)
    /// The answer about the delegate for `pane`, to the agent that asked.
    /// To Beam, `withdrawn`: the question is no longer asked.
    case confirmed(pane: PaneID, answer: DelegateQuestion.Answer)
}
