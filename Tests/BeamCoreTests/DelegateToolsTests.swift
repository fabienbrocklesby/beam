import BeamProtocol
import Foundation
import Testing

@testable import BeamCore

/// Beam's MCP tools as an agent in a pane calls them, against a beamd that
/// keeps sessions and reports as the real one does.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct DelegateToolsTests {
    private let caller = Pane.ID()
    private let folder = "/Users/me/Code/beam"
    private let size = WindowSize(columns: 120, rows: 40, width: 1200, height: 800)

    /// A beamd running the caller's session, and a rules file beside it.
    private func beamd(rules: String = "---\nconfirm: never\n---\n", depth: Int? = nil) throws -> FakeBeamd {
        let beamd = try FakeBeamd()
        beamd.sessions = [
            ControlEvent.Session(
                pane: caller, reports: [], folder: folder, agent: .claude, size: size,
                delegation: depth.map { Delegation(caller: Pane.ID(), kind: .ask, depth: $0) })
        ]
        try Data(rules.utf8).write(to: beamd.directory.appending(path: "agents.md"))
        return beamd
    }

    /// The caller's tools, with every agent installed but `missing`.
    private func tools(
        _ beamd: FakeBeamd, missing: Set<Agent> = [], limits: DelegateTools.Limits = DelegateTools.Limits()
    ) -> DelegateTools {
        DelegateTools(
            pane: caller, socket: beamd.path,
            hooks: AgentHooks(
                helper: "/Applications/Beam.app/Contents/Helpers/beam",
                antigravity: "/Applications/Beam.app/Contents/Resources/antigravity", delegates: true),
            rulesFile: AgentRulesFile(url: beamd.directory.appending(path: "agents.md")), limits: limits
        ) { !missing.contains($0) }
    }

    /// A delegate session of `caller`'s, or of whoever `of` names.
    private func delegate(
        _ pane: Pane.ID, kind: Delegation.Kind = .ask, of owner: Pane.ID? = nil, takenOver: Bool? = nil
    ) -> ControlEvent.Session {
        ControlEvent.Session(
            pane: pane, reports: [], folder: folder, agent: .codex, size: size, madeRemotely: true,
            delegation: Delegation(caller: owner ?? caller, kind: kind, depth: 1), takenOver: takenOver)
    }

    private func creates(_ beamd: FakeBeamd) -> [ControlRequest.Create] {
        beamd.requests { request in
            guard case .create(let create) = request else { return nil }
            return create
        }
    }

    private func pastes(_ beamd: FakeBeamd) -> [String] {
        beamd.requests { request in
            guard case .paste(_, let text) = request else { return nil }
            return text
        }
    }

    // MARK: Asking a new agent

    @Test func askingStartsTheAgentBesideItsCallerAndWaitsForItsAnswer() async throws {
        let beamd = try beamd()
        let review = "Two problems:\n\n1. The test never fails.\n2. The docs say 60."
        beamd.onListed = { [unowned beamd] pane in
            beamd.report(.started(session: "019b"), from: pane)
            beamd.report(.working, from: pane)
            beamd.report(.done(message: "Two problems:"), from: pane, reply: review)
        }
        let reply = await tools(beamd).call(
            "ask", ["agent": "codex", "prompt": "Review the diff. Do not edit files.", "effort": "high"])
        let create = try #require(creates(beamd).first)
        #expect(!reply.isError)
        #expect(reply.text.contains(review))
        #expect(reply.text.contains(create.pane.description))
        #expect(create.folder == folder)
        #expect(create.size == size)
        #expect(create.agent == .codex)
        #expect(create.delegation == Delegation(caller: caller, kind: .ask, depth: 1))
        #expect(
            create.environment == [
                "BEAM_PANE_ID=\(create.pane)", "BEAM_PROMPT=Review the diff. Do not edit files.",
                "BEAM_DELEGATION=ask",
            ])
        #expect(
            create.initialInput
                == #"codex -c "$BEAM_CODEX_HOOKS" -c "$BEAM_CODEX_MCP" -c model_reasoning_effort=high "$BEAM_PROMPT""#
                + "\r"
        )
    }

    @Test func theCallerPicksTheModelAndEffortOfAnAskAndAHandoff() async throws {
        let beamd = try beamd()
        let tools = tools(beamd)
        _ = await tools.call(
            "ask", ["agent": "antigravity", "prompt": "Read it.", "model": "gemini-4", "effort": "low", "wait": false])
        _ = await tools.call(
            "handoff", ["agent": "claude", "brief": "Finish it.", "model": "opus", "effort": " XHigh "])
        let inputs = creates(beamd).map(\.initialInput)
        #expect(inputs.count == 2)
        #expect(inputs.first??.contains(" --model gemini-4 --effort low -i ") == true)
        #expect(inputs.last??.contains(" --model opus --effort xhigh ") == true)
    }

    // Claude Code and Antigravity start on the user's default when they do not
    // know an effort, so nothing would tell the caller it was not used.
    @Test func anEffortTheAgentDoesNotHaveIsRefusedWithThoseItHas() async throws {
        let beamd = try beamd()
        for (agent, effort) in [("claude", "ultra"), ("codex", "very high"), ("antigravity", "max")] {
            let reply = await tools(beamd).call(
                "ask", ["agent": .string(agent), "prompt": "Plan it.", "effort": .string(effort)])
            #expect(reply.isError, "\(agent)")
            #expect(reply.text.contains("low, medium, high, xhigh"), "\(agent)")
        }
        #expect(creates(beamd).isEmpty)
    }

    // Some clients fill in every option they know of.
    @Test func anEmptyModelOrEffortIsNone() async throws {
        let beamd = try beamd()
        for empty: JSONValue in ["", " ", .null] {
            _ = await tools(beamd).call(
                "ask", ["agent": "antigravity", "prompt": "Go.", "model": empty, "effort": empty, "wait": false])
        }
        let plain = #"agy --add-dir "$BEAM_AGY_DIR" --settings "$BEAM_AGY_SETTINGS" -i "$BEAM_PROMPT""# + "\r"
        #expect(creates(beamd).map(\.initialInput) == [plain, plain, plain])

        let pane = Pane.ID()
        beamd.sessions.append(delegate(pane))
        let reply = await tools(beamd).call(
            "ask", ["session": .string(pane.description), "prompt": "Go on.", "model": .null, "effort": ""])
        #expect(!reply.text.contains("keeps the model"))
    }

    // A follow up goes to a session already running on its own.
    @Test func aFollowUpRefusesAModelOrEffort() async throws {
        let beamd = try beamd()
        let pane = Pane.ID()
        beamd.sessions.append(delegate(pane))
        for key in ["model", "effort"] {
            let reply = await tools(beamd).call(
                "ask", ["session": .string(pane.description), "prompt": "Go on.", key: "high"])
            #expect(reply.isError)
            #expect(reply.text.contains("new"))
        }
        #expect(beamd.requests.isEmpty)
    }

    // So its conversation is known before any hook reports it.
    @Test func claudeStartsOnAConversationBeamPicked() async throws {
        let beamd = try beamd()
        _ = await tools(beamd).call("ask", ["agent": "claude", "prompt": "Plan it.", "wait": false])
        let input = try #require(creates(beamd).first?.initialInput)
        let prefix = #"claude --mcp-config "$BEAM_CLAUDE_MCP" --settings "$BEAM_CLAUDE_SETTINGS" --session-id "#
        let suffix = #" "$BEAM_PROMPT""# + "\r"
        #expect(input.hasPrefix(prefix))
        #expect(input.hasSuffix(suffix))
        #expect(UUID(uuidString: String(input.dropFirst(prefix.count).dropLast(suffix.count))) != nil)
    }

    @Test func askingWithoutWaitingReturnsOnceItHasStarted() async throws {
        let beamd = try beamd()
        let reply = await tools(beamd).call("ask", ["agent": "codex", "prompt": "Review the diff.", "wait": false])
        let create = try #require(creates(beamd).first)
        #expect(!reply.isError)
        #expect(reply.text.contains(create.pane.description))
        #expect(reply.text.contains("wait"))
    }

    @Test func aHandoffStartsTheAgentWithTheBriefAndReturnsAtOnce() async throws {
        let beamd = try beamd(depth: 1)
        let reply = await tools(beamd).call("handoff", ["agent": "claude", "brief": "Finish the release."])
        let create = try #require(creates(beamd).first)
        #expect(!reply.isError)
        #expect(create.delegation == Delegation(caller: caller, kind: .handoff, depth: 2))
        #expect(create.environment.contains("BEAM_PROMPT=Finish the release."))
        #expect(create.environment.contains("BEAM_DELEGATION=handoff"))
    }

    @Test func anAgentThatCouldNotStartIsAFailure() async throws {
        let beamd = try beamd()
        beamd.failsToCreate = true
        let reply = await tools(beamd).call("ask", ["agent": "codex", "prompt": "Review the diff."])
        #expect(reply.isError)
        #expect(creates(beamd).count == 1)
    }

    // MARK: What stops an ask

    @Test func outsideABeamPaneNothingCanBeAsked() async {
        let tools = DelegateTools(
            pane: nil, socket: nil,
            hooks: AgentHooks(
                helper: "/Applications/Beam.app/Contents/Helpers/beam",
                antigravity: "/Applications/Beam.app/Contents/Resources/antigravity", delegates: true),
            rulesFile: AgentRulesFile(url: URL(filePath: "/Users/me/.config/beam/agents.md"))
        ) { _ in true }
        for name in ["agents", "ask", "wait", "read", "close", "handoff"] {
            let reply = await tools.call(name, ["agent": "codex", "prompt": "Hi", "brief": "Hi", "session": "x"])
            #expect(reply.isError, "\(name)")
        }
    }

    // An older beamd hangs up on what it cannot read, or starts a delegate
    // from too little environment, so it is asked nothing.
    @Test func aBeamdFromBeforeDelegatesIsAskedNothingMore() async throws {
        let beamd = try beamd()
        beamd.supports = [.watch, .create, .claim, .colors, .view]
        let reply = await tools(beamd).call("ask", ["agent": "codex", "prompt": "Review the diff."])
        #expect(reply.isError)
        #expect(reply.text.contains("too old"))
        #expect(beamd.requests == [.list])
    }

    // Beam gives its agents the tools by this: one that only connected to an
    // older beamd, to learn its age, would cost Beam its own connection.
    @Test func onlyABeamdThatTakesAllTheToolsSendRunsThem() {
        #expect(DelegateTools.canRun(on: [.watch, .create, .delegation, .paste, .screen, .confirm]))
        #expect(!DelegateTools.canRun(on: [.watch, .create, .claim, .colors, .view]))
        #expect(!DelegateTools.canRun(on: nil))
    }

    @Test func theRulesAndWhatIsInstalledDecideWhoCanBeAsked() async throws {
        let beamd = try beamd(rules: "---\nagents: codex, antigravity, gemini\nconfirm: never\n---\n")
        let tools = tools(beamd, missing: [.antigravity])
        for agent in ["claude", "antigravity", "gemini", "nobody"] {
            let reply = await tools.call("ask", ["agent": .string(agent), "prompt": "Review the diff."])
            #expect(reply.isError, "\(agent)")
        }
        #expect(creates(beamd).isEmpty)
        #expect(!(await tools.call("ask", ["agent": "codex", "prompt": "Review it.", "wait": false])).isError)
    }

    @Test func aDelegateAsDeepAsTheRulesAllowAsksNoFurther() async throws {
        let beamd = try beamd(rules: "---\ndepth: 2\nconfirm: never\n---\n", depth: 2)
        let reply = await tools(beamd).call("ask", ["agent": "codex", "prompt": "Review the diff."])
        #expect(reply.isError)
        #expect(creates(beamd).isEmpty)
    }

    @Test func noMoreDelegatesAreOpenThanTheRulesAllow() async throws {
        let beamd = try beamd(rules: "---\nopen: 2\nconfirm: never\n---\n")
        // Whoever asked for them.
        beamd.sessions += [delegate(Pane.ID()), delegate(Pane.ID(), of: Pane.ID())]
        let reply = await tools(beamd).call("handoff", ["agent": "codex", "brief": "Finish it."])
        #expect(reply.isError)
        #expect(creates(beamd).isEmpty)
    }

    /// Not told it is a delegate, nor to close one of none.
    @Test(arguments: ["depth", "open"])
    func rulesThatAllowNoDelegatesSaySo(_ limit: String) async throws {
        let beamd = try beamd(rules: "---\n\(limit): 0\nconfirm: never\n---\n")
        let reply = await tools(beamd).call("ask", ["agent": "codex", "prompt": "Review the diff."])
        #expect(reply.isError)
        #expect(reply.text == "The user's rules let no agent ask another: do the work yourself.")
        #expect(creates(beamd).isEmpty)
    }

    @Test func anEmptyOrHugePromptIsRefused() async throws {
        let beamd = try beamd()
        let tools = tools(beamd)
        for prompt in ["", " \n ", String(repeating: "x", count: 65 * 1024)] {
            #expect(await tools.call("ask", ["agent": "codex", "prompt": .string(prompt)]).isError)
        }
        #expect(creates(beamd).isEmpty)
    }

    // MARK: Asking the user first

    @Test func theUserIsAskedFirstAndTheirAnswerDecides() async throws {
        let beamd = try beamd(rules: "---\nconfirm: always\n---\n")
        var answer = DelegateQuestion.Answer.declined
        beamd.onRequest = { [unowned beamd] request, connection in
            guard case .confirm(let question) = request else { return }
            beamd.send(.confirmed(pane: question.pane, answer: answer), to: connection)
        }
        let tools = tools(beamd)
        let declined = await tools.call("ask", ["agent": "codex", "prompt": "Review the diff."])
        #expect(declined.isError)
        let question = try #require(
            beamd.requests { request -> DelegateQuestion? in
                guard case .confirm(let question) = request else { return nil }
                return question
            }.first)
        #expect(question.agent == .codex)
        #expect(question.prompt == "Review the diff.")
        #expect(question.delegation == Delegation(caller: caller, kind: .ask, depth: 1))
        #expect(question.asker == .claude)
        #expect(question.folder == folder)
        #expect(!question.firstInWorkspace)

        answer = .unavailable
        let unavailable = await tools.call("ask", ["agent": "codex", "prompt": "Review the diff."])
        #expect(unavailable.isError)
        #expect(unavailable.text.contains("confirm: never"))
        #expect(creates(beamd).isEmpty)

        answer = .allowed
        #expect(!(await tools.call("ask", ["agent": "codex", "prompt": "Review the diff.", "wait": false])).isError)
        #expect(creates(beamd).count == 1)
    }

    // The user's answer never came in the call's time: the question goes,
    // so Beam puts its sheet away.
    @Test func aQuestionTheUserLeavesIsWithdrawn() async throws {
        let beamd = try beamd(rules: "---\nconfirm: first\n---\n")
        let reply = await tools(beamd, limits: DelegateTools.Limits(call: .seconds(2))).call(
            "ask", ["agent": "codex", "prompt": "Review the diff."])
        #expect(reply.isError)
        #expect(creates(beamd).isEmpty)
        await beamd.changes.wait(for: "the question withdrawn") { beamd.closed == 1 }
        // Beam reads no rules itself: the question says one answer will do
        // for the workspace.
        let first = beamd.requests { request -> Bool? in
            guard case .confirm(let question) = request else { return nil }
            return question.firstInWorkspace
        }
        #expect(first == [true])
    }

    // MARK: Waiting

    @Test func waitTellsWhereTheDelegateIsAtOnce() async throws {
        let cases: [(events: [AgentReport.Event], reply: String?, takenOver: Bool?, says: String, isError: Bool)] = [
            ([.working, .done(message: "Done.")], "Done.\n\nAll green.", nil, "All green.", false),
            ([.working, .waiting(message: "Needs your permission to use Bash")], nil, nil, "use Bash", false),
            ([.working, .idle], nil, nil, "stopped", false),
            ([.done(message: "Done.")], nil, true, "taken", false),
        ]
        for (events, reply, takenOver, says, isError) in cases {
            let beamd = try beamd()
            let pane = Pane.ID()
            beamd.sessions.append(delegate(pane, takenOver: takenOver))
            for (index, event) in events.enumerated() {
                beamd.report(event, from: pane, reply: index == events.count - 1 ? reply : nil)
            }
            let answer = await tools(beamd).call("wait", ["session": .string(pane.description)])
            #expect(answer.text.contains(says), "\(events)")
            #expect(answer.isError == isError, "\(events)")
        }
    }

    // Antigravity's title command says idle as it starts, before its first
    // turn: no turn has stopped.
    @Test func anIdleBeforeTheFirstTurnDoesNotEndTheWait() async throws {
        let beamd = try beamd()
        beamd.onListed = { [unowned beamd] pane in
            beamd.report(.idle, from: pane, agent: .antigravity)
            beamd.report(.started(session: "c83590a6"), from: pane, agent: .antigravity)
            beamd.report(.working, from: pane, agent: .antigravity)
            beamd.report(.done(message: "Ran it."), from: pane, agent: .antigravity, reply: "Ran it: exit code 0.")
        }
        let reply = await tools(beamd).call("ask", ["agent": "antigravity", "prompt": "Run the tests."])
        #expect(!reply.isError)
        #expect(reply.text.contains("Ran it: exit code 0."))
        #expect(
            creates(beamd).first?.initialInput
                == #"agy --add-dir "$BEAM_AGY_DIR" --settings "$BEAM_AGY_SETTINGS" -i "$BEAM_PROMPT""# + "\r")
    }

    // The caller works in the folder already, so its delegate does not ask
    // the user whether to trust it. The other agents have no such setting.
    @Test func anAntigravityDelegateIsStartedTrustingItsCallersFolder() async throws {
        let beamd = try beamd()
        for agent in ["antigravity", "codex"] {
            _ = await tools(beamd).call("ask", ["agent": .string(agent), "prompt": "Read the log.", "wait": false])
        }
        let settings = creates(beamd).map { create in
            create.environment.filter { $0.hasPrefix("BEAM_AGY_SETTINGS=") }
        }
        #expect(settings == [["BEAM_AGY_SETTINGS=" + AgentHooks.antigravitySettings(trusting: folder)], []])
    }

    @Test func aTurnInterruptedWhileWaitedOnStopped() async throws {
        let beamd = try beamd()
        let pane = Pane.ID()
        beamd.sessions.append(delegate(pane))
        beamd.report(.working, from: pane)
        beamd.onRequest = { [unowned beamd] request, _ in
            guard request == .list, beamd.count(.list) == 2 else { return }
            beamd.report(.idle, from: pane)
        }
        let reply = await tools(beamd).call("wait", ["session": .string(pane.description)])
        #expect(!reply.isError)
        #expect(reply.text.contains("stopped"))
    }

    @Test func waitFollowsADelegateUntilItNeedsTheUser() async throws {
        let beamd = try beamd()
        let pane = Pane.ID()
        beamd.sessions.append(delegate(pane))
        beamd.report(.working, from: pane)
        beamd.onRequest = { [unowned beamd] request, _ in
            guard request == .list, beamd.count(.list) == 2 else { return }
            beamd.report(.working, from: pane)
            beamd.report(.waiting(message: "Needs your permission to use Bash"), from: pane)
        }
        let reply = await tools(beamd).call("wait", ["session": .string(pane.description.lowercased())])
        #expect(!reply.isError)
        #expect(reply.text.contains("Needs your permission to use Bash"))
    }

    /// Told to have the user answer it and call wait again, a caller does
    /// so at once: the same words back would have it give up on the user.
    @Test func waitingAgainOnAPromptTheCallerKnowsOfLastsUntilItIsAnswered() async throws {
        let beamd = try beamd()
        let pane = Pane.ID()
        let session: [String: JSONValue] = ["session": .string(pane.description)]
        beamd.sessions.append(delegate(pane))
        beamd.report(.waiting(message: "Needs your permission to use Bash"), from: pane)
        let tools = tools(beamd)
        #expect(await tools.call("wait", session).text.contains("use Bash"))
        beamd.onRequest = { [unowned beamd] request, _ in
            guard request == .list, beamd.count(.list) == 4 else { return }
            // Claude Code tells of one prompt twice, through two hooks.
            beamd.report(.waiting(message: "Claude needs your permission"), from: pane)
            beamd.report(.working, from: pane)
            beamd.report(.done(message: "Done."), from: pane, reply: "All green.")
        }
        #expect(await tools.call("wait", session).text.contains("All green."))
    }

    @Test func aPromptLeftUnansweredIsToldAgainWhenTheCallRunsOut() async throws {
        let beamd = try beamd()
        let pane = Pane.ID()
        let session: [String: JSONValue] = ["session": .string(pane.description)]
        beamd.sessions.append(delegate(pane))
        beamd.report(.waiting(message: "Needs your permission to use Bash"), from: pane)
        let tools = tools(beamd, limits: DelegateTools.Limits(call: .seconds(2)))
        for _ in 1...2 { #expect(await tools.call("wait", session).text.contains("use Bash")) }
    }

    /// An agent new to a folder asks whether to trust it before it reports
    /// anything, and a Codex whose hooks are not trusted never reports.
    @Test func aDelegateThatNeverBeginsSaysSoWellBeforeTheCallRunsOut() async throws {
        let beamd = try beamd()
        let pane = Pane.ID()
        let session: [String: JSONValue] = ["session": .string(pane.description)]
        beamd.sessions.append(delegate(pane))
        beamd.report(.started(session: nil), from: pane)
        let tools = tools(beamd, limits: DelegateTools.Limits(begin: .milliseconds(100)))
        let started = ContinuousClock.now
        let reply = await tools.call("wait", session)
        #expect(!reply.isError)
        #expect(reply.text.contains("Read its screen"))
        #expect(ContinuousClock.now - started < .seconds(20))
        // Told once, the caller waits for the user to answer it.
        beamd.onRequest = { [unowned beamd] request, _ in
            guard request == .list, beamd.count(.list) == 4 else { return }
            Task {
                try? await Task.sleep(for: .milliseconds(300))
                beamd.report(.working, from: pane)
                beamd.report(.done(message: "Done."), from: pane, reply: "All green.")
            }
        }
        #expect(await tools.call("wait", session).text.contains("All green."))
    }

    @Test func aDelegateThatBeginsInTimeIsWaitedOnToTheEnd() async throws {
        let beamd = try beamd()
        beamd.onListed = { [unowned beamd] pane in
            beamd.report(.working, from: pane)
            Task {
                try? await Task.sleep(for: .seconds(2))
                beamd.report(.done(message: "Done."), from: pane, reply: "All green.")
            }
        }
        let reply = await tools(beamd, limits: DelegateTools.Limits(begin: .seconds(1))).call(
            "ask", ["agent": "codex", "prompt": "Run the tests."])
        #expect(reply.text.contains("All green."))
    }

    @Test func aDelegateThatEndsWhileWaitedOnSaysSo() async throws {
        let beamd = try beamd()
        let pane = Pane.ID()
        beamd.sessions.append(delegate(pane))
        beamd.report(.working, from: pane)
        beamd.onRequest = { [unowned beamd] request, _ in
            guard request == .list, beamd.count(.list) == 2 else { return }
            beamd.sessions.removeAll { $0.pane == pane }
            beamd.broadcast(.ended(pane: pane))
        }
        let reply = await tools(beamd).call("wait", ["session": .string(pane.description)])
        #expect(reply.text.contains("ended"))
    }

    @Test func aDelegateTheUserTakesOverWhileWaitedOnSaysSo() async throws {
        let beamd = try beamd()
        let pane = Pane.ID()
        beamd.sessions.append(delegate(pane))
        beamd.report(.working, from: pane)
        beamd.onRequest = { [unowned beamd] request, _ in
            guard request == .list, beamd.count(.list) == 2 else { return }
            beamd.broadcast(.changed(delegate(pane, takenOver: true)))
        }
        let reply = await tools(beamd).call("wait", ["session": .string(pane.description)])
        #expect(reply.text.contains("taken"))
    }

    // Antigravity cuts a call at 180 seconds, so a wait answers before that
    // and the agent calls again. The call's time covers connecting too,
    // which can take a few hundred milliseconds under the whole suite.
    @Test func waitAnswersStillWorkingBeforeTheClientGivesUp() async throws {
        let beamd = try beamd()
        let pane = Pane.ID()
        beamd.sessions.append(delegate(pane))
        beamd.report(.working, from: pane)
        let started = ContinuousClock.now
        let reply = await tools(beamd, limits: DelegateTools.Limits(call: .seconds(2))).call(
            "wait", ["session": .string(pane.description), "timeout": 120])
        #expect(!reply.isError, "\(reply.text)")
        #expect(reply.text.contains("working"))
        #expect(ContinuousClock.now - started >= .seconds(2))
    }

    // Esc in Claude cancels the call: it hangs up at once.
    @Test func aCancelledWaitHangsUp() async throws {
        let beamd = try beamd()
        let pane = Pane.ID()
        beamd.sessions.append(delegate(pane))
        beamd.report(.working, from: pane)
        let tools = tools(beamd)
        let call = Task { await tools.call("wait", ["session": .string(pane.description)]) }
        await beamd.changes.wait(for: "the wait under way") { beamd.count(.list) == 2 }
        call.cancel()
        _ = await call.value
        await beamd.changes.wait(for: "the connection closed") { beamd.closed == 1 }
    }

    // MARK: Only the caller's own

    @Test func noToolReachesASessionThatIsNotTheCallersDelegate() async throws {
        let beamd = try beamd()
        let users = Pane.ID()
        let anothers = Pane.ID()
        beamd.sessions += [
            ControlEvent.Session(pane: users, reports: [], folder: folder), delegate(anothers, of: Pane.ID()),
        ]
        beamd.report(.done(message: "Done."), from: anothers, reply: "Secret.")
        let tools = tools(beamd)
        for session in [users, anothers, Pane.ID()] {
            for name in ["wait", "read", "close", "ask"] {
                let reply = await tools.call(name, ["session": .string(session.description), "prompt": "More."])
                #expect(reply.isError, "\(name)")
                #expect(!reply.text.contains("Secret."))
            }
        }
        #expect(
            beamd.requests.allSatisfy { request in
                switch request {
                case .end, .paste, .screen: false
                default: true
                }
            })
        #expect(await tools.call("wait", ["session": "not an ID"]).isError)
    }

    // MARK: Follow ups

    @Test func aFollowUpIsPastedAndItsAnswerAwaited() async throws {
        let beamd = try beamd()
        let pane = Pane.ID()
        beamd.sessions.append(delegate(pane))
        beamd.report(.done(message: "Done."), from: pane, reply: "Done.")
        beamd.onRequest = { [unowned beamd] request, _ in
            guard case .paste = request else { return }
            beamd.report(.working, from: pane)
            beamd.report(.done(message: "They pass."), from: pane, reply: "They pass.\n\nAll 503.")
        }
        let reply = await tools(beamd).call("ask", ["session": .string(pane.description), "prompt": "And the tests?"])
        #expect(!reply.isError)
        #expect(reply.text.contains("All 503."))
        #expect(pastes(beamd) == ["And the tests?"])
    }

    @Test func aFollowUpGoesOnlyToADelegateAtItsPrompt() async throws {
        let cases: [(events: [AgentReport.Event], kind: Delegation.Kind, takenOver: Bool?)] = [
            ([.working], .ask, nil),
            ([.working, .waiting(message: "Needs your permission")], .ask, nil),
            ([.started(session: "a")], .ask, nil),
            ([.done(message: "Done.")], .ask, true),
            ([.done(message: "Done.")], .handoff, nil),
        ]
        for (events, kind, takenOver) in cases {
            let beamd = try beamd()
            let pane = Pane.ID()
            beamd.sessions.append(delegate(pane, kind: kind, takenOver: takenOver))
            for event in events { beamd.report(event, from: pane) }
            let reply = await tools(beamd).call("ask", ["session": .string(pane.description), "prompt": "More."])
            #expect(reply.isError, "\(events) \(kind)")
            #expect(pastes(beamd).isEmpty)
        }
    }

    // No report means the text may sit unsent in the delegate's composer.
    // Sent again it would go twice, so it is not: the agent is told.
    @Test func aFollowUpTheDelegateNeverTookIsAFailure() async throws {
        let beamd = try beamd()
        let pane = Pane.ID()
        beamd.sessions.append(delegate(pane))
        beamd.report(.working, from: pane)
        beamd.report(.idle, from: pane)
        let reply = await tools(beamd, limits: DelegateTools.Limits(paste: .milliseconds(300))).call(
            "ask", ["session": .string(pane.description), "prompt": "And the tests?"])
        #expect(reply.isError)
        #expect(reply.text.contains("composer"))
        #expect(pastes(beamd) == ["And the tests?"])
    }

    // MARK: Reading and closing

    @Test func readGivesTheDelegatesScreen() async throws {
        let beamd = try beamd()
        let pane = Pane.ID()
        beamd.sessions.append(delegate(pane))
        beamd.onRequest = { [unowned beamd] request, connection in
            guard case .screen(let asked, let rows) = request else { return }
            beamd.send(.screen(pane: asked, text: "Allow Bash(rm -rf build)?\n> 1. Yes  2. No \(rows)"), to: connection)
        }
        let tools = tools(beamd)
        let reply = await tools.call("read", ["session": .string(pane.description)])
        #expect(!reply.isError)
        #expect(reply.text.contains("Allow Bash(rm -rf build)?\n> 1. Yes  2. No 60"))
        #expect(
            await tools.call("read", ["session": .string(pane.description), "rows": 5000]).text.contains("No 1000"))
    }

    @Test func closeEndsTheDelegate() async throws {
        let beamd = try beamd()
        let pane = Pane.ID()
        beamd.sessions.append(delegate(pane))
        let reply = await tools(beamd).call("close", ["session": .string(pane.description)])
        #expect(!reply.isError)
        #expect(beamd.count(.end(pane: pane)) == 1)
    }

    // MARK: What there is

    @Test func agentsSaysWhoCanBeAskedWhatIsOpenAndTheRules() async throws {
        let rules = "---\nagents: codex, antigravity\nconfirm: never\n---\n\n# How agents work together in Beam\n"
        let beamd = try beamd(rules: rules)
        let pane = Pane.ID()
        beamd.sessions.append(delegate(pane))
        beamd.report(.waiting(message: "Needs your permission to use Bash"), from: pane)
        let reply = await tools(beamd, missing: [.antigravity]).call("agents", [:])
        #expect(!reply.isError)
        #expect(reply.text.contains("codex"))
        #expect(reply.text.contains(pane.description))
        #expect(reply.text.contains("Needs your permission to use Bash"))
        #expect(reply.text.contains("# How agents work together in Beam"))
    }
}
