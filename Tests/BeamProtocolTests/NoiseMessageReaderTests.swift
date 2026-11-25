import BeamProtocol
import Testing

/// Noise messages on a byte stream: each behind its length, however the
/// stream's reads happened to fall.
struct NoiseMessageReaderTests {
    private func framed(_ message: [UInt8]) throws -> [UInt8] {
        try NoiseMessageReader.framed(message)
    }

    private func messages(in reader: inout NoiseMessageReader) -> [[UInt8]] {
        var read: [[UInt8]] = []
        while let message = reader.next() { read.append(message) }
        return read
    }

    @Test func aMessageIsSentBehindItsLittleEndianLength() throws {
        #expect(try framed([7, 8, 9]) == [3, 0, 7, 8, 9])
        #expect(try framed([]) == [0, 0])
        let long = [UInt8](repeating: 1, count: 0x1234)
        #expect(try framed(long).prefix(2) == [0x34, 0x12])
        #expect(try framed(long).count == 0x1236)
    }

    @Test func messagesSurviveBeingSplitAcrossReadsAnywhere() throws {
        let sent: [[UInt8]] = [[1, 2, 3], [], Array(repeating: 7, count: 300), [9]]
        let stream = try sent.flatMap { try framed($0) }
        for cut in 0...stream.count {
            var reader = NoiseMessageReader()
            reader.append(stream[..<cut])
            var read = messages(in: &reader)
            reader.append(stream[cut...])
            read += messages(in: &reader)
            #expect(read == sent, "cut at \(cut)")
        }
    }

    @Test func aStreamReadAByteAtATimeGivesTheSameMessages() throws {
        let sent: [[UInt8]] = (0..<40).map { [UInt8](repeating: UInt8($0), count: $0 * 7) }
        var reader = NoiseMessageReader()
        var read: [[UInt8]] = []
        for byte in try sent.flatMap({ try framed($0) }) {
            reader.append([byte])
            read += messages(in: &reader)
        }
        #expect(read == sent)
    }

    @Test func anIncompleteMessageWaitsForTheRest() throws {
        var reader = NoiseMessageReader()
        #expect(reader.next() == nil)
        reader.append([3])
        #expect(reader.next() == nil)
        reader.append([0, 7, 8])
        #expect(reader.next() == nil)
        reader.append([9, 1])
        #expect(reader.next() == [7, 8, 9])
        #expect(reader.next() == nil)
        reader.append([0, 5])
        #expect(reader.next() == [5])
    }

    // The length is 16 bits and Noise's longest message is the most 16
    // bits can say, so nothing a stranger writes makes the reader wait for
    // more than one message, and there is no length to refuse.
    @Test func theLongestLengthIsTheLongestMessage() throws {
        let longest = [UInt8](repeating: 0xab, count: NoiseCipher.maximumMessage)
        #expect(NoiseCipher.maximumMessage == Int(UInt16.max))
        var reader = NoiseMessageReader()
        reader.append(try framed(longest))
        #expect(reader.next() == longest)

        reader.append([0xff, 0xff])
        reader.append([UInt8](repeating: 0, count: NoiseCipher.maximumMessage - 1))
        #expect(reader.next() == nil)
        reader.append([0])
        #expect(reader.next()?.count == NoiseCipher.maximumMessage)
    }

    @Test func aMessageTooLongForItsLengthIsNotSent() {
        let long = [UInt8](repeating: 0, count: NoiseCipher.maximumMessage + 1)
        #expect(throws: NoiseCipher.Failure.tooLong) { try framed(long) }
    }

    // What has been read is let go of: a long connection does not keep
    // every byte it ever carried.
    @Test func aLongRunOfMessagesIsReadInOrder() throws {
        var reader = NoiseMessageReader()
        var read = 0
        for index in 0..<5000 {
            reader.append(try framed([UInt8(index & 0xff), UInt8(index >> 8)]))
            if index.isMultiple(of: 3) {
                for message in messages(in: &reader) {
                    #expect(message == [UInt8(read & 0xff), UInt8(read >> 8)])
                    read += 1
                }
            }
        }
        read += messages(in: &reader).count
        #expect(read == 5000)
    }
}
