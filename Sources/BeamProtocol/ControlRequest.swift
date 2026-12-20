/// What Beam asks of beamd on its control connection, one per `control`
/// frame.
public enum ControlRequest: Codable, Equatable, Sendable {
    /// A request added after the first three, by the name beamd gives it.
    ///
    /// A beamd hangs up on a request it cannot decode, and the beamd of an
    /// older Beam.app keeps running after an update. So beamd names the
    /// requests it takes beyond the first three in its `sessions` answer,
    /// and no other is sent to it (see `isSupported(by:)`).
    public struct Feature: RawRepresentable, Hashable, Codable, Sendable {
        public var rawValue: String

        public init(rawValue: String) {
            self.rawValue = rawValue
        }

        public static let watch = Feature(rawValue: "watch")
        public static let create = Feature(rawValue: "create")
        public static let claim = Feature(rawValue: "claim")
        public static let colors = Feature(rawValue: "colors")
        /// Not a request: the `view` connection kind, which a beamd from
        /// before it closes a connection for opening with.
        public static let view = Feature(rawValue: "view")
        public static let host = Feature(rawValue: "host")
        public static let agents = Feature(rawValue: "agents")
        public static let folders = Feature(rawValue: "folders")
        public static let listing = Feature(rawValue: "listing")
        /// A `create` with a `delegation`, which a beamd from before it
        /// would start without one, from too little environment.
        public static let delegation = Feature(rawValue: "delegation")
        public static let paste = Feature(rawValue: "paste")
        public static let screen = Feature(rawValue: "screen")
        /// `confirm`, `confirms` and `decide`: asking the user before an
        /// agent starts another.
        public static let confirm = Feature(rawValue: "confirm")
    }

    /// What a session made with nobody attached starts with: what
    /// beam-attach sends for a pane's, and what the pane would have typed.
    public struct Create: Codable, Equatable, Sendable {
        public var pane: PaneID
        /// Where the shell starts.
        public var folder: String
        /// One `KEY=value` each: the session's whole environment, or with a
        /// `delegation`, what the delegate adds to its caller's.
        public var environment: [String]
        public var size: WindowSize
        /// Typed into the shell as it starts, as a pane types its command.
        public var initialInput: String?
        /// The agent `initialInput` starts, for whoever lists the session
        /// before its hooks have reported, or when it has none.
        public var agent: Agent?
        /// Set when an agent asked for the session. It then starts from the
        /// environment its caller's session started with, so it has what a
        /// pane of the user's has and nothing the caller's agent set.
        public var delegation: Delegation?

        public init(
            pane: PaneID, folder: String, environment: [String], size: WindowSize, initialInput: String? = nil,
            agent: Agent? = nil, delegation: Delegation? = nil
        ) {
            self.pane = pane
            self.folder = folder
            self.environment = environment
            self.size = size
            self.initialInput = initialInput
            self.agent = agent
            self.delegation = delegation
        }
    }

    /// Every session beamd runs, answered with `ControlEvent.sessions`.
    case list
    /// Ends the pane's session as closing a terminal ends its shell: the
    /// shell is hung up, and the pane's attachment closes once it exits.
    case end(pane: PaneID)
    /// Ends every session, for Quit and End Sessions.
    case endAll
    /// From now on, tell this connection as sessions start, change and end
    /// (`ControlEvent.started`, `changed` and `ended`).
    case watch
    /// Starts a session with nobody attached to it.
    case create(Create)
    /// Gives the pane's own terminal the session's size back. Beam sends it
    /// for a key pressed in a pane that does not own its size, never for
    /// anything the terminal wrote by itself.
    case claim(pane: PaneID)
    /// The colours of Beam's theme, sent as it connects and when they
    /// change. A session's own terminal answers a program with them while
    /// the size is its pane's and no pane is there to answer.
    case colors(TerminalColors)
    /// The Mac a device has connected to, answered with `ControlEvent.host`.
    /// It and the three below are beam-serve's to answer, never beamd's: no
    /// beamd names them.
    case host
    /// The agents a pane's shell would find, answered with
    /// `ControlEvent.agents`.
    case agents
    /// Beam's workspaces, as folders to start a session in, answered with
    /// `ControlEvent.folders`.
    case folders
    /// The folders inside `folder`, for picking one to start a session in,
    /// answered with `ControlEvent.listing`.
    case listing(folder: String)
    /// Pastes `text` into the pane's session and presses Return, in one
    /// write: a follow up from the agent that asked for the session. What
    /// would end the paste early is dropped from it first.
    case paste(pane: PaneID, text: String)
    /// The last `rows` lines of the pane's screen and the scrollback above
    /// it, as plain text, answered with `ControlEvent.screen`.
    case screen(pane: PaneID, rows: Int)
    /// Asks the user, through the connection that `confirms`, whether an
    /// agent may start the delegate. Answered with `ControlEvent.confirmed`,
    /// at once when no connection confirms.
    case confirm(DelegateQuestion)
    /// From Beam: this connection asks the user about each delegate an
    /// agent wants, and is sent `ControlEvent.confirm` for it.
    case confirms
    /// From Beam: the user's answer about the delegate for `pane`.
    case decide(pane: PaneID, allowed: Bool)

    /// What a beamd must name before it is sent this request. Nil for the
    /// first three, which every beamd takes.
    public var feature: Feature? {
        switch self {
        case .list, .end, .endAll: nil
        case .watch: .watch
        case .create(let create): create.delegation == nil ? .create : .delegation
        case .claim: .claim
        case .colors: .colors
        case .host: .host
        case .agents: .agents
        case .folders: .folders
        case .listing: .listing
        case .paste: .paste
        case .screen: .screen
        case .confirm, .confirms, .decide: .confirm
        }
    }

    /// Whether a beamd that named `features` in its `sessions` answer takes
    /// this request. An older beamd names none.
    public func isSupported(by features: Set<Feature>?) -> Bool {
        guard let feature else { return true }
        return features?.contains(feature) ?? false
    }
}
