import BeamCore
import BeamProtocol
import Foundation
import os

// This Mac's reads: Beam's state file, the file system, and the user's login
// shell.
nonisolated extension HostReads {
    /// Beam's workspaces from `state`, read and never written, folders as
    /// the file system lists them, and agents on the `PATH` the user's login
    /// `shell` builds. The shell runs once, and again only while it fails:
    /// one asked as the Mac starts up can time out and answer later.
    static func mac(
        name: String, version: String, home: String, state: StateFile, shell: String, environment: [String: String]
    ) -> HostReads {
        let found = OSAllocatedUnfairLock<String?>(initialState: nil)
        return HostReads(
            name: name, version: version, home: home,
            agents: {
                let path =
                    found.withLock { $0 }
                    ?? {
                        let search = LoginShell.searchPath(shell: shell, environment: environment, timeout: 10)
                        if search.isFromLoginShell { found.withLock { $0 = search.path } }
                        return search.path
                    }()
                let isExecutable = FileManager.default.isExecutableFile
                return Agent.allCases.filter { $0.location(onPath: path, isExecutable: isExecutable) != nil }
            },
            folders: { folders(from: state) },
            listing: { subfolders(of: $0) })
    }

    /// Nothing when Beam has saved nothing, or its file does not read.
    static func folders(from state: StateFile) -> [ControlEvent.Folder] {
        do {
            return folders(in: try state.load())
        } catch {
            Logger.serve.error("could not read Beam's workspaces: \(error, privacy: .public)")
            return []
        }
    }

    static func folders(in store: WorkspaceStore?) -> [ControlEvent.Folder] {
        (store?.unarchived ?? []).map { ControlEvent.Folder(name: $0.name, path: $0.folder) }
    }

    /// The names of the folders in the one at `path`, and of links to
    /// folders, in Finder's order, the first `limit` of them: past that a
    /// listing would outgrow what a stream may have waiting. Nil for a path
    /// that is not absolute, which would be read against beam-serve's own
    /// directory.
    static func subfolders(of path: String, limit: Int = 1000) -> [String]? {
        guard path.hasPrefix("/"),
            let contents = try? FileManager.default.contentsOfDirectory(
                at: URL(filePath: path, directoryHint: .isDirectory), includingPropertiesForKeys: nil,
                options: .skipsHiddenFiles)
        else { return nil }
        let names = contents.filter(isFolder).map(\.lastPathComponent)
        return Array(names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.prefix(limit))
    }

    private static func isFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}
