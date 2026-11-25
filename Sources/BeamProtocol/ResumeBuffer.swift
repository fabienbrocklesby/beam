/// The last of what a view was sent, kept by a host for a client that has
/// gone away, and the count of every byte the view was ever sent.
///
/// A phone's connection ends whenever the phone locks. For a while after,
/// the host keeps the view going and keeps what the client would have been
/// sent. A client that comes back says how many bytes of the view it holds
/// (`ViewRequest.offset`). If the buffer reaches back that far the client is
/// sent the frames after it, and the view goes on as if nothing happened.
/// If it does not, the host starts a new view of the session, whose replay
/// begins by clearing the screen and so is right for a terminal in any
/// state.
///
/// A new view counts on from the offset its client named (`startingAt`).
/// So the count is one count for as long as the client holds a screen,
/// through any number of views, and an offset can only mean one thing. The
/// client is never told which it got, and need not know. The number is the
/// client's to choose, so the count goes round past the last one there is
/// and no offset can stop a view being counted.
///
/// Whole frames are kept, each counted with its header, and a client is sent
/// on only from where a frame begins: it counts the frames it was sent
/// whole, so any other offset is a miscount, and half a frame would be read
/// as garbage.
///
/// A host learns late that a client has gone: a phone that locks leaves a
/// connection that goes on taking bytes for a while. So a view's buffer is
/// given every frame from the view's first, not from when its client was
/// found missing, or what went into the dead connection is lost to it. And
/// a device has one view of a pane at a time, whichever connection asks for
/// it: two would count on from the same number, and an offset would mean a
/// place in each.
///
/// How long a view is kept is its holder's to decide. This holds no clock.
public struct ResumeBuffer: Sendable {
    /// What a session prints in the moments a phone is away, many times
    /// over. A client gone for longer is better served by a new replay.
    public static let defaultCapacity = 256 << 10

    /// The most bytes kept.
    public let capacity: Int
    /// The count of every byte the view was sent: the offset of a client
    /// that holds it all.
    public private(set) var end: UInt64

    private var frames: [DaemonFrame] = []
    /// Where the oldest frame still kept is in `frames`. Those before it
    /// are dropped in bulk, so a run of small frames does not move the rest
    /// once for each.
    private var first = 0
    private var kept = 0

    public init(capacity: Int = defaultCapacity, startingAt offset: UInt64 = 0) {
        self.capacity = capacity
        end = offset
    }

    /// The oldest offset a client can still be sent on from.
    public var start: UInt64 { end &- UInt64(kept) }

    /// Counts `frame`, which the view is being sent, and keeps it, letting
    /// go of the oldest to make room. One too large to keep is counted and
    /// not kept, and takes everything before it with it.
    public mutating func append(_ frame: DaemonFrame) {
        frames.append(frame)
        kept += frame.byteCount
        end &+= UInt64(frame.byteCount)
        while kept > capacity, first < frames.count {
            kept -= frames[first].byteCount
            // Its bytes go now. Its place goes with the others, in bulk.
            frames[first].payload = []
            first += 1
        }
        if first > 0, first * 2 >= frames.count {
            frames.removeFirst(first)
            first = 0
        }
    }

    /// What a client that holds every byte before `offset` is still owed,
    /// which is nothing when it holds them all. Nil when that cannot be
    /// sent: `offset` is from before what is kept, past what was ever sent,
    /// or not where a frame begins. Then the client gets a new view.
    public func frames(after offset: UInt64) -> [DaemonFrame]? {
        var position = start
        for index in first..<frames.count {
            if position == offset {
                return Array(frames[index...])
            }
            position &+= UInt64(frames[index].byteCount)
        }
        return position == offset ? [] : nil
    }
}
