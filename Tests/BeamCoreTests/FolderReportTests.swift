import BeamCore
import Testing

/// What a shell writes to say where it is, read as a pane's terminal reads
/// it, so beamd and the pane name the same folder for one session.
struct FolderReportTests {
    private let host = "studio.local"

    private func report(_ text: String) -> FolderReport {
        FolderReport(text, host: host)
    }

    // The bundled shell integration writes the path as it is, so nothing in
    // it is an escape: not a percent sign, a question mark or a hash.
    @Test func theBundledIntegrationsReportIsTakenAsWritten() {
        #expect(report("kitty-shell-cwd://studio.local/Users/me/Code") == .folder("/Users/me/Code"))
        #expect(report("kitty-shell-cwd://studio.local/Users/me/50%20off?#1") == .folder("/Users/me/50%20off?#1"))
        #expect(report("kitty-shell-cwd://studio.local/") == .folder("/"))
    }

    @Test func aFileAddressIsPercentDecoded() {
        #expect(report("file://studio.local/Users/me/My%20Code") == .folder("/Users/me/My Code"))
        #expect(report("file://studio.local/Users/me/caf%C3%A9") == .folder("/Users/me/café"))
    }

    // Many shells write the path into a file address without encoding it,
    // and a path may hold a percent sign that starts no escape.
    @Test func aFileAddressThatWasNeverEncodedIsTakenAsWritten() {
        #expect(report("file://studio.local/Users/me/My Code") == .folder("/Users/me/My Code"))
        #expect(report("file://studio.local/Users/me/50%off") == .folder("/Users/me/50%off"))
    }

    @Test func localhostIsThisMachine() {
        #expect(report("file://localhost/tmp") == .folder("/tmp"))
        #expect(report("kitty-shell-cwd://localhost/tmp") == .folder("/tmp"))
    }

    // What OSC 9;9 and OSC 1337 CurrentDir carry.
    @Test func aBarePathIsAFolder() {
        #expect(report("/Users/me/Code") == .folder("/Users/me/Code"))
    }

    @Test func anEmptyReportTakesBackWhatTheShellSaid() {
        #expect(report("") == .cleared)
    }

    // A shell reached over ssh reports a folder of the machine it runs on,
    // which is no folder here. A pane's terminal drops it, and so does this.
    @Test func anotherMachinesFolderIsNotOneOfThisMachines() {
        #expect(report("kitty-shell-cwd://server/home/me") == .unusable)
        #expect(report("file://server/home/me") == .unusable)
        #expect(report("file://STUDIO.local/Users/me") == .unusable)
    }

    // As a pane's terminal has it: an address must name its machine.
    @Test func anAddressThatNamesNoMachineIsNotUsed() {
        #expect(report("file:///Users/me") == .unusable)
        #expect(report("kitty-shell-cwd:///Users/me") == .unusable)
    }

    @Test func whatIsNeitherAnAddressOfAFolderNorAPathIsNotUsed() {
        #expect(report("https://studio.local/Users/me") == .unusable)
        #expect(report("file://studio.local") == .unusable)
        #expect(report("Code/beam") == .unusable)
        #expect(report("C:\\Users\\me") == .unusable)
    }
}
