import BeamProtocol

/// Something the launcher opens in a new pane: an agent, or a plain shell.
public enum LauncherEntry: Hashable, Sendable {
    case agent(Agent)
    case shell

    /// In the order the title bar, the Shell menu and the switcher list them.
    public static let all = Agent.allCases.map(LauncherEntry.agent) + [.shell]

    public var name: String {
        switch self {
        case .agent(let agent): agent.name
        case .shell: "Shell"
        }
    }

    public var title: String { "New \(name) Pane" }

    /// Typed into the new pane's shell; a plain shell gets nothing.
    public var command: String? {
        switch self {
        case .agent(let agent): agent.command
        case .shell: nil
        }
    }
}

// What an entry is saved under: its agent's name, or `shell`.
extension LauncherEntry: RawRepresentable {
    public init?(rawValue: String) {
        if rawValue == "shell" {
            self = .shell
        } else if let agent = Agent(rawValue: rawValue) {
            self = .agent(agent)
        } else {
            return nil
        }
    }

    public var rawValue: String {
        switch self {
        case .agent(let agent): agent.rawValue
        case .shell: "shell"
        }
    }
}
