import Darwin
import Foundation

extension Data {
    /// Replaces the file at `url` in one step with one only its owner can
    /// read or write, creating its folder. `Data.write(options: .atomic)`
    /// would make it readable by every user for as long as the umask says.
    /// Blocks, so callers keep it off the main thread.
    public func writeForOwnerOnly(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temporary = url.path + ".new"
        let descriptor = open(temporary, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(errno, path: temporary) }
        defer { close(descriptor) }
        // A leftover from a write that did not finish keeps the mode it was
        // made with, whatever `open` is told.
        guard fchmod(descriptor, 0o600) == 0 else { throw POSIXError(errno, path: temporary) }
        try FileHandle(fileDescriptor: descriptor, closeOnDealloc: false).write(contentsOf: self)
        guard fsync(descriptor) == 0, rename(temporary, url.path) == 0 else { throw POSIXError(errno, path: temporary) }
    }
}

extension POSIXError {
    fileprivate init(_ number: Int32, path: String) {
        self.init(POSIXErrorCode(rawValue: number) ?? .EIO, userInfo: [NSFilePathErrorKey: path])
    }
}
