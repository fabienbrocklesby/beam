import BeamProtocol

/// The questions agents have for the user, each before one starts another:
/// asked one at a time, in the order they came.
///
/// Where the user's rules ask only before the first delegate in a workspace,
/// allowing one allows the rest of its workspace for as long as Beam runs.
/// That is never saved, so a relaunch asks again.
public struct DelegateQuestions: Equatable, Sendable {
    private struct Entry: Equatable {
        let question: DelegateQuestion
        /// The caller's, which a delegate that asks shares with its own
        /// caller. Nil when no pane of Beam's holds the caller, as for one
        /// that has just closed: always asked about.
        let workspace: Workspace.ID?
    }

    private var waiting: [Entry] = []
    private var freed: Set<Workspace.ID> = []

    public init() {}

    /// The question the user is asked now.
    public var shown: DelegateQuestion? { waiting.first?.question }

    /// Adds `question`, whose caller runs in `workspace`, unless the user has
    /// allowed it already, and says whether they have.
    public mutating func add(_ question: DelegateQuestion, from workspace: Workspace.ID?) -> Bool {
        if question.firstInWorkspace, let workspace, freed.contains(workspace) { return true }
        waiting.append(Entry(question: question, workspace: workspace))
        return false
    }

    /// Takes the user's answer about the delegate for `pane`, and returns
    /// every delegate it answers for: none when the question had gone.
    public mutating func answer(_ pane: Pane.ID, allowed: Bool) -> [Pane.ID] {
        guard let index = waiting.firstIndex(where: { $0.question.pane == pane }) else { return [] }
        let answered = waiting.remove(at: index)
        guard allowed, answered.question.firstInWorkspace, let workspace = answered.workspace else { return [pane] }
        freed.insert(workspace)
        let isFreed = { (entry: Entry) in entry.question.firstInWorkspace && entry.workspace == workspace }
        let others = waiting.filter(isFreed).map(\.question.pane)
        waiting.removeAll(where: isFreed)
        return [pane] + others
    }

    /// The agent no longer asks about the delegate for `pane`.
    public mutating func withdraw(_ pane: Pane.ID) {
        waiting.removeAll { $0.question.pane == pane }
    }

    /// No agent can be answered any more.
    public mutating func withdrawAll() {
        waiting = []
    }
}
