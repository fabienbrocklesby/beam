import Foundation

/// The conversations the Antigravity CLI keeps, read from the summary it
/// keeps of each in `conversation_summaries.db`, in
/// `~/.gemini/antigravity-cli`.
///
/// Nothing documents the table, so only what a list needs is read, and a
/// database without those columns lists nothing. A conversation's folder is
/// the first of its workspace's URLs.
public struct AntigravityHistory: Sendable {
    /// Every conversation but a subagent's, which runs inside its parent's.
    private static let query = """
        SELECT conversation_id, title, preview, workspace_uris, unixepoch(last_modified_time, 'subsec')
        FROM conversation_summaries WHERE parent_conversation_id = ''
        """

    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// The history of the user whose home folder is `home`.
    public init(home: String) {
        directory = URL(filePath: home).appending(path: ".gemini/antigravity-cli")
    }

    /// The conversations that ran in `folder` or in a folder inside it,
    /// newest first. Reads files, so callers keep it off the main thread.
    public func conversations(in folder: String) -> [Conversation] {
        let database = SQLiteFile(url: directory.appending(path: "conversation_summaries.db"))
        guard let rows = database.rows(Self.query) else { return [] }
        let folder = Conversation.realPath(folder)
        let decoder = JSONDecoder()
        return rows.compactMap { row -> Conversation? in
            // The CLI titles a conversation after a few turns; a short one
            // has only its preview, the start of what the user said.
            guard row.count == 5, let session = row[0], let workspaces = row[3],
                let modified = row[4].flatMap(TimeInterval.init),
                let title = row[1...2].lazy.compactMap({ $0.flatMap(Conversation.title(from:)) }).first,
                let first = (try? decoder.decode([String].self, from: Data(workspaces.utf8)))?.first,
                let url = URL(string: first), url.isFileURL
            else { return nil }
            let conversation = Conversation(
                agent: .antigravity, session: session, folder: url.path(percentEncoded: false), title: title,
                modified: Date(timeIntervalSince1970: modified))
            return conversation.ran(inside: folder) ? conversation : nil
        }
        .sorted { $0.modified > $1.modified }
    }
}
