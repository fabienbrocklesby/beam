import BeamCore
import BeamProtocol
import Darwin
import Foundation
import os

/// Beam's connection to beam-serve's socket while the Remote Access window
/// is open: the paired devices as they change, a code to show, and revoke.
///
/// beam-serve's socket appears a moment after Remote Access is turned on,
/// already listening, and its file is left behind when it is turned off. So
/// the file is watched, and connected to whenever it changes.
final class ServeClient {
    private nonisolated static let queue = DispatchQueue(label: "dev.beam.terminal.serve-client")
    private let path: String
    private var watcher: FileWatcher?
    private var connection: DaemonConnection?
    private var isConnecting = false
    /// The file changed while a connection was held or being made, which
    /// may be to a beam-serve on its way out: worth one more connect once
    /// that ends. Only a change sets it, so a socket that refuses is never
    /// tried twice in a row.
    private var missedChange = false
    /// As beam-serve last said; nil while there is no connection.
    private(set) var devices: PairedDevices?
    /// Each time `devices` changes, the connection ending included.
    var onDevices: (() -> Void)?
    /// beam-serve's answer to `invite`.
    var onOffer: ((String?) -> Void)?

    init(socket path: String) {
        self.path = path
        watcher = FileWatcher(path: path) { [weak self] in self?.connect() }
    }

    var isConnected: Bool { connection != nil }

    func stop() {
        watcher?.cancel()
        watcher = nil
        connection?.close()
    }

    func invite() { send(.invite) }

    func withdraw() { send(.withdraw) }

    func revoke(_ device: PairedDevice) { send(.revoke(key: device.key.hex)) }

    private func send(_ request: ServeRequest) {
        guard let connection, let frame = try? DaemonFrame(.control, encoding: request) else { return }
        connection.send(frame.bytes)
    }

    private func connect() {
        guard watcher != nil, connection == nil, !isConnecting else {
            missedChange = true
            return
        }
        isConnecting = true
        Self.queue.async { [weak self, path] in
            let descriptor = try? DaemonSocket.connect(to: path)
            DispatchQueue.main.async {
                guard let self else {
                    if let descriptor { close(descriptor) }
                    return
                }
                self.connected(descriptor)
            }
        }
    }

    private func connected(_ descriptor: Int32?) {
        isConnecting = false
        guard let descriptor, watcher != nil else {
            if let descriptor { close(descriptor) }
            retryMissedChange()
            return
        }
        let connection = DaemonConnection(descriptor: descriptor)
        connection.onFrame = { [weak self] frame in self?.receive(frame) }
        connection.onBroken = { failure in
            Logger.app.error("beam-serve sent what is no frame: \(String(describing: failure), privacy: .public)")
        }
        connection.onClose = { [weak self] in self?.disconnected() }
        self.connection = connection
        send(.watch)
    }

    private func receive(_ frame: DaemonFrame) {
        guard frame.kind == .control, let event = try? frame.decode(ServeEvent.self) else {
            Logger.app.error("beam-serve sent what is no event")
            return
        }
        switch event {
        case .devices(let devices):
            self.devices = devices
            onDevices?()
        case .offer(let text):
            onOffer?(text)
        case .build:
            break
        }
    }

    private func disconnected() {
        connection = nil
        devices = nil
        onDevices?()
        retryMissedChange()
    }

    private func retryMissedChange() {
        guard missedChange else { return }
        missedChange = false
        connect()
    }
}
