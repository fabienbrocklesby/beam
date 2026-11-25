/// The streams open on one channel, as one end keeps them: which exist, the
/// bytes of each put back together into the local protocol's frames, and the
/// rules that keep the two ends agreeing about both.
///
/// A client opens every stream, and opens it with its first frame: a
/// `control` or a `view`, as a local connection opens, which says what the
/// stream is. A host hears of a stream when that frame has arrived whole.
/// Either end closes one.
///
/// The rules:
/// - A stream's number is used once on a channel, and numbers only go up.
///   Closes cross, so messages arrive for streams that are gone. They are
///   dropped, and because no number comes round again they can never land in
///   a newer stream.
/// - An end holds at most `maximumStreams` at once, each with at most one
///   frame arriving, so what the other end can make it hold is bounded.
/// - A stream whose bytes are not frames is closed, as a local connection is
///   hung up on. The channel and its other streams go on.
/// - Whatever this end will not have, it answers with a `close`, so the
///   other end is never left holding a stream this one has dropped.
///
/// There is no credit scheme: a channel has its connection's own back
/// pressure, and a session's viewer that falls behind is closed and replays.
public struct StreamTable: Sendable {
    public enum Event: Equatable, Sendable {
        /// The client opened a stream, and this is its first frame: a
        /// `control` or a `view`. Only a host hears this.
        case opened(UInt32, DaemonFrame)
        /// A frame arrived whole on a stream.
        case frame(UInt32, DaemonFrame)
        /// A stream is over: the other end closed it, or sent what cannot
        /// be read on it. Said only of a stream this end's owner knows.
        case closed(UInt32)
    }

    /// What a message came to: what to tell this end's owner, and what to
    /// send back, which must be sent.
    public struct Received: Equatable, Sendable {
        public var events: [Event]
        public var replies: [StreamFrame]

        public init(events: [Event] = [], replies: [StreamFrame] = []) {
            self.events = events
            self.replies = replies
        }
    }

    private struct Stream {
        var reader = DaemonFrameReader()
        /// False for a stream a host has accepted and not yet been sent the
        /// first frame of: its owner has not heard of it.
        var isKnown: Bool
    }

    /// The most streams an end holds at once. A device shows a session or
    /// two and keeps one control stream.
    public static let maximumStreams = 16

    private let opens: Bool
    private var streams: [UInt32: Stream] = [:]
    /// The highest number opened: by this end if it is a client, by the
    /// client if it is a host.
    private var last: UInt32 = 0

    private init(opens: Bool) {
        self.opens = opens
    }

    /// The end that connected, and opens streams.
    public static func client() -> StreamTable {
        StreamTable(opens: true)
    }

    /// The end that was connected to, and accepts them.
    public static func host() -> StreamTable {
        StreamTable(opens: false)
    }

    public var count: Int { streams.count }

    public func isOpen(_ stream: UInt32) -> Bool {
        streams[stream] != nil
    }

    /// Opens a stream with `first` as its first frame, and gives its number
    /// and what to send. Nil for a host, for a frame that opens no
    /// connection a stream can be, and when this end has all the streams it
    /// may or has used every number.
    public mutating func open(with first: DaemonFrame) -> (stream: UInt32, frames: [StreamFrame])? {
        guard opens, Self.opensAStream(first), streams.count < Self.maximumStreams, last < .max else { return nil }
        last += 1
        streams[last] = Stream(isKnown: true)
        return (last, [StreamFrame(.open, stream: last)] + StreamFrame.data(splitting: first.bytes, on: last))
    }

    /// Closes `stream`, and gives the message that tells the other end.
    /// Nil when it is not open: there is nothing to tell.
    public mutating func close(_ stream: UInt32) -> StreamFrame? {
        streams.removeValue(forKey: stream) == nil ? nil : StreamFrame(.close, stream: stream)
    }

    /// What `frame`, opened from the other end's message, comes to.
    public mutating func receive(_ frame: StreamFrame) -> Received {
        var received = Received()
        switch frame.kind {
        case .open:
            if !opens, frame.stream > last, streams.count < Self.maximumStreams {
                last = frame.stream
                streams[frame.stream] = Stream(isKnown: false)
            } else {
                // Spent all the same, or a refusal could be asked again.
                if !opens {
                    last = max(last, frame.stream)
                }
                end(frame.stream, into: &received)
                received.replies.append(StreamFrame(.close, stream: frame.stream))
            }
        case .data:
            streams[frame.stream]?.reader.append(frame.payload)
            read(frame.stream, into: &received)
        case .close:
            end(frame.stream, into: &received)
        default:
            break
        }
        return received
    }

    /// The frames that have arrived whole on `stream`, if it is open.
    private mutating func read(_ stream: UInt32, into received: inout Received) {
        do {
            while let frame = try streams[stream]?.reader.next() ?? nil {
                if streams[stream]?.isKnown == true {
                    received.events.append(.frame(stream, frame))
                } else if Self.opensAStream(frame) {
                    streams[stream]?.isKnown = true
                    received.events.append(.opened(stream, frame))
                } else {
                    throw DaemonFrameReader.Failure.unknownKind(frame.kind.rawValue)
                }
            }
        } catch {
            end(stream, into: &received)
            received.replies.append(StreamFrame(.close, stream: stream))
        }
    }

    private mutating func end(_ stream: UInt32, into received: inout Received) {
        if streams.removeValue(forKey: stream)?.isKnown == true {
            received.events.append(.closed(stream))
        }
    }

    /// Whether `frame` opens one of the local connection kinds a stream can
    /// be. `attach` and `report` open local connections too, and stay
    /// local: a pane's own terminal and an agent's hook are on the host.
    private static func opensAStream(_ frame: DaemonFrame) -> Bool {
        frame.kind == .control || frame.kind == .view
    }
}
