import BeamProtocol
import Foundation

/// One connection from a device, as beam-serve holds its end: the bytes that
/// arrive on it and the bytes to send back, with no socket in it.
///
/// It keeps `DeviceAccess`'s order. The hello is read and judged, and
/// answered either way: a device that is refused is told why, and that is the
/// end of the link. One that is admitted is not yet known to be there, since
/// its hello may be a copy of an old one, so it is confirmed by the first
/// message on its channel. Only then is anything it asked for done, and only
/// from then do its streams exist.
///
/// A hello that cannot be read, and anything after it that does not open or
/// is no stream frame, ends the link unanswered.
final class DeviceLink {
    /// What a read came to.
    struct Step {
        /// To send, in order, and before hanging up when the link is over.
        var bytes: [UInt8] = []
        /// The device as it is now kept, on the read that showed it is there.
        var confirmed: PairedDevice?
        /// What the device's streams did.
        var events: [StreamTable.Event] = []
        /// True once nothing more is read or sent: hang up.
        var isOver = false
    }

    private enum Phase {
        /// Waiting for the hello.
        case hello
        /// Answered, and waiting for the first message on the channel.
        case admitted(DeviceAccess.Admission)
        case confirmed
        case over
    }

    private var phase = Phase.hello
    private var reader = NoiseMessageReader()
    private var handshake: NoiseHandshake?
    private var channel: NoiseHandshake.Channel?
    private var table = StreamTable.host()
    /// The device's key, once it is confirmed.
    private(set) var device: NoiseHandshake.PublicKey?

    /// A link for a connection that has just arrived, answered with `key`,
    /// the host's own.
    init(key: NoiseHandshake.PrivateKey) {
        handshake = .responder(key: key, prologue: NoiseHandshake.prologue)
    }

    var isOver: Bool {
        if case .over = phase { true } else { false }
    }

    /// Takes what the device sent, judged by `access` as things stand at
    /// `now`. Every whole message is taken before it returns, so the reader
    /// never holds more than the one still arriving.
    func receive(_ bytes: some Sequence<UInt8>, access: inout DeviceAccess, now: Date) -> Step {
        var step = Step()
        reader.append(bytes)
        while !isOver, let message = reader.next() {
            take(message, into: &step, access: &access, now: now)
        }
        step.isOver = isOver
        return step
    }

    /// `frame` on `stream`, as it goes on the wire. Nothing when the stream
    /// is not open.
    func send(_ frame: DaemonFrame, on stream: UInt32) -> [UInt8] {
        guard table.isOpen(stream) else { return [] }
        return sealed(StreamFrame.data(splitting: frame.bytes, on: stream))
    }

    /// Closes `stream`, and gives what tells the device. Nothing when it is
    /// not open.
    func close(_ stream: UInt32) -> [UInt8] {
        guard let closing = table.close(stream) else { return [] }
        return sealed([closing])
    }

    /// Ends the link: nothing more is read or sent.
    func end() {
        phase = .over
        handshake = nil
        channel = nil
    }

    private func take(_ message: [UInt8], into step: inout Step, access: inout DeviceAccess, now: Date) {
        switch phase {
        case .hello:
            answer(message, into: &step, access: access, now: now)
        case .admitted(let admission):
            guard let plain = try? channel?.receiving.open(message),
                let device = try? access.confirm(admission, now: now)
            else { return end() }
            phase = .confirmed
            self.device = device.key
            step.confirmed = device
            hear(plain, into: &step)
        case .confirmed:
            guard let plain = try? channel?.receiving.open(message) else { return end() }
            hear(plain, into: &step)
        case .over:
            break
        }
    }

    /// Reads the hello and answers it: the reply that lets its device onto
    /// a channel, or the one that says why not.
    private func answer(_ message: [UInt8], into step: inout Step, access: DeviceAccess, now: Date) {
        guard let payload = try? handshake?.read(message), let hello = ClientHello(payload: payload),
            let key = handshake?.peer
        else { return end() }
        do {
            let admission = try access.admit(hello, from: key, now: now)
            guard let reply = written(HostReply()) else { return end() }
            channel = try? handshake?.channel()
            guard channel != nil else { return end() }
            step.bytes += reply
            handshake = nil
            phase = .admitted(admission)
        } catch {
            step.bytes += written(HostReply(refusing: error)) ?? []
            end()
        }
    }

    /// The handshake's second message carrying `reply`, as it goes on the
    /// wire.
    private func written(_ reply: HostReply) -> [UInt8]? {
        guard let payload = try? reply.payload(), let message = try? handshake?.write(payload) else { return nil }
        return try? NoiseMessageReader.framed(message)
    }

    /// Takes one message off the channel: a stream frame, or the link ends.
    private func hear(_ plain: [UInt8], into step: inout Step) {
        guard let frame = try? StreamFrame(plain) else { return end() }
        let received = table.receive(frame)
        step.events += received.events
        step.bytes += sealed(received.replies)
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
