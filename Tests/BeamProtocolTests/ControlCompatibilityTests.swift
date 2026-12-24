import BeamProtocol
import Foundation
import Testing

/// beamd outlives the Beam that started it, so after an update a new Beam
/// talks to the old beamd, and an older Beam can meet a newer one. Neither
/// forgives: each hangs up on a message it cannot decode. These hold today's
/// messages to the JSON Beam 0.2.3 wrote and read.
struct ControlCompatibilityTests {
    private let id = "6F1C2E0A-9B7D-4C3E-8A51-0D2B4E6F8A10"

    /// The requests as Beam 0.2.3 declared them, frozen here: what an older
    /// beamd makes of today's JSON.
    private enum FirstRequest: Codable, Equatable {
        case list
        case end(pane: PaneID)
        case endAll
    }

    /// The events as Beam 0.2.3 declared them: what an older Beam makes of
    /// today's JSON.
    private enum FirstEvent: Codable, Equatable {
        struct Session: Codable, Equatable {
            var pane: PaneID
            var reports: [AgentReport]
        }

        case sessions([Session])
        case report(AgentReport)
    }

    /// A report as Beam 0.2.3's helper and beamd declared it.
    private struct FirstReport: Codable, Equatable {
        var pane: PaneID
        var agent: Agent
        var event: AgentReport.Event
    }

    /// `create` as Beam 0.3's beamd declared it, before delegations.
    private struct FirstCreate: Codable, Equatable {
        var pane: PaneID
        var folder: String
        var environment: [String]
        var size: WindowSize
        var initialInput: String?
        var agent: Agent?
    }

    private func decode<Message: Decodable>(_ type: Message.Type, from json: String) throws -> Message {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    private func recode<Message: Decodable>(_ message: some Encodable, as type: Message.Type) throws -> Message {
        try JSONDecoder().decode(type, from: try JSONEncoder().encode(message))
    }

    private func pane() throws -> PaneID {
        PaneID(uuid: try #require(UUID(uuidString: id)))
    }

    private func session() throws -> ControlEvent.Session {
        let pane = try pane()
        return ControlEvent.Session(
            pane: pane, reports: [AgentReport(pane: pane, agent: .claude, event: .working)], folder: "/Users/me/Code",
            title: "claude", agent: .claude, size: WindowSize(columns: 51, rows: 30, width: 408, height: 510),
            sizeOwner: .viewer, madeRemotely: true, delegation: Delegation(caller: PaneID(), kind: .ask, depth: 1))
    }

    // MARK: What 0.2.3 wrote, read today

    @Test func theRequestsAnOlderBeamSendsStillDecode() throws {
        #expect(try decode(ControlRequest.self, from: #"{"list":{}}"#) == .list)
        #expect(try decode(ControlRequest.self, from: #"{"end":{"pane":"\#(id)"}}"#) == .end(pane: pane()))
        #expect(try decode(ControlRequest.self, from: #"{"endAll":{}}"#) == .endAll)
    }

    @Test func theSessionsAnOlderBeamdAnswersWithStillDecode() throws {
        let json = """
            {"sessions":{"_0":[{"pane":"\(id)","reports":[\
            {"agent":"claude","event":{"started":{"session":"abc"}},"pane":"\(id)"},\
            {"agent":"claude","event":{"waiting":{"message":"Needs your permission"}},"pane":"\(id)"}]}]}}
            """
        let pane = try pane()
        let reports = [
            AgentReport(pane: pane, agent: .claude, event: .started(session: "abc")),
            AgentReport(pane: pane, agent: .claude, event: .waiting(message: "Needs your permission")),
        ]
        // Nothing an older beamd does not say is made up, and it names no
        // requests beyond the first three.
        #expect(
            try decode(ControlEvent.self, from: json)
                == .sessions([ControlEvent.Session(pane: pane, reports: reports)], supports: nil))
        #expect(try decode(ControlEvent.self, from: #"{"sessions":{"_0":[]}}"#) == .sessions([], supports: nil))
    }

    @Test func theReportAnOlderBeamdPassesOnStillDecodes() throws {
        let json = """
            {"report":{"_0":{"agent":"claude","event":{"waiting":{"message":"Needs your permission"}},"pane":"\(id)"}}}
            """
        let report = AgentReport(pane: try pane(), agent: .claude, event: .waiting(message: "Needs your permission"))
        #expect(try decode(ControlEvent.self, from: json) == .report(report))
    }

    // MARK: What is written today, read by 0.2.3

    @Test func anOlderBeamdReadsTheFirstThreeRequests() throws {
        #expect(try recode(ControlRequest.list, as: FirstRequest.self) == .list)
        #expect(try recode(ControlRequest.end(pane: pane()), as: FirstRequest.self) == .end(pane: pane()))
        #expect(try recode(ControlRequest.endAll, as: FirstRequest.self) == .endAll)
    }

    // An older Beam skips what it does not know in a session and in the
    // answer around it, so beamd can say more to every Beam.
    @Test func anOlderBeamReadsTodaysSessions() throws {
        let session = try session()
        let answer = ControlEvent.sessions([session], supports: [.watch, .create, .claim])
        let read = FirstEvent.sessions([FirstEvent.Session(pane: session.pane, reports: session.reports)])
        #expect(try recode(answer, as: FirstEvent.self) == read)
    }

    @Test func anOlderBeamReadsTodaysReport() throws {
        let report = AgentReport(pane: try pane(), agent: .codex, event: .done(message: nil))
        #expect(try recode(ControlEvent.report(report), as: FirstEvent.self) == .report(report))
    }

    // A delegate's report carries its whole answer; an older beamd, and an
    // older Beam behind a newer beamd, read the rest and skip it.
    @Test func anOlderPeerReadsAReportWithAReply() throws {
        let pane = try pane()
        let report = AgentReport(
            pane: pane, agent: .claude, event: .done(message: "Done."), reply: "Done.\n\nAll green.")
        #expect(
            try recode(report, as: FirstReport.self) == FirstReport(pane: pane, agent: .claude, event: report.event))
    }

    // Everyday reports stay as small as they were: no reply, no key.
    @Test func aReportWithoutAReplyHasNoReplyKey() throws {
        let report = AgentReport(pane: try pane(), agent: .codex, event: .working)
        let data = try JSONEncoder().encode(report)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(object.keys) == ["pane", "agent", "event"])
    }

    // A delegation is held to its JSON, as everything a beamd keeps is.
    @Test func aDelegationIsReadFromItsJSON() throws {
        let json = #"{"caller":"\#(id)","kind":"handoff","depth":2}"#
        #expect(try decode(Delegation.self, from: json) == Delegation(caller: try pane(), kind: .handoff, depth: 2))
    }

    // An older beamd would take a delegate's `create` and drop the
    // delegation without a word, starting a shell with only what the
    // delegate adds to its caller's environment. So that `create` names a
    // feature of its own.
    @Test func aDelegatesCreateGoesOnlyToABeamdThatKeepsDelegations() throws {
        let pane = try pane()
        let size = WindowSize(columns: 51, rows: 30, width: 408, height: 510)
        var create = ControlRequest.Create(pane: pane, folder: "/Users/me/Code", environment: [], size: size)
        #expect(ControlRequest.create(create).feature == .create)

        create.delegation = Delegation(caller: PaneID(), kind: .ask, depth: 1)
        #expect(throws: Never.self) { try recode(create, as: FirstCreate.self) }
        #expect(ControlRequest.create(create).feature == .delegation)
        #expect(!ControlRequest.create(create).isSupported(by: [.watch, .create, .claim, .colors, .view]))
        #expect(ControlRequest.create(create).isSupported(by: [.create, .delegation]))
    }

    // A session with nothing new to say is written as it always was.
    @Test func aSessionWithOnlyItsReportsHasNoOtherKeys() throws {
        let data = try JSONEncoder().encode(ControlEvent.Session(pane: try pane(), reports: []))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(object.keys) == ["pane", "reports"])
    }

    // MARK: What must be asked for

    // An older beamd hangs up on a request it cannot decode, which is every
    // one added since. So each names a feature, and goes only to a beamd
    // whose answer named it.
    @Test func anOlderBeamdCannotReadTheRequestsAddedSince() throws {
        let pane = try pane()
        let create = ControlRequest.Create(
            pane: pane, folder: "/Users/me/Code", environment: ["TERM=xterm-ghostty"],
            size: WindowSize(columns: 51, rows: 30, width: 408, height: 510), initialInput: "claude\n", agent: .claude)
        let colors = TerminalColors(
            foreground: TerminalColors.Color(red: 220, green: 221, blue: 222),
            background: TerminalColors.Color(red: 10, green: 11, blue: 12))
        let added = [
            ControlRequest.watch, .create(create), .claim(pane: pane), .colors(colors), .host, .agents, .folders,
            .listing(folder: "/Users/me"), .paste(pane: pane, text: "And the tests?"), .screen(pane: pane, rows: 60),
            .confirms, .decide(pane: pane, allowed: false),
        ]
        for request in added {
            #expect(throws: (any Error).self) { try recode(request, as: FirstRequest.self) }
            #expect(request.feature != nil)
        }
        for request in [ControlRequest.list, .end(pane: pane), .endAll] {
            #expect(request.feature == nil)
        }
    }

    @Test func aRequestGoesOnlyToABeamdThatNamedIt() throws {
        let pane = try pane()
        // An older beamd names nothing.
        #expect(ControlRequest.list.isSupported(by: nil))
        #expect(ControlRequest.end(pane: pane).isSupported(by: nil))
        #expect(ControlRequest.endAll.isSupported(by: nil))
        #expect(!ControlRequest.watch.isSupported(by: nil))
        #expect(!ControlRequest.claim(pane: pane).isSupported(by: nil))

        #expect(ControlRequest.watch.isSupported(by: [.watch]))
        #expect(!ControlRequest.claim(pane: pane).isSupported(by: [.watch, .create]))
        #expect(ControlRequest.claim(pane: pane).isSupported(by: [.watch, .create, .claim]))
        #expect(ControlRequest.list.isSupported(by: []))
    }

    // beam-serve answers these itself, and no beamd names them, so none is
    // ever sent to one.
    @Test func whatBeamServeAnswersItselfIsNamedByAFeatureOfItsOwn() throws {
        let requests = [ControlRequest.host, .agents, .folders, .listing(folder: "/Users/me")]
        #expect(requests.map(\.feature) == [.host, .agents, .folders, .listing])
        let json = #"[{"host":{}},{"agents":{}},{"folders":{}},{"listing":{"folder":"\/Users\/me"}}]"#
        #expect(try decode([ControlRequest].self, from: json) == requests)
    }

    // What `beam mcp` asks for a caller's delegate, from a helper that can be
    // newer than the beamd it finds. Held to the JSON, each with a feature.
    @Test func whatAnAgentAsksOfItsDelegateIsReadFromItsJSON() throws {
        let pane = try pane()
        let json = #"[{"paste":{"pane":"\#(id)","text":"And the tests?"}},{"screen":{"pane":"\#(id)","rows":60}}]"#
        let requests = [ControlRequest.paste(pane: pane, text: "And the tests?"), .screen(pane: pane, rows: 60)]
        #expect(try decode([ControlRequest].self, from: json) == requests)
        #expect(requests.map(\.feature) == [.paste, .screen])
    }

    // Beam asks the user before an agent starts another, and a helper newer
    // than beamd, or a Beam older, must never be sent what it cannot read.
    @Test func askingTheUserIsReadFromItsJSON() throws {
        let pane = try pane()
        let json = """
            [{"confirm":{"_0":{"pane":"\(id)","agent":"codex",\
            "delegation":{"caller":"\(id)","kind":"ask","depth":1},"asker":"claude","folder":"/Users/me",\
            "prompt":"Review the diff","firstInWorkspace":true}}},\
            {"confirms":{}},{"decide":{"pane":"\(id)","allowed":true}}]
            """
        let question = DelegateQuestion(
            pane: pane, agent: .codex, delegation: Delegation(caller: pane, kind: .ask, depth: 1), asker: .claude,
            folder: "/Users/me", prompt: "Review the diff", firstInWorkspace: true)
        let requests = [ControlRequest.confirm(question), .confirms, .decide(pane: pane, allowed: true)]
        #expect(try decode([ControlRequest].self, from: json) == requests)
        #expect(requests.map(\.feature) == [.confirm, .confirm, .confirm])
        let answer = #"{"confirmed":{"pane":"\#(id)","answer":"unavailable"}}"#
        #expect(try decode(ControlEvent.self, from: answer) == .confirmed(pane: pane, answer: .unavailable))
    }

    // Beam's theme, for a program that asks its terminal's colours while no
    // pane is there to answer. Held to the JSON, as the requests above are.
    @Test func beamsColoursAreReadFromTheirJSON() throws {
        let json = """
            {"colors":{"_0":{"foreground":{"red":220,"green":221,"blue":222},\
            "background":{"red":10,"green":11,"blue":12}}}}
            """
        let colors = TerminalColors(
            foreground: TerminalColors.Color(red: 220, green: 221, blue: 222),
            background: TerminalColors.Color(red: 10, green: 11, blue: 12))
        #expect(try decode(ControlRequest.self, from: json) == .colors(colors))
        #expect(ControlRequest.colors(colors).feature == .colors)
        #expect(!ControlRequest.colors(colors).isSupported(by: [.watch, .create, .claim]))
    }

    // A beamd newer than this Beam may name what this Beam has not heard of.
    @Test func aFeatureThisBeamDoesNotKnowStillDecodes() throws {
        let event = try decode(ControlEvent.self, from: #"{"sessions":{"_0":[],"supports":["watch","teleport"]}}"#)
        #expect(event == .sessions([], supports: [.watch, ControlRequest.Feature(rawValue: "teleport")]))
    }

    // An older Beam hangs up on an event it cannot decode, so these go only
    // to a connection that asked to watch.
    @Test func anOlderBeamCannotReadTheEventsAddedSince() throws {
        let session = try session()
        for event in [ControlEvent.started(session), .changed(session), .ended(pane: session.pane)] {
            #expect(throws: (any Error).self) { try recode(event, as: FirstEvent.self) }
        }
    }
}
