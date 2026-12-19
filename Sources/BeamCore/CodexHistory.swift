import Foundation

/// The threads Codex keeps, read from its database: `state_<n>.sqlite` in
/// `~/.codex`, where `n` goes up each time Codex changes the database's
/// shape.
///
/// Nothing documents the table, so only what a list needs is read, and a
/// database without those columns lists nothing. Codex's session files hold
/// the same, but spread by date over hundreds of files that each open with
/// tens of kilobytes of instructions.
public struct CodexHistory: Sendable {
    /// Every thread a user started: one archived is out of Codex's own list,
    /// and a subagent's runs inside its parent's.
    private static let query = """
        SELECT id, cwd, name, title, first_user_message, updated_at FROM threads
        WHERE archived = 0 AND source NOT LIKE '%subagent%'
        """

    public let codexHome: URL

    public init(codexHome: URL) {
        self.codexHome = codexHome
    }

    /// The history of the user whose home folder is `home`.
    public init(home: String) {
        codexHome = URL(filePath: home).appending(path: ".codex")
    }

    /// The threads that ran in `folder` or in a folder inside it, newest
    /// first. Reads files, so callers keep it off the main thread.
    public func conversations(in folder: String) -> [Conversation] {
        guard let database, let rows = SQLiteFile(url: database).rows(Self.query) else { return [] }
        let folder = Conversation.realPath(folder)
        return rows.compactMap { row -> Conversation? in
            // Codex names a thread once it has run a while; until then its
            // title is the start of what the user said.
            guard row.count == 6, let session = row[0], let cwd = row[1],
                let updated = row[5].flatMap(TimeInterval.init),
                let title = row[2...4].lazy.compactMap({ $0.flatMap(Conversation.title(from:)) }).first
            else { return nil }
            let conversation = Conversation(
                agent: .codex, session: session, folder: cwd, title: title,
                modified: Date(timeIntervalSince1970: updated))
            return conversation.ran(inside: folder) ? conversation : nil
        }
        .sorted { $0.modified > $1.modified }
    }

    /// The newest `state_<n>.sqlite`, by `n`.
    private var database: URL? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: codexHome.path)) ?? []
        let newest =
            names
            .compactMap { name -> (version: Int, name: String)? in
                guard let match = name.wholeMatch(of: /state_(\d+)\.sqlite/), let version = Int(match.1) else {
                    return nil
                }
                return (version, name)
            }
            .max { $0.version < $1.version }
        return newest.map { codexHome.appending(path: $0.name) }
    }
}
