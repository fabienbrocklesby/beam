import Foundation
import SQLite3

/// Writes a database as an agent's CLI would, for a test to read back.
enum SQLiteFixture {
    struct Failure: Error {
        let message: String
    }

    /// Runs `sql`, any number of statements, against a new or existing
    /// database at `url`.
    static func run(_ sql: String, at url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        guard sqlite3_open(url.path, &handle) == SQLITE_OK else {
            throw Failure(message: "cannot open \(url.path)")
        }
        var error: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(handle, sql, nil, nil, &error) == SQLITE_OK else {
            defer { sqlite3_free(error) }
            throw Failure(message: error.map { String(cString: $0) } ?? "unknown")
        }
    }
}
