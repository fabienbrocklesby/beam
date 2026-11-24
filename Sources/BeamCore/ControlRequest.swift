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
    }

    /// What a session made with nobody attached starts with: what
    /// beam-attach sends for a pane's, and what the pane would have typed.
    public struct Create: Codable, Equatable, Sendable {
        public var pane: Pane.ID
        /// Where the shell starts.
        public var folder: String
        /// One `KEY=value` each: the session's whole environment.
        public var environment: [String]
        public var size: WindowSize
        /// Typed into the shell as it starts, as a pane types its command.
        public var initialInput: String?
        /// The agent `initialInput` starts, for whoever lists the session
        /// before its hooks have reported, or when it has none.
        public var agent: Agent?

        public init(
            pane: Pane.ID, folder: String, environment: [String], size: WindowSize, initialInput: String? = nil,
            agent: Agent? = nil
        ) {
            self.pane = pane
            self.folder = folder
            self.environment = environment
            self.size = size
            self.initialInput = initialInput
            self.agent = agent
        }
    }

    /// Every session beamd runs, answered with `ControlEvent.sessions`.
    case list
    /// Ends the pane's session as closing a terminal ends its shell: the
    /// shell is hung up, and the pane's attachment closes once it exits.
    case end(pane: Pane.ID)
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
    case claim(pane: Pane.ID)
    /// The colours of Beam's theme, sent as it connects and when they
    /// change. A session's own terminal answers a program with them while
    /// the size is its pane's and no pane is there to answer.
    case colors(TerminalColors)

    /// What a beamd must name before it is sent this request. Nil for the
    /// first three, which every beamd takes.
    public var feature: Feature? {
        switch self {
        case .list, .end, .endAll: nil
        case .watch: .watch
        case .create: .create
        case .claim: .claim
        case .colors: .colors
        }
    }

    /// Whether a beamd that named `features` in its `sessions` answer takes
    /// this request. An older beamd names none.
    public func isSupported(by features: Set<Feature>?) -> Bool {
        guard let feature else { return true }
        return features?.contains(feature) ?? false
    }
}
