import BeamProtocol

/// What beam-serve tells a device about this Mac itself, none of which is
/// beamd's to say. The reads block on files and the user's shell, so they
/// run off the main thread, and `Server` does no file work of its own.
nonisolated struct HostReads: Sendable {
    /// The Mac's name, as Sharing names it.
    var name: String
    /// Beam's version.
    var version: String
    /// The user's home.
    var home: String
    /// The agents a pane's shell would find.
    var agents: @Sendable () -> [Agent]
    /// Beam's workspaces as it last saved them, archived ones left out.
    var folders: @Sendable () -> [ControlEvent.Folder]
    /// The folders inside one, nil when it cannot be read.
    var listing: @Sendable (String) -> [String]?

    /// The answer to `request`, when it is one of these.
    func answer(_ request: ControlRequest) -> ControlEvent? {
        switch request {
        case .host: .host(name: name, version: version, home: home)
        case .agents: .agents(agents())
        case .folders: .folders(folders())
        case .listing(let folder): .listing(folder: folder, subfolders: listing(folder))
        case .list, .end, .endAll, .watch, .create, .claim, .colors, .paste, .screen, .confirm, .confirms, .decide:
            nil
        }
    }
}
