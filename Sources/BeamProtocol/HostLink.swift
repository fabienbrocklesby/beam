/// One connection to a host, as a device holds its end: the bytes that arrive
/// on it and the bytes to send back, with no socket in it.
///
/// It says its hello, and once the host lets it in it opens a control stream
/// with `list`, which is the first message on the channel and so what shows
/// the host it is there. From the first answer it watches, and lists once
/// more so nothing that changed in between is missed; from then on it keeps
/// the host's sessions as they start, change and end. It shows one session
/// at a time, in a view stream of its own, which takes what is typed and the
/// device's size, and can take the session's size over.
///
/// A host that refuses it is told nothing more. A reply that does not read,
/// anything after it that does not open or is no stream frame, and a control
/// stream the host closes end the link.
public final class HostLink {
    /// What the host said.
    public enum Event: Equatable, Sendable {
        /// The host will not have this device, and why. The link is over.
        case refused(HostReply.Refusal)
        /// The host's sessions as they are now: on its first answer and
        /// whenever one starts, changes or ends.
        case sessions([ControlEvent.Session])
        /// What the session on show sent its view.
        case view(ViewEvent)
        /// The view's stream is over: after `ended`, or when the host cut it
        /// off. A view of another session never says this.
        case viewClosed
    }

    /// What a read came to.
    public struct Step: Sendable {
        /// To send, in order.
        public var bytes: [UInt8] = []
        public var events: [Event] = []
        /// True once nothing more is read or sent: hang up.
        public var isOver = false
    }

    private enum Phase {
        /// The hello is to be said, or has been and the reply is awaited.
        case hello
        case channel
        case over
    }

    private var phase = Phase.hello
    private let hello: ClientHello
    private var handshake: NoiseHandshake?
    private var channel: NoiseHandshake.Channel?
    private var reader = NoiseMessageReader()
    private var table = StreamTable.client()
    private var control: UInt32?
    /// The stream of the session on show.
    private var view: UInt32?
    /// What the host takes beyond the first three requests, once it has
    /// answered.
    private var supports: Set<ControlRequest.Feature>?
    /// Nil until the host's first answer.
    public private(set) var sessions: [ControlEvent.Session]?

    /// A link of the device whose key is `key` to the host whose key is
    /// `host`, which will say `hello`.
    public init(key: NoiseHandshake.PrivateKey, host: NoiseHandshake.PublicKey, hello: ClientHello) {
        self.hello = hello
        handshake = .initiator(key: key, peer: host, prologue: NoiseHandshake.prologue)
    }

    public var isOver: Bool {
        if case .over = phase { true } else { false }
    }

    /// The hello, as it goes on the wire: the first thing sent.
    public func start() throws -> [UInt8] {
        guard let message = try handshake?.write(try hello.payload()) else { return [] }
        return try NoiseMessageReader.framed(message)
    }

    /// Takes what the host sent. Every whole message is taken before it
    /// returns.
    public func receive(_ bytes: some Sequence<UInt8>) -> Step {
        var step = Step()
        reader.append(bytes)
        while !isOver, let message = reader.next() {
            switch phase {
            case .hello: answered(message, into: &step)
            case .channel: hear(message, into: &step)
            case .over: break
            }
        }
        step.isOver = isOver
        return step
    }

    /// Shows `pane`'s session at `size`, with at most `scrollback` rows of
    /// what scrolled off above its screen, and gives what to send. The
    /// session on show before it is closed. `colors` are what a program
    /// that asks is told while the device owns the size.
    public func view(
        _ pane: PaneID, size: WindowSize, colors: TerminalColors? = nil, scrollback: Int?
    ) -> [UInt8] {
        var bytes = closeView()
        let request = ViewRequest(pane: pane, size: size, colors: colors, scrollback: scrollback)
        guard case .channel = phase, let first = try? DaemonFrame(.view, encoding: request),
            let opened = table.open(with: first)
        else { return bytes }
        view = opened.stream
        bytes += sealed(opened.frames)
        return bytes
    }

    /// Stops showing the session on show, and gives what to send.
    public func closeView() -> [UInt8] {
        guard let stream = view else { return [] }
        view = nil
        return table.close(stream).map { sealed([$0]) } ?? []
    }

    /// What is typed into the session on show, as it goes on the wire.
    public func type(_ input: [UInt8]) -> [UInt8] {
        stride(from: 0, to: input.count, by: DaemonFrame.maximumPayload).flatMap { start in
            let end = min(start + DaemonFrame.maximumPayload, input.count)
            return onView(DaemonFrame(.input, payload: Array(input[start..<end])))
        }
    }

    /// The device's own size for the session on show, which the session
    /// takes while the device owns it.
    public func resize(to size: WindowSize) -> [UInt8] {
        onView(DaemonFrame(.resize, payload: size.bytes))
    }

    /// Takes the session on show over: its size becomes the device's own,
    /// until whoever had it claims it back.
    public func claim() -> [UInt8] {
        onView(DaemonFrame(.claim))
    }

    /// Ends the link: nothing more is read or sent.
    public func end() {
        phase = .over
        handshake = nil
        channel = nil
    }

    private func onView(_ frame: DaemonFrame) -> [UInt8] {
        guard let view else { return [] }
        return sealed(StreamFrame.data(splitting: frame.bytes, on: view))
    }

    /// Reads the host's reply: a channel to list on, or a refusal.
    private func answered(_ message: [UInt8], into step: inout Step) {
        guard let payload = try? handshake?.read(message), let reply = HostReply(payload: payload) else {
            return end()
        }
        if let refusal = reply.refusal {
            step.events.append(.refused(refusal))
            return end()
        }
        channel = try? handshake?.channel()
        handshake = nil
        guard channel != nil, let list = try? DaemonFrame(.control, encoding: ControlRequest.list),
            let opened = table.open(with: list)
        else { return end() }
        phase = .channel
        control = opened.stream
        step.bytes += sealed(opened.frames)
    }

    /// Takes one message off the channel: a stream frame, or the link ends.
    private func hear(_ message: [UInt8], into step: inout Step) {
        guard let plain = try? channel?.receiving.open(message), let frame = try? StreamFrame(plain) else {
            return end()
        }
        let received = table.receive(frame)
        step.bytes += sealed(received.replies)
        for event in received.events {
            switch event {
            case .frame(let stream, let frame) where stream == control:
                heard(frame, into: &step)
            case .frame(let stream, let frame) where stream == view:
                guard let event = try? ViewEvent(frame) else {
                    step.bytes += closeView()
                    step.events.append(.viewClosed)
                    continue
                }
                step.events.append(.view(event))
            case .closed(let stream) where stream == control:
                return end()
            case .closed(let stream) where stream == view:
                view = nil
                step.events.append(.viewClosed)
            case .opened, .frame, .closed:
                break
            }
        }
    }

    /// Takes one control event.
    private func heard(_ frame: DaemonFrame, into step: inout Step) {
        // A newer host may say what this device has not heard of.
        guard let event = try? frame.decode(ControlEvent.self) else { return }
        var sessions = self.sessions ?? []
        switch event {
        case .sessions(let all, let supports):
            sessions = all
            if self.supports == nil {
                self.supports = supports
                // Watching from here would miss what changes before the
                // watch arrives, so the list is asked for again behind it.
                if ControlRequest.watch.isSupported(by: supports) {
                    step.bytes += onControl([.watch, .list])
                }
            }
        case .started(let session), .changed(let session):
            if let index = sessions.firstIndex(where: { $0.pane == session.pane }) {
                sessions[index] = session
            } else {
                sessions.append(session)
            }
        case .ended(let pane):
            sessions.removeAll { $0.pane == pane }
        case .report, .host, .agents, .folders, .listing, .screen, .confirm, .confirmed:
            return
        }
        self.sessions = sessions
        step.events.append(.sessions(sessions))
    }

    private func onControl(_ requests: [ControlRequest]) -> [UInt8] {
        guard let control else { return [] }
        return requests.flatMap { request in
            guard let frame = try? DaemonFrame(.control, encoding: request) else { return [UInt8]() }
            return sealed(StreamFrame.data(splitting: frame.bytes, on: control))
        }
    }

    /// `frames` sealed, each one message, as they go on the wire. Nothing
    /// once the link is over, and a channel that can seal no more is over.
    private func sealed(_ frames: [StreamFrame]) -> [UInt8] {
        var bytes: [UInt8] = []
        for frame in frames {
            guard let message = try? channel?.sending.seal(frame.bytes),
                let framed = try? NoiseMessageReader.framed(message)
            else {
                end()
                return []
            }
            bytes += framed
        }
        return bytes
    }
}
