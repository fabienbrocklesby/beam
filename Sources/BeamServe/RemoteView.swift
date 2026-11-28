import BeamCore
import BeamProtocol
import Foundation
import os

/// One device's view of one pane, as beam-serve keeps it: a view connection
/// to beamd of its own, what that has sent, and the stream it is shown on.
///
/// A phone's connection ends whenever the phone locks, and the host hears
/// late. So a view outlives the stream it is shown on: beamd is read all the
/// while, every frame from the first goes into its `ResumeBuffer`, and a
/// device that comes back within the time it is kept is sent on from where
/// it was.
final class RemoteView {
    /// A device has one view of a pane, whichever connection asks for it:
    /// two would count on from the same offset, and an offset would mean a
    /// place in each.
    struct Key: Hashable {
        let device: [UInt8]
        let pane: PaneID
    }

    private let daemon: DaemonConnection
    private(set) var buffer: ResumeBuffer
    /// The size it last gave beamd.
    private var size: WindowSize
    private let limits: Server.Limits
    private var shown: (connection: DeviceConnection, stream: UInt32)?
    private var keeping: (any DispatchSourceTimer)?
    /// Once, when it ends: beamd closed it, it was kept too long, or `end`.
    var onEnd: (() -> Void)?

    /// Opens a view to the beamd at `path` with `frame`, the device's `view`
    /// frame, which says `request`. Throws when no beamd answers there.
    init(path: String, opening frame: DaemonFrame, request: ViewRequest, limits: Server.Limits) throws {
        daemon = DaemonConnection(descriptor: try DaemonSocket.connect(to: path))
        // Counted on from where the device says it is, so its offset is one
        // count through any number of views.
        buffer = ResumeBuffer(startingAt: request.offset ?? 0)
        size = request.size
        self.limits = limits
        daemon.onFrame = { [weak self] frame in self?.heard(frame) }
        daemon.onClose = { [weak self] in self?.ended() }
        daemon.send(frame.bytes)
    }

    isolated deinit {
        keeping?.cancel()
    }

    func isShown(on connection: DeviceConnection, stream: UInt32? = nil) -> Bool {
        guard let shown, shown.connection === connection else { return false }
        return stream.map { $0 == shown.stream } ?? true
    }

    /// Shows it on `stream` of `connection`, first sending `owed`, what the
    /// device does not yet hold of it. A stream it was shown on before is
    /// closed.
    func show(on connection: DeviceConnection, stream: UInt32, owed: [DaemonFrame] = []) {
        if let old = shown { old.connection.close(old.stream) }
        keeping?.cancel()
        keeping = nil
        shown = (connection, stream)
        for frame in owed { send(frame) }
    }

    /// Its stream has gone with its connection, so it is kept for a while
    /// for the device to come back to.
    func hide() {
        shown = nil
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + limits.kept)
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
        timer.resume()
        keeping = timer
    }

    /// Passes on what the device sent on its stream.
    func forward(_ frame: DaemonFrame) {
        if frame.kind == .resize, let size = try? WindowSize(bytes: frame.payload) {
            self.size = size
        }
        daemon.send(frame.bytes)
    }

    /// For a device that came back: a screen of another size is a resize.
    func resize(to size: WindowSize) {
        guard size != self.size else { return }
        forward(DaemonFrame(.resize, payload: size.bytes))
    }

    func end() {
        daemon.close()
    }

    private func heard(_ frame: DaemonFrame) {
        buffer.append(frame)
        send(frame)
    }

    /// Sends `frame` to the device, unless it is too far behind: its stream
    /// is then closed and the view kept, and the device comes back to a new
    /// view, since what it has missed is more than the buffer holds and the
    /// screen is less to send. A frame is only ever held back whole, so a
    /// large one never closes a stream that has caught up.
    private func send(_ frame: DaemonFrame) {
        guard let shown else { return }
        guard shown.connection.unsentCount(on: shown.stream) <= limits.inFlight else {
            Logger.serve.info("closing the view of a device that fell behind")
            shown.connection.close(shown.stream)
            return hide()
        }
        shown.connection.send(frame, on: shown.stream)
    }

    /// beamd closed it after the last of what it sent, so the stream closes
    /// after that too.
    private func ended() {
        keeping?.cancel()
        keeping = nil
        if let shown { shown.connection.close(shown.stream) }
        shown = nil
        let onEnd = self.onEnd
        self.onEnd = nil
        onEnd?()
    }
}
