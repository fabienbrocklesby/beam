import Darwin
import Dispatch
import Foundation

/// Messages a line each over two descriptors, as an agent CLI and the MCP
/// server it starts talk on the server's stdin and stdout: lines read as
/// they arrive, written without ever blocking. On the main queue.
@MainActor
public final class LineStream {
    /// The longest line taken: far past any message an agent sends.
    static let lineLimit = 16 << 20

    private let input: WatchedDescriptor
    private let source: any DispatchSourceRead
    private let writer: Writer
    private var buffer: [UInt8] = []
    private var ended = false
    /// Each line, without its newline.
    public var onLine: ((Data) -> Void)?
    /// Once, when the input ends, fails, or sends a line past the limit.
    public var onEnd: (() -> Void)?

    /// Takes over `input` and `output`.
    public init(input: Int32, output: Int32) {
        // A terminal's descriptors share one open file with the shell that
        // ran this, which a non-blocking flag would follow back to it.
        if isatty(output) == 0 { _ = fcntl(output, F_SETFL, fcntl(output, F_GETFL) | O_NONBLOCK) }
        self.input = WatchedDescriptor(input)
        writer = Writer(descriptor: WatchedDescriptor(output))
        source = self.input.makeReadSource()
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.read() }
        }
        source.resume()
    }

    isolated deinit {
        source.cancel()
        writer.cancel()
    }

    /// Sends `line`, which holds no newline, and a newline after it.
    public func send(_ line: Data) {
        writer.write(Array(line) + [0x0A])
    }

    private func read() {
        var chunk = [UInt8](repeating: 0, count: 65536)
        // The source fires once there is something to read, so this never
        // blocks, whatever the descriptor's mode.
        let count = Darwin.read(input.value, &chunk, chunk.count)
        if count < 0, errno == EAGAIN || errno == EINTR { return }
        guard count > 0 else {
            if !buffer.isEmpty { onLine?(Data(buffer)) }
            return end()
        }
        buffer += chunk[..<count]
        var start = buffer.startIndex
        while !ended, let newline = buffer[start...].firstIndex(of: 0x0A) {
            onLine?(Data(buffer[start..<newline]))
            start = newline + 1
        }
        buffer.removeFirst(start - buffer.startIndex)
        if buffer.count > Self.lineLimit { end() }
    }

    private func end() {
        guard !ended else { return }
        ended = true
        source.cancel()
        onEnd?()
    }
}
