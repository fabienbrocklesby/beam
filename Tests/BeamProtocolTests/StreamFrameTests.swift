import Testing

@testable import BeamProtocol

/// One message on a channel: it opens a stream, carries some of a stream's
/// bytes, or closes one.
struct StreamFrameTests {
    @Test func aFrameIsItsKindItsStreamAndItsPayload() throws {
        let frame = StreamFrame(.data, stream: 0x0102_0304, payload: [7, 8, 9])
        #expect(frame.bytes == [2, 4, 3, 2, 1, 7, 8, 9])
        #expect(try StreamFrame([2, 4, 3, 2, 1, 7, 8, 9]) == frame)
        #expect(StreamFrame(.open, stream: 1).bytes == [1, 1, 0, 0, 0])
        #expect(StreamFrame(.close, stream: UInt32.max).bytes == [3, 0xff, 0xff, 0xff, 0xff])
        #expect(try StreamFrame([3, 1, 0, 0, 0]) == StreamFrame(.close, stream: 1))
    }

    @Test func whatIsShorterThanAHeaderIsNoFrame() {
        for count in 0..<5 {
            #expect(throws: StreamFrame.Failure.malformed, "\(count) bytes") {
                try StreamFrame([UInt8](repeating: 1, count: count))
            }
        }
    }

    // A newer end may send a kind this one has not heard of. It is read,
    // for whoever keeps the streams to skip.
    @Test func aKindThisEndHasNotHeardOfIsStillRead() throws {
        let frame = try StreamFrame([99, 1, 0, 0, 0, 5])
        #expect(frame.kind == StreamFrame.Kind(rawValue: 99))
        #expect(frame.stream == 1)
        #expect(frame.payload == [5])
    }

    // The local protocol's longest frame is a megabyte and a Noise message
    // holds 64KB, so a frame goes as many messages.
    @Test func bytesAreSplitIntoFramesThatEachFitOneMessage() {
        let bytes = (0..<(DaemonFrame.headerSize + DaemonFrame.maximumPayload)).map { UInt8(truncatingIfNeeded: $0) }
        let frames = StreamFrame.data(splitting: bytes, on: 7)
        #expect(frames.count == 17)
        #expect(frames.allSatisfy { $0.kind == .data && $0.stream == 7 })
        #expect(frames.allSatisfy { (1...StreamFrame.maximumPayload).contains($0.payload.count) })
        #expect(frames.flatMap(\.payload) == bytes)
        #expect(StreamFrame.data(splitting: [], on: 7).isEmpty)
        #expect(StreamFrame.data(splitting: [1], on: 7) == [StreamFrame(.data, stream: 7, payload: [1])])
        let full = [UInt8](repeating: 1, count: StreamFrame.maximumPayload)
        #expect(StreamFrame.data(splitting: full, on: 7).count == 1)
        #expect(StreamFrame.data(splitting: full + [1], on: 7).map(\.payload.count) == [StreamFrame.maximumPayload, 1])
    }

    @Test func theFullestFrameSealsIntoTheLongestNoiseMessage() throws {
        var cipher = NoiseCipher(key: [UInt8](repeating: 0x2a, count: 32))
        let fullest = StreamFrame(.data, stream: 1, payload: [UInt8](repeating: 1, count: StreamFrame.maximumPayload))
        #expect(try cipher.seal(fullest.bytes).count == NoiseCipher.maximumMessage)
        let over = StreamFrame(.data, stream: 1, payload: [UInt8](repeating: 1, count: StreamFrame.maximumPayload + 1))
        #expect(throws: NoiseCipher.Failure.tooLong) { try cipher.seal(over.bytes) }
    }
}
