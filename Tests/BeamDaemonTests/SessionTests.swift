import BeamCore
import Darwin
import Foundation
import Testing

@testable import BeamDaemon

/// A session with a pane and viewers attached, over socket pairs, running a
/// real pty. Its shell is a script made for these tests: no prompt, no echo,
/// each line typed run as `sh` runs it, so what comes back is only what a
/// test asked for.
@MainActor
@Suite(.timeLimit(.minutes(2)))
struct SessionTests {
    private let mac = WindowSize(columns: 80, rows: 24, width: 800, height: 480)
    private let phone = WindowSize(columns: 51, rows: 30, width: 408, height: 510)
    private let tablet = WindowSize(columns: 100, rows: 40, width: 1000, height: 800)

    /// `ask` writes a query to the terminal and prints what comes back, up
    /// to the character that ends the answer.
    private static let shell = #"""
        #!/bin/sh
        ask() {
            stty -icanon min 1 time 0
            printf "$1"
            IFS= read -r -d "$2" -t 5 reply
            stty icanon
            echo "heard:${reply#?}"
        }
        stty -echo
        echo ready
        while IFS= read -r line; do eval "$line"; done
        """#

    /// Runs `body` on a session of its own, then ends the session and waits
    /// for its shell to go. `changes` is marked each time the session says
    /// its size or its owner changed.
    private func withSession(_ body: (Session, Changes) async throws -> Void) async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "beam-session-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let shell = home.appending(path: "shell")
        try Data(Self.shell.utf8).write(to: shell)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shell.path)
        let session = try Session(
            AttachRequest(
                pane: Pane.ID(), size: mac, workingDirectory: home.path,
                environment: ["SHELL=\(shell.path)", "HOME=\(home.path)", "PATH=/usr/bin:/bin", "TERM=xterm-256color"]))
        let changes = Changes()
        session.onChange = { changes.mark() }
        let (ended, end) = AsyncStream.makeStream(of: Void.self)
        session.onEnd = { end.yield() }
        var failure: (any Error)?
        do {
            try await body(session, changes)
        } catch {
            failure = error
        }
        session.hangUp()
        var ends = ended.makeAsyncIterator()
        _ = await ends.next()
        if let failure { throw failure }
    }

    /// The session's pane, attached and past its shell's start.
    private func pane(of session: Session, size: WindowSize? = nil) async throws -> Peer {
        let pane = try Peer()
        session.attach(pane.connection, size: size ?? mac)
        await pane.wait(for: "the shell to start") { pane.text.contains("ready") }
        return pane
    }

    /// A viewer of the session, attached and shown its screen.
    private func viewer(
        of session: Session, size: WindowSize? = nil, colors: TerminalColors? = nil, observes: Bool? = nil
    ) async throws -> Peer {
        let viewer = try Peer()
        let request = ViewRequest(pane: session.pane, size: size ?? phone, colors: colors, observes: observes)
        session.attach(viewer.connection, viewing: request)
        await viewer.wait(for: "the session's screen") { viewer.viewed.contains("ready") }
        return viewer
    }

    private func count(_ character: Character, in bytes: [UInt8]) -> Int {
        bytes.count { $0 == character.asciiValue }
    }

    // MARK: A pane

    @Test func aPaneIsSentTheScreenThenTheSessionsBytesAsTheyAre() async throws {
        try await withSession { session, _ in
            let pane = try await pane(of: session)
            #expect(pane.received.starts(with: ReplaySequence.reset))
            #expect(session.sizeOwner == .pane)
            pane.type("echo $((6 * 7))\n")
            await pane.wait(for: "what it typed to run") { pane.text.contains("42\r\n") }
        }
    }

    // As when Beam starts again before beamd has seen its last pane go.
    @Test func aNewerPaneTakesOverFromAnOlderOne() async throws {
        try await withSession { session, _ in
            let older = try await pane(of: session)
            let newer = try await pane(of: session, size: tablet)
            await older.wait(for: "the older pane to be let go") { older.isClosed }
            #expect(session.size == tablet)
            #expect(session.sizeOwner == .pane)
            newer.type("stty size\n")
            await newer.wait(for: "the newer pane's size") { newer.text.contains("40 100") }
        }
    }

    // A pane that falls behind holds the pty back, and nothing is dropped
    // for it: its terminal is fed every byte.
    @Test func aPaneThatReadsSlowlyStillGetsEverything() async throws {
        try await withSession { session, _ in
            let pane = try await pane(of: session)
            let viewer = try await viewer(of: session)
            pane.pause()
            pane.type("head -c 3000000 /dev/zero | tr '\\0' x; echo; echo do''ne\n")
            await viewer.wait(for: "a megabyte to pile up") { viewer.received.count >= 1_000_000 }
            pane.resume()
            await pane.wait(for: "the end of the output") { pane.received.ends(with: "done\r\n") }
            #expect(count("x", in: pane.received) == 3_000_000)
        }
    }

    // MARK: A viewer

    @Test func aViewerIsToldTheSizeThenSentTheScreenInFrames() async throws {
        try await withSession { session, _ in
            let pane = try await pane(of: session)
            let viewer = try await viewer(of: session)
            let events = viewer.events
            #expect(events.first == .resized(mac, isOwner: false))
            guard events.count > 1, case .output(let screen) = events[1] else {
                Issue.record("the screen did not follow the size: \(events)")
                return
            }
            #expect(screen.starts(with: ReplaySequence.reset))

            // Looking costs the pane nothing: it keeps the size and stays live.
            #expect(session.size == mac)
            #expect(session.sizeOwner == .pane)
            pane.type("echo $((6 * 7))\n")
            await viewer.wait(for: "the pane's output") { viewer.viewed.contains("42\r\n") }
            await pane.wait(for: "its own output") { pane.text.contains("42\r\n") }
            viewer.type("echo $((7 * 7))\n")
            await pane.wait(for: "what the viewer typed to run") { pane.text.contains("49\r\n") }
        }
    }

    @Test func theFirstViewerOfASessionNobodyOwnsSizesIt() async throws {
        try await withSession { session, _ in
            #expect(session.sizeOwner == nil)
            let viewer = try await viewer(of: session)
            #expect(viewer.events.first == .resized(phone, isOwner: true))
            #expect(session.size == phone)
            #expect(session.sizeOwner == .viewer)
            viewer.type("stty size\n")
            await viewer.wait(for: "the pty at its size") { viewer.viewed.contains("30 51") }
        }
    }

    @Test func aViewerIsSentNoMoreScrollbackThanItAsksFor() async throws {
        try await withSession { session, _ in
            let pane = try await pane(of: session)
            pane.type("seq 1 300; echo fi''lled\n")
            await pane.wait(for: "the scrollback to fill") { pane.text.contains("filled\r\n") }

            let bounded = try Peer()
            session.attach(bounded.connection, viewing: ViewRequest(pane: session.pane, size: phone, scrollback: 5))
            await bounded.wait(for: "a bounded screen") { bounded.viewed.contains("filled") }
            let everything = try Peer()
            session.attach(everything.connection, viewing: ViewRequest(pane: session.pane, size: phone))
            await everything.wait(for: "the whole screen") { everything.viewed.contains("filled") }

            let shown = try VirtualTerminal(size: mac)
            bounded.output.withUnsafeBytes { shown.write($0) }
            #expect(shown.scrollbackRows == 5)
            let whole = try VirtualTerminal(size: mac)
            everything.output.withUnsafeBytes { whole.write($0) }
            #expect(whole.scrollbackRows > 250)
        }
    }

    // A viewer is never worth stalling a session for: it is let go, and
    // comes back to a replay.
    @Test func aViewerThatFallsAMegabyteBehindIsLetGoAndTheSessionRunsOn() async throws {
        try await withSession { session, _ in
            let pane = try await pane(of: session)
            let viewer = try await viewer(of: session)
            viewer.pause()
            pane.type("head -c 3000000 /dev/zero | tr '\\0' x; echo; echo do''ne\n")
            await pane.wait(for: "the output to run to its end") { pane.received.ends(with: "done\r\n") }
            #expect(count("x", in: pane.received) == 3_000_000)

            viewer.resume()
            await viewer.wait(for: "the viewer to be let go") { viewer.isClosed }
            #expect(count("x", in: viewer.received) < 3_000_000)
            #expect(!viewer.events.contains(.ended))
        }
    }

    @Test func anObserverIsShownTheSessionAndNothingItSendsIsTaken() async throws {
        try await withSession { session, _ in
            let observer = try await viewer(of: session, observes: true)
            #expect(observer.events.first == .resized(mac, isOwner: false))
            #expect(session.sizeOwner == nil)

            observer.type("echo from-the-''observer\n")
            observer.send(DaemonFrame(.resize, payload: tablet.bytes))
            observer.send(DaemonFrame(.claim))
            let pane = try await pane(of: session)
            pane.type("stty size\n")
            await observer.wait(for: "the pane's output") { observer.viewed.contains("24 80") }
            #expect(!observer.viewed.contains("from-the-observer"))
            #expect(session.size == mac)
            #expect(session.sizeOwner == .pane)
        }
    }

    // MARK: Whose size

    /// A session whose pane has been held by a viewer that took the size.
    private func heldPane(of session: Session) async throws -> (pane: Peer, viewer: Peer) {
        let pane = try await pane(of: session)
        let viewer = try await viewer(of: session)
        viewer.send(DaemonFrame(.claim))
        await viewer.wait(for: "the size to be the viewer's") {
            viewer.events.contains(.resized(phone, isOwner: true))
        }
        return (pane, viewer)
    }

    // Fed output laid out for another size, a pane's terminal loses its
    // wrapped lines and answers with the wrong geometry. So it is sent
    // nothing, and what it sends is dropped: a focus report reads as typing.
    @Test func aViewersClaimSizesTheSessionAndHoldsThePane() async throws {
        try await withSession { session, changes in
            let (pane, viewer) = try await heldPane(of: session)
            // Once for the pane that took the size as it attached, once for
            // the claim: looking at a session is no news.
            #expect(changes.count == 2)
            #expect(session.size == phone)
            #expect(session.sizeOwner == .viewer)
            let sent = pane.received.count

            pane.type("echo from-the-''pane\n")
            viewer.type("stty size\n")
            await viewer.wait(for: "the pty at the viewer's size") { viewer.viewed.contains("30 51") }
            viewer.type("echo e''nd\n")
            await viewer.wait(for: "the viewer's last line") { viewer.viewed.contains("end\r\n") }
            #expect(!viewer.viewed.contains("from-the-pane"))
            #expect(pane.received.count == sent)
        }
    }

    // What Beam asks for when a key is pressed in a held pane.
    @Test func aPaneThatTakesTheSizeBackIsSentTheScreenAgain() async throws {
        try await withSession { session, _ in
            let (pane, viewer) = try await heldPane(of: session)
            viewer.type("echo whi''le-held\n")
            await viewer.wait(for: "output the pane missed") { viewer.viewed.contains("while-held\r\n") }
            let sent = pane.received.count

            session.claimForPane()
            await pane.wait(for: "the screen again") { pane.text.contains("while-held") }
            #expect(pane.received[sent...].starts(with: ReplaySequence.reset))
            await viewer.wait(for: "the size to be the pane's") {
                viewer.events.last == .resized(mac, isOwner: false)
            }
            #expect(session.size == mac)
            #expect(session.sizeOwner == .pane)
            pane.type("echo $((6 * 7))\n")
            await viewer.wait(for: "the pane typing again") { viewer.viewed.contains("42\r\n") }
        }
    }

    // What Beam does when it sizes a pane's grid to the phone's.
    @Test func aHeldPaneResizedToTheSessionsGridIsLiveAgain() async throws {
        try await withSession { session, _ in
            let (pane, viewer) = try await heldPane(of: session)
            let sent = pane.received.count
            pane.send(DaemonFrame(.resize, payload: WindowSize(columns: 51, rows: 30, width: 714, height: 1020).bytes))
            await pane.wait(for: "the screen again") { pane.received.count > sent }
            #expect(pane.received[sent...].starts(with: ReplaySequence.reset))
            #expect(session.size == phone)
            #expect(session.sizeOwner == .viewer)
            pane.type("echo $((6 * 7))\n")
            await viewer.wait(for: "the pane typing again") { viewer.viewed.contains("42\r\n") }
        }
    }

    @Test func onlyTheOwnerResizingMovesTheSessionAndEveryViewerHears() async throws {
        try await withSession { session, _ in
            let owner = try await viewer(of: session)
            let other = try await viewer(of: session, size: tablet)
            #expect(other.events.first == .resized(phone, isOwner: false))

            // Not its to move, but remembered for when it claims.
            other.send(DaemonFrame(.resize, payload: mac.bytes))
            let taller = WindowSize(columns: 51, rows: 60, width: 408, height: 1020)
            owner.send(DaemonFrame(.resize, payload: taller.bytes))
            await owner.wait(for: "its own resize") { owner.events.contains(.resized(taller, isOwner: true)) }
            await other.wait(for: "the owner's resize") { other.events.contains(.resized(taller, isOwner: false)) }
            #expect(session.size == taller)

            other.send(DaemonFrame(.claim))
            await other.wait(for: "the size it last gave") { other.events.contains(.resized(mac, isOwner: true)) }
            await owner.wait(for: "the size to be the other's") {
                owner.events.last == .resized(mac, isOwner: false)
            }
            other.type("stty size\n")
            await other.wait(for: "the pty at that size") { other.viewed.contains("24 80") }
        }
    }

    // A phone drops its connection every time it locks. Falling back to
    // another client would resize the session on every lock.
    @Test func theSizeStaysWhereItsOwnerLeftIt() async throws {
        try await withSession { session, changes in
            let (pane, viewer) = try await heldPane(of: session)
            viewer.close()
            await changes.wait(for: "the viewer to have gone") { session.sizeOwner == nil }
            #expect(session.size == phone)

            // Still held: nothing but a claim gives the pane the size.
            let sent = pane.received.count
            session.claimForPane()
            await pane.wait(for: "the screen again") { pane.received.count > sent }
            #expect(session.size == mac)
            #expect(session.sizeOwner == .pane)
        }
    }

    // MARK: Who answers

    // Two terminals answering one query give the program both answers, so
    // beamd's own stays quiet while a pane's can answer.
    @Test func aLivePanesTerminalAnswersForTheSession() async throws {
        try await withSession { session, _ in
            let pane = try await pane(of: session)
            _ = try await viewer(of: session)
            pane.type("ask '\\033[c' c\n")
            await pane.wait(for: "the question") { pane.text.contains("\u{1b}[c") }
            pane.type("\u{1b}[?1;2c")
            await pane.wait(for: "an answer") { pane.text.contains("heard:") }
            #expect(pane.text.contains("heard:[?1;2\r\n"))
        }
    }

    // A held pane hears no question, and a viewer never answers one.
    @Test func theSessionAnswersForItselfWhileItsPaneIsHeld() async throws {
        try await withSession { session, _ in
            let (_, viewer) = try await heldPane(of: session)
            viewer.type("ask '\\033[18t' t\n")
            await viewer.wait(for: "an answer") { viewer.viewed.contains("heard:") }
            #expect(viewer.viewed.contains("heard:[8;30;51\r\n"))
        }
    }

    // An agent picks light or dark from its terminal's background, and the
    // terminal it is shown in is the one that owns the size.
    @Test func aProgramIsToldTheColoursOfTheViewerThatOwnsTheSize() async throws {
        try await withSession { session, _ in
            let colors = TerminalColors(
                foreground: ReplaySequence.Color(red: 0xd0, green: 0xd1, blue: 0xd2),
                background: ReplaySequence.Color(red: 0x1a, green: 0x1b, blue: 0x26))
            let viewer = try await viewer(of: session, colors: colors)
            viewer.type("ask '\\033]11;?\\033\\\\' '\\'\n")
            await viewer.wait(for: "an answer") { viewer.viewed.contains("heard:") }
            #expect(viewer.viewed.contains("heard:]11;rgb:1a1a/1b1b/2626"))
        }
    }

    // MARK: The end

    @Test func whenTheShellExitsAViewerIsToldAndEveryClientIsLetGo() async throws {
        try await withSession { session, _ in
            let pane = try await pane(of: session)
            let viewer = try await viewer(of: session)
            viewer.type("echo la''st; exit\n")
            await viewer.wait(for: "to be let go") { viewer.isClosed }
            await pane.wait(for: "to be let go") { pane.isClosed }
            #expect(pane.text.hasSuffix("last\r\n"))
            #expect(viewer.viewed.hasSuffix("last\r\n"))
            #expect(viewer.events.last == .ended)
        }
    }

    // Its session is over, so the pane closes, held or not.
    @Test func aHeldPaneIsLetGoWhenTheSessionEnds() async throws {
        try await withSession { session, _ in
            let (pane, viewer) = try await heldPane(of: session)
            viewer.type("exit\n")
            await pane.wait(for: "to be let go") { pane.isClosed }
            await viewer.wait(for: "to be let go") { viewer.isClosed }
            #expect(viewer.events.last == .ended)
        }
    }
}

extension [UInt8] {
    /// Without decoding megabytes to look at their last few.
    fileprivate func ends(with text: String) -> Bool {
        suffix(text.utf8.count).elementsEqual(text.utf8)
    }
}
