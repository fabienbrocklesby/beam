import AppKit
import BeamCore
import BeamProtocol

// Agents asking each other for help: the switch, the rules, the question to
// the user before one starts another, and the panes of those that started.
extension MainWindowController {
    /// Agents > Let Agents Ask Each Other. A pane keeps what it started
    /// with, so this reaches the panes opened from now on.
    @objc func toggleAgentsAskEachOther(_ sender: Any?) {
        update { $0.agentsAskEachOther.toggle() }
        guard store.agentsAskEachOther, daemon != nil, !runsDelegates, let window else { return }
        let alert = NSAlert()
        alert.messageText = "Agents can ask each other once Beam's sessions restart."
        alert.informativeText =
            "The sessions running now were started by an older Beam. When you are ready to end them, choose Beam > Quit and End Sessions, then open Beam again."
        alert.beginSheetModal(for: window)
    }

    /// Agents > Edit Agent Rules…: opens the rules in the user's editor,
    /// written with Beam's defaults first when there are none.
    @objc func editAgentRules(_ sender: Any?) {
        let file = AgentRulesFile.standard
        Self.fileQueue.async { [weak self] in
            let created = Result { try file.createIfMissing() }
            DispatchQueue.main.async {
                switch created {
                case .success:
                    self?.openOutsideBeam(file.url)
                case .failure(let error):
                    let alert = NSAlert(error: error)
                    alert.messageText = "Beam could not create its agent rules file."
                    alert.runModal()
                }
            }
        }
    }

    // MARK: Their panes

    /// Shows each delegate among `sessions` that has no pane yet beside its
    /// caller, those it asked in turn after it.
    func showDelegates(among sessions: [ControlEvent.Session]) {
        let depth = { (session: ControlEvent.Session) in session.delegation?.depth ?? 0 }
        for session in sessions.sorted(by: { depth($0) < depth($1) }) { showDelegate(session) }
    }

    /// Shows the delegate in `session` beside its caller, once, and says
    /// whether it could: not when its caller has no pane. Only a handoff
    /// takes the keyboard, and only from the workspace it is in.
    @discardableResult
    func showDelegate(_ session: ControlEvent.Session) -> Bool {
        guard let delegation = session.delegation else { return true }
        delegates.record(session)
        restore.add(session.pane)
        let siblings = delegates.panes(askedBy: delegation.caller)
        let bounds = paneBounds
        var next = store
        guard next.openDelegate(session, siblings: siblings, bounds: bounds) else { return false }
        let isSelected = next.workspaceID(containing: session.pane) == next.selection
        update(movesKeyboardFocus: delegation.kind == .handoff && isSelected) { $0 = next }
        return true
    }

    /// Whether a finished turn in `pane` is another agent's to read, which
    /// it is while the one that asked still has a pane.
    func answersAnotherAgent(_ pane: Pane.ID) -> Bool {
        guard delegates.answersItsCaller(pane), let caller = delegates[pane]?.caller else { return false }
        return store.workspaceID(containing: caller) != nil
    }

    // MARK: Asking the user

    /// Asks the user `question`, after any already waiting, or answers it at
    /// once when they have allowed its workspace.
    func ask(_ question: DelegateQuestion) {
        if questions.add(question, from: store.workspaceID(containing: question.delegation.caller)) {
            daemon?.send(.decide(pane: question.pane, allowed: true))
        }
        showQuestion()
    }

    /// The agent that asked about the delegate for `pane` stopped waiting.
    func withdrawQuestion(about pane: Pane.ID) {
        questions.withdraw(pane)
        showQuestion()
    }

    /// beamd has gone, and with it every agent that was waiting.
    func withdrawQuestions() {
        questions.withdrawAll()
        showQuestion()
    }

    /// Brings the sheet in line with `questions`.
    private func showQuestion() {
        withdrawNotifications()
        let question = questions.shown
        guard question?.pane != questionSheet?.pane else { return }
        if let sheet = questionSheet {
            questionSheet = nil
            window?.endSheet(sheet.alert.window)
        }
        guard let question, let window else { return }
        let alert = makeAlert(for: question)
        questionSheet = (question.pane, alert)
        alert.beginSheetModal(for: window) { [weak self] response in
            // Any other response is Beam's own, ending a withdrawn
            // question's sheet.
            guard response == .alertFirstButtonReturn || response == .alertSecondButtonReturn else { return }
            self?.answer(question.pane, allowed: response == .alertFirstButtonReturn)
        }
        if !NSApp.isActive,
            let workspace = store.workspaceID(containing: question.delegation.caller).flatMap(store.workspace)
        {
            notifier.post(question, of: workspace)
        }
    }

    private func answer(_ pane: Pane.ID, allowed: Bool) {
        questionSheet = nil
        for pane in questions.answer(pane, allowed: allowed) {
            daemon?.send(.decide(pane: pane, allowed: allowed))
        }
        showQuestion()
    }

    private func makeAlert(for question: DelegateQuestion) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = question.title
        let folder = (question.folder as NSString).abbreviatingWithTildeInPath
        var details = "\(question.agent.name) will run in \(folder) with this prompt."
        if question.firstInWorkspace, store.workspaceID(containing: question.delegation.caller) != nil {
            details += " Allowing it allows the ones after it in this workspace, until Beam quits."
        }
        alert.informativeText = details
        let prompt = NSTextField(wrappingLabelWithString: question.excerpt)
        prompt.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        prompt.maximumNumberOfLines = 14
        prompt.cell?.truncatesLastVisibleLine = true
        prompt.preferredMaxLayoutWidth = 332
        let size = NSSize(width: 332, height: prompt.fittingSize.height)
        // An alert sets its accessory 4 points left of its own text.
        prompt.frame = NSRect(origin: NSPoint(x: 4, y: 0), size: size)
        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: size.height))
        accessory.addSubview(prompt)
        alert.accessoryView = accessory
        // It comes up unasked, perhaps mid word: Return, on its way to a
        // terminal, must not allow it. Escape says no.
        alert.addButton(withTitle: "Allow").keyEquivalent = ""
        alert.addButton(withTitle: "Don't Allow").keyEquivalent = "\u{1B}"
        // Quitting leaves the agent without an answer, and beamd tells it so.
        alert.window.preventsApplicationTerminationWhenModal = false
        return alert
    }
}
