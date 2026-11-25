import BeamProtocol
import Foundation
import Testing

/// The streams on one channel, as each end keeps them: what a client opens
/// and a host accepts, what each makes of the frames that arrive, and what
/// it does about the ones it should not have been sent.
struct StreamTableTests {
    private let size = WindowSize(columns: 51, rows: 30, width: 408, height: 510)
    private let input = DaemonFrame(.input, payload: Array("ls\r".utf8))

    private func control() throws -> DaemonFrame {
        try DaemonFrame(.control, encoding: ControlRequest.list)
    }

    private func view() throws -> DaemonFrame {
        try DaemonFrame(.view, encoding: ViewRequest(pane: PaneID(), size: size))
    }

    private func data(_ frames: DaemonFrame..., on stream: UInt32) -> [StreamFrame] {
        StreamFrame.data(splitting: frames.flatMap(\.bytes), on: stream)
    }

    // The macros hand a call inside them its receiver immutable, so what
    // changes a table is called outside one.
    private func open(
        _ first: DaemonFrame, on client: inout StreamTable
    ) throws -> (stream: UInt32, frames: [StreamFrame]) {
        let opening = client.open(with: first)
        return try #require(opening)
    }

    private func close(_ stream: UInt32, on table: inout StreamTable) throws -> StreamFrame {
        let frame = table.close(stream)
        return try #require(frame)
    }

    /// All that `frames`, in order, come to at `table`.
    private func deliver(_ frames: [StreamFrame], to table: inout StreamTable) -> StreamTable.Received {
        var all = StreamTable.Received()
        for frame in frames {
            let received = table.receive(frame)
            all.events += received.events
            all.replies += received.replies
        }
        return all
    }

    /// A client and a host with `count` streams open between them, each a
    /// view, numbered from 1.
    private func ends(streams count: Int) throws -> (client: StreamTable, host: StreamTable) {
        var client = StreamTable.client()
        var host = StreamTable.host()
        for _ in 0..<count {
            _ = deliver(try open(try view(), on: &client).frames, to: &host)
        }
        return (client, host)
    }

    // MARK: Opening

    @Test func aClientOpensAStreamWithItsFirstFrame() throws {
        var client = StreamTable.client()
        let first = try open(try control(), on: &client)
        #expect(first.stream == 1)
        #expect(try first.frames == [StreamFrame(.open, stream: 1)] + data(control(), on: 1))
        #expect(client.isOpen(1))
        let second = try open(try view(), on: &client)
        #expect(second.stream == 2)
        #expect(client.count == 2)
    }

    // A stream is a local connection, and a local connection's first frame
    // says what it is for. So a host hears of a stream when that frame is
    // whole, and hears then what kind of stream it is.
    @Test func aHostHearsOfAStreamWhenItsFirstFrameArrives() throws {
        var client = StreamTable.client()
        var host = StreamTable.host()
        let request = try view()
        let opening = try open(request, on: &client)

        #expect(host.receive(opening.frames[0]) == StreamTable.Received())
        #expect(host.isOpen(1))
        #expect(deliver(Array(opening.frames.dropFirst()), to: &host).events == [.opened(1, request)])
        #expect(deliver(data(input, on: 1), to: &host) == StreamTable.Received(events: [.frame(1, input)]))
    }

    @Test func aStreamBeginsAsAControlOrAViewConnectionAndNoOther() throws {
        let others: [DaemonFrame.Kind] = [.attach, .input, .resize, .report, .claim, .output, .resized, .ended]
        for kind in others {
            var client = StreamTable.client()
            #expect(client.open(with: DaemonFrame(kind, payload: [1, 2, 3])) == nil, "\(kind)")
            #expect(client.count == 0)

            // A client that sent one all the same is told the stream is
            // closed, and the host's owner never hears of it.
            var host = StreamTable.host()
            let frames = [StreamFrame(.open, stream: 1)] + data(DaemonFrame(kind, payload: [1, 2, 3]), on: 1)
            let closed = StreamTable.Received(replies: [StreamFrame(.close, stream: 1)])
            #expect(deliver(frames, to: &host) == closed, "\(kind)")
            #expect(!host.isOpen(1))
        }
    }

    @Test func onlyAClientOpensStreams() throws {
        var host = StreamTable.host()
        #expect(host.open(with: try control()) == nil)

        var (client, _) = try ends(streams: 1)
        let refused = client.receive(StreamFrame(.open, stream: 7))
        #expect(refused == StreamTable.Received(replies: [StreamFrame(.close, stream: 7)]))
        #expect(!client.isOpen(7))
        // What a host does to a number the client has open ends that
        // stream at both ends, since the host is told it is closed.
        let taken = client.receive(StreamFrame(.open, stream: 1))
        #expect(taken == StreamTable.Received(events: [.closed(1)], replies: [StreamFrame(.close, stream: 1)]))
        #expect(client.count == 0)
        // And the client's own numbers go on from where they were.
        #expect(try open(try view(), on: &client).stream == 2)
    }

    // MARK: Frames

    @Test func framesSurviveBeingSplitAcrossMessagesAnywhere() throws {
        let frames = [input, DaemonFrame(.resize, payload: size.bytes), DaemonFrame(.claim), input]
        let bytes = frames.flatMap(\.bytes)
        for cut in 0...bytes.count {
            var (_, host) = try ends(streams: 1)
            let messages = [
                StreamFrame(.data, stream: 1, payload: Array(bytes[..<cut])),
                StreamFrame(.data, stream: 1, payload: Array(bytes[cut...])),
            ]
            #expect(deliver(messages, to: &host).events == frames.map { .frame(1, $0) }, "cut at \(cut)")
        }
    }

    @Test func aFrameOfAMegabyteArrivesWholeAfterManyMessages() throws {
        var (client, _) = try ends(streams: 1)
        let printed = (0..<DaemonFrame.maximumPayload).map { UInt8(truncatingIfNeeded: $0) }
        let output = DaemonFrame(.output, payload: printed)
        let messages = data(output, on: 1)
        #expect(messages.count == 17)
        #expect(deliver(Array(messages.dropLast()), to: &client) == StreamTable.Received())
        #expect(client.receive(messages[16]).events == [.frame(1, output)])
    }

    // A long frame on one stream does not hold up another: their messages
    // go in turn, and each stream's bytes stay its own.
    @Test func theMessagesOfTwoStreamsCanGoInTurn() throws {
        var (client, _) = try ends(streams: 2)
        let long = DaemonFrame(.output, payload: [UInt8](repeating: 7, count: 200_000))
        let short = DaemonFrame(.output, payload: Array("done\r\n".utf8))
        let ended = DaemonFrame(.ended)
        var messages = data(long, on: 1)
        messages.insert(contentsOf: data(short, on: 2), at: 1)
        messages.insert(contentsOf: data(ended, on: 2), at: 3)
        #expect(deliver(messages, to: &client).events == [.frame(2, short), .frame(2, ended), .frame(1, long)])
    }

    @Test func aMessageWithNothingInItChangesNothing() throws {
        var (_, host) = try ends(streams: 1)
        #expect(host.receive(StreamFrame(.data, stream: 1)) == StreamTable.Received())
        #expect(deliver(data(input, on: 1), to: &host).events == [.frame(1, input)])
    }

    // MARK: Closing

    @Test func eitherEndClosesAStream() throws {
        var (client, host) = try ends(streams: 2)
        let fromClient = try close(1, on: &client)
        #expect(fromClient == StreamFrame(.close, stream: 1))
        #expect(!client.isOpen(1))
        #expect(host.receive(fromClient) == StreamTable.Received(events: [.closed(1)]))
        #expect(!host.isOpen(1))

        let fromHost = try close(2, on: &host)
        #expect(client.receive(fromHost) == StreamTable.Received(events: [.closed(2)]))
        #expect(client.count == 0)
        #expect(host.count == 0)
    }

    @Test func aStreamIsClosedOnce() throws {
        var (client, host) = try ends(streams: 1)
        #expect(client.close(1) != nil)
        #expect(client.close(1) == nil)
        #expect(client.close(9) == nil)
        #expect(host.close(9) == nil)
    }

    // Closes cross: a host ends a stream while the client is still typing
    // into it. What was already on its way is nobody's fault.
    @Test func whatArrivesForAStreamThatIsNotOpenIsDropped() throws {
        var (client, host) = try ends(streams: 2)
        let closed = try close(1, on: &host)
        let late = data(input, on: 1) + [try close(1, on: &client)]
        #expect(deliver(late, to: &host) == StreamTable.Received())
        #expect(client.receive(closed) == StreamTable.Received())
        // A stream that never was is no different.
        #expect(deliver(data(input, on: 40) + [StreamFrame(.close, stream: 40)], to: &host) == StreamTable.Received())
        #expect(deliver(data(input, on: 2), to: &host).events == [.frame(2, input)])
    }

    @Test func aStreamClosedBeforeItsFirstFrameIsNeverHeardOf() throws {
        var host = StreamTable.host()
        let frames = [StreamFrame(.open, stream: 1), StreamFrame(.close, stream: 1)]
        #expect(deliver(frames, to: &host) == StreamTable.Received())
        #expect(host.count == 0)
        // Closed by the host's owner, who can only have been guessing.
        _ = host.receive(StreamFrame(.open, stream: 2))
        #expect(host.close(2) == StreamFrame(.close, stream: 2))
    }

    // MARK: What a host does not take

    // A late message for a closed stream must never land in a new one, so
    // a number is good once on a channel and a host holds its client to it.
    @Test func aStreamsNumberIsNeverUsedAgain() throws {
        var (client, host) = try ends(streams: 2)
        _ = host.receive(try close(2, on: &client))
        let again = [StreamFrame(.open, stream: 2)] + data(try view(), on: 2)
        #expect(deliver(again, to: &host) == StreamTable.Received(replies: [StreamFrame(.close, stream: 2)]))
        #expect(!host.isOpen(2))

        // Numbers only go up, whatever was skipped on the way.
        #expect(host.receive(StreamFrame(.open, stream: 9)) == StreamTable.Received())
        let lower = host.receive(StreamFrame(.open, stream: 5))
        #expect(lower == StreamTable.Received(replies: [StreamFrame(.close, stream: 5)]))

        // Opening one that is open ends it: the client is told it is
        // closed, so it is.
        let taken = host.receive(StreamFrame(.open, stream: 1))
        #expect(taken == StreamTable.Received(events: [.closed(1)], replies: [StreamFrame(.close, stream: 1)]))
        #expect(!host.isOpen(1))
        #expect(host.isOpen(9))
    }

    // A refused number is spent too, or the refusal could be argued with.
    @Test func aHostTakesOnlySoManyStreamsAtOnce() throws {
        var (client, host) = try ends(streams: StreamTable.maximumStreams)
        #expect(host.count == 16)
        let over = host.receive(StreamFrame(.open, stream: 17))
        #expect(over == StreamTable.Received(replies: [StreamFrame(.close, stream: 17)]))
        #expect(host.count == 16)
        #expect(deliver(data(input, on: 16), to: &host).events == [.frame(16, input)])

        _ = host.receive(try close(3, on: &client))
        let again = host.receive(StreamFrame(.open, stream: 17))
        #expect(again == StreamTable.Received(replies: [StreamFrame(.close, stream: 17)]))
        #expect(host.receive(StreamFrame(.open, stream: 18)) == StreamTable.Received())
        #expect(host.count == 16)
    }

    @Test func aClientOpensOnlySoManyStreamsAtOnce() throws {
        var (client, _) = try ends(streams: StreamTable.maximumStreams)
        #expect(client.open(with: try view()) == nil)
        #expect(client.count == 16)
        _ = try close(4, on: &client)
        #expect(try open(try view(), on: &client).stream == 17)
    }

    // The local rule, a stream at a time: an end hangs up on what it
    // cannot read. The other streams are not what was wrong.
    @Test func aStreamThatCarriesWhatAreNotFramesIsClosed() throws {
        let tooLong = [UInt8(2)] + withUnsafeBytes(of: UInt32(DaemonFrame.maximumPayload + 1).littleEndian, Array.init)
        for garbage in [[99, 0, 0, 0, 0], tooLong] {
            var (client, host) = try ends(streams: 2)
            let bad = host.receive(StreamFrame(.data, stream: 1, payload: garbage))
            #expect(bad == StreamTable.Received(events: [.closed(1)], replies: [StreamFrame(.close, stream: 1)]))
            #expect(!host.isOpen(1))
            #expect(deliver(data(input, on: 2), to: &host).events == [.frame(2, input)])

            // A client is as strict with its host.
            let same = client.receive(StreamFrame(.data, stream: 2, payload: garbage))
            #expect(same == StreamTable.Received(events: [.closed(2)], replies: [StreamFrame(.close, stream: 2)]))
            #expect(client.isOpen(1))
        }
    }

    // Frames that arrived whole before the bad one were sent in good
    // faith and are passed on. Nothing after it is.
    @Test func whatCameBeforeTheBadFrameIsStillPassedOn() throws {
        var (_, host) = try ends(streams: 1)
        let payload = input.bytes + [99, 0, 0, 0, 0] + input.bytes
        let received = host.receive(StreamFrame(.data, stream: 1, payload: payload))
        #expect(received.events == [.frame(1, input), .closed(1)])
        #expect(received.replies == [StreamFrame(.close, stream: 1)])
    }

    // A newer end may send a kind of message this one has not heard of.
    @Test func aKindOfMessageThisEndDoesNotKnowIsSkipped() throws {
        var (client, host) = try ends(streams: 1)
        let unknown = StreamFrame(StreamFrame.Kind(rawValue: 99), stream: 1, payload: [1, 2, 3])
        #expect(host.receive(unknown) == StreamTable.Received())
        #expect(client.receive(unknown) == StreamTable.Received())
        #expect(deliver(data(input, on: 1), to: &host).events == [.frame(1, input)])
    }

    // What `open` and `close` carry is for a later version to decide.
    @Test func whatAnOpenOrACloseCarriesIsSkipped() throws {
        var host = StreamTable.host()
        let request = try view()
        let frames = [StreamFrame(.open, stream: 1, payload: [1, 2, 3])] + data(request, on: 1)
        #expect(deliver(frames, to: &host).events == [.opened(1, request)])
        #expect(host.receive(StreamFrame(.close, stream: 1, payload: [4, 5])).events == [.closed(1)])
    }
}
