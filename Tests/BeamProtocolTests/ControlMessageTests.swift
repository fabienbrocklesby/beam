import BeamProtocol
import Foundation
import Testing

/// What Beam and beamd say to each other once a connection has opened as a
/// control connection, and what `beam hook` sends.
struct ControlMessageTests {
    let pane = PaneID()
    let size = WindowSize(columns: 51, rows: 30, width: 408, height: 510)

    @Test func requestsTravelAsJSONInControlFrames() throws {
        let create = ControlRequest.Create(
            pane: pane, folder: "/Users/me/Code", environment: ["TERM=xterm-ghostty", "LANG=en_NZ.UTF-8"], size: size,
            initialInput: "claude\n", agent: .claude)
        let shell = ControlRequest.Create(pane: pane, folder: "/Users/me", environment: [], size: size)
        let colors = TerminalColors(
            foreground: TerminalColors.Color(red: 220, green: 221, blue: 222),
            background: TerminalColors.Color(red: 10, green: 11, blue: 12))
        let question = DelegateQuestion(
            pane: pane, agent: .codex, delegation: Delegation(caller: PaneID(), kind: .ask, depth: 1), asker: .claude,
            folder: "/Users/me/Code", prompt: "Review the diff", firstInWorkspace: true)
        let requests = [
            ControlRequest.list, .end(pane: pane), .endAll, .watch, .create(create), .create(shell), .claim(pane: pane),
            .colors(colors), .host, .agents, .folders, .listing(folder: "/Users/me/Code"),
            .paste(pane: pane, text: "And the tests?\n\tAll of them."), .screen(pane: pane, rows: 60),
            .confirm(question), .confirms, .decide(pane: pane, allowed: true),
        ]
        for request in requests {
            let frame = try DaemonFrame(.control, encoding: request)
            #expect(frame.kind == .control)
            #expect(try frame.decode(ControlRequest.self) == request)
        }
    }

    @Test func eventsTravelAsJSONInControlFrames() throws {
        let started = AgentReport(pane: pane, agent: .claude, event: .started(session: "abc"))
        let waiting = AgentReport(pane: pane, agent: .claude, event: .waiting(message: "Needs your permission"))
        let remote = ControlEvent.Session(
            pane: pane, reports: [started], folder: "/Users/me/Code", title: "claude", agent: .claude, size: size,
            sizeOwner: .viewer, madeRemotely: true)
        let local = ControlEvent.Session(pane: pane, reports: [], folder: "/Users/me", size: size, sizeOwner: .pane)
        let events = [
            ControlEvent.sessions([ControlEvent.Session(pane: pane, reports: [started, waiting])]),
            .sessions([]),
            .sessions([remote, local], supports: [.watch, .create, .claim]),
            .sessions([], supports: []),
            .report(waiting),
            .started(remote),
            .changed(local),
            .ended(pane: pane),
            .host(name: "Studio", version: "0.3.0", home: "/Users/me"),
            .agents([.claude, .codex]),
            .agents([]),
            .folders([ControlEvent.Folder(name: "beam", path: "/Users/me/Code/beam")]),
            .listing(folder: "/Users/me/Code", subfolders: ["beam", "site"]),
            .listing(folder: "/Users/me/Gone", subfolders: nil),
            .screen(pane: pane, text: "> Review the diff\n\nTwo problems."),
            .screen(pane: pane, text: nil),
            .confirm(
                DelegateQuestion(
                    pane: pane, agent: .claude, delegation: Delegation(caller: PaneID(), kind: .handoff, depth: 2),
                    folder: "/Users/me/Code", prompt: "Finish the release")),
            .confirmed(pane: pane, answer: .allowed), .confirmed(pane: pane, answer: .declined),
            .confirmed(pane: pane, answer: .unavailable), .confirmed(pane: pane, answer: .withdrawn),
        ]
        for event in events {
            let frame = try DaemonFrame(.control, encoding: event)
            #expect(try frame.decode(ControlEvent.self) == event)
        }
    }

    // A session an agent asked for says whose it is, from the request that
    // makes it to every listing of it.
    @Test func aDelegationTravelsWithItsCreateAndItsSession() throws {
        let caller = PaneID()
        let ask = Delegation(caller: caller, kind: .ask, depth: 1)
        let create = ControlRequest.Create(
            pane: pane, folder: "/Users/me/Code", environment: ["BEAM_PROMPT=Review the diff"], size: size,
            initialInput: "codex \"$BEAM_PROMPT\"\r", agent: .codex, delegation: ask)
        let frame = try DaemonFrame(.control, encoding: ControlRequest.create(create))
        #expect(try frame.decode(ControlRequest.self) == .create(create))

        let handoff = Delegation(caller: caller, kind: .handoff, depth: 2)
        let session = ControlEvent.Session(
            pane: pane, reports: [], folder: "/Users/me/Code", agent: .claude, madeRemotely: true, delegation: handoff,
            takenOver: true)
        for event in [ControlEvent.started(session), .sessions([session], supports: [.create, .delegation])] {
            let frame = try DaemonFrame(.control, encoding: event)
            #expect(try frame.decode(ControlEvent.self) == event)
        }
    }

    // A delegate's whole answer rides on the report of the turn it ends.
    @Test func aReplyTravelsWithItsReport() throws {
        let reply = "Two problems:\n\n1. The test never fails.\n2. `wait` ignores its deadline."
        let report = AgentReport(pane: pane, agent: .codex, event: .done(message: "Two problems:"), reply: reply)
        let frame = try DaemonFrame(.report, encoding: report)
        #expect(try frame.decode(AgentReport.self) == report)
        let event = try DaemonFrame(.control, encoding: ControlEvent.report(report))
        #expect(try event.decode(ControlEvent.self) == .report(report))
    }

    @Test func aReportTravelsAsJSONInAReportFrame() throws {
        let report = AgentReport(pane: pane, agent: .codex, event: .done(message: nil))
        let frame = try DaemonFrame(.report, encoding: report)
        #expect(frame.bytes.first == 5)
        #expect(try frame.decode(AgentReport.self) == report)
    }

    @Test func controlAndReportKindsHaveFixedNumbers() {
        #expect(DaemonFrame.Kind.control.rawValue == 4)
        #expect(DaemonFrame.Kind.report.rawValue == 5)
    }

    // A size is four numbers by name in JSON, and stays eight bytes in an
    // attach header.
    @Test func aSizeTravelsInJSONByName() throws {
        let data = try JSONEncoder().encode(size)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Int])
        #expect(object == ["columns": 51, "rows": 30, "width": 408, "height": 510])
        #expect(try JSONDecoder().decode(WindowSize.self, from: data) == size)
    }

    @Test func aPayloadThatIsNotTheMessageFailsToDecode() {
        let frame = DaemonFrame(.control, payload: Array("nonsense".utf8))
        #expect(throws: (any Error).self) { try frame.decode(ControlRequest.self) }
    }
}
