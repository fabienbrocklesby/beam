import BeamCore
import BeamProtocol
import Foundation
import Testing

@testable import BeamServe

/// What beam-serve reads from this Mac to answer a device.
struct HostReadsTests {
    private func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "beam-reads-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @Test func theFoldersAreBeamsWorkspacesInSidebarOrderWithoutArchivedOnes() {
        var store = WorkspaceStore()
        let beam = store.create(folder: "/Users/me/Code/beam")
        let site = store.create(folder: "/Users/me/Code/site")
        let old = store.create(folder: "/Users/me/Code/old")
        store.setPinned(site, true)
        store.setArchived(old, true)
        store.rename(beam, to: "Beam")
        #expect(
            HostReads.folders(in: store) == [
                ControlEvent.Folder(name: "site", path: "/Users/me/Code/site"),
                ControlEvent.Folder(name: "Beam", path: "/Users/me/Code/beam"),
            ])
        #expect(HostReads.folders(in: nil) == [])
    }

    @Test func theFoldersAreReadFromBeamsStateFile() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let state = StateFile(url: folder.appending(path: "state.json"))
        #expect(HostReads.folders(from: state) == [])
        var store = WorkspaceStore()
        _ = store.create(folder: "/Users/me/Code/beam")
        try state.save(store)
        #expect(HostReads.folders(from: state) == [ControlEvent.Folder(name: "beam", path: "/Users/me/Code/beam")])
        try Data("{".utf8).write(to: state.url)
        #expect(HostReads.folders(from: state) == [])
    }

    @Test func aListingIsTheFoldersInOneInFindersOrderWithoutHiddenOnes() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["site", "Beam", ".git", "notes 10", "notes 9"] {
            try FileManager.default.createDirectory(at: folder.appending(path: name), withIntermediateDirectories: true)
        }
        try Data().write(to: folder.appending(path: "README.md"))
        try FileManager.default.createSymbolicLink(
            at: folder.appending(path: "linked"), withDestinationURL: folder.appending(path: "site"))
        #expect(HostReads.subfolders(of: folder.path) == ["Beam", "linked", "notes 9", "notes 10", "site"])
        #expect(HostReads.subfolders(of: folder.path, limit: 2) == ["Beam", "linked"])
    }

    @Test func aFolderThatCannotBeListedOrIsNotAPathGivesNothing() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data().write(to: folder.appending(path: "README.md"))
        #expect(HostReads.subfolders(of: folder.appending(path: "gone").path) == nil)
        #expect(HostReads.subfolders(of: folder.appending(path: "README.md").path) == nil)
        // beam-serve's own directory is nobody's business.
        #expect(HostReads.subfolders(of: "Code") == nil)
        #expect(HostReads.subfolders(of: "") == nil)
    }
}
