import BeamCore
import BeamProtocol
import BeamTerminal
import Darwin
import Dispatch
import os

/// One pane's shell: its pty, the processes on it, and the screen they have
/// drawn. It runs on whoever is attached, until its shell exits.
///
/// Its clients are the pane's own terminal, through beam-attach, and any
/// number of viewers. The pane's terminal is fed the session's bytes as they
/// are. A viewer is told the size and sent the output in frames. One client
/// owns the size (`SizeOwnership`), and a pane's terminal whose grid is not
/// the session's is held: sent nothing, and nothing it sends is taken.
final class Session {
    /// Output a client may fall behind by. A pane's terminal then holds the
    /// pty back, and with it whatever is printing. A viewer is let go
    /// instead, and comes back to a replay: it is never worth a stall.
    private static let backlogLimit = 1 << 20
    /// The most of its screen a session gives as text: well inside a frame.
    private static let screenLimit = 256 * 1024

    private typealias Client = ObjectIdentifier

    /// A client that draws the session at the session's size.
    private struct Viewer {
        let connection: DaemonConnection
        let request: ViewRequest
        /// The size, and whether it owns it, as it was last told.
        var told: ViewEvent?
        /// How far behind it may fall: the limit, past what was still to be
        /// sent of its replay, which can be longer than the limit itself.
        var allowance = Session.backlogLimit
    }

    let pane: Pane.ID
    private let pty: PseudoTerminal
    private let terminal: Terminal
    private let output: any DispatchSourceRead
    private let input: Writer
    private let exit: any DispatchSourceProcess
    /// Whether `output` is resumed.
    private var reading = true
    /// Set once nothing more is read from the pty: every slave descriptor has
    /// closed, or the shell has exited and its last output has been read.
    private var outputDone = false
    private var ended = false
    /// Who owns the size and who is live, by connection. A connection is
    /// kept, as `surface` or among `viewers`, for as long as it is known
    /// here, so its identity stands for nothing else.
    private var ownership: SizeOwnership<Client>
    /// The pane's own terminal, through beam-attach.
    private var surface: DaemonConnection?
    private var viewers: [Client: Viewer] = [:]
    /// Where its shell is: where it last said it was on this machine, else
    /// where it started.
    private(set) var folder: String
    /// The colours of Beam's theme, which its pane is drawn in.
    var paneColors: TerminalColors? {
        didSet { takeOwnersColors() }
    }
    /// Once, after the shell has exited and the pane's terminal has taken
    /// the last of its output.
    var onEnd: (() -> Void)?
    /// Each viewer still attached as the shell exits, once it has been sent
    /// the last of the output and told of the end. It is nothing of the
    /// session's after that: whoever takes it keeps it, and lets it go when
    /// it has taken what it was sent (`closeAfterSending`).
    var onViewerDismissed: ((DaemonConnection) -> Void)?
    /// Each time its size, who owns it, its title or its folder may have
    /// changed. A title or a folder changes while output is being taken, so
    /// nothing called from here may reach back into the session.
    var onChange: (() -> Void)?

    /// Starts a shell for `pane` with exactly `environment`, in `directory`
    /// (home when that has gone), with nobody attached.
    ///
    /// Every size a client gives, here and after, is bounded as it comes in
    /// (`WindowSize.bounded`): the terminal keeps every cell of it, and
    /// beamd going down for the size one client asked would take every
    /// session with it.
    init(pane: Pane.ID, size: WindowSize, environment: [String], directory: String) throws {
        let size = size.bounded
        self.pane = pane
        ownership = SizeOwnership(size: size)
        terminal = try Terminal(session: size)
        pty = try PseudoTerminal.spawn(environment: environment, directory: directory, size: size)
        folder = pty.directory
        // Closed once both are cancelled, which happens only as the session
        // goes, so the descriptor is never reused while input or a resize can
        // reach it.
        let master = WatchedDescriptor(pty.master)
        input = Writer(descriptor: master)
        output = master.makeReadSource()
        exit = DispatchSource.makeProcessSource(identifier: pty.process, eventMask: .exit, queue: .main)
        terminal.onAnswer = { [weak self] answer in
            // A live pane's terminal answers for itself, and a program that
            // hears two answers takes the second for typing.
            guard let self, !ownership.hasLiveSurface else { return }
            input.write(answer)
        }
        terminal.onTitleChange = { [weak self] in self?.onChange?() }
        terminal.onFolderReport = { [weak self] in self?.takeFolderReport() }
        output.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.readOutput() }
        }
        exit.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
        output.resume()
        exit.resume()
        Logger.daemon.info("session \(pane, privacy: .public) started, pid \(self.pty.process)")
    }

    isolated deinit {
        input.cancel()
        if !reading { output.resume() }
        output.cancel()
        exit.cancel()
    }

    /// The pty's size.
    var size: WindowSize { ownership.size }

    /// Which of its clients the size follows. Nil when none does.
    var sizeOwner: ControlEvent.Session.SizeOwner? {
        guard let owner = ownership.owner else { return nil }
        return surface.map(ObjectIdentifier.init) == owner ? .pane : .viewer
    }

    /// The title a program gave it. Nil until one does.
    var title: String? { terminal.title }

    /// Types `text` into the shell, whoever is attached: what a pane types
    /// as its shell starts, for a session made without one. The pty keeps
    /// it until the shell reads.
    func type(_ text: String) {
        input.write(Array(text.utf8))
    }

    /// Pastes `text` and presses Return, whoever is attached: a follow up
    /// from the agent that asked for the session.
    func paste(_ text: String) {
        input.write(BracketedPaste.bytes(of: text))
    }

    /// The last `rows` lines of the screen and the scrollback above it, as
    /// plain text, without the blank rows under the last line written. Cut
    /// from the top to `screenLimit` bytes, so the answer fits in a frame.
    func screen(rows: Int) -> String {
        let rows = max(0, min(rows, Int(WindowSize.largestRows)))
        let text = String(decoding: terminal.format(.text, scrollback: rows), as: UTF8.self)
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        while let last = lines.last, last.allSatisfy({ $0 == " " }) { lines.removeLast() }
        var kept: [Substring] = []
        var size = 0
        for line in lines.suffix(rows).reversed() {
            size += line.utf8.count + 1
            guard size <= Self.screenLimit else { break }
            kept.append(line)
        }
        return kept.reversed().joined(separator: "\n")
    }

    /// Attaches the pane's own terminal: given the screen, then the session's
    /// bytes as they are, for as long as its grid is the session's. A
    /// terminal already attached is let go: the newer one wins.
    func attach(_ connection: DaemonConnection, size: WindowSize) {
        guard !ended else { return connection.close() }
        surface?.close()
        surface = connection
        let client = ObjectIdentifier(connection)
        connection.onFrame = { [weak self] frame in self?.receive(frame, fromSurface: client) }
        connection.onClose = { [weak self] in self?.surfaceClosed(client) }
        connection.onDrain = { [weak self] in self?.resumeOutput() }
        apply(ownership.attach(client, as: .surface, size: size.bounded))
    }

    /// Attaches a viewer: told the size, given the screen, then sent the
    /// session's output and every change of size, in order.
    func attach(_ connection: DaemonConnection, viewing request: ViewRequest) {
        guard !ended else {
            connection.send(ViewEvent.ended.frame.bytes)
            return connection.closeAfterSending()
        }
        let client = ObjectIdentifier(connection)
        viewers[client] = Viewer(connection: connection, request: request)
        connection.onFrame = { [weak self] frame in self?.receive(frame, fromViewer: client) }
        connection.onClose = { [weak self] in self?.viewerClosed(client) }
        let kind: SizeOwnership<Client>.Kind = request.observes == true ? .observer : .viewer
        apply(ownership.attach(client, as: kind, size: request.size.bounded))
    }

    /// Gives the pane's own terminal the size back, which Beam asks for when
    /// a key is pressed in a pane that is held. Not once the shell has
    /// exited: a client may still be taking the last of the output, and
    /// nothing follows that.
    func claimForPane() {
        guard !ended, let surface else { return }
        apply(ownership.claim(ObjectIdentifier(surface)))
    }

    /// Hangs up the shell, as closing its terminal would: its process group
    /// and the terminal's foreground job get SIGHUP. The session ends the
    /// usual way once the shell exits, and closing the pty at the end hangs
    /// up whatever is left on it.
    func hangUp() {
        guard !ended else { return }
        let foreground = tcgetpgrp(pty.master)
        if foreground > 0, foreground != pty.process { killpg(foreground, SIGHUP) }
        // A shell just started leads no group until it has made its session,
        // and is then hung up by itself: a signal to no group goes nowhere.
        if killpg(pty.process, SIGHUP) != 0, errno == ESRCH { kill(pty.process, SIGHUP) }
        Logger.daemon.info("session \(self.pane, privacy: .public) hung up")
    }

    private func receive(_ frame: DaemonFrame, fromSurface client: Client) {
        guard let surface, ObjectIdentifier(surface) == client else { return }
        switch frame.kind {
        case .input:
            // A held terminal still writes, a focus report for one, and the
            // program would read it as typing.
            guard ownership.isLive(client) else { return }
            input.write(frame.payload)
        case .resize:
            guard let size = try? WindowSize(bytes: frame.payload) else { return surface.close() }
            apply(ownership.resize(client, to: size.bounded))
        case .attach, .control, .report, .view, .claim, .output, .resized, .ended:
            surface.close()
        }
    }

    private func receive(_ frame: DaemonFrame, fromViewer client: Client) {
        guard let viewer = viewers[client] else { return }
        switch frame.kind {
        case .input:
            guard viewer.request.observes != true else { return }
            input.write(frame.payload)
        case .resize:
            guard let size = try? WindowSize(bytes: frame.payload) else { return viewer.connection.close() }
            apply(ownership.resize(client, to: size.bounded))
        case .claim:
            apply(ownership.claim(client))
        case .attach, .control, .report, .view, .output, .resized, .ended:
            viewer.connection.close()
        }
    }

    private func surfaceClosed(_ client: Client) {
        guard let surface, ObjectIdentifier(surface) == client else { return }
        self.surface = nil
        apply(ownership.detach(client))
    }

    private func viewerClosed(_ client: Client) {
        guard viewers.removeValue(forKey: client) != nil else { return }
        apply(ownership.detach(client))
    }

    /// Does what the rules ask after a client came, went, resized or claimed.
    /// A client may go while it is told, which comes back through here.
    private func apply(_ effect: SizeOwnership<Client>.Effect) {
        if let size = effect.resize {
            pty.resize(size)
            terminal.resize(size)
        }
        if effect.announce { takeOwnersColors() }
        // Ahead of the screen, which is laid out for this size.
        for client in viewers.keys { tellSize(client) }
        for client in effect.replay { replay(to: client) }
        // A terminal that has just been held, or has gone, holds nothing back.
        if !isHeldBack { resumeOutput() }
        if effect.announce { onChange?() }
    }

    /// Tells a viewer the size and whether it is its own, unless it knows.
    private func tellSize(_ client: Client) {
        guard let viewer = viewers[client] else { return }
        let event = ViewEvent.resized(ownership.size, isOwner: ownership.owner == client)
        guard viewer.told != event else { return }
        viewers[client]?.told = event
        viewer.connection.send(event.frame.bytes)
    }

    private func replay(to client: Client) {
        if let surface, ObjectIdentifier(surface) == client {
            surface.send(terminal.replay())
        } else if let viewer = viewers[client] {
            for event in ViewEvent.output(splitting: terminal.replay(scrollback: viewer.request.scrollback)) {
                viewer.connection.send(event.frame.bytes)
            }
            viewers[client]?.allowance = viewer.connection.pendingCount + Self.backlogLimit
        }
    }

    /// A program that asks its terminal's colours is told those of the
    /// client the session is sized for: that is where it is being read.
    /// Those are Beam's unless a viewer owns the size and gave its own: the
    /// pane's size is shown in Beam, and so is a session nobody owns, next.
    private func takeOwnersColors() {
        guard let colors = ownership.owner.flatMap({ viewers[$0]?.request.colors }) ?? paneColors else { return }
        terminal.setColors(foreground: colors.foreground, background: colors.background)
    }

    /// Reads what the shell just wrote to say where it is.
    private func takeFolderReport() {
        let reported: String
        switch FolderReport(terminal.folderReport, host: Self.hostName()) {
        case .folder(let path): reported = path
        case .cleared: reported = pty.directory
        case .unusable: return
        }
        guard reported != folder else { return }
        folder = reported
        onChange?()
    }

    /// This machine's name, which a shell writes with its folder. Asked each
    /// time: it changes with the network.
    private static func hostName() -> String {
        var name = [UInt8](repeating: 0, count: Int(MAXHOSTNAMELEN) + 1)
        let status = name.withUnsafeMutableBytes { bytes in
            gethostname(bytes.baseAddress?.assumingMemoryBound(to: CChar.self), bytes.count - 1)
        }
        guard status == 0 else { return "" }
        return String(decoding: name.prefix { $0 != 0 }, as: UTF8.self)
    }

    /// Whether the pane's terminal is being sent output and has too much
    /// of it still to take.
    private var isHeldBack: Bool {
        guard let surface, ownership.isLive(ObjectIdentifier(surface)) else { return false }
        return surface.pendingCount > Self.backlogLimit
    }

    private func readOutput() {
        var buffer = [UInt8](repeating: 0, count: 65536)
        let count = read(pty.master, &buffer, buffer.count)
        if count < 0, errno == EAGAIN || errno == EINTR { return }
        // Nothing holds the pty open any more; the exit source ends the
        // session once the shell is reaped.
        guard count > 0 else { return stopOutput() }
        take(Array(buffer[..<count]))
        if isHeldBack, reading {
            reading = false
            output.suspend()
        }
    }

    /// What the shell printed goes to the session's terminal, then to every
    /// client that is live.
    private func take(_ bytes: [UInt8]) {
        bytes.withUnsafeBytes { terminal.write($0) }
        if let surface, ownership.isLive(ObjectIdentifier(surface)) { surface.send(bytes) }
        guard !viewers.isEmpty else { return }
        let frame = ViewEvent.output(bytes).frame.bytes
        for viewer in viewers.values {
            if viewer.connection.pendingCount > viewer.allowance {
                Logger.daemon.info("session \(self.pane, privacy: .public) let go of a viewer that fell behind")
                viewer.connection.close()
            } else {
                viewer.connection.send(frame)
            }
        }
    }

    private func resumeOutput() {
        guard !reading, !outputDone else { return }
        reading = true
        output.resume()
    }

    private func stopOutput() {
        outputDone = true
        guard reading else { return }
        reading = false
        output.suspend()
    }

    /// The shell has exited: what it printed last still reaches the
    /// terminal and every live client, a viewer is told, and then each
    /// client is let go, which closes a pane. The end waits for the pane's
    /// terminal alone. A viewer is never worth a stall, and one that has
    /// stopped reading would hold the session listed for as long as it
    /// stayed connected.
    private func end() {
        guard !ended else { return }
        ended = true
        while !outputDone {
            var buffer = [UInt8](repeating: 0, count: 65536)
            let count = read(pty.master, &buffer, buffer.count)
            guard count > 0 else { break }
            take(Array(buffer[..<count]))
        }
        stopOutput()
        var status: Int32 = 0
        waitpid(pty.process, &status, 0)
        Logger.daemon.info("session \(self.pane, privacy: .public) ended, status \(status)")
        let dismissed = viewers.values.map(\.connection)
        viewers = [:]
        for viewer in dismissed {
            viewer.send(ViewEvent.ended.frame.bytes)
            viewer.onFrame = nil
            viewer.onClose = nil
            onViewerDismissed?(viewer)
        }
        // The pane's terminal is held until it closes: nothing else keeps
        // it, and it must live until it has taken the last of the output.
        guard let surface else {
            onEnd?()
            return
        }
        surface.onClose = { [weak self] in self?.onEnd?() }
        surface.closeAfterSending()
    }
}
