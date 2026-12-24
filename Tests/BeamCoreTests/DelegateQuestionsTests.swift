import BeamCore
import BeamProtocol
import Testing

struct DelegateQuestionsTests {
    let workspace = Workspace.ID()
    let other = Workspace.ID()

    private func question(
        first: Bool = false, asker: Agent? = .claude, kind: Delegation.Kind = .ask, prompt: String = "Review the diff"
    ) -> DelegateQuestion {
        DelegateQuestion(
            pane: Pane.ID(), agent: .codex, delegation: Delegation(caller: Pane.ID(), kind: kind, depth: 1),
            asker: asker, folder: "/Users/me/Code", prompt: prompt, firstInWorkspace: first)
    }

    // MARK: Order

    @Test func questionsAreShownOneAtATimeInTheOrderTheyCame() {
        var questions = DelegateQuestions()
        #expect(questions.shown == nil)
        let one = question()
        let two = question()
        #expect(questions.add(one, from: workspace) == false)
        #expect(questions.add(two, from: other) == false)
        #expect(questions.shown == one)
        #expect(questions.answer(one.pane, allowed: false) == [one.pane])
        #expect(questions.shown == two)
        #expect(questions.answer(two.pane, allowed: true) == [two.pane])
        #expect(questions.shown == nil)
    }

    @Test func aWithdrawnQuestionGoesWhereverItStands() {
        var questions = DelegateQuestions()
        let one = question()
        let two = question()
        let three = question()
        for question in [one, two, three] { _ = questions.add(question, from: workspace) }
        questions.withdraw(two.pane)
        #expect(questions.shown == one)
        questions.withdraw(one.pane)
        #expect(questions.shown == three)
        // An answer that crossed the withdrawal goes to nobody.
        #expect(questions.answer(one.pane, allowed: true) == [])
        #expect(questions.shown == three)
        questions.withdrawAll()
        #expect(questions.shown == nil)
    }

    // MARK: First in a workspace

    @Test func allowingTheFirstInAWorkspaceAllowsTheRestOfIt() {
        var questions = DelegateQuestions()
        let first = question(first: true)
        let waiting = question(first: true)
        let elsewhere = question(first: true)
        #expect(questions.add(first, from: workspace) == false)
        #expect(questions.add(waiting, from: workspace) == false)
        #expect(questions.add(elsewhere, from: other) == false)
        // The one already waiting in the workspace is answered with it.
        #expect(questions.answer(first.pane, allowed: true) == [first.pane, waiting.pane])
        #expect(questions.shown == elsewhere)
        #expect(questions.add(question(first: true), from: workspace) == true)
        #expect(questions.add(question(first: true), from: other) == false)
        #expect(questions.shown == elsewhere)
    }

    @Test func sayingNoFreesNothing() {
        var questions = DelegateQuestions()
        let first = question(first: true)
        let waiting = question(first: true)
        _ = questions.add(first, from: workspace)
        _ = questions.add(waiting, from: workspace)
        #expect(questions.answer(first.pane, allowed: false) == [first.pane])
        #expect(questions.shown == waiting)
        #expect(questions.add(question(first: true), from: workspace) == false)
    }

    // The rules are read afresh for each question, so `always` may follow
    // `first`, and its questions are asked whatever was allowed before.
    @Test func aQuestionThatIsAlwaysAskedNeitherFreesNorIsFreed() {
        var questions = DelegateQuestions()
        let always = question()
        let first = question(first: true)
        _ = questions.add(always, from: workspace)
        _ = questions.add(first, from: workspace)
        #expect(questions.answer(always.pane, allowed: true) == [always.pane])
        #expect(questions.shown == first)
        #expect(questions.answer(first.pane, allowed: true) == [first.pane])
        #expect(questions.add(question(), from: workspace) == false)
    }

    // A caller that is itself a delegate may run in no pane of Beam's, so in
    // no workspace it knows: that is no workspace to free, nor a freed one.
    @Test func aCallerInNoWorkspaceIsAlwaysAskedFor() {
        var questions = DelegateQuestions()
        let first = question(first: true)
        let waiting = question(first: true)
        #expect(questions.add(first, from: nil) == false)
        #expect(questions.add(waiting, from: nil) == false)
        #expect(questions.answer(first.pane, allowed: true) == [first.pane])
        #expect(questions.shown == waiting)
        #expect(questions.add(question(first: true), from: nil) == false)
    }

    // MARK: What the user reads

    @Test func theTitleSaysWhoWantsWhatOfWhom() {
        #expect(question().title == "Let Claude ask Codex?")
        #expect(question(kind: .handoff).title == "Let Claude hand the work to Codex?")
        #expect(question(asker: nil).title == "Let an agent ask Codex?")
    }

    @Test func theExcerptIsThePromptsStartAndSaysWhenItIsCut() {
        #expect(question(prompt: "\n  Review the diff.\n\nBe brief.\n").excerpt == "Review the diff.\n\nBe brief.")
        let limit = String(repeating: "é", count: 500)
        #expect(question(prompt: limit).excerpt == limit)
        #expect(question(prompt: limit + "x").excerpt == limit + "…")
    }

    // The user decides by what they read, so nothing in it may hide or turn
    // the rest.
    @Test func theExcerptLeavesOutWhatWouldChangeHowItReads() {
        #expect(question(prompt: "Delete\u{202E} nothing\u{1B}[2K\r").excerpt == "Delete nothing[2K")
    }
}
