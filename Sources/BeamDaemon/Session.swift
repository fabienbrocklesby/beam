import BeamCore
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

    private typealias Client = ObjectIdentifier

    /// A client that draws the session at the session's size.
    private struct Viewer {
        let connection: Connection
        let request: ViewRequest
        /// The size, and whether it owns it, as it was last told.
        var told: ViewEvent?
        /// How far behind it may fall: the limit, past what was still to be
        /// sent of its replay, which can be longer than the limit itself.
        var allowance = Session.backlogLimit
    }

    let pane: Pane.ID
    private let pty: PseudoTerminal
    private let terminal: VirtualTerminal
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
    private var surface: Connection?
    private var viewers: [Client: Viewer] = [:]
    /// Once, after the shell has exited and every client has taken the last
    /// of its output.
    var onEnd: (() -> Void)?
    /// Each time the size, or who owns it, changes.
    var onChange: (() -> Void)?

    init(_ request: AttachRequest) throws {
        pane = request.pane
        ownership = SizeOwnership(size: request.size)
        terminal = try VirtualTerminal(size: request.size)
        pty = try PseudoTerminal.spawn(
            environment: request.environment, directory: request.workingDirectory, size: request.size)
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
        output.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.readOutput() }
        }
        exit.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
        output.resume()
        exit.resume()
        Logger.daemon.info("session \(request.pane, privacy: .public) started, pid \(self.pty.process)")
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

    /// Attaches the pane's own terminal: given the screen, then the session's
    /// bytes as they are, for as long as its grid is the session's. A
    /// terminal already attached is let go: the newer one wins.
    func attach(_ connection: Connection, size: WindowSize) {
        guard !ended else { return connection.close() }
        surface?.close()
        surface = connection
        let client = ObjectIdentifier(connection)
        connection.onFrame = { [weak self] frame in self?.receive(frame, fromSurface: client) }
        connection.onClose = { [weak self] in self?.surfaceClosed(client) }
        connection.onDrain = { [weak self] in self?.resumeOutput() }
        apply(ownership.attach(client, as: .surface, size: size))
    }

    /// Attaches a viewer: told the size, given the screen, then sent the
    /// session's output and every change of size, in order.
    func attach(_ connection: Connection, viewing request: ViewRequest) {
        guard !ended else {
            connection.send(ViewEvent.ended.frame.bytes)
            return connection.closeAfterSending()
        }
        let client = ObjectIdentifier(connection)
        viewers[client] = Viewer(connection: connection, request: request)
        connection.onFrame = { [weak self] frame in self?.receive(frame, fromViewer: client) }
        connection.onClose = { [weak self] in self?.viewerClosed(client) }
        apply(ownership.attach(client, as: request.observes == true ? .observer : .viewer, size: request.size))
    }

    /// Gives the pane's own terminal the size back, which Beam asks for when
    /// a key is pressed in a pane that is held.
    func claimForPane() {
        guard let surface else { return }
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
        killpg(pty.process, SIGHUP)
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
            apply(ownership.resize(client, to: size))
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
            apply(ownership.resize(client, to: size))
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
    private func takeOwnersColors() {
        guard let owner = ownership.owner, let colors = viewers[owner]?.request.colors else { return }
        terminal.setColors(foreground: colors.foreground, background: colors.background)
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
    /// client is let go, which closes a pane.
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
        for viewer in viewers.values { viewer.connection.send(ViewEvent.ended.frame.bytes) }
        // Whoever is still here after that. Each is held until it closes:
        // nothing else keeps it, and it must live until it has taken the
        // last of the output.
        let clients = [surface].compactMap { $0 } + viewers.values.map(\.connection)
        var open = clients.count
        guard open > 0 else {
            onEnd?()
            return
        }
        for client in clients {
            client.onClose = { [weak self] in
                open -= 1
                if open == 0 { self?.onEnd?() }
            }
            client.closeAfterSending()
        }
    }
}
