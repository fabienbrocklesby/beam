import BeamCore
import Foundation
import Testing

struct WorkspaceStoreTests {
    /// Three open workspaces, `/one` selected.
    func makeStore() -> (store: WorkspaceStore, one: Workspace.ID, two: Workspace.ID, three: Workspace.ID) {
        var store = WorkspaceStore()
        let three = store.open(folder: "/three")
        let two = store.open(folder: "/two")
        let one = store.open(folder: "/one")
        return (store, one, two, three)
    }

    func folders(_ workspaces: [Workspace]) -> [String] { workspaces.map(\.folder) }

    // MARK: Opening

    @Test func openingAFolderStartsOneShellThereAndSelectsIt() throws {
        var store = WorkspaceStore()
        let id = store.open(folder: "/Users/me/Code/beam")
        let workspace = try #require(store.workspace(id))
        #expect(store.selection == id)
        #expect(workspace.name == "beam")
        #expect(workspace.tree.panes.map(\.workingDirectory) == ["/Users/me/Code/beam"])
        #expect(workspace.focusedPane == workspace.tree.panes.first?.id)
    }

    @Test func openingAFolderTwiceSelectsTheExistingWorkspace() {
        var (store, one, two, _) = makeStore()
        #expect(store.open(folder: "/two") == two)
        #expect(store.selection == two)
        #expect(store.workspaces.count == 3)
        #expect(store.open(folder: "/one/") == one)
    }

    @Test func creatingAWorkspaceInAnOpenFolderAddsAnother() throws {
        var (store, one, _, _) = makeStore()
        let another = store.create(folder: "/one/")
        #expect(another != one)
        #expect(store.selection == another)
        #expect(folders(store.workspaces) == ["/three", "/two", "/one", "/one"])
        let workspace = try #require(store.workspace(another))
        #expect(workspace.tree.panes.map(\.workingDirectory) == ["/one"])
        #expect(store.open(folder: "/one") == one)
    }

    @Test func aNewWorkspaceIsNumberedUntilItsNameIsFree() {
        var store = WorkspaceStore()
        store.open(folder: "/Users/me/Code/beam")
        let second = store.create(folder: "/Users/me/Code/beam")
        let fork = store.create(folder: "/Users/me/Forks/beam")
        #expect(store.workspace(second)?.name == "beam 2")
        #expect(store.workspace(fork)?.name == "beam 3")
        store.rename(second, to: "review")
        let third = store.create(folder: "/Users/me/Code/beam")
        #expect(store.workspace(third)?.name == "beam 2")
    }

    @Test func renamingTrimsTheNameAndAnEmptyNameIsTheFolders() {
        var (store, one, _, _) = makeStore()
        store.rename(one, to: "  api server\n")
        #expect(store.workspace(one)?.name == "api server")
        store.rename(one, to: " \t")
        #expect(store.workspace(one)?.name == "one")
    }

    @Test func openingAnArchivedFolderBringsItBack() {
        var (store, _, two, _) = makeStore()
        store.setArchived(two, true)
        #expect(store.open(folder: "/two") == two)
        #expect(store.workspace(two)?.isArchived == false)
        #expect(store.workspace(two)?.tree.isEmpty == false)
    }

    // MARK: Order and switching

    @Test func sidebarListsPinnedFirstAndHidesArchived() {
        var (store, _, two, three) = makeStore()
        #expect(folders(store.sidebar) == ["/three", "/two", "/one"])
        store.setPinned(two, true)
        #expect(folders(store.sidebar) == ["/two", "/three", "/one"])
        store.setArchived(three, true)
        #expect(folders(store.sidebar) == ["/two", "/one"])
        store.showsArchived = true
        #expect(folders(store.sidebar) == ["/two", "/one", "/three"])
    }

    @Test func selectingByPositionFollowsTheSidebar() {
        var (store, one, two, three) = makeStore()
        store.select(at: 0)
        #expect(store.selection == three)
        store.select(at: 2)
        #expect(store.selection == one)
        store.select(at: 9)
        #expect(store.selection == one)
        store.setPinned(two, true)
        store.select(at: 0)
        #expect(store.selection == two)
    }

    @Test func nextAndPreviousWrapAroundTheSidebar() {
        var (store, one, _, three) = makeStore()
        store.selectNext()
        #expect(store.selection == three)
        store.selectPrevious()
        #expect(store.selection == one)
    }

    @Test func switchingSkipsShownArchivedWorkspaces() {
        var (store, one, two, three) = makeStore()
        store.setArchived(two, true)
        store.showsArchived = true
        #expect(folders(store.unarchived) == ["/three", "/one"])

        store.select(at: 2)
        #expect(store.selection == one)
        store.selectNext()
        #expect(store.selection == three)
        store.selectPrevious()
        #expect(store.selection == one)
        #expect(store.workspace(two)?.isArchived == true)
    }

    // MARK: Reordering

    @Test func movingAWorkspaceReordersItsSection() {
        var (store, one, _, three) = makeStore()
        store.moveWorkspaces([one], pinned: false, to: 0)
        #expect(folders(store.sidebar) == ["/one", "/three", "/two"])
        store.moveWorkspaces([one], pinned: false, to: 3)
        #expect(folders(store.sidebar) == ["/three", "/two", "/one"])
        store.moveWorkspaces([three], pinned: false, to: 2)
        #expect(folders(store.sidebar) == ["/two", "/three", "/one"])
    }

    @Test func droppingAWorkspaceWhereItIsChangesNothing() {
        var (store, _, two, three) = makeStore()
        store.setPinned(three, true)
        let before = store
        store.moveWorkspaces([three], pinned: true, to: 0)
        store.moveWorkspaces([three], pinned: true, to: 1)
        store.moveWorkspaces([two], pinned: false, to: 0)
        store.moveWorkspaces([two], pinned: false, to: 1)
        #expect(store == before)
    }

    @Test func aWorkspaceDroppedInTheOtherSectionJoinsIt() {
        var (store, one, two, three) = makeStore()
        store.setPinned(three, true)

        // The end of the pinned section and the start of the rest are the
        // same place in the list; the section says which was meant.
        store.moveWorkspaces([two], pinned: true, to: 1)
        #expect(folders(store.sidebar) == ["/three", "/two", "/one"])
        #expect(store.workspace(two)?.isPinned == true)

        store.moveWorkspaces([three], pinned: false, to: 0)
        #expect(folders(store.sidebar) == ["/two", "/three", "/one"])
        #expect(store.workspace(three)?.isPinned == false)

        store.moveWorkspaces([one], pinned: true, to: 0)
        #expect(folders(store.sidebar) == ["/one", "/two", "/three"])
        #expect(store.workspace(one)?.isPinned == true)
    }

    @Test func archivedWorkspacesStayLastAndDoNotMove() {
        var (store, one, two, _) = makeStore()
        store.setArchived(two, true)
        store.showsArchived = true
        store.moveWorkspaces([two], pinned: false, to: 0)
        #expect(folders(store.sidebar) == ["/three", "/one", "/two"])
        store.moveWorkspaces([one], pinned: false, to: 0)
        #expect(folders(store.sidebar) == ["/one", "/three", "/two"])
    }

    @Test func switchingByNumberFollowsTheNewOrder() {
        var (store, one, _, _) = makeStore()
        store.select(at: 0)
        store.moveWorkspaces([one], pinned: false, to: 0)
        store.select(at: 0)
        #expect(store.selection == one)
    }

    // MARK: Panes

    @Test func movingAPaneRearrangesItsWorkspaceAndFocusesIt() throws {
        var (store, one, _, _) = makeStore()
        let first = try #require(store.workspace(one)?.focusedPane)
        let secondResult = store.split(first, toward: .right)
        let second = try #require(secondResult)
        store.focus(first)

        store.movePane(second, onto: first, .beside(.up))
        let workspace = try #require(store.workspace(one))
        #expect(workspace.tree.panes.map(\.id) == [second, first])
        #expect(workspace.focusedPane == second)
    }

    @Test func aPaneDoesNotMoveIntoAnotherWorkspace() throws {
        var (store, one, two, _) = makeStore()
        let first = try #require(store.workspace(one)?.focusedPane)
        let other = try #require(store.workspace(two)?.focusedPane)
        let before = store
        store.movePane(first, onto: other, .beside(.left))
        store.movePane(first, onto: first, .swap)
        #expect(store == before)
    }

    @Test func splitAddsAFocusedPaneInTheWorkspaceFolder() throws {
        var (store, one, _, _) = makeStore()
        let first = try #require(store.workspace(one)?.focusedPane)
        store.updatePane(first) { $0.workingDirectory = "/one/src" }
        let addedResult = store.split(first, toward: .right)
        let added = try #require(addedResult)
        let workspace = try #require(store.workspace(one))
        #expect(workspace.tree.panes.map(\.id) == [first, added])
        #expect(workspace.tree.pane(added)?.workingDirectory == "/one")
        #expect(workspace.focusedPane == added)
    }

    @Test func focusingAnotherPaneEndsZoom() throws {
        var (store, one, _, _) = makeStore()
        let first = try #require(store.workspace(one)?.focusedPane)
        let secondResult = store.split(first, toward: .down)
        let second = try #require(secondResult)
        store.toggleZoom(second)
        #expect(store.workspace(one)?.tree.zoomed == second)
        store.focus(second)
        #expect(store.workspace(one)?.tree.zoomed == second)
        store.focus(first)
        #expect(store.workspace(one)?.tree.zoomed == nil)
        #expect(store.workspace(one)?.focusedPane == first)
    }

    @Test func treeChangesFindTheWorkspaceByID() throws {
        var (store, one, two, _) = makeStore()
        let first = try #require(store.workspace(one)?.focusedPane)
        store.split(first, toward: .right)
        var expected = try #require(store.workspace(one)?.tree)
        expected.setRatio(0.3, at: [])
        let untouched = store.workspace(two)

        store.modifyTree(of: one) { $0.setRatio(0.3, at: []) }
        #expect(store.workspace(one)?.tree == expected)
        #expect(store.workspace(two) == untouched)
    }

    @Test func closingAPaneFocusesItsNeighbour() throws {
        var (store, one, _, _) = makeStore()
        let first = try #require(store.workspace(one)?.focusedPane)
        let secondResult = store.split(first, toward: .right)
        let second = try #require(secondResult)
        store.closePane(second)
        #expect(store.workspace(one)?.focusedPane == first)
        #expect(store.workspace(one)?.tree.panes.map(\.id) == [first])
    }

    @Test func closingTheLastPaneClosesTheWorkspaceAndSelectsTheNextOne() throws {
        var (store, one, two, three) = makeStore()
        store.select(two)
        store.closePane(try #require(store.workspace(two)?.focusedPane))
        #expect(store.workspace(two) == nil)
        #expect(store.selection == one)

        store.closePane(try #require(store.workspace(one)?.focusedPane))
        #expect(store.selection == three)

        store.closePane(try #require(store.workspace(three)?.focusedPane))
        #expect(store.workspaces.isEmpty)
        #expect(store.selection == nil)
    }

    @Test func aPinnedWorkspaceOutlivesItsLastPane() throws {
        var (store, one, two, _) = makeStore()
        store.setPinned(two, true)
        store.select(two)
        store.closePane(try #require(store.workspace(two)?.focusedPane))
        #expect(store.workspace(two)?.tree.isEmpty == true)
        #expect(store.workspace(two)?.focusedPane == nil)
        #expect(store.selection != two)
        _ = one
    }

    /// Close Workspace used to empty a pinned workspace and leave its row,
    /// which looked like nothing had happened.
    @Test func closingAPinnedWorkspaceRemovesIt() {
        var (store, _, two, three) = makeStore()
        store.setPinned(two, true)
        store.select(two)
        store.close(two)
        #expect(store.workspace(two) == nil)
        #expect(store.selection == three)
    }

    @Test func movingSeveralWorkspacesKeepsThemTogetherInOrder() {
        var (store, one, two, three) = makeStore()
        let four = store.open(folder: "/four")
        // Rows are three, two, one, four. The gap counts the moving rows too.
        store.moveWorkspaces([two, three], pinned: false, to: 3)
        #expect(store.unarchived.map(\.id) == [one, three, two, four])
        store.moveWorkspaces([two, four], pinned: false, to: 0)
        #expect(store.unarchived.map(\.id) == [two, four, one, three])
    }

    @Test func movingWorkspacesFromBothSectionsPutsThemInTheOneDroppedIn() {
        var (store, one, two, three) = makeStore()
        store.setPinned(one, true)
        store.moveWorkspaces([one, two], pinned: true, to: 1)
        #expect(store.unarchived.map(\.id) == [one, two, three])
        #expect(store.unarchived.map(\.isPinned) == [true, true, false])
    }

    /// The sidebar closes several at once. The workspace that opens next is
    /// the nearest one left, not one that is closing too.
    @Test func closingSeveralWorkspacesSelectsTheNearestOneLeft() {
        var (store, one, two, three) = makeStore()
        let four = store.open(folder: "/four")
        store.select(two)
        for id in [two, one] { store.close(id) }
        #expect(store.workspaces.map(\.id) == [three, four])
        #expect(store.selection == four)
    }

    @Test func closingAnEmptyPinnedWorkspaceRemovesIt() throws {
        var (store, one, two, _) = makeStore()
        store.setPinned(two, true)
        store.closePane(try #require(store.workspace(two)?.focusedPane))
        store.close(two)
        #expect(store.workspace(two) == nil)
        #expect(store.selection == one)
    }

    @Test func selectionSkipsEmptyWorkspacesAndEndsWhenNoneAreOpen() throws {
        var store = WorkspaceStore()
        let pinned = store.open(folder: "/pinned")
        store.setPinned(pinned, true)
        store.closePane(try #require(store.workspace(pinned)?.focusedPane))
        #expect(store.selection == nil)
    }

    @Test func selectingAnEmptyWorkspaceStartsAShellInItsFolder() throws {
        var (store, _, two, _) = makeStore()
        store.setPinned(two, true)
        store.closePane(try #require(store.workspace(two)?.focusedPane))
        store.select(two)
        let workspace = try #require(store.workspace(two))
        #expect(workspace.tree.panes.map(\.workingDirectory) == ["/two"])
        #expect(workspace.focusedPane == workspace.tree.panes.first?.id)
    }

    @Test func openingAPaneTilesItInTheWorkspaceFolderAndFocusesIt() throws {
        var (store, one, _, _) = makeStore()
        let first = try #require(store.workspace(one)?.focusedPane)
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 600)
        let opened = store.openPane(running: "claude", in: one, bounds: bounds)
        let added = try #require(opened)
        let workspace = try #require(store.workspace(one))
        #expect(workspace.tree.panes.map(\.id) == [first, added])
        #expect(workspace.tree.pane(added)?.workingDirectory == "/one")
        #expect(workspace.tree.pane(added)?.command == "claude")
        #expect(workspace.focusedPane == added)
    }

    @Test func aPaneCanOpenInAnotherFolder() throws {
        var (store, one, _, _) = makeStore()
        let opened = store.openPane(running: "brew upgrade gemini-cli", in: one, folder: "/home", bounds: .zero)
        let added = try #require(opened)
        #expect(store.workspace(one)?.tree.pane(added)?.workingDirectory == "/home")
        #expect(store.workspace(one)?.folder == "/one")
    }

    @Test func openingAPaneInAnEmptyWorkspaceFillsIt() throws {
        var (store, one, two, _) = makeStore()
        store.setPinned(two, true)
        store.closePane(try #require(store.workspace(two)?.focusedPane))
        let opened = store.openPane(running: nil, in: two, bounds: .zero)
        let added = try #require(opened)
        #expect(store.workspace(two)?.tree.panes.map(\.id) == [added])
        #expect(store.workspace(two)?.focusedPane == added)
        #expect(store.selection == one)
        let unknown = store.openPane(running: nil, in: Workspace.ID(), bounds: .zero)
        #expect(unknown == nil)
    }

    // MARK: Launching

    @Test func anAgentTakesTheUntouchedShellsPlace() throws {
        var store = WorkspaceStore()
        let id = store.create(folder: "/w")
        let shell = try #require(store.workspace(id)?.focusedPane)
        let launched = store.launch("claude", in: id, bounds: .zero)
        let agent = try #require(launched)
        let workspace = try #require(store.workspace(id))
        #expect(agent != shell)
        #expect(workspace.tree.panes.map(\.id) == [agent])
        #expect(workspace.tree.pane(agent)?.command == "claude")
        #expect(workspace.tree.pane(agent)?.workingDirectory == "/w")
        #expect(workspace.focusedPane == agent)
    }

    // MARK: Resuming a conversation

    private func conversation(_ session: String, in folder: String = "/w") -> Conversation {
        Conversation(
            agent: .claude, session: session, folder: folder, title: "Restore sessions",
            modified: Date(timeIntervalSince1970: 0))
    }

    @Test func aConversationOpensWhereItRanAndResumesItsSession() throws {
        var store = WorkspaceStore()
        let id = store.create(folder: "/w")
        let shell = try #require(store.workspace(id)?.focusedPane)
        store.markUsed(shell)
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 600)

        let resumed = store.resume(conversation("abc-123", in: "/w/Sources"), in: id, bounds: bounds)
        let pane = try #require(resumed)
        let workspace = try #require(store.workspace(id))
        #expect(Set(workspace.tree.panes.map(\.id)) == [shell, pane])
        #expect(workspace.tree.pane(pane)?.command == "claude --resume abc-123")
        #expect(workspace.tree.pane(pane)?.workingDirectory == "/w/Sources")
        #expect(workspace.tree.pane(pane)?.agentSession == "abc-123")
        #expect(workspace.focusedPane == pane)
    }

    @Test func aConversationTakesTheUntouchedShellsPlace() throws {
        var store = WorkspaceStore()
        let id = store.create(folder: "/w")
        let resumed = store.resume(conversation("abc-123", in: "/w/Sources"), in: id, bounds: .zero)
        let pane = try #require(resumed)
        let workspace = try #require(store.workspace(id))
        #expect(workspace.tree.panes.map(\.id) == [pane])
        #expect(workspace.tree.pane(pane)?.workingDirectory == "/w/Sources")
    }

    @Test func aConversationAlreadyOpenIsShownWhereItIs() throws {
        var store = WorkspaceStore()
        let first = store.create(folder: "/w")
        let opened = store.resume(conversation("abc-123"), in: first, bounds: .zero)
        let pane = try #require(opened)
        let second = store.create(folder: "/w")
        #expect(store.selection == second)

        #expect(store.resume(conversation("abc-123"), in: second, bounds: .zero) == pane)
        #expect(store.selection == first)
        #expect(store.workspace(first)?.focusedPane == pane)
        #expect(store.workspace(second)?.tree.panes.count == 1)
        #expect(store.workspace(first)?.tree.panes.count == 1)
    }

    /// A pane keeps its session's ID until its shell says the agent
    /// finished, which clears both. One left behind names nothing running.
    @Test func aConversationWhoseAgentExitedOpensAgain() throws {
        var store = WorkspaceStore()
        let id = store.create(folder: "/w")
        let opened = store.resume(conversation("abc-123"), in: id, bounds: .zero)
        let exited = try #require(opened)
        store.updatePane(exited) { $0.command = nil }

        let again = store.resume(conversation("abc-123"), in: id, bounds: .zero)
        #expect(again != nil)
        #expect(again != exited)
    }

    @Test func theNextAgentOpensBesideTheFirst() throws {
        var store = WorkspaceStore()
        let id = store.create(folder: "/w")
        let first = store.launch("claude", in: id, bounds: .zero)
        let second = store.launch("codex", in: id, bounds: .zero)
        let panes = [try #require(first), try #require(second)]
        #expect(store.workspace(id)?.tree.panes.map(\.id) == panes)
    }

    @Test func aShellThatWasUsedIsKept() throws {
        var store = WorkspaceStore()
        let id = store.create(folder: "/w")
        let shell = try #require(store.workspace(id)?.focusedPane)
        store.markUsed(shell)
        let launched = store.launch("claude", in: id, bounds: .zero)
        #expect(store.workspace(id)?.tree.panes.map(\.id) == [shell, try #require(launched)])
    }

    @Test func aPlainShellOpensBesideTheUntouchedOne() throws {
        var store = WorkspaceStore()
        let id = store.create(folder: "/w")
        let shell = try #require(store.workspace(id)?.focusedPane)
        let launched = store.launch(nil, in: id, bounds: .zero)
        #expect(store.workspace(id)?.tree.panes.map(\.id) == [shell, try #require(launched)])
    }

    /// Only a workspace that is nothing but its untouched shell: beside
    /// another pane the shell stays, and alone again it gives way.
    @Test func theUntouchedShellStaysWhileItHasCompany() throws {
        var store = WorkspaceStore()
        let id = store.create(folder: "/w")
        let shell = try #require(store.workspace(id)?.focusedPane)
        let split = store.split(shell, toward: .right)
        let other = try #require(split)
        let beside = store.launch("claude", in: id, bounds: .zero)
        let first = try #require(beside)
        #expect(store.workspace(id)?.tree.panes.count == 3)

        store.closePane(other)
        store.closePane(first)
        let alone = store.launch("claude", in: id, bounds: .zero)
        #expect(store.workspace(id)?.tree.panes.map(\.id) == [try #require(alone)])
    }

    @Test func theShellAnEmptyWorkspaceStartsAgainIsUntouched() throws {
        var (store, _, two, _) = makeStore()
        store.setPinned(two, true)
        let first = try #require(store.workspace(two)?.focusedPane)
        store.markUsed(first)
        store.closePane(first)
        store.select(two)
        let launched = store.launch("claude", in: two, bounds: .zero)
        #expect(store.workspace(two)?.tree.panes.map(\.id) == [try #require(launched)])
    }

    /// A state file from before Beam marked the shell says nothing of
    /// whether it was used, so it counts as used.
    @Test func aShellSavedWithoutTheMarkIsKept() throws {
        var store = WorkspaceStore()
        store.create(folder: "/w")
        let data = try JSONEncoder().encode(store)
        var json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        var saved = try #require(json["workspaces"] as? [[String: Any]])
        #expect(saved[0].removeValue(forKey: "untouchedShell") != nil)
        json["workspaces"] = saved
        var old = try JSONDecoder().decode(WorkspaceStore.self, from: try JSONSerialization.data(withJSONObject: json))
        let id = try #require(old.selection)
        old.launch("claude", in: id, bounds: .zero)
        #expect(old.workspace(id)?.tree.panes.count == 2)
    }

    // MARK: Pin, archive, colour

    /// Archiving used to close the panes, which ended the agents in them.
    @Test func archivingKeepsThePanesAndSelectsTheAdjacentWorkspace() throws {
        var (store, one, two, _) = makeStore()
        let before = try #require(store.workspace(one))
        store.setArchived(one, true)
        #expect(store.workspace(one)?.isArchived == true)
        #expect(store.workspace(one)?.tree == before.tree)
        #expect(store.selection == two)

        store.select(one)
        #expect(store.workspace(one) == before)
    }

    @Test func anArchivedWorkspaceOutlivesItsLastPane() throws {
        var (store, one, two, _) = makeStore()
        store.setArchived(two, true)
        store.closePane(try #require(store.workspace(two)?.focusedPane))
        #expect(store.workspace(two)?.isArchived == true)
        #expect(store.workspace(two)?.tree.isEmpty == true)
        #expect(store.selection == one)

        store.select(two)
        #expect(store.workspace(two)?.tree.panes.map(\.workingDirectory) == ["/two"])
    }

    @Test func colourIsStored() {
        var (store, one, _, _) = makeStore()
        store.setColor(one, .purple)
        #expect(store.workspace(one)?.color == .purple)
        store.setColor(one, nil)
        #expect(store.workspace(one)?.color == nil)
    }

    @Test func paneIDsAreFoundAcrossWorkspaces() throws {
        let (store, _, two, _) = makeStore()
        let pane = try #require(store.workspace(two)?.focusedPane)
        #expect(store.workspaceID(containing: pane) == two)
    }

    // MARK: Launch

    @Test func launchKeepsAnOpenSelection() {
        var (store, _, _, _) = makeStore()
        let saved = store
        store.prepareForLaunch(home: "/home") { _ in true }
        #expect(store == saved)
    }

    @Test func launchReopensTheFirstPinnedWorkspaceWhenNoneWasOpen() throws {
        var store = WorkspaceStore()
        let first = store.open(folder: "/first")
        let second = store.open(folder: "/second")
        store.setPinned(first, true)
        store.setPinned(second, true)
        store.closePane(try #require(store.workspace(second)?.focusedPane))
        store.closePane(try #require(store.workspace(first)?.focusedPane))
        #expect(store.selection == nil)

        store.prepareForLaunch(home: "/home") { _ in true }
        #expect(store.selection == first)
        #expect(store.workspace(first)?.tree.panes.map(\.workingDirectory) == ["/first"])
        #expect(store.workspace(second)?.tree.isEmpty == true)
        #expect(folders(store.sidebar) == ["/first", "/second"])
    }

    @Test func launchWithNothingSavedOpensHome() {
        var store = WorkspaceStore()
        store.prepareForLaunch(home: "/Users/me") { _ in true }
        #expect(folders(store.sidebar) == ["/Users/me"])
        #expect(store.selectedWorkspace?.folder == "/Users/me")
    }

    @Test func launchWithEveryWorkspaceArchivedOpensHome() {
        var (store, one, two, three) = makeStore()
        for id in [one, two, three] { store.setArchived(id, true) }
        store.prepareForLaunch(home: "/home") { _ in true }
        #expect(store.selectedWorkspace?.folder == "/home")
        #expect(store.workspace(one)?.isArchived == true)
    }

    @Test func launchMovesPanesOutOfDirectoriesThatAreGone() throws {
        var store = WorkspaceStore()
        let kept = store.open(folder: "/kept")
        let pane = try #require(store.workspace(kept)?.focusedPane)
        store.updatePane(pane) { $0.workingDirectory = "/kept/deleted-worktree" }
        let gone = store.open(folder: "/gone")

        store.prepareForLaunch(home: "/home") { ["/kept", "/home"].contains($0) }
        #expect(store.workspace(kept)?.tree.panes.map(\.workingDirectory) == ["/kept"])
        #expect(store.workspace(gone)?.tree.panes.map(\.workingDirectory) == ["/home"])
        #expect(store.selection == gone)
    }

    @Test func launchResumesAgentsAndRunsOtherCommandsAgain() throws {
        var store = WorkspaceStore()
        let id = store.open(folder: "/w")
        let shell = try #require(store.workspace(id)?.focusedPane)
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 600)
        let openedClaude = store.openPane(running: "claude", in: id, bounds: bounds)
        let openedServer = store.openPane(running: "npm run dev", in: id, bounds: bounds)
        let claude = try #require(openedClaude)
        let server = try #require(openedServer)

        store.prepareForLaunch(home: "/home") { _ in true }
        let tree = try #require(store.workspace(id)?.tree)
        #expect(tree.pane(shell)?.command == nil)
        #expect(tree.pane(claude)?.command == "claude --continue")
        #expect(tree.pane(server)?.command == "npm run dev")
    }

    @Test func launchResumesTheSessionAnAgentReported() throws {
        var store = WorkspaceStore()
        let id = store.open(folder: "/w")
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 600)
        let openedClaude = store.openPane(running: "claude", in: id, bounds: bounds)
        let openedCodex = store.openPane(running: "codex", in: id, bounds: bounds)
        let claude = try #require(openedClaude)
        let codex = try #require(openedCodex)
        store.updatePane(claude) { $0.agentSession = "00893aaf-19fa-41d2-8238-13269b9b3ca0" }
        store.updatePane(codex) { $0.agentSession = "11111111-2222-7333-8444-555555555555" }

        store.prepareForLaunch(home: "/home") { _ in true }
        let tree = try #require(store.workspace(id)?.tree)
        #expect(tree.pane(claude)?.command == "claude --resume 00893aaf-19fa-41d2-8238-13269b9b3ca0")
        #expect(tree.pane(codex)?.command == "codex resume 11111111-2222-7333-8444-555555555555")
        #expect(tree.pane(claude)?.agentSession == "00893aaf-19fa-41d2-8238-13269b9b3ca0")
    }

    /// Beam typed nothing into a shell the user started an agent in, so the
    /// agent's own report is all that says it runs there.
    @Test func launchResumesAnAgentTheUserTyped() throws {
        var store = WorkspaceStore()
        let id = store.open(folder: "/w")
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 600)
        let claude = try #require(store.workspace(id)?.focusedPane)
        let openedCodex = store.openPane(running: nil, in: id, bounds: bounds)
        let codex = try #require(openedCodex)
        store.agentStarted(.claude, session: "00893aaf-19fa-41d2-8238-13269b9b3ca0", in: claude)
        store.agentStarted(.codex, session: nil, in: codex)

        store.prepareForLaunch(home: "/home") { _ in true }
        let tree = try #require(store.workspace(id)?.tree)
        #expect(tree.pane(claude)?.command == "claude --resume 00893aaf-19fa-41d2-8238-13269b9b3ca0")
        #expect(tree.pane(codex)?.command == "codex resume --last")
    }

    @Test func anAgentThatStartsKeepsTheCommandBeamTyped() throws {
        var store = WorkspaceStore()
        let id = store.open(folder: "/w")
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 600)
        let openedClaude = store.openPane(running: "claude --resume old", in: id, bounds: bounds)
        let openedServer = store.openPane(running: "npm run dev", in: id, bounds: bounds)
        let claude = try #require(openedClaude)
        let server = try #require(openedServer)
        store.agentStarted(.claude, session: "new", in: claude)
        store.agentStarted(.claude, session: "new", in: server)

        let tree = try #require(store.workspace(id)?.tree)
        #expect(tree.pane(claude)?.command == "claude --resume old")
        #expect(tree.pane(claude)?.agentSession == "new")
        #expect(tree.pane(server)?.command == "npm run dev")
    }

    @Test func aPaneWithoutAnAgentSessionLoads() throws {
        let pane = try JSONDecoder().decode(
            Pane.self,
            from: Data(
                #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","workingDirectory":"/w","command":"claude"}"#.utf8))
        #expect(pane.command == "claude")
        #expect(pane.agentSession == nil)
    }

    // MARK: Persistence

    @Test func storeRoundTripsThroughJSON() throws {
        var (store, one, two, _) = makeStore()
        store.setPinned(two, true)
        store.setColor(one, .green)
        store.showsArchived = true
        let data = try JSONEncoder().encode(store)
        #expect(try JSONDecoder().decode(WorkspaceStore.self, from: data) == store)
    }
}
