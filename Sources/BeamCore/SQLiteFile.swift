import Foundation
import SQLite3

/// A SQLite database another program keeps, read and never written.
///
/// SQLite ships with macOS, and an agent CLI that keeps its history in a
/// database answers a list from it far faster than from its session files.
/// Every column comes back as text, which SQLite turns any value into, so a
/// query asks for each in the form its caller reads most easily.
///
/// The agents keep their databases in WAL mode, and the last process to
/// close one takes its `-wal` and `-shm` files away. A read-only connection
/// cannot make them again, so the file is opened for writing, never
/// created, and every statement is refused a write.
struct SQLiteFile {
    /// How long a read waits for a writer's lock, which an agent holds only
    /// while it saves a turn.
    private static let busyTimeout: Int32 = 500

    let url: URL

    /// The rows `sql` returns, each column's text in order and nil for NULL.
    /// Nil when the file cannot be opened or the query fails, as one written
    /// for a table of another shape does. Blocks on the disk.
    func rows(_ sql: String) -> [[String?]]? {
        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
            sqlite3_exec(handle, "PRAGMA query_only = ON", nil, nil, nil) == SQLITE_OK
        else { return nil }
        // Apple's SQLite keeps the `-wal` file after the last connection
        // closes; the agents' own do not, so a read leaves none behind.
        var persistsWAL: Int32 = 0
        sqlite3_file_control(handle, "main", SQLITE_FCNTL_PERSIST_WAL, &persistsWAL)
        sqlite3_busy_timeout(handle, Self.busyTimeout)
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        var rows: [[String?]] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                rows.append(
                    (0..<sqlite3_column_count(statement)).map { column in
                        sqlite3_column_text(statement, column).map { String(cString: $0) }
                    })
            case SQLITE_DONE:
                return rows
            default:
                return nil
            }
        }
    }
}
