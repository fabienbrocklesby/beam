import BeamCore
import Foundation
import Testing

/// The table is cut down to the columns Beam reads from what Codex 0.166
/// keeps in `state_5.sqlite`.
struct CodexHistoryTests {
    private let home = FileManager.default.temporaryDirectory.appending(path: "beam-codex-\(UUID().uuidString)")
    private var history: CodexHistory { CodexHistory(codexHome: home) }
    private let now = 1_800_000_000

    private static let schema = """
        CREATE TABLE threads (
            id TEXT PRIMARY KEY, cwd TEXT NOT NULL, title TEXT NOT NULL, name TEXT,
            first_user_message TEXT NOT NULL DEFAULT '', source TEXT NOT NULL,
            archived INTEGER NOT NULL DEFAULT 0, updated_at INTEGER NOT NULL);
        """

    /// Writes `rows`, each a `VALUES` tuple, into a new `state_<version>`.
    private func write(_ rows: [String], version: Int = 5) throws {
        let insert = rows.map {
            "INSERT INTO threads (id, cwd, title, name, first_user_message, source, archived, updated_at) VALUES \($0);"
        }
        try SQLiteFixture.run(
            Self.schema + insert.joined(separator: "\n"), at: home.appending(path: "state_\(version).sqlite"))
    }

    @Test func aFolderListsWhatRanInItAndBelowItNewestFirst() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try write([
            "('old', '/Users/me/app', 'fix the bug', 'Fix the bug', '', 'cli', 0, \(now - 3600))",
            "('new', '/Users/me/app', 'add a test', 'Add a test', '', 'cli', 0, \(now - 60))",
            "('sub', '/Users/me/app/Sources', 'tidy', 'Tidy up', '', 'vscode', 0, \(now - 600))",
            // Named alike, but beside the folder rather than in it.
            "('notes', '/Users/me/app-notes', 'notes', 'Notes', '', 'cli', 0, \(now))",
            "('other', '/Users/me/site', 'site', 'Site', '', 'cli', 0, \(now))",
        ])

        let found = history.conversations(in: "/Users/me/app")
        #expect(found.map(\.title) == ["Add a test", "Tidy up", "Fix the bug"])
        #expect(found.map(\.session) == ["new", "sub", "old"])
        #expect(found.map(\.folder) == ["/Users/me/app", "/Users/me/app/Sources", "/Users/me/app"])
        #expect(found.allSatisfy { $0.agent == .codex })
        #expect(found.first?.modified == Date(timeIntervalSince1970: TimeInterval(now - 60)))
        #expect(history.conversations(in: "/Users/me/app-notes").map(\.title) == ["Notes"])
    }

    /// Codex names a thread once it has run a while; until then its title is
    /// the first thing the user said.
    @Test func aThreadGoesByItsNameElseItsTitleElseItsFirstMessage() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try write([
            "('named', '/w', 'first words', 'Named', '', 'cli', 0, \(now))",
            "('titled', '/w', 'first words', NULL, '', 'cli', 0, \(now - 1))",
            "('blank', '/w', '', '', 'from the message', 'cli', 0, \(now - 2))",
            "('lines', '/w', '\n  # Review: the guide\nmore', NULL, '', 'exec', 0, \(now - 3))",
            "('silent', '/w', '', NULL, '', 'cli', 0, \(now - 4))",
        ])
        #expect(
            history.conversations(in: "/w").map(\.title)
                == ["Named", "first words", "from the message", "# Review: the guide"])
    }

    @Test func archivedThreadsAndSubagentsAreLeftOut() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let spawn = #"{"subagent":{"thread_spawn":{"parent_thread_id":"main","depth":1}}}"#
        try write([
            "('main', '/w', 'main', 'Main', '', 'cli', 0, \(now))",
            "('archived', '/w', 'old', 'Old', '', 'cli', 1, \(now))",
            "('helper', '/w', 'look it up', NULL, '', '\(spawn)', 0, \(now))",
        ])
        #expect(history.conversations(in: "/w").map(\.session) == ["main"])
    }

    /// Codex starts a new file when it changes the database's shape.
    @Test func theNewestDatabaseIsRead() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try write(["('nine', '/w', 'nine', 'Nine', '', 'cli', 0, \(now))"], version: 9)
        try write(["('ten', '/w', 'ten', 'Ten', '', 'cli', 0, \(now))"], version: 10)
        try Data().write(to: home.appending(path: "state_11.sqlite-wal"))
        #expect(history.conversations(in: "/w").map(\.title) == ["Ten"])
    }

    @Test func aDatabaseOfAnotherShapeListsNothing() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try SQLiteFixture.run("CREATE TABLE threads (id TEXT);", at: home.appending(path: "state_6.sqlite"))
        #expect(history.conversations(in: "/w").isEmpty)
    }

    /// Codex keeps the database in WAL mode, and its last process to close
    /// it takes the `-wal` and `-shm` files away.
    @Test func aDatabaseCodexClosedInWALModeIsRead() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try SQLiteFixture.run("PRAGMA journal_mode = WAL;", at: home.appending(path: "state_5.sqlite"))
        try write(["('a', '/w', 'a', 'Logged', '', 'cli', 0, \(now))"])
        // Apple's SQLite keeps them; Codex's own does not.
        try FileManager.default.removeItem(at: home.appending(path: "state_5.sqlite-wal"))
        try FileManager.default.removeItem(at: home.appending(path: "state_5.sqlite-shm"))
        #expect(history.conversations(in: "/w").map(\.title) == ["Logged"])
    }

    @Test func noDatabaseListsNothing() {
        #expect(history.conversations(in: "/w").isEmpty)
    }
}
