import BeamCore
import BeamProtocol
import Foundation

/// What a session a device makes starts with: what a pane in Beam gives its
/// shell, and nothing the device sent but its pane, folder, size and agent.
nonisolated struct PaneSetup: Sendable {
    /// What every session's environment starts from: beam-serve's own,
    /// without what launched it, with the terminal and shell integration a
    /// pane's has.
    let environment: [String: String]
    let hooks: AgentHooks?

    /// From beam-serve's `environment` and the Beam.app at `bundle`, for
    /// sessions whose shell is the user's login `shell`.
    init(environment: [String: String], home: String, bundle: URL, shell: String) {
        let resources = bundle.appending(path: "Contents/Resources")
        let terminfo = resources.appending(path: "terminfo").path
        // libghostty sets these on a pane's surface, and beam-attach passes
        // them on. beam-serve has no surface, so it sets them as libghostty
        // does, down to the fallback for a bundle without terminfo.
        let terminal =
            FileManager.default.fileExists(atPath: terminfo)
            ? ["TERM": "xterm-ghostty", "TERMINFO": terminfo, "COLORTERM": "truecolor"]
            : ["TERM": "xterm-256color", "COLORTERM": "truecolor"]
        let integration = PaneEnvironment.shellIntegration(
            resources: resources, shell: shell, zdotdir: environment["ZDOTDIR"])
        self.environment = PaneEnvironment.sanitized(environment, home: home)
            .merging(terminal) { $1 }
            .merging(integration) { $1 }
        let helper = bundle.appending(path: "Contents/Helpers/beam").path
        // A phone's sessions cannot ask each other: the user would be asked
        // on the Mac, and none has a pane there for a delegate to go beside.
        let antigravity = resources.appending(path: "antigravity").path
        hooks =
            FileManager.default.isExecutableFile(atPath: helper)
            ? AgentHooks(helper: helper, antigravity: antigravity, delegates: false) : nil
    }

    /// `request` as a pane would start, reporting to the beamd at `socket`:
    /// in a workspace of its own, since Beam has none for it yet, and with
    /// its agent typed as Beam's launcher types it.
    func create(_ request: ControlRequest.Create, socket: String) -> ControlRequest.Create {
        var create = request
        create.environment =
            environment
            .merging(PaneEnvironment.variables(pane: request.pane, workspace: Workspace.ID(), hooks: hooks)) { $1 }
            .merging(["BEAM_SOCKET": socket]) { $1 }
            .map { "\($0)=\($1)" }
            .sorted()
        create.initialInput = request.agent.map { (hooks?.typed($0.command) ?? $0.command) + "\r" }
        return create
    }
}
