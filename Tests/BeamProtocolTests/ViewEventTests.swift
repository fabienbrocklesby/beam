import BeamProtocol
import Testing

/// What beamd sends a viewer, a frame each.
struct ViewEventTests {
    private let size = WindowSize(columns: 51, rows: 30, width: 408, height: 510)

    @Test func eventsTravelAsFrames() throws {
        let events = [
            ViewEvent.output(Array("ls\r\n".utf8)),
            .output([]),
            .resized(size, isOwner: true),
            .resized(size, isOwner: false),
            .ended,
        ]
        for event in events {
            #expect(try ViewEvent(event.frame) == event)
        }
    }

    @Test func outputIsTheSessionsBytesAsTheyAre() {
        let bytes: [UInt8] = [0x1b, 0x5b, 0x48, 0x00, 0xff]
        #expect(ViewEvent.output(bytes).frame == DaemonFrame(.output, payload: bytes))
    }

    @Test func aResizeIsTheSizeThenWhetherTheViewerOwnsIt() {
        #expect(ViewEvent.resized(size, isOwner: true).frame == DaemonFrame(.resized, payload: size.bytes + [1]))
        #expect(ViewEvent.resized(size, isOwner: false).frame == DaemonFrame(.resized, payload: size.bytes + [0]))
    }

    @Test func theEndCarriesNothing() {
        #expect(ViewEvent.ended.frame == DaemonFrame(.ended))
    }

    // A viewer may be older than the beamd it reaches, and hangs up on a
    // frame it cannot read. So what a later beamd adds goes after what is
    // read today, where it is skipped.
    @Test func whatALaterBeamdAddsIsSkipped() throws {
        #expect(
            try ViewEvent(DaemonFrame(.resized, payload: size.bytes + [1, 7, 7])) == .resized(size, isOwner: true))
        #expect(try ViewEvent(DaemonFrame(.ended, payload: [0, 1])) == .ended)
    }

    @Test func aResizeCutShortIsRefused() {
        #expect(throws: ViewEvent.Failure.malformed) { try ViewEvent(DaemonFrame(.resized, payload: size.bytes)) }
        #expect(throws: ViewEvent.Failure.malformed) { try ViewEvent(DaemonFrame(.resized)) }
    }

    @Test func aFrameBeamdNeverSendsAViewerIsRefused() {
        for kind in [DaemonFrame.Kind.attach, .input, .resize, .control, .report, .view, .claim] {
            #expect(throws: ViewEvent.Failure.malformed) { try ViewEvent(DaemonFrame(kind, payload: size.bytes + [1])) }
        }
    }

    // A replay can be longer than a frame may be.
    @Test func outputLongerThanAFrameGoesOutAsSeveral() {
        let bytes = (0..<(DaemonFrame.maximumPayload * 2 + 10)).map { UInt8(truncatingIfNeeded: $0 &* 31) }
        let events = ViewEvent.output(splitting: bytes)
        #expect(events.count == 3)
        var joined: [UInt8] = []
        for event in events {
            guard case .output(let part) = event else {
                Issue.record("not output: \(event)")
                continue
            }
            #expect(part.count <= DaemonFrame.maximumPayload)
            joined += part
        }
        #expect(joined == bytes)
    }

    @Test func outputThatFitsIsOneFrameAndNoneIsNoFrame() {
        #expect(ViewEvent.output(splitting: [1, 2, 3]) == [.output([1, 2, 3])])
        #expect(ViewEvent.output(splitting: []).isEmpty)
    }
}
