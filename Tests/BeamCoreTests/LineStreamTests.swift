import BeamCore
import Darwin
import Foundation
import Testing

/// Over pipes, as an agent CLI gives the MCP server it starts its stdin and
/// stdout.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct LineStreamTests {
    private func pipe() throws -> (read: Int32, write: Int32) {
        var descriptors: [Int32] = [0, 0]
        try #require(Darwin.pipe(&descriptors) == 0)
        return (descriptors[0], descriptors[1])
    }

    private func write(_ text: String, to descriptor: Int32) {
        let bytes = Array(text.utf8)
        #expect(bytes.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) } == bytes.count)
    }

    @Test func linesArriveWholeHoweverTheyAreRead() async throws {
        let input = try pipe()
        let output = try pipe()
        defer { close(output.read) }
        let stream = LineStream(input: input.read, output: output.write)
        let (lines, received) = AsyncStream.makeStream(of: String.self)
        let (ended, end) = AsyncStream.makeStream(of: Void.self)
        stream.onLine = { received.yield(String(decoding: $0, as: UTF8.self)) }
        stream.onEnd = { end.yield() }
        var next = lines.makeAsyncIterator()

        write(#"{"id":1}"# + "\n" + #"{"id""#, to: input.write)
        #expect(await next.next() == #"{"id":1}"#)
        write(#":2}"# + "\n" + #"{"id":3}"#, to: input.write)
        #expect(await next.next() == #"{"id":2}"#)
        // The last line is taken without its newline once the input ends.
        close(input.write)
        #expect(await next.next() == #"{"id":3}"#)
        var endedNext = ended.makeAsyncIterator()
        _ = await endedNext.next()
    }

    @Test func aSentLineEndsInANewline() throws {
        let input = try pipe()
        let output = try pipe()
        defer {
            close(input.write)
            close(output.read)
        }
        let stream = LineStream(input: input.read, output: output.write)
        stream.send(Data(#"{"id":1,"result":{}}"#.utf8))
        var buffer = [UInt8](repeating: 0, count: 64)
        let count = read(output.read, &buffer, buffer.count)
        #expect(count > 0)
        #expect(String(decoding: buffer[..<max(count, 0)], as: UTF8.self) == #"{"id":1,"result":{}}"# + "\n")
    }
}
