import AppKit
import BeamCore
import BeamProtocol
import os

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let ghostty: GhosttyApp
    private let saver = StateSaver(file: .standard)
    private let installedAgents = InstalledAgents()
    private let updates: AgentUpdates
    private let agentsMenu: AgentsMenu
    private let notifier = AgentNotifier()
    let remoteAccess = RemoteAccess(bundle: .main)
    private(set) lazy var remoteAccessWindow = RemoteAccessWindowController(remoteAccess: remoteAccess)
    private var windowController: MainWindowController?
    /// Runs every pane's session; nil when beamd could not be reached, and
    /// then panes run their shell themselves and agents start without hooks.
    private var daemon: DaemonClient?
    /// The saved store, held until beamd says which of its sessions live.
    private var restoring: (store: WorkspaceStore, loaded: Bool)?
    /// Whether beamd tells this Beam as sessions start, change and end.
    private var watches = false
    /// Files and folders asked for before the window opens on beamd's
    /// answer: Finder sends them before `applicationDidFinishLaunching`.
    private var pendingOpens: [(url: URL, isFolder: Bool)] = []
    /// Where opened files are told from folders, off the main thread.
    private static let openQueue = DispatchQueue(label: "dev.beam.terminal.open", qos: .userInitiated)

    init(ghostty: GhosttyApp) {
        self.ghostty = ghostty
        updates = AgentUpdates(installedAgents: installedAgents)
        agentsMenu = AgentsMenu(updates: updates)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.make(ghostty: ghostty, agents: agentsMenu)
        // Menus show the keys the config binds, so they are rebuilt with it.
        ghostty.onConfigChange = { [weak self] in
            guard let self else { return }
            NSApp.mainMenu = MainMenu.make(ghostty: ghostty, agents: agentsMenu)
            windowController?.applyConfig()
        }
        updates.onChange = { [weak self] in
            self?.agentsMenu.refresh()
            self?.windowController?.showUpdates()
        }
        installedAgents.onLoginPath = { [updates] in updates.start() }
        remoteAccess.start()
        installedAgents.start { [updates] in updates.start() }
        StateSaver.load(.standard) { [self] store, loaded in
            guard let daemon = DaemonClient(bundle: .main) else {
                openWindow(store, sessions: [], stateLoaded: loaded, runsDelegates: false)
                return
            }
            self.daemon = daemon
            restoring = (store, loaded)
            daemon.onEvent = { [weak self] event in self?.handle(event) }
            daemon.onClose = { [weak self] in self?.daemonClosed() }
        }
    }

    private func handle(_ event: ControlEvent) {
        switch event {
        case .sessions(let sessions, let supports):
            guard let restoring else { return }
            // Asked to watch before the list the window opens on, so no
            // session starts unheard between the two. An older beamd hangs up
            // on a request it does not know, here and below.
            if !watches, supports?.contains(.watch) == true {
                watches = true
                daemon?.send(.watch)
                daemon?.send(.list)
                return
            }
            self.restoring = nil
            openWindow(
                restoring.store, sessions: sessions, stateLoaded: restoring.loaded,
                runsDelegates: DelegateTools.canRun(on: supports))
            // With a window to ask in.
            if supports?.contains(.confirm) == true { daemon?.send(.confirms) }
        case .report(let report):
            windowController?.handle(report)
        case .confirm(let question):
            windowController?.ask(question)
        case .confirmed(let pane, _):
            // Only ever withdrawn: the other answers go to the agent.
            windowController?.withdrawQuestion(about: pane)
        case .started(let session):
            // One whose caller closed as it started would run on unseen.
            if windowController?.showDelegate(session) == false { daemon?.send(.end(pane: session.pane)) }
        case .changed(let session):
            // The user may have taken a delegate over.
            windowController?.delegates.record(session)
        case .ended(let pane):
            windowController?.sessionEnded(in: pane)
        case .host, .agents, .folders, .listing:
            // beam-serve's answers to a device, which beamd never sends.
            break
        case .screen:
            // Sent only for a request Beam does not make.
            break
        }
    }

    /// beamd went away. Before it answered, the panes start without it.
    private func daemonClosed() {
        guard let restoring else {
            windowController?.withdrawQuestions()
            return
        }
        self.restoring = nil
        daemon = nil
        openWindow(restoring.store, sessions: [], stateLoaded: restoring.loaded, runsDelegates: false)
    }

    /// Rebuilds the saved workspaces: panes with a live session attach to it,
    /// delegates started while Beam was not running get panes, what agents
    /// reported meanwhile shows in the sidebar, and sessions no pane wants
    /// are ended.
    private func openWindow(
        _ store: WorkspaceStore, sessions: [ControlEvent.Session], stateLoaded: Bool, runsDelegates: Bool
    ) {
        let restore = SessionRestore(sessions: sessions)
        let controller = MainWindowController(
            ghostty: ghostty, store: store, saver: saver, installedAgents: installedAgents, updates: updates,
            updatesMenu: agentsMenu.makeMenu(pullDown: true), hooks: daemon == nil ? nil : agentHooks(), daemon: daemon,
            runsDelegates: runsDelegates, restore: restore, notifier: notifier)
        windowController = controller
        controller.showDelegates(among: sessions)
        for report in restore.reports { controller.handle(report, notifies: false) }
        for pane in restore.orphans(in: controller.store, stateLoaded: stateLoaded) {
            daemon?.send(.end(pane: pane))
        }
        controller.open(pendingOpens)
        pendingOpens = []
        controller.showWindow(nil)
        NSApp.activate()
    }

    /// A Finder double-click, Open With, a drop on the Dock icon or an Apple
    /// event, on a running Beam or the one it launches.
    func application(_ application: NSApplication, open urls: [URL]) {
        open(urls)
    }

    /// Opens `urls` once it knows which are folders. On a cold launch that
    /// is done while beamd starts, so the window opens on them.
    private func open(_ urls: [URL]) {
        Self.openQueue.async { [weak self] in
            let items = urls.map { url in
                (url: url, isFolder: (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                guard let windowController = self.windowController else {
                    self.pendingOpens += items
                    return
                }
                windowController.open(items)
                windowController.showWindow(nil)
            }
        }
    }

    /// Shell > Open…: files and folders, opened as Finder opens them.
    @objc func showOpenPanel(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.begin { [weak self] response in
            guard response == .OK else { return }
            self?.open(panel.urls)
        }
    }

    @objc func openSettings(_ sender: Any?) {
        ghostty.openSettings()
    }

    @objc func reloadConfiguration(_ sender: Any?) {
        ghostty.reloadConfig()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Quitting leaves every session running in beamd, so it only asks when
    /// the panes run their shells themselves.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard daemon?.isConnected != true, ghostty.needsConfirmQuit else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Quit Beam?"
        alert.informativeText = "A process is still running in a pane. Quitting will end it."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }

    /// Beam > Quit and End Sessions: ends every pane's session, then quits.
    @objc func quitAndEndSessions(_ sender: Any?) {
        guard let daemon, daemon.isConnected else { return NSApp.terminate(sender) }
        if ghostty.needsConfirmQuit {
            let alert = NSAlert()
            alert.messageText = "End every session and quit?"
            alert.informativeText = "A process is still running in a pane. Ending its session will end it."
            alert.addButton(withTitle: "End Sessions and Quit")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        // Terminating never returns to the run loop, so the panes closing as
        // their sessions end cannot reach the saved state.
        daemon.send(.endAll)
        NSApp.terminate(sender)
    }

    func applicationWillTerminate(_ notification: Notification) {
        saver.flush()
    }

    /// Hooks for the agents Beam starts, which report through beamd. The
    /// window says, for each pane, whether its agents may ask each other.
    private func agentHooks() -> AgentHooks? {
        let helper = Bundle.main.bundleURL.appending(path: "Contents/Helpers/beam").path
        guard FileManager.default.isExecutableFile(atPath: helper) else {
            Logger.app.error("no beam helper at \(helper, privacy: .public), so agents start without hooks")
            return nil
        }
        let antigravity = Bundle.main.bundleURL.appending(path: "Contents/Resources/antigravity").path
        return AgentHooks(helper: helper, antigravity: antigravity, delegates: false)
    }
}
