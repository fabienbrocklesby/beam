import AppKit
import BeamCore
import BeamProtocol

// What terminals, menus and the sidebar ask the window to do.
extension MainWindowController: NSMenuItemValidation {
    // MARK: Terminal events

    func handle(_ event: TerminalEvent, from pane: Pane.ID) -> Bool {
        guard let workspace = store.workspaceID(containing: pane).flatMap(store.workspace) else { return false }
        let tree = workspace.tree
        let bounds = workspaceView(for: workspace.id)?.bounds ?? .zero

        switch event {
        case .focused:
            update(movesKeyboardFocus: false) { $0.focus(pane) }

        case .titleChanged(let title):
            paneViews[pane]?.title = title
            updateTitle()

        case .workingDirectoryChanged(let directory):
            LaunchTime.promptReached()
            paneViews[pane]?.directory = directory
            paneViews[pane]?.hasWorkingShell = true
            update { $0.updatePane(pane) { $0.workingDirectory = directory } }

        case .commandFinished:
            // A shell runs one command at a time, so once any finishes,
            // neither what Beam typed nor an agent typed since is running.
            activity.forget(pane)
            update(movesKeyboardFocus: false) {
                $0.updatePane(pane) {
                    $0.command = nil
                    $0.agentSession = nil
                }
                $0.markUsed(pane)
            }
            showSidebar()
            // It may have installed an agent.
            installedAgents.refresh()
            if updatePanes.remove(pane) != nil { updates.updateFinished() }

        case .input:
            paneViews[pane]?.hasWorkingShell = true
            update(movesKeyboardFocus: false) { $0.markUsed(pane) }

        case .openLink(let text):
            openLink(text, from: pane)

        case .closeRequested(let processAlive):
            confirmClose("Close this pane?", needed: processAlive) { [weak self] in
                self?.update { $0.closePane(pane) }
            }

        case .newSplit(let direction):
            var next = store
            guard let added = next.split(pane, toward: direction),
                let new = next.workspace(workspace.id)?.tree.pane(added)
            else { return false }
            adopt(new, in: workspace.id, splitFrom: paneViews[pane]?.terminal)
            update { $0 = next }

        case .focusSplit(let target):
            let neighbour: Pane.ID?
            switch target {
            case .previous: neighbour = tree.pane(before: pane)
            case .next: neighbour = tree.pane(after: pane)
            case .neighbour(let direction): neighbour = tree.neighbour(of: pane, toward: direction, in: bounds)
            }
            guard let neighbour else { return false }
            update { $0.focus(neighbour) }

        case .toggleSplitZoom:
            guard tree.panes.count > 1 else { return false }
            update { $0.toggleZoom(pane) }

        case .equalizeSplits:
            guard tree.panes.count > 1 else { return false }
            update { $0.modifyTree(containing: pane) { $0.equalize() } }

        case .resizeSplit(let direction, let points):
            guard tree.panes.count > 1 else { return false }
            update { store in
                store.modifyTree(containing: pane) {
                    $0.resize(
                        pane, toward: direction, by: points, in: bounds,
                        dividerThickness: WorkspaceView.dividerThickness,
                        minimumExtent: WorkspaceView.minimumPaneExtent)
                }
            }

        case .newWorkspace:
            chooseWorkspaceFolder()

        case .selectWorkspace(let target):
            switch target {
            case .position(let position): update { $0.select(at: position) }
            case .previous: update { $0.selectPrevious() }
            case .next: update { $0.selectNext() }
            case .last: update { $0.select(at: $0.unarchived.count - 1) }
            }

        case .closeWorkspace:
            closeWorkspaces([workspace.id])

        case .closeWindow:
            window?.performClose(nil)
        }
        return true
    }

    /// The session in `pane` has ended, and its pane goes with it, shown or
    /// not: its terminal would hold the last screen until a key is pressed.
    /// Only beamd's word closes one. A terminal's own word would not do: with
    /// beamd gone every terminal exits at once, and every pane would close.
    /// Nor does a shell that never got going close its pane: one whose
    /// startup files exit would close every saved workspace at launch, each
    /// opening the next. That pane says the process exited, and waits.
    func sessionEnded(in pane: Pane.ID) {
        delegates.forget(pane)
        if let view = paneViews[pane], !view.hasWorkingShell { return }
        let keyboard = window?.firstResponder as? NSView
        let hadKeyboard = paneViews[pane].map { keyboard?.isDescendant(of: $0) == true } ?? false
        update(movesKeyboardFocus: hadKeyboard) { $0.closePane(pane) }
    }

    /// Asks for a project folder and opens a new workspace for it, beside
    /// any already open there.
    func chooseWorkspaceFolder() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Open"
        panel.message = "Choose a project folder for the new workspace."
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.update { $0.create(folder: url.path) }
        }
    }

    /// Closes `ids` together, asking once for all of them.
    func closeWorkspaces(_ ids: [Workspace.ID]) {
        let message = ids.count == 1 ? "Close this workspace?" : "Close these \(ids.count) workspaces?"
        confirmClose(message, needed: ids.contains(where: needsConfirmClose)) { [weak self] in
            self?.update { store in
                for id in ids { store.close(id) }
            }
        }
    }

    // MARK: Sidebar commands

    func perform(_ command: SidebarViewController.Command, on id: Workspace.ID) {
        switch command {
        case .select:
            update { $0.select(id) }
        case .setPinned(let pinned):
            update { $0.setPinned(id, pinned) }
        case .setColor(let color):
            update { $0.setColor(id, color) }
        case .setArchived(let archived):
            update { $0.setArchived(id, archived) }
        case .rename(let name):
            // The edit ended because the keyboard went somewhere: to the
            // terminal on Return or Escape, else to whatever was clicked.
            update(movesKeyboardFocus: false) { $0.rename(id, to: name) }
        case .movePane(let pane):
            update { $0.movePane(pane, toWorkspace: id) }
        }
    }

    // MARK: Launcher

    /// Opens `entry` in the selected workspace's folder: in a new pane tiled
    /// beside the workspace's largest, or, for an agent in a workspace that
    /// is still only its untouched shell, in that shell's place.
    func open(_ entry: LauncherEntry) {
        guard let id = store.selection else { return }
        let bounds = workspaceView(for: id)?.bounds ?? .zero
        update { $0.launch(entry.command, in: id, bounds: bounds) }
    }

    /// Whether `entry` can open now: an agent needs to be installed.
    func canOpen(_ entry: LauncherEntry) -> Bool {
        guard store.selectedWorkspace != nil else { return false }
        guard case .agent(let agent) = entry else { return true }
        return installedAgents.agents.contains(agent)
    }

    // MARK: Menu actions

    /// Opens the `LauncherEntry` in the item's `representedObject`.
    @objc func openLauncherEntry(_ sender: NSMenuItem) {
        guard let entry = sender.representedObject as? LauncherEntry else { return }
        open(entry)
    }

    /// View > Title Bar Launchers: shows or hides the title bar's launcher
    /// for the `LauncherEntry` in the item's `representedObject`.
    @objc func toggleLauncherShown(_ sender: NSMenuItem) {
        guard let entry = sender.representedObject as? LauncherEntry else { return }
        update { $0.hiddenLaunchers.formSymmetricDifference([entry]) }
    }

    /// Runs the Ghostty keybinding action in the item's `representedObject`
    /// on the focused pane, the same path its key takes. A document has no
    /// surface to run it, so Beam acts on it itself.
    @objc func performBindingAction(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? String, let pane = focusedPane else { return }
        if let terminal = pane.terminal {
            terminal.performBindingAction(action)
        } else if let action = BindingAction(action) {
            perform(action, from: pane.id)
        }
    }

    /// Acts on a keybinding action from document `pane` as a terminal's
    /// surface would. False when Beam has nothing to do for it.
    @discardableResult
    func perform(_ action: BindingAction, from pane: Pane.ID) -> Bool {
        guard let event = TerminalEvent(action, size: paneViews[pane]?.bounds.size ?? .zero) else { return false }
        return handle(event, from: pane)
    }

    @objc func toggleShowsArchived(_ sender: Any?) {
        update { $0.showsArchived.toggle() }
    }

    /// Opens the switcher on everything there is to go to, or closes it.
    @objc func toggleSwitcher(_ sender: Any?) {
        guard switcher == nil else {
            closeSwitcher()
            return
        }
        showSwitcher(switcherItems() + launcherItems(), placeholder: "Go to a workspace or pane, or open an agent")
    }

    /// Opens the switcher on `items` near the top of the window.
    func showSwitcher(_ items: [SwitcherViewController.Item], placeholder: String) {
        guard let window else { return }
        let controller = SwitcherViewController(items: items, placeholder: placeholder)
        controller.onPick = { [weak self] target in
            self?.closeSwitcher()
            self?.go(to: target)
        }
        controller.onCancel = { [weak self] in self?.closeSwitcher() }
        let panel = SwitcherPanel(contentViewController: controller)
        panel.onResignKey = { [weak self] in self?.closeSwitcher() }

        // Centred, a little below the title bar; it grows downward as results
        // come in.
        let size = SwitcherViewController.size(rows: 0)
        let top = window.frame.minY + window.contentLayoutRect.maxY - 56
        panel.setFrame(
            NSRect(x: window.frame.midX - size.width / 2, y: top - size.height, width: size.width, height: size.height),
            display: false)
        switcher = panel
        window.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)
    }

    func closeSwitcher() {
        guard let panel = switcher else { return }
        switcher = nil
        window?.removeChildWindow(panel)
        panel.orderOut(nil)
        window?.makeKey()
    }

    /// Every workspace the sidebar shows, each followed by its panes. A
    /// document goes by its file's name; a terminal by its agent, else by
    /// its directory named from the workspace (terminal titles are mostly
    /// that same path in full), and one whose agent has reported shows its
    /// state.
    private func switcherItems() -> [SwitcherViewController.Item] {
        store.sidebar.flatMap { workspace in
            let folder = (workspace.folder as NSString).abbreviatingWithTildeInPath
            let detail = [folder, branches[workspace.id]].compactMap { $0 }.joined(separator: " · ")
            let panes = workspace.tree.panes.map { pane in
                if let document = pane.document {
                    return SwitcherViewController.Item(
                        target: .pane(pane.id), title: (document as NSString).lastPathComponent,
                        detail: workspace.name, symbol: "doc.text")
                }
                let directory = pane.workingDirectory ?? workspace.folder
                let title =
                    agentLabel(of: pane) ?? workspace.relativeName(of: directory)
                    ?? (directory as NSString).abbreviatingWithTildeInPath
                return SwitcherViewController.Item(
                    target: .pane(pane.id), title: title, detail: workspace.name,
                    symbol: activity[pane.id]?.symbolName ?? "terminal")
            }
            let symbol = workspace.isArchived ? "archivebox" : workspace.isPinned ? "pin" : "folder"
            let item = SwitcherViewController.Item(
                target: .workspace(workspace.id), title: workspace.name, detail: detail, symbol: symbol)
            return [item] + panes
        }
    }

    /// What the launcher can open in the selected workspace, after
    /// everything there is to go to.
    private func launcherItems() -> [SwitcherViewController.Item] {
        guard let workspace = store.selectedWorkspace else { return [] }
        return LauncherEntry.all.filter(canOpen).map { entry in
            SwitcherViewController.Item(
                target: .launch(entry), title: entry.title, detail: workspace.name, symbol: "plus.rectangle")
        }
    }

    private func go(to target: SwitcherViewController.Item.Target) {
        switch target {
        case .launch(let entry):
            open(entry)
        case .workspace(let id):
            update { $0.select(id) }
        case .pane(let pane):
            reveal(pane)
        case .conversation(let conversation):
            guard let id = store.selection else { return }
            let bounds = workspaceView(for: id)?.bounds ?? .zero
            update { $0.resume(conversation, in: id, bounds: bounds) }
        }
    }

    /// Selects `pane`'s workspace and focuses it.
    func reveal(_ pane: Pane.ID) {
        guard let workspace = store.workspaceID(containing: pane) else { return }
        update {
            $0.select(workspace)
            $0.focus(pane)
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(performBindingAction(_:)):
            // Tagged items select the workspace at that sidebar position.
            if menuItem.tag > 0 {
                let unarchived = store.unarchived
                guard unarchived.indices.contains(menuItem.tag - 1) else {
                    menuItem.title = "Workspace \(menuItem.tag)"
                    return false
                }
                menuItem.title = unarchived[menuItem.tag - 1].name
            }
            return focusedPane != nil
        case #selector(openLauncherEntry(_:)):
            return (menuItem.representedObject as? LauncherEntry).map(canOpen) ?? false
        case #selector(showConversations(_:)):
            return store.selectedWorkspace != nil && installedAgents.agents.contains(where: \.listsConversations)
        case #selector(toggleLauncherShown(_:)):
            guard let entry = menuItem.representedObject as? LauncherEntry else { return false }
            menuItem.state = store.hiddenLaunchers.contains(entry) ? .off : .on
            return true
        case #selector(toggleAgentsAskEachOther(_:)):
            menuItem.state = store.agentsAskEachOther ? .on : .off
            return true
        case #selector(goToNextAgentNeedingUser(_:)):
            return nextAgentNeedingUser != nil
        case #selector(updateAgent(_:)), #selector(updateAllAgents(_:)):
            return canUpdate(menuItem)
        case #selector(toggleShowsArchived(_:)):
            menuItem.state = store.showsArchived ? .on : .off
            return true
        case #selector(toggleShowsPreviews(_:)):
            menuItem.state = store.showsPreviews ? .on : .off
            return true
        default:
            return true
        }
    }
}
