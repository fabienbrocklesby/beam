import BeamCore
import Foundation
import Testing

/// The table is cut down to the columns Beam reads from what the
/// Antigravity CLI 1.5 keeps in `conversation_summaries.db`.
struct AntigravityHistoryTests {
    private let home = FileManager.default.temporaryDirectory.appending(path: "beam-agy-\(UUID().uuidString)")
    private var history: AntigravityHistory { AntigravityHistory(directory: home) }

    private static let schema = """
        CREATE TABLE conversation_summaries (
            conversation_id TEXT, title TEXT NOT NULL DEFAULT '', preview TEXT NOT NULL DEFAULT '',
            last_modified_time DATETIME NOT NULL, workspace_uris TEXT NOT NULL,
            parent_conversation_id TEXT NOT NULL DEFAULT '', PRIMARY KEY (conversation_id));
        """

    /// Writes `rows`, each a `VALUES` tuple.
    private func write(_ rows: [String]) throws {
        let insert = rows.map {
            """
            INSERT INTO conversation_summaries
                (conversation_id, title, preview, last_modified_time, workspace_uris, parent_conversation_id)
                VALUES \($0);
            """
        }
        try SQLiteFixture.run(
            Self.schema + insert.joined(separator: "\n"), at: home.appending(path: "conversation_summaries.db"))
    }

    @Test func aFolderListsWhatRanInItAndBelowItNewestFirst() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try write([
            #"('old', 'Old', '', '2026-12-16 21:08:49.395396+00:00', '["file:///Users/me/app"]', '')"#,
            #"('new', 'New', '', '2026-12-16 23:16:28.262619+00:00', '["file:///Users/me/app"]', '')"#,
            #"('sub', 'Sub', '', '2026-12-16 22:00:00+00:00', '["file:///Users/me/app/Sources"]', '')"#,
            // Named alike, but beside the folder rather than in it.
            #"('notes', 'Notes', '', '2026-12-16 23:30:00+00:00', '["file:///Users/me/app-notes"]', '')"#,
            #"('other', 'Other', '', '2026-12-16 23:30:00+00:00', '["file:///Users/me/site"]', '')"#,
        ])

        let found = history.conversations(in: "/Users/me/app")
        #expect(found.map(\.title) == ["New", "Sub", "Old"])
        #expect(found.map(\.session) == ["new", "sub", "old"])
        #expect(found.map(\.folder) == ["/Users/me/app", "/Users/me/app/Sources", "/Users/me/app"])
        #expect(found.allSatisfy { $0.agent == .antigravity })
        let modified = try #require(found.first?.modified.timeIntervalSince1970)
        #expect(abs(modified - 1_797_462_988.262619) < 0.001)
        #expect(history.conversations(in: "/Users/me/app-notes").map(\.title) == ["Notes"])
    }

    @Test func aFolderWithSpacesIsReadFromItsURL() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try write([
            #"('a', 'Deal', '', '2026-12-16 21:00:00+00:00', '["file:///Users/me/Mobile%20Documents/deals"]', '')"#
        ])
        #expect(
            history.conversations(in: "/Users/me/Mobile Documents").map(\.folder) == [
                "/Users/me/Mobile Documents/deals"
            ])
    }

    /// The CLI titles a conversation after a few turns; a short one has only
    /// its preview, the start of what the user said.
    @Test func aConversationGoesByItsTitleElseItsPreview() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try write([
            #"('titled', 'Daily Plan', 'hello', '2026-12-16 21:00:03+00:00', '["file:///w"]', '')"#,
            #"('previewed', '', 'Reply with exactly: ok', '2026-12-16 21:00:02+00:00', '["file:///w"]', '')"#,
            #"('empty', '', '', '2026-12-16 21:00:01+00:00', '["file:///w"]', '')"#,
        ])
        #expect(history.conversations(in: "/w").map(\.title) == ["Daily Plan", "Reply with exactly: ok"])
    }

    /// A subagent's conversation runs under its parent's, and is resumed
    /// through it.
    @Test func subagentsAreLeftOut() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try write([
            #"('main', 'Main', '', '2026-12-16 21:00:00+00:00', '["file:///w"]', '')"#,
            #"('helper', '', 'research', '2026-12-16 21:00:00+00:00', '["file:///w"]', 'main')"#,
        ])
        #expect(history.conversations(in: "/w").map(\.session) == ["main"])
    }

    @Test func aConversationWithNoFolderIsLeftOut() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try write([
            #"('none', 'None', '', '2026-12-16 21:00:00+00:00', '[]', '')"#,
            #"('remote', 'Remote', '', '2026-12-16 21:00:00+00:00', '["https://example.com/w"]', '')"#,
            #"('garbled', 'Garbled', '', '2026-12-16 21:00:00+00:00', 'not JSON', '')"#,
        ])
        #expect(history.conversations(in: "/").isEmpty)
    }

    /// The CLI keeps the database in WAL mode, and closing it last takes
    /// the `-wal` and `-shm` files away, which a read-only connection cannot
    /// make again.
    @Test func aDatabaseItsOwnerClosedInWALModeIsReadAndLeftAsItWas() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let database = home.appending(path: "conversation_summaries.db")
        try SQLiteFixture.run("PRAGMA journal_mode = WAL;", at: database)
        try write([#"('a', 'Logged', '', '2026-12-16 21:00:00+00:00', '["file:///w"]', '')"#])
        // Apple's SQLite keeps them; the CLI's own does not.
        let wal = database.path + "-wal"
        try FileManager.default.removeItem(atPath: wal)
        try FileManager.default.removeItem(atPath: database.path + "-shm")
        let before = try Data(contentsOf: database)

        #expect(history.conversations(in: "/w").map(\.title) == ["Logged"])
        #expect(try Data(contentsOf: database) == before)
        #expect(!FileManager.default.fileExists(atPath: wal))
    }

    @Test func noDatabaseListsNothingAndMakesNone() {
        #expect(history.conversations(in: "/w").isEmpty)
        #expect(!FileManager.default.fileExists(atPath: home.appending(path: "conversation_summaries.db").path))
    }
}
