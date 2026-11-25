import AppKit
import BeamCore
import BeamProtocol

// The conversations the installed agents keep for the selected workspace's
// folder.
extension MainWindowController {
    /// Where session files are read, off the main thread.
    private static let historyQueue = DispatchQueue(label: "dev.beam.terminal.history", qos: .userInitiated)

    /// Shell > Resume Conversation… and the title bar's clock: opens the
    /// switcher on the selected workspace's past conversations with every
    /// installed agent that keeps them, newest first, or closes it. Picking
    /// one opens it in a pane (see `WorkspaceStore.resume`).
    @objc func showConversations(_ sender: Any?) {
        guard switcher == nil else {
            closeSwitcher()
            return
        }
        guard let workspace = store.selectedWorkspace else { return }
        let (id, folder) = (workspace.id, workspace.folder)
        let agents = Agent.allCases.filter { $0.listsConversations && installedAgents.agents.contains($0) }
        let home = NSHomeDirectory()
        Self.historyQueue.async { [weak self] in
            let conversations = agents.flatMap { $0.conversations(in: folder, home: home) }
                .sorted { $0.modified > $1.modified }
            DispatchQueue.main.async { self?.show(conversations, of: id, from: agents) }
        }
    }

    private func show(_ conversations: [Conversation], of id: Workspace.ID, from agents: [Agent]) {
        // The user may have moved on while the files were read.
        guard switcher == nil, store.selection == id, let workspace = store.workspace(id) else { return }
        let ages = RelativeDateTimeFormatter()
        ages.dateTimeStyle = .named
        let now = Date()
        let items = conversations.map { conversation in
            // One from a folder inside the workspace's says which.
            let name = workspace.relativeName(of: conversation.folder)
            let folder = name == workspace.name ? nil : name
            // Never in the future, whatever the clock did since.
            let age = ages.localizedString(for: min(conversation.modified, now), relativeTo: now)
            let agent = agents.count > 1 ? conversation.agent.name : nil
            return SwitcherViewController.Item(
                target: .conversation(conversation), title: conversation.title,
                detail: [agent, folder, age].compactMap(\.self).joined(separator: " · "), symbol: "bubble.left")
        }
        // Named when there is only one, as "No Claude conversations".
        let kind = agents.count == 1 ? "\(agents[0].name) conversations" : "conversations"
        let placeholder =
            items.isEmpty ? "No \(kind) in \(workspace.name) yet" : "Resume a conversation in \(workspace.name)"
        showSwitcher(items, placeholder: placeholder)
    }
}
