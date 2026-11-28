import BeamCore
import BeamProtocol
import Darwin
import Foundation
import os

/// Beam's control connection to beamd, which runs every pane's session
/// (docs/sessions.md). Starts beamd when none is running.
final class DaemonClient {
    /// beamd's socket, which each pane's beam-attach and agent hooks reach
    /// through `BEAM_SOCKET`.
    let path: String
    /// What each pane's terminal runs: beam-attach. libghostty always runs a
    /// surface's command through `bash -c "exec -l <command>"`, so it is a
    /// shell word, and no shell stays behind.
    let surfaceCommand: String
    /// Added to every pane's environment: where beamd is, and the shell
    /// integration Ghostty would have added to the shell itself.
    let paneEnvironment: [String: String]
    /// Every event beamd sends, in order.
    var onEvent: ((ControlEvent) -> Void)?
    /// Once, when beamd goes away or breaks the protocol.
    var onClose: (() -> Void)?
    private(set) var isConnected = true

    private let descriptor: WatchedDescriptor
    private let source: any DispatchSourceRead
    private let writer: Writer
    private var reader = DaemonFrameReader()
    /// Reaps the beamd this Beam started, should it exit first.
    private var started: (any DispatchSourceProcess)?

    /// Connects to beamd at `$TMPDIR/beamd-<version>.sock`, starting the
    /// bundled one when nothing answers, and asks for its sessions. Nil when
    /// neither works, and then panes run their shell themselves.
    init?(bundle: Bundle) {
        let helpers = bundle.bundleURL.appending(path: "Contents/Helpers")
        let beamd = helpers.appending(path: "beamd").path
        let attach = helpers.appending(path: "beam-attach").path
        guard FileManager.default.isExecutableFile(atPath: beamd), FileManager.default.isExecutableFile(atPath: attach)
        else {
            Logger.app.error(
                "no beamd or beam-attach in \(helpers.path, privacy: .public), so panes will not survive quit")
            return nil
        }
        let path = DaemonSocket.path(in: DaemonSocket.directory())
        let socket: Int32
        let process: pid_t?
        do {
            (socket, process) = try DaemonSocket.connect(to: path, starting: beamd)
        } catch {
            Logger.app.error("could not reach beamd at \(path, privacy: .public): \(error, privacy: .public)")
            return nil
        }
        self.path = path
        _ = fcntl(socket, F_SETFL, O_NONBLOCK)
        descriptor = WatchedDescriptor(socket)
        surfaceCommand = Shell.escape(attach)
        paneEnvironment = ["BEAM_SOCKET": path].merging(Self.shellIntegration(bundle: bundle)) { $1 }
        writer = Writer(descriptor: descriptor)
        source = descriptor.makeReadSource()
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.read() }
        }
        source.resume()
        if let process {
            Logger.app.info("started beamd, pid \(process)")
            reap(process)
        }
        // The first frame makes this the control connection. A connection
        // that closes without one would let an idle beamd exit.
        send(.list)
    }

    isolated deinit {
        writer.cancel()
        source.cancel()
        started?.cancel()
    }

    func send(_ request: ControlRequest) {
        guard isConnected else { return }
        do {
            writer.write(try DaemonFrame(.control, encoding: request).bytes)
        } catch {
            Logger.app.error("could not encode a request for beamd: \(error, privacy: .public)")
        }
        if writer.failed { close() }
    }

    private func read() {
        var buffer = [UInt8](repeating: 0, count: 65536)
        let count = Darwin.read(descriptor.value, &buffer, buffer.count)
        if count < 0, errno == EAGAIN || errno == EINTR { return }
        guard count > 0 else { return close() }
        reader.append(buffer[..<count])
        do {
            while isConnected, let frame = try reader.next() {
                guard frame.kind == .control else { throw DaemonFrameReader.Failure.unknownKind(frame.kind.rawValue) }
                onEvent?(try frame.decode(ControlEvent.self))
            }
        } catch {
            Logger.app.error("closing beamd's connection, which sent \(String(describing: error), privacy: .public)")
            close()
        }
    }

    private func close() {
        guard isConnected else { return }
        isConnected = false
        writer.cancel()
        source.cancel()
        Logger.app.error("beamd went away, so new panes will not survive quit")
        let onClose = self.onClose
        self.onClose = nil
        onClose?()
    }

    private func reap(_ process: pid_t) {
        let source = DispatchSource.makeProcessSource(identifier: process, eventMask: .exit, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                var status: Int32 = 0
                waitpid(process, &status, 0)
                self?.started?.cancel()
                self?.started = nil
            }
        }
        source.resume()
        started = source
    }

    /// For the user's login shell, which `login` gives every pane whatever
    /// `$SHELL` Beam inherited, and only when the bundle has both
    /// integrations: Beam's own leaves `ZDOTDIR` for Ghostty's to put back.
    private static func shellIntegration(bundle: Bundle) -> [String: String] {
        guard let resources = bundle.resourceURL else { return [:] }
        let directory = resources.appending(path: "shell-integration/zsh").path
        let ghostty = resources.appending(path: "ghostty/shell-integration/zsh").path
        let files = [directory, ghostty].map { $0 + "/.zshenv" }
        guard files.allSatisfy(FileManager.default.isReadableFile(atPath:)),
            let entry = getpwuid(getuid()), let shell = entry.pointee.pw_shell
        else { return [:] }
        return PaneEnvironment.shellIntegration(
            shell: String(cString: shell), zdotdir: ProcessInfo.processInfo.environment["ZDOTDIR"],
            directory: directory, ghostty: ghostty)
    }
}
