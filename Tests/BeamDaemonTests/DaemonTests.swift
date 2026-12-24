import BeamCore
import BeamProtocol
import Darwin
import Foundation
import Testing

@testable import BeamDaemon

/// beamd's connections, against a `Daemon` of its own in this process: a real
/// socket in a folder of its own, and sessions that run a `TestShell`.
@MainActor
@Suite(.timeLimit(.minutes(2)))
struct DaemonTests {
    private let mac = WindowSize(columns: 80, rows: 24, width: 800, height: 480)
    private let phone = WindowSize(columns: 51, rows: 30, width: 408, height: 510)
    private let askedByClaude = Delegation(caller: Pane.ID(), kind: .ask, depth: 1)

    /// A beamd under test, and what its clients need to reach it.
    @MainActor
    private struct Beamd {
        /// Its socket.
        let path: String
        let shell: TestShell
        /// Marked each time it has no session and nobody connected.
        let idle: Changes

        /// Beam's connection, opened as Beam opens it: by asking for the
        /// sessions.
        func control() throws -> Peer {
            let beam = try Peer(connectingTo: path)
            try beam.send(.list)
            return beam
        }

        /// A pane's terminal, attached through beam-attach's frame and past
        /// its shell's start. Starts the pane's session if it has none.
        func pane(_ pane: Pane.ID, size: WindowSize) async throws -> Peer {
            let terminal = try Peer(connectingTo: path)
            let request = AttachRequest(
                pane: pane, size: size, workingDirectory: shell.home.path, environment: shell.environment)
            terminal.send(DaemonFrame(.attach, payload: request.payload))
            await terminal.wait(for: "the shell to start") { terminal.text.contains("ready") }
            return terminal
        }

        /// What `beam hook` does for an agent.
        func report(_ report: AgentReport) throws {
            try DaemonSocket.send(try DaemonFrame(.report, encoding: report), to: path)
        }

        /// A viewer, as it opens its connection.
        func viewer(_ request: ViewRequest) throws -> Peer {
            let viewer = try Peer(connectingTo: path)
            viewer.send(try DaemonFrame(.view, encoding: request))
            return viewer
        }

        /// A client that says `requests` and has hung up before beamd reads
        /// the first of them.
        func say(_ requests: [ControlRequest]) throws {
            let socket = try DaemonSocket.connect(to: path)
            defer { close(socket) }
            let bytes = try requests.flatMap { try DaemonFrame(.control, encoding: $0).bytes }
            #expect(bytes.withUnsafeBytes { write(socket, $0.baseAddress, $0.count) } == bytes.count)
        }
    }

    /// Runs `body` against a beamd of its own, then ends its sessions and
    /// waits until it has nothing left, so no shell outlives the test.
    private func withDaemon(_ body: (Beamd) async throws -> Void) async throws {
        let shell = try TestShell()
        defer { shell.remove() }
        // As beamd's entry point does. A connection whose peer has already
        // gone cannot be told to keep the signal to itself.
        signal(SIGPIPE, SIG_IGN)
        let path = shell.home.appending(path: "s").path
        let daemon = Daemon(listener: try DaemonSocket.listen(at: path))
        let idle = Changes()
        daemon.onIdle = { idle.mark() }
        var failure: (any Error)?
        do {
            try await body(Beamd(path: path, shell: shell, idle: idle))
        } catch {
            failure = error
        }
        let before = idle.count
        let last = try Peer(connectingTo: path)
        try last.send(.endAll)
        last.close()
        await idle.wait(for: "beamd to have nothing left") { idle.count > before }
        if let failure { throw failure }
    }

    /// The sessions in the `index`th answer `beam` was given.
    private func sessions(in beam: Peer, answer index: Int = 0) -> [ControlEvent.Session]? {
        let answers = beam.controlEvents.compactMap { event -> [ControlEvent.Session]? in
            guard case .sessions(let sessions, _) = event else { return nil }
            return sessions
        }
        return answers.indices.contains(index) ? answers[index] : nil
    }

    /// How `pane` is listed in a fresh answer on `beam`, which beamd gives
    /// once it has taken everything `beam` sent before.
    private func listing(of pane: Pane.ID, on beam: Peer) async throws -> ControlEvent.Session? {
        let answer = beam.controlEvents.count { event in
            guard case .sessions = event else { return false }
            return true
        }
        try beam.send(.list)
        guard await beam.wait(for: "beamd's answer", until: { sessions(in: beam, answer: answer) != nil }) else {
            return nil
        }
        return sessions(in: beam, answer: answer)?.first { $0.pane == pane }
    }

    /// Reports `event` as the hook of a Codex in `pane` would, and waits for
    /// `beam` to hear it.
    private func report(_ event: AgentReport.Event, from pane: Pane.ID, to beamd: Beamd, heardBy beam: Peer)
        async throws
    {
        let report = AgentReport(pane: pane, agent: .codex, event: event)
        let heard = beam.controlEvents.count
        try beamd.report(report)
        await beam.wait(for: "the report") { beam.controlEvents[heard...].contains(.report(report)) }
    }

    // MARK: What beamd has always done

    @Test func aPaneThatAttachesStartsItsSessionAndBeamIsToldOfIt() async throws {
        try await withDaemon { beamd in
            let empty = try beamd.control()
            await empty.wait(for: "beamd's answer") { sessions(in: empty) != nil }
            #expect(sessions(in: empty) == [])

            let id = Pane.ID()
            let pane = try await beamd.pane(id, size: mac)
            #expect(pane.received.starts(with: ReplaySequence.reset))
            let beam = try beamd.control()
            await beam.wait(for: "beamd's answer") { sessions(in: beam) != nil }
            #expect(sessions(in: beam)?.map(\.pane) == [id])
        }
    }

    // The pane's terminal comes and goes with Beam. The session stays.
    @Test func aSessionOutlivesItsPaneAndIsGivenBackToIt() async throws {
        try await withDaemon { beamd in
            let id = Pane.ID()
            let first = try await beamd.pane(id, size: mac)
            first.type("echo $((6 * 7))\n")
            await first.wait(for: "its output") { first.text.contains("42\r\n") }
            first.close()

            let second = try await beamd.pane(id, size: mac)
            #expect(second.text.contains("42"))
            let beam = try beamd.control()
            await beam.wait(for: "beamd's answer") { sessions(in: beam) != nil }
            #expect(sessions(in: beam)?.count == 1)
        }
    }

    @Test func aReportFromALiveSessionsAgentIsKeptAndPassedOn() async throws {
        try await withDaemon { beamd in
            let id = Pane.ID()
            let pane = try await beamd.pane(id, size: mac)
            let beam = try beamd.control()
            await beam.wait(for: "beamd's answer") { sessions(in: beam) != nil }

            let report = AgentReport(pane: id, agent: .claude, event: .waiting(message: "Needs your permission"))
            try beamd.report(report)
            await beam.wait(for: "the report") { beam.controlEvents.contains(.report(report)) }

            // A Beam that starts later still hears what the agent last said.
            let later = try beamd.control()
            await later.wait(for: "beamd's answer") { sessions(in: later) != nil }
            #expect(sessions(in: later)?.first?.reports == [report])
            #expect(!pane.isClosed)
        }
    }

    @Test func endHangsUpASessionAndItsPaneCloses() async throws {
        try await withDaemon { beamd in
            let id = Pane.ID()
            let pane = try await beamd.pane(id, size: mac)
            let kept = try await beamd.pane(Pane.ID(), size: mac)
            let beam = try beamd.control()
            try beam.send(.end(pane: id))
            await pane.wait(for: "its session to end") { pane.isClosed }
            try beam.send(.list)
            await beam.wait(for: "beamd's second answer") { sessions(in: beam, answer: 1) != nil }
            #expect(sessions(in: beam, answer: 1)?.count == 1)
            #expect(!kept.isClosed)
        }
    }

    @Test func beamdHasNothingLeftOnceItsSessionsAndConnectionsHaveGone() async throws {
        try await withDaemon { beamd in
            let pane = try await beamd.pane(Pane.ID(), size: mac)
            let beam = try beamd.control()
            await beam.wait(for: "beamd's answer") { sessions(in: beam) != nil }
            #expect(beamd.idle.count == 0)
            beam.close()
            pane.type("exit\n")
            await pane.wait(for: "its session to end") { pane.isClosed }
            await beamd.idle.wait(for: "beamd to have nothing left") { beamd.idle.count > 0 }
        }
    }

    // Beam says "end every session" and quits in the same breath. Whatever
    // beamd could not then tell it, an answer or a report passed on, is no
    // reason to drop what it said before it went.
    @Test func whatAClientSaidBeforeItLeftIsStillDone() async throws {
        try await withDaemon { beamd in
            let id = Pane.ID()
            let pane = try await beamd.pane(id, size: mac)
            // The answer to the first request has nobody to go to.
            try beamd.say([.list, .end(pane: id)])
            await pane.wait(for: "its session to end") { pane.isClosed }
        }
    }

    // Neither side forgives: a connection that says what beamd cannot read
    // is closed, as is one that opens with a frame that opens nothing.
    @Test func aConnectionBeamdCannotReadIsClosed() async throws {
        try await withDaemon { beamd in
            let stranger = try Peer(connectingTo: beamd.path)
            stranger.send(DaemonFrame(.control, payload: Array("nonsense".utf8)))
            await stranger.wait(for: "to be closed") { stranger.isClosed }
            let typist = try Peer(connectingTo: beamd.path)
            typist.type("ls\n")
            await typist.wait(for: "to be closed") { typist.isClosed }
        }
    }

    // beam-serve answers these itself and no beamd names them, so one that
    // reaches beamd comes from a client that does not follow the protocol.
    @Test func aRequestBeamServeAnswersClosesTheConnection() async throws {
        try await withDaemon { beamd in
            let remote = try beamd.control()
            await remote.wait(for: "beamd's answer") { sessions(in: remote) != nil }
            try remote.send(.host)
            await remote.wait(for: "to be closed") { remote.isClosed }
        }
    }

    // MARK: Many clients

    @Test func itsAnswerNamesWhatItTakesBeyondTheFirstRequests() async throws {
        try await withDaemon { beamd in
            let beam = try beamd.control()
            await beam.wait(for: "beamd's answer") { sessions(in: beam) != nil }
            #expect(
                beam.controlEvents.first
                    == .sessions(
                        [], supports: [.watch, .create, .claim, .colors, .view, .delegation, .paste, .screen, .confirm])
            )
        }
    }

    // Beam and a phone each hold one, and neither replaces the other.
    @Test func everyControlConnectionIsServedAtOnce() async throws {
        try await withDaemon { beamd in
            let id = Pane.ID()
            let pane = try await beamd.pane(id, size: mac)
            let beam = try beamd.control()
            let remote = try beamd.control()
            await beam.wait(for: "beamd's answer") { sessions(in: beam) != nil }
            await remote.wait(for: "beamd's answer") { sessions(in: remote) != nil }

            let report = AgentReport(pane: id, agent: .claude, event: .working)
            try beamd.report(report)
            await beam.wait(for: "the report") { beam.controlEvents.contains(.report(report)) }
            await remote.wait(for: "the report") { remote.controlEvents.contains(.report(report)) }

            beam.close()
            try remote.send(.list)
            await remote.wait(for: "beamd's second answer") { sessions(in: remote, answer: 1) != nil }
            #expect(!pane.isClosed)
        }
    }

    @Test func aSessionIsListedWithItsFolderItsSizeAndWhoseSizeItIs() async throws {
        try await withDaemon { beamd in
            let id = Pane.ID()
            let pane = try await beamd.pane(id, size: mac)
            let beam = try beamd.control()
            await beam.wait(for: "beamd's answer") { sessions(in: beam) != nil }
            let listed = ControlEvent.Session(
                pane: id, reports: [], folder: beamd.shell.home.path, size: mac, sizeOwner: .pane)
            #expect(sessions(in: beam) == [listed])
            #expect(!pane.isClosed)
        }
    }

    // An older Beam hangs up on an event it cannot read, so only a
    // connection that asked hears a session start, change and end.
    @Test func aConnectionThatWatchesHearsSessionsStartChangeAndEnd() async throws {
        try await withDaemon { beamd in
            let watcher = try beamd.control()
            try watcher.send(.watch)
            let older = try beamd.control()
            await older.wait(for: "beamd's answer") { sessions(in: older) != nil }

            let id = Pane.ID()
            let home = beamd.shell.home.path
            let pane = try await beamd.pane(id, size: mac)
            let started = ControlEvent.Session(pane: id, reports: [], folder: home, size: mac, sizeOwner: .pane)
            guard
                await watcher.wait(
                    for: "the session to start",
                    until: {
                        watcher.controlEvents.contains(.started(started))
                    })
            else { return }

            let viewer = try beamd.viewer(ViewRequest(pane: id, size: phone))
            viewer.send(DaemonFrame(.claim))
            let claimed = ControlEvent.Session(pane: id, reports: [], folder: home, size: phone, sizeOwner: .viewer)
            guard
                await watcher.wait(
                    for: "the size to change hands",
                    until: {
                        watcher.controlEvents.contains(.changed(claimed))
                    })
            else { return }

            viewer.type("exit\n")
            await watcher.wait(for: "the session to end") { watcher.controlEvents.last == .ended(pane: id) }
            await pane.wait(for: "its session to end") { pane.isClosed }
            #expect(older.controlEvents.count == 1)
            #expect(!older.isClosed)
        }
    }

    // What a phone does to start an agent on the Mac: nobody is attached, and
    // what the pane would have typed is typed as the shell starts.
    @Test func createStartsASessionWithNobodyAttached() async throws {
        try await withDaemon { beamd in
            let remote = try beamd.control()
            try remote.send(.watch)
            let id = Pane.ID()
            let home = beamd.shell.home.path
            let create = ControlRequest.Create(
                pane: id, folder: home, environment: beamd.shell.environment, size: phone,
                initialInput: "echo cre''ated\n", agent: .claude)
            try remote.send(.create(create))
            let made = ControlEvent.Session(
                pane: id, reports: [], folder: home, agent: .claude, size: phone, madeRemotely: true)
            guard
                await remote.wait(
                    for: "the session to start",
                    until: {
                        remote.controlEvents.contains(.started(made))
                    })
            else { return }

            let viewer = try beamd.viewer(ViewRequest(pane: id, size: phone))
            await viewer.wait(for: "what was typed as it started to have run") { viewer.viewed.contains("created") }
            #expect(viewer.events.first == .resized(phone, isOwner: true))
        }
    }

    // An agent asks for another beside it. The delegate starts as its
    // caller's pane did, with what it adds over that, and says whose it is.
    @Test func aDelegateStartsFromItsCallersEnvironment() async throws {
        try await withDaemon { beamd in
            let remote = try beamd.control()
            try remote.send(.watch)
            let home = beamd.shell.home.path
            let caller = Pane.ID()
            try remote.send(
                .create(
                    ControlRequest.Create(
                        pane: caller, folder: home,
                        environment: beamd.shell.environment + ["BEAM_PANE_ID=caller", "FROM_PANE=kept"], size: mac)))
            let delegate = Pane.ID()
            let ask = Delegation(caller: caller, kind: .ask, depth: 1)
            try remote.send(
                .create(
                    ControlRequest.Create(
                        pane: delegate, folder: home, environment: ["BEAM_PANE_ID=delegate", "BEAM_PROMPT=asked"],
                        size: phone, initialInput: "echo \"$FROM_PANE $BEAM_PANE_ID $BEAM_PROMPT\"\n", agent: .codex,
                        delegation: ask)))
            let made = ControlEvent.Session(
                pane: delegate, reports: [], folder: home, agent: .codex, size: phone, madeRemotely: true,
                delegation: ask)
            guard
                await remote.wait(
                    for: "the delegate to start", until: { remote.controlEvents.contains(.started(made)) })
            else { return }

            let viewer = try beamd.viewer(ViewRequest(pane: delegate, size: phone))
            await viewer.wait(for: "its environment") { viewer.viewed.contains("kept delegate asked") }
        }
    }

    // Without its caller's session there is nothing to start a delegate
    // from, and a shell with only what it adds would have no PATH.
    @Test func aDelegateWhoseCallerHasGoneIsNotStarted() async throws {
        try await withDaemon { beamd in
            let beam = try beamd.control()
            let ask = Delegation(caller: Pane.ID(), kind: .ask, depth: 1)
            try beam.send(
                .create(
                    ControlRequest.Create(
                        pane: Pane.ID(), folder: "/", environment: ["BEAM_PROMPT=asked"], size: phone, delegation: ask))
            )
            try beam.send(.list)
            guard await beam.wait(for: "beamd's second answer", until: { sessions(in: beam, answer: 1) != nil })
            else { return }
            #expect(sessions(in: beam, answer: 1) == [])
        }
    }

    // A delegate's whole answer is passed on as it arrives, and kept for a
    // caller that asks for it later. Listings sent as a session changes
    // leave it out: whoever watches heard it once already.
    @Test func aDelegatesReplyIsKeptButNotRepeated() async throws {
        try await withDaemon { beamd in
            let id = Pane.ID()
            let pane = try await beamd.pane(id, size: mac)
            let watcher = try beamd.control()
            try watcher.send(.watch)
            await watcher.wait(for: "beamd's answer") { sessions(in: watcher) != nil }

            let done = AgentReport(
                pane: id, agent: .codex, event: .done(message: "Looks good."), reply: "Looks good.\n\nShip it.")
            try beamd.report(done)
            await watcher.wait(for: "the report") { watcher.controlEvents.contains(.report(done)) }

            pane.type("printf '\\033]2;finished\\033\\\\'\n")
            let changed = { () -> ControlEvent.Session? in
                watcher.controlEvents.lazy.compactMap { event -> ControlEvent.Session? in
                    guard case .changed(let session) = event, session.title == "finished" else { return nil }
                    return session
                }.first
            }
            guard await watcher.wait(for: "the new title", until: { changed() != nil }) else { return }
            let quiet = AgentReport(pane: id, agent: .codex, event: .done(message: "Looks good."))
            #expect(changed()?.reports == [quiet])

            let caller = try beamd.control()
            await caller.wait(for: "beamd's answer") { sessions(in: caller) != nil }
            #expect(sessions(in: caller)?.first?.reports == [done])
        }
    }

    // A follow up from the agent that asked for a session: one paste, then
    // Return, with nothing in it that could end the paste early.
    @Test func aPasteArrivesWholeAndIsSent() async throws {
        try await withDaemon { beamd in
            let id = Pane.ID()
            let pane = try await beamd.pane(id, size: mac)
            // Raw, so what is pasted reaches the program byte for byte.
            pane.type("stty raw; echo listening; head -c 17 | xxd -p; stty -raw\n")
            guard await pane.wait(for: "the reader", until: { pane.text.contains("listening") }) else { return }
            let beam = try beamd.control()
            try beam.send(.paste(pane: id, text: "a\u{7}b\nc"))
            await pane.wait(for: "the paste") { pane.text.contains("1b5b3230307e61620a631b5b3230317e0d") }
        }
    }

    @Test func screenAnswersItsLastRowsAsText() async throws {
        try await withDaemon { beamd in
            let id = Pane.ID()
            let pane = try await beamd.pane(id, size: mac)
            pane.type("for n in 1 2 3 4 5; do echo line $n; done\n")
            guard await pane.wait(for: "its output", until: { pane.text.contains("line 5") }) else { return }
            let beam = try beamd.control()
            try beam.send(.screen(pane: id, rows: 2))
            let gone = Pane.ID()
            try beam.send(.screen(pane: gone, rows: 2))
            await beam.wait(for: "both answers") { beam.controlEvents.count == 3 }
            #expect(
                beam.controlEvents.dropFirst() == [
                    .screen(pane: id, text: "line 4\nline 5"), .screen(pane: gone, text: nil),
                ])
        }
    }

    // A delegate's caller starts its turns: the first by asking for it, each
    // after by a paste. A turn it did not start is one the user sent, who
    // has taken the delegate over.
    @Test func aTurnItsCallerDidNotStartTakesADelegateOver() async throws {
        try await withDaemon { beamd in
            let watcher = try beamd.control()
            try watcher.send(.watch)
            let home = beamd.shell.home.path
            let caller = Pane.ID()
            try watcher.send(
                .create(
                    ControlRequest.Create(pane: caller, folder: home, environment: beamd.shell.environment, size: mac)))
            let delegate = Pane.ID()
            try watcher.send(
                .create(
                    ControlRequest.Create(
                        pane: delegate, folder: home, environment: [], size: mac, agent: .codex,
                        delegation: Delegation(caller: caller, kind: .ask, depth: 1))))
            let turn: [AgentReport.Event] = [
                .started(session: "a"), .working, .waiting(message: "Needs you"), .working, .done(message: "Done."),
                .idle,
            ]
            for event in turn { try await report(event, from: delegate, to: beamd, heardBy: watcher) }
            #expect(try #require(await listing(of: delegate, on: watcher)).takenOver == nil)

            try watcher.send(.paste(pane: delegate, text: "And the tests?"))
            _ = try await listing(of: delegate, on: watcher)
            for event in [AgentReport.Event.working, .done(message: "Done.")] {
                try await report(event, from: delegate, to: beamd, heardBy: watcher)
            }
            #expect(try #require(await listing(of: delegate, on: watcher)).takenOver == nil)

            try await report(.working, from: delegate, to: beamd, heardBy: watcher)
            await watcher.wait(for: "the delegate taken over") {
                watcher.controlEvents.contains { event in
                    guard case .changed(let session) = event else { return false }
                    return session.pane == delegate && session.takenOver == true
                }
            }
            #expect(try #require(await listing(of: delegate, on: watcher)).takenOver == true)
        }
    }

    // Only an agent that another asked for has a caller to take it from.
    @Test func aPaneOfTheUsersOwnIsNeverTakenOver() async throws {
        try await withDaemon { beamd in
            let id = Pane.ID()
            let pane = try await beamd.pane(id, size: mac)
            let beam = try beamd.control()
            for event in [AgentReport.Event.working, .done(message: nil), .working] {
                try await report(event, from: id, to: beamd, heardBy: beam)
            }
            #expect(try #require(await listing(of: id, on: beam)).takenOver == nil)
            #expect(!pane.isClosed)
        }
    }

    // MARK: Asking the user

    /// What an agent's helper asks before it starts a delegate.
    private func question(for pane: Pane.ID) -> DelegateQuestion {
        DelegateQuestion(
            pane: pane, agent: .codex, delegation: askedByClaude, asker: .claude, folder: "/Users/me",
            prompt: "Review the diff")
    }

    /// Beam's connection, which asks the user, once beamd has taken that.
    private func confirmingBeam(_ beamd: Beamd) async throws -> Peer {
        let beam = try beamd.control()
        try beam.send(.confirms)
        try beam.send(.list)
        await beam.wait(for: "beamd's second answer") { sessions(in: beam, answer: 1) != nil }
        return beam
    }

    @Test func aQuestionWithNobodyToAskIsAnsweredAtOnce() async throws {
        try await withDaemon { beamd in
            let agent = try beamd.control()
            let pane = Pane.ID()
            try agent.send(.confirm(question(for: pane)))
            await agent.wait(for: "the answer") {
                agent.controlEvents.contains(.confirmed(pane: pane, answer: .unavailable))
            }
        }
    }

    @Test func beamAsksTheUserAndTheAgentHearsTheAnswer() async throws {
        try await withDaemon { beamd in
            let beam = try await confirmingBeam(beamd)
            let agent = try beamd.control()
            let allowed = Pane.ID()
            let declined = Pane.ID()
            try agent.send(.confirm(question(for: allowed)))
            try agent.send(.confirm(question(for: declined)))
            guard
                await beam.wait(
                    for: "both questions",
                    until: {
                        beam.controlEvents.contains(.confirm(question(for: allowed)))
                            && beam.controlEvents.contains(.confirm(question(for: declined)))
                    })
            else { return }

            // Only Beam answers for the user.
            let other = try beamd.control()
            try other.send(.decide(pane: declined, allowed: true))
            try beam.send(.decide(pane: allowed, allowed: true))
            try beam.send(.decide(pane: declined, allowed: false))
            await agent.wait(for: "both answers") {
                agent.controlEvents.contains(.confirmed(pane: allowed, answer: .allowed))
                    && agent.controlEvents.contains(.confirmed(pane: declined, answer: .declined))
            }
            #expect(!agent.controlEvents.contains(.confirmed(pane: declined, answer: .allowed)))
        }
    }

    // The agent's call was cancelled, or ran out of time: Beam puts the
    // question away.
    @Test func aQuestionWhoseAgentHangsUpIsWithdrawn() async throws {
        try await withDaemon { beamd in
            let beam = try await confirmingBeam(beamd)
            let agent = try beamd.control()
            let pane = Pane.ID()
            try agent.send(.confirm(question(for: pane)))
            guard
                await beam.wait(
                    for: "the question", until: { beam.controlEvents.contains(.confirm(question(for: pane))) })
            else { return }
            agent.close()
            await beam.wait(for: "the question withdrawn") {
                beam.controlEvents.contains(.confirmed(pane: pane, answer: .withdrawn))
            }
        }
    }

    @Test func aQuestionBeamQuitsOnIsLeftUnanswerable() async throws {
        try await withDaemon { beamd in
            let beam = try await confirmingBeam(beamd)
            let agent = try beamd.control()
            let pane = Pane.ID()
            try agent.send(.confirm(question(for: pane)))
            guard
                await beam.wait(
                    for: "the question", until: { beam.controlEvents.contains(.confirm(question(for: pane))) })
            else { return }
            beam.close()
            await agent.wait(for: "the answer") {
                agent.controlEvents.contains(.confirmed(pane: pane, answer: .unavailable))
            }
        }
    }

    // A phone that asks twice, after a dropped connection, gets one session.
    @Test func creatingASessionThatAlreadyRunsChangesNothing() async throws {
        try await withDaemon { beamd in
            let id = Pane.ID()
            let pane = try await beamd.pane(id, size: mac)
            let beam = try beamd.control()
            try beam.send(
                .create(ControlRequest.Create(pane: id, folder: "/", environment: beamd.shell.environment, size: phone))
            )
            try beam.send(.list)
            guard await beam.wait(for: "beamd's second answer", until: { sessions(in: beam, answer: 1) != nil })
            else { return }
            let listed = ControlEvent.Session(
                pane: id, reports: [], folder: beamd.shell.home.path, size: mac, sizeOwner: .pane)
            #expect(sessions(in: beam, answer: 1) == [listed])
            #expect(!pane.isClosed)
        }
    }

    // What Beam sends for a key pressed in a pane that is held.
    @Test func claimGivesAHeldPaneTheSizeBack() async throws {
        try await withDaemon { beamd in
            let id = Pane.ID()
            let pane = try await beamd.pane(id, size: mac)
            let viewer = try beamd.viewer(ViewRequest(pane: id, size: phone))
            viewer.send(DaemonFrame(.claim))
            guard
                await viewer.wait(
                    for: "the size to be the viewer's",
                    until: {
                        viewer.events.contains(.resized(phone, isOwner: true))
                    })
            else { return }

            let sent = pane.received.count
            let beam = try beamd.control()
            try beam.send(.claim(pane: id))
            await viewer.wait(for: "the size to be the pane's") { viewer.events.last == .resized(mac, isOwner: false) }
            await pane.wait(for: "the screen again") { pane.received.count > sent }
            #expect(pane.received[sent...].starts(with: ReplaySequence.reset))
        }
    }

    @Test func aViewAttachesToTheSessionOfItsPane() async throws {
        try await withDaemon { beamd in
            let id = Pane.ID()
            let pane = try await beamd.pane(id, size: mac)
            let viewer = try beamd.viewer(ViewRequest(pane: id, size: phone))
            guard await viewer.wait(for: "the session's screen", until: { viewer.viewed.contains("ready") })
            else { return }
            #expect(viewer.events.first == .resized(mac, isOwner: false))
            pane.type("echo $((6 * 7))\n")
            await viewer.wait(for: "the pane's output") { viewer.viewed.contains("42\r\n") }
        }
    }

    // A view never starts a session: there is nothing to come back to.
    @Test func aViewOfAPaneWithNoSessionIsToldItHasEnded() async throws {
        try await withDaemon { beamd in
            let viewer = try beamd.viewer(ViewRequest(pane: Pane.ID(), size: phone))
            await viewer.wait(for: "to be let go") { viewer.isClosed }
            #expect(viewer.events == [.ended])
            let beam = try beamd.control()
            await beam.wait(for: "beamd's answer") { sessions(in: beam) != nil }
            #expect(sessions(in: beam) == [])
        }
    }

    // A viewer that has stopped reading holds nothing but beamd itself: the
    // session is over for everyone else, and beamd stays until the viewer
    // has taken the last of the output.
    @Test func aSessionEndsUnderAViewerThatHasStoppedReadingAndBeamdStaysForIt() async throws {
        try await withDaemon { beamd in
            let id = Pane.ID()
            let pane = try await beamd.pane(id, size: mac)
            let viewer = try beamd.viewer(ViewRequest(pane: id, size: phone))
            await viewer.wait(for: "the session's screen") { viewer.viewed.contains("ready") }
            viewer.pause()
            // More than a socket holds. Nobody else is connected, so the
            // viewer is all beamd has left once the pane has been let go.
            pane.type("head -c 300000 /dev/zero | tr '\\0' x; echo; echo la''st; exit\n")
            await pane.wait(for: "its session to end") { pane.isClosed }
            #expect(beamd.idle.count == 0)
            #expect(!viewer.isClosed)
            let beam = try beamd.control()
            await beam.wait(for: "beamd's answer") { sessions(in: beam) != nil }
            #expect(sessions(in: beam) == [])

            beam.close()
            viewer.resume()
            await viewer.wait(for: "to be let go") { viewer.isClosed }
            #expect(viewer.viewed.hasSuffix("last\r\n"))
            #expect(viewer.events.last == .ended)
            await beamd.idle.wait(for: "beamd to have nothing left") { beamd.idle.count > 0 }
        }
    }

    /// A connection that watches, and a pane whose session it has heard start.
    private func watched(_ beamd: Beamd, _ id: Pane.ID) async throws -> (watcher: Peer, pane: Peer)? {
        let watcher = try beamd.control()
        try watcher.send(.watch)
        let pane = try await beamd.pane(id, size: mac)
        let started = ControlEvent.Session(
            pane: id, reports: [], folder: beamd.shell.home.path, size: mac, sizeOwner: .pane)
        guard
            await watcher.wait(
                for: "the session to start",
                until: {
                    watcher.controlEvents.contains(.started(started))
                })
        else { return nil }
        return (watcher, pane)
    }

    // An agent animates its title many times a second, and a title is not
    // worth an event each: what is announced is where it came to rest.
    @Test func aTitleSetSeveralTimesAtOnceIsAnnouncedOnce() async throws {
        try await withDaemon { beamd in
            let id = Pane.ID()
            guard let (watcher, pane) = try await watched(beamd, id) else { return }
            pane.type("printf '\\033]2;one\\033\\\\\\033]2;two\\033\\\\\\033]2;three\\033\\\\'\n")
            let titled = ControlEvent.Session(
                pane: id, reports: [], folder: beamd.shell.home.path, title: "three", size: mac, sizeOwner: .pane)
            guard await watcher.wait(for: "the title", until: { watcher.controlEvents.contains(.changed(titled)) })
            else { return }
            let titles = watcher.controlEvents.compactMap { event -> String? in
                guard case .changed(let session) = event else { return nil }
                return session.title
            }
            #expect(titles == ["three"])
        }
    }

    // An agent animates its title for as long as it works, and a watcher
    // that has stopped reading would be owed an event for every turn of it.
    // It is owed where the session came to rest, once it has taken what it
    // was sent.
    @Test func aWatcherThatIsBehindIsToldOnlyWhereASessionCameToRest() async throws {
        try await withDaemon { beamd in
            let id = Pane.ID()
            guard let (behind, pane) = try await watched(beamd, id) else { return }
            let reading = try beamd.control()
            try reading.send(.watch)
            behind.pause()
            // Far more than a socket holds, so beamd has events for it waiting.
            let filler = AgentReport(
                pane: id, agent: .claude, event: .waiting(message: String(repeating: "x", count: 4096)))
            for _ in 0..<60 { try beamd.report(filler) }
            let reports = { (peer: Peer) in peer.controlEvents.count { if case .report = $0 { true } else { false } } }
            guard await reading.wait(for: "the reports", until: { reports(reading) == 60 }) else { return }

            let titles = { (peer: Peer) in
                peer.controlEvents.compactMap { event -> String? in
                    guard case .changed(let session) = event else { return nil }
                    return session.title
                }
            }
            for title in ["one", "two", "three"] {
                pane.type("printf '\\033]2;\(title)\\033\\\\'\n")
                guard await reading.wait(for: "the title \(title)", until: { titles(reading).last == title })
                else { return }
            }
            #expect(titles(reading) == ["one", "two", "three"])

            behind.resume()
            await behind.wait(for: "where the session came to rest") { titles(behind).last == "three" }
            #expect(reports(behind) == 60)
            #expect(titles(behind) == ["three"])
        }
    }

    // A shell sets its title at every prompt, mostly to what it already is,
    // and what an agent reports is passed on as it comes. Neither is news of
    // the session.
    @Test func aTitleSetToWhatItAlreadyIsIsNotAnnouncedAgain() async throws {
        try await withDaemon { beamd in
            let id = Pane.ID()
            guard let (watcher, pane) = try await watched(beamd, id) else { return }
            let titles = {
                watcher.controlEvents.compactMap { event -> String? in
                    guard case .changed(let session) = event else { return nil }
                    return session.title
                }
            }
            pane.type("printf '\\033]2;one\\033\\\\'\n")
            guard await watcher.wait(for: "the title", until: { titles() == ["one"] }) else { return }
            let report = AgentReport(pane: id, agent: .claude, event: .working)
            try beamd.report(report)
            guard await watcher.wait(for: "the report", until: { watcher.controlEvents.contains(.report(report)) })
            else { return }

            pane.type("printf '\\033]2;one\\033\\\\'; echo ag''ain\n")
            await pane.wait(for: "the title to have been set again") { pane.text.contains("again\r\n") }
            pane.type("printf '\\033]2;two\\033\\\\'\n")
            await watcher.wait(for: "the next title") { titles().last == "two" }
            #expect(titles() == ["one", "two"])
        }
    }

    // As the bundled zsh integration reports it, each time the shell moves.
    @Test func aFolderTheShellReportsIsAnnounced() async throws {
        try await withDaemon { beamd in
            let id = Pane.ID()
            guard let (watcher, pane) = try await watched(beamd, id) else { return }
            pane.type("printf '\\033]7;kitty-shell-cwd://%s/usr/share\\a' \"$(hostname)\"\n")
            let moved = ControlEvent.Session(pane: id, reports: [], folder: "/usr/share", size: mac, sizeOwner: .pane)
            await watcher.wait(for: "the folder") { watcher.controlEvents.contains(.changed(moved)) }
        }
    }

    // An agent asks its terminal's background to pick light or dark. With
    // Beam quit no pane's terminal is there to say, so beamd's answers with
    // the theme Beam gave it.
    @Test func beamsColoursAnswerForASessionWhoseBeamHasQuit() async throws {
        try await withDaemon { beamd in
            let id = Pane.ID()
            let pane = try await beamd.pane(id, size: mac)
            let beam = try beamd.control()
            let colors = TerminalColors(
                foreground: ReplaySequence.Color(red: 0xd0, green: 0xd1, blue: 0xd2),
                background: ReplaySequence.Color(red: 0x1a, green: 0x1b, blue: 0x26))
            try beam.send(.colors(colors))
            try beam.send(.list)
            guard await beam.wait(for: "beamd's second answer", until: { sessions(in: beam, answer: 1) != nil })
            else { return }
            pane.close()
            beam.close()

            // A viewer with no colours of its own to give.
            let viewer = try beamd.viewer(ViewRequest(pane: id, size: phone))
            guard await viewer.wait(for: "the session's screen", until: { viewer.viewed.contains("ready") })
            else { return }
            viewer.type("ask '\\033]11;?\\033\\\\' '\\'\n")
            await viewer.wait(for: "an answer") { viewer.viewed.contains("heard:") }
            #expect(viewer.viewed.contains("heard:]11;rgb:1a1a/1b1b/2626"))
        }
    }
}
