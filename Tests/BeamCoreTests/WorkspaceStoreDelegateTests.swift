import BeamCore
import BeamProtocol
import CoreGraphics
import Testing

struct WorkspaceStoreDelegateTests {
    let wide = CGRect(x: 0, y: 0, width: 1000, height: 600)

    /// Workspace `/one`, selected or not, with an agent as its only pane.
    private func makeStore(selected: Bool = true) throws -> (store: WorkspaceStore, one: Workspace.ID, caller: Pane.ID)
    {
        var store = WorkspaceStore()
        let one = store.open(folder: "/one")
        let launched = store.launch("claude", in: one, bounds: wide)
        let caller = try #require(launched)
        if !selected { store.open(folder: "/two") }
        return (store, one, caller)
    }

    private func delegate(
        of caller: Pane.ID, kind: Delegation.Kind = .ask, depth: Int = 1, folder: String? = "/one/sub"
    ) -> ControlEvent.Session {
        ControlEvent.Session(
            pane: Pane.ID(), reports: [], folder: folder, agent: .codex,
            delegation: Delegation(caller: caller, kind: kind, depth: depth))
    }

    @Test func anAskOpensOnItsCallersRightAndLeavesTheFocus() throws {
        var (store, one, caller) = try makeStore()
        let asked = delegate(of: caller)
        let opened = store.openDelegate(asked, siblings: [], bounds: wide)
        #expect(opened)
        let workspace = try #require(store.workspace(one))
        #expect(workspace.tree.panes.map(\.id) == [caller, asked.pane])
        #expect(workspace.tree.layout(in: wide, dividerThickness: 0).frames[asked.pane]?.minX == 500)
        #expect(workspace.focusedPane == caller)
        let pane = workspace.tree.pane(asked.pane)
        #expect(pane?.workingDirectory == "/one/sub")
        #expect(pane?.command == "codex")
    }

    @Test func aHandoffTakesTheFocus() throws {
        var (store, one, caller) = try makeStore()
        let handed = delegate(of: caller, kind: .handoff)
        let opened = store.openDelegate(handed, siblings: [], bounds: wide)
        #expect(opened)
        #expect(store.workspace(one)?.focusedPane == handed.pane)
    }

    /// Whatever the user is doing in another workspace goes on.
    @Test func aDelegateOpensInItsCallersWorkspaceWithoutSelectingIt() throws {
        var (store, one, caller) = try makeStore(selected: false)
        let selected = store.selection
        let handed = delegate(of: caller, kind: .handoff)
        let opened = store.openDelegate(handed, siblings: [], bounds: wide)
        #expect(opened)
        #expect(store.selection == selected)
        #expect(store.workspaceID(containing: handed.pane) == one)
    }

    @Test func aNarrowCallerGetsItsDelegateBelow() throws {
        var (store, one, caller) = try makeStore()
        let asked = delegate(of: caller)
        let tall = CGRect(x: 0, y: 0, width: 400, height: 600)
        let opened = store.openDelegate(asked, siblings: [], bounds: tall)
        #expect(opened)
        let frames = store.workspace(one)?.tree.layout(in: tall, dividerThickness: 0).frames
        #expect(frames?[asked.pane]?.minY == 300)
    }

    /// The caller keeps the half it has, however many it asks.
    @Test func aSecondDelegateSharesTheFirstOnesSpace() throws {
        var (store, one, caller) = try makeStore()
        let first = delegate(of: caller)
        let second = delegate(of: caller)
        store.openDelegate(first, siblings: [], bounds: wide)
        store.openDelegate(second, siblings: [first.pane], bounds: wide)
        let frames = store.workspace(one)?.tree.layout(in: wide, dividerThickness: 0).frames
        #expect(frames?[caller] == CGRect(x: 0, y: 0, width: 500, height: 600))
        #expect(frames?[first.pane] == CGRect(x: 500, y: 0, width: 500, height: 300))
        #expect(frames?[second.pane] == CGRect(x: 500, y: 300, width: 500, height: 300))
    }

    /// One the caller has closed, or that never got a pane.
    @Test func aSiblingWithNoPaneIsPassedOver() throws {
        var (store, one, caller) = try makeStore()
        let asked = delegate(of: caller)
        store.openDelegate(asked, siblings: [Pane.ID()], bounds: wide)
        #expect(store.workspace(one)?.tree.panes.map(\.id) == [caller, asked.pane])
    }

    /// It would be hidden behind the zoomed pane.
    @Test func aDelegateEndsAZoom() throws {
        var (store, one, caller) = try makeStore()
        store.openPane(running: nil, in: one, bounds: wide)
        store.toggleZoom(caller)
        store.openDelegate(delegate(of: caller), siblings: [], bounds: wide)
        #expect(store.workspace(one)?.tree.zoomed == nil)
    }

    @Test func aDelegateWhoseCallerHasNoPaneOpensNone() throws {
        var (store, _, _) = try makeStore()
        let before = store
        let opened = store.openDelegate(delegate(of: Pane.ID()), siblings: [], bounds: wide)
        #expect(!opened)
        #expect(store == before)
    }

    @Test func aDelegateWithAPaneKeepsIt() throws {
        var (store, _, caller) = try makeStore()
        let asked = delegate(of: caller)
        store.openDelegate(asked, siblings: [], bounds: wide)
        let before = store
        let opened = store.openDelegate(asked, siblings: [], bounds: wide)
        #expect(opened)
        #expect(store == before)
    }
}
