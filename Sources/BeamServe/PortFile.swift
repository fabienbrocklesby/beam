import BeamCore
import Foundation

/// The port beam-serve listened on last, asked for again at each start so
/// the addresses a paired device was shown stay good. The system picks one
/// the first time, so two users of one Mac are never given the same. Reads
/// and writes block, so callers keep them off the main thread.
nonisolated struct PortFile {
    let url: URL

    /// `serve-port` beside Beam's state file.
    static var standard: PortFile {
        PortFile(url: StateFile.standard.url.deletingLastPathComponent().appending(path: "serve-port"))
    }

    /// Nil when none was saved, or the file says no port one can listen on.
    func load() -> UInt16? {
        guard let data = try? Data(contentsOf: url), let port = UInt16(String(decoding: data, as: UTF8.self)),
            port != 0
        else { return nil }
        return port
    }

    func save(_ port: UInt16) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(String(port).utf8).write(to: url, options: .atomic)
    }

    /// For when the port is no longer to be had, so the next start takes
    /// whichever the system gives.
    func forget() {
        try? FileManager.default.removeItem(at: url)
    }
}
