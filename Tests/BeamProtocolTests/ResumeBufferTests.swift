import BeamProtocol
import Testing

/// What a host keeps of a view for a client that has gone away, and what a
/// client that comes back and says how much it holds is still owed.
struct ResumeBufferTests {
    /// An `output` frame that is `size` bytes on its stream, header and
    /// all.
    private func output(_ size: Int, of byte: UInt8 = 7) -> DaemonFrame {
        DaemonFrame(.output, payload: [UInt8](repeating: byte, count: size - DaemonFrame.headerSize))
    }

    @Test func aViewCountsEveryByteItWasSent() {
        var buffer = ResumeBuffer()
        #expect(buffer.end == 0)
        buffer.append(output(100))
        #expect(buffer.end == 100)
        buffer.append(DaemonFrame(.ended))
        #expect(buffer.end == 105)
        #expect(buffer.start == 0)
    }

    @Test func aClientIsOwedWhatCameAfterWhatItHolds() {
        var buffer = ResumeBuffer()
        let resized = DaemonFrame(.resized, payload: [1, 2, 3])
        let frames = [output(100, of: 1), resized, output(50, of: 2), DaemonFrame(.ended)]
        for frame in frames { buffer.append(frame) }
        #expect(buffer.frames(after: 0) == frames)
        #expect(buffer.frames(after: 100) == Array(frames[1...]))
        #expect(buffer.frames(after: 108) == Array(frames[2...]))
        #expect(buffer.frames(after: 158) == [DaemonFrame(.ended)])
    }

    // Nothing to send, which is not the same as nothing to be done: the
    // view goes on from here.
    @Test func aClientThatHoldsEverythingIsOwedNothing() {
        var buffer = ResumeBuffer()
        #expect(buffer.frames(after: 0) == [])
        buffer.append(output(100))
        #expect(buffer.frames(after: 100) == [])
    }

    @Test func whatWasSentBeforeTheBufferFilledIsGone() {
        var buffer = ResumeBuffer(capacity: 300)
        let frames = (1...4).map { output(100, of: UInt8($0)) }
        for frame in frames.prefix(3) { buffer.append(frame) }
        #expect(buffer.start == 0)
        #expect(buffer.frames(after: 0) == Array(frames.prefix(3)))

        buffer.append(frames[3])
        #expect(buffer.start == 100)
        #expect(buffer.end == 400)
        #expect(buffer.frames(after: 0) == nil)
        #expect(buffer.frames(after: 100) == Array(frames[1...]))
        #expect(buffer.frames(after: 400) == [])
    }

    // A client counts the frames it was sent whole, so what it holds ends
    // where a frame ends. An offset that does not is a client that has
    // miscounted, and sending it half a frame would be read as garbage.
    @Test func anOffsetInsideAFrameIsNotSentOnFrom() {
        var buffer = ResumeBuffer()
        buffer.append(output(100))
        buffer.append(output(100))
        for offset in [1, 5, 50, 99, 101, 199] as [UInt64] {
            #expect(buffer.frames(after: offset) == nil, "\(offset)")
        }
    }

    @Test func aClientThatClaimsMoreThanWasSentIsNotBelieved() {
        var buffer = ResumeBuffer()
        buffer.append(output(100))
        #expect(buffer.frames(after: 101) == nil)
        #expect(buffer.frames(after: .max) == nil)
    }

    // A replay can be a megabyte in one frame. The buffer is for coming
    // back after a moment away, and a client that missed that much is
    // better served by a new replay than by an old one.
    @Test func aFrameLargerThanTheBufferIsNotKept() {
        var buffer = ResumeBuffer(capacity: 300)
        buffer.append(output(100))
        buffer.append(output(301))
        #expect(buffer.end == 401)
        #expect(buffer.start == 401)
        #expect(buffer.frames(after: 100) == nil)
        #expect(buffer.frames(after: 401) == [])
        buffer.append(output(300, of: 9))
        #expect(buffer.frames(after: 401) == [output(300, of: 9)])
    }

    @Test func theBufferNeverKeepsMoreThanItsCapacity() {
        var buffer = ResumeBuffer(capacity: 1000)
        var sent: [DaemonFrame] = []
        for index in 0..<2000 {
            let frame = output(5 + (index * 37) % 211, of: UInt8(truncatingIfNeeded: index))
            buffer.append(frame)
            sent.append(frame)
            #expect(buffer.end - buffer.start <= 1000)
            // Everything it still answers for is exactly what was sent.
            let kept = buffer.frames(after: buffer.start) ?? []
            #expect(kept == Array(sent.suffix(kept.count)))
            #expect(UInt64(kept.reduce(0) { $0 + $1.byteCount }) == buffer.end - buffer.start)
        }
        #expect(buffer.end == UInt64(sent.reduce(0) { $0 + $1.byteCount }))
    }

    @Test func aHostKeepsAFewHundredKilobytesOfAView() {
        #expect(ResumeBuffer.defaultCapacity == 256 * 1024)
        var buffer = ResumeBuffer()
        #expect(buffer.capacity == 256 * 1024)
        buffer.append(output(DaemonFrame.headerSize + DaemonFrame.maximumPayload))
        #expect(buffer.start == buffer.end)
        buffer.append(output(256 * 1024))
        #expect(buffer.start == buffer.end - 256 * 1024)
    }

    // A client that came back too late for the buffer is given a new view
    // of the session, which counts on from the offset the client named. So
    // the client never has to be told which it got: whatever arrives next
    // is what follows what it holds.
    @Test func aViewStartedAfreshCountsOnFromWhereItsClientWas() {
        var buffer = ResumeBuffer(startingAt: 5000)
        #expect(buffer.start == 5000)
        #expect(buffer.end == 5000)
        #expect(buffer.frames(after: 5000) == [])
        #expect(buffer.frames(after: 4999) == nil)
        #expect(buffer.frames(after: 0) == nil)
        buffer.append(output(100))
        #expect(buffer.end == 5100)
        #expect(buffer.frames(after: 5000) == [output(100)])
    }

    // The case that rule is for. A client at 5000 comes back too late, and
    // the connection drops again before any of the new view reaches it.
    // It still holds 5000 of the old view, and says 5000 again. The new
    // view starts there, so it is sent the replay from its start, which
    // is right for a terminal in any state. Had the new view counted from
    // nothing, 5000 could have fallen inside it and been sent on from.
    @Test func aClientThatNeverSawItsReplayIsSentItFromTheStart() {
        let resized = DaemonFrame(.resized, payload: [UInt8](repeating: 0, count: 9))
        let replay = output(6000, of: 3)
        var fresh = ResumeBuffer(startingAt: 5000)
        fresh.append(resized)
        fresh.append(replay)
        #expect(fresh.frames(after: 5000) == [resized, replay])
        // And had the size reached it, it would say so and be sent the
        // rest.
        #expect(fresh.frames(after: 5000 + UInt64(resized.byteCount)) == [replay])
    }

    // The offset a view counts on from is a number its client chose, and a
    // client can choose the last one there is. The count goes round, as the
    // client's own would, and an offset still means the one place.
    @Test func aViewCountsOnFromAnyOffsetItsClientNames() {
        let named: UInt64 = .max - 49
        var buffer = ResumeBuffer(capacity: 300, startingAt: named)
        let frames = [output(100, of: 1), output(100, of: 2), output(100, of: 3)]
        buffer.append(frames[0])
        #expect(buffer.start == named)
        #expect(buffer.end == 50)
        #expect(buffer.frames(after: named) == [frames[0]])
        #expect(buffer.frames(after: 50) == [])
        #expect(buffer.frames(after: 0) == nil)

        for frame in frames[1...] { buffer.append(frame) }
        #expect(buffer.frames(after: named) == frames)
        #expect(buffer.frames(after: 50) == Array(frames[1...]))
        #expect(buffer.frames(after: 250) == [])

        buffer.append(output(100, of: 4))
        #expect(buffer.start == 50)
        #expect(buffer.frames(after: named) == nil)
    }
}
