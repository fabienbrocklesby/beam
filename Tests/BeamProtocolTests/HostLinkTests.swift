import BeamProtocol
import Testing

/// What `HostLink` makes of a host that says what beam-serve today never
/// does. The conversation with a real one is in `BeamServeTests`.
struct HostLinkTests {
    private let size = WindowSize(columns: 51, rows: 30, width: 1173, height: 1560)

    /// A link the host has let in, and the host, which has heard the link
    /// open its control stream.
    private func admitted() throws -> (link: HostLink, host: ScriptedHost) {
        let host = ScriptedHost()
        let link = HostLink(key: NoiseHandshake.PrivateKey(), host: host.key.publicKey, hello: ClientHello())
        let step = link.receive(try host.answer(try link.start()))
        try host.receive(step.bytes)
        #expect(host.events == [.opened(1, try DaemonFrame(.control, encoding: ControlRequest.list))])
        return (link, host)
    }

    /// A newer host may tell of what this device has not heard of.
    @Test func aControlEventItHasNotHeardOfIsSkipped() throws {
        let (link, host) = try admitted()
        let unknown = DaemonFrame(.control, payload: Array(#"{"someday":{}}"#.utf8))
        let sessions = try DaemonFrame(.control, encoding: ControlEvent.sessions([]))
        let step = link.receive(try host.send(unknown, on: 1) + host.send(sessions, on: 1))
        #expect(step.events == [.sessions([])])
        #expect(!step.isOver)
    }

    @Test func aViewSentWhatIsNoViewEventIsClosedAndTheLinkGoesOn() throws {
        let (link, host) = try admitted()
        try host.receive(link.view(PaneID(), size: size, scrollback: 100))
        let step = link.receive(try host.send(DaemonFrame(.input, payload: [0x61]), on: 2))
        #expect(step.events == [.viewClosed])
        #expect(!step.isOver)
        try host.receive(step.bytes)
        #expect(host.events.last == .closed(2))
        #expect(link.type([0x61]).isEmpty)
    }

    @Test func aReplyThatIsNoReplyEndsTheLinkUnsaid() throws {
        let host = ScriptedHost()
        let link = HostLink(key: NoiseHandshake.PrivateKey(), host: host.key.publicKey, hello: ClientHello())
        let step = link.receive(try host.answer(try link.start(), with: Array("nope".utf8)))
        #expect(step.events.isEmpty)
        #expect(step.bytes.isEmpty)
        #expect(step.isOver)
    }
}
