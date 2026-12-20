import BeamCore
import BeamProtocol
import Foundation
import os

/// beam-serve's one control connection to beamd, which watches, and the
/// devices' control streams it answers from it.
///
/// It connects when a device first opens a control stream, starting beamd
/// if none runs, and lets go once the last one has closed, so a beamd with
/// nothing left to keep can still exit. A device may list the sessions,
/// watch them, and make, end and claim one. Ending them all and setting the
/// colours are Beam's: a stream that asks either is closed. What a device
/// asks about the Mac itself is answered here, from `HostReads`.
final class RemoteControl {
    /// What a device may ask of beamd beyond the first three requests, when
    /// beamd takes it.
    private static let served: Set<ControlRequest.Feature> = [.watch, .create, .claim, .view]
    /// What a device may ask that is answered here, whatever beamd takes.
    private static let answered: Set<ControlRequest.Feature> = [.host, .agents, .folders, .listing]
    /// One queue, so a device's answers come back in the order it asked.
    private nonisolated static let reading = DispatchQueue(label: "dev.beam.terminal.serve.reads", qos: .userInitiated)

    private struct Stream {
        let connection: DeviceConnection
        let number: UInt32
        var watches = false
    }

    /// beamd's socket.
    private let path: String
    /// beamd itself, started when nothing answers at `path`. Nil in tests.
    private let beamd: String?
    private let inFlight: Int
    private let reads: HostReads
    private let setup: PaneSetup
    private var daemon: DaemonConnection?
    private var started: (any DispatchSourceProcess)?
    /// What beamd takes beyond the first three requests, once it has said.
    private var supports: Set<ControlRequest.Feature>?
    private var streams: [Stream] = []
    /// Where each answer to `list` that beamd still owes goes, oldest first:
    /// beamd answers in order. Nil for beam-serve's own.
    private var asking: [(connection: DeviceConnection, stream: UInt32)?] = []

    /// Answers from the beamd at `path`, starting `beamd` when none runs
    /// there, and about the Mac from `reads`. A session a device makes starts
    /// as `setup` has it. A stream with more than `inFlight` waiting is
    /// closed.
    init(path: String, beamd: String?, reads: HostReads, setup: PaneSetup, inFlight: Int) {
        self.path = path
        self.beamd = beamd
        self.reads = reads
        self.setup = setup
        self.inFlight = inFlight
    }

    isolated deinit {
        started?.cancel()
    }

    func serves(_ stream: UInt32, on connection: DeviceConnection) -> Bool {
        streams.contains { $0.connection === connection && $0.number == stream }
    }

    /// Takes `stream` as a control stream, and `first` as its first request.
    func open(_ stream: UInt32, on connection: DeviceConnection, with first: DaemonFrame) {
        if daemon == nil { connect() }
        guard daemon != nil else { return connection.close(stream) }
        streams.append(Stream(connection: connection, number: stream))
        receive(first, on: stream, of: connection)
    }

    /// A request a device sent on one of its control streams.
    func receive(_ frame: DaemonFrame, on stream: UInt32, of connection: DeviceConnection) {
        guard let index = streams.firstIndex(where: { $0.connection === connection && $0.number == stream }) else {
            return
        }
        guard let request = try? frame.decode(ControlRequest.self), isServed(request) else {
            return close(stream, on: connection)
        }
        switch request {
        case .watch:
            // beam-serve's own connection watches, for every device.
            streams[index].watches = true
        case .host, .agents, .folders, .listing:
            answer(request, on: stream, of: connection)
        case .list:
            asking.append((connection, stream))
            daemon?.send(frame.bytes)
        case .create(let create):
            send(.create(setup.create(create, socket: path)))
        case .end, .endAll, .claim, .colors, .paste, .screen, .confirm, .confirms, .decide:
            daemon?.send(frame.bytes)
        }
    }

    /// The device closed `stream`, or it is closed here.
    func close(_ stream: UInt32, on connection: DeviceConnection) {
        connection.close(stream)
        streams.removeAll { $0.connection === connection && $0.number == stream }
        letGoIfUnused()
    }

    /// Its connection has gone, and its streams with it.
    func closed(_ connection: DeviceConnection) {
        streams.removeAll { $0.connection === connection }
        letGoIfUnused()
    }

    func stop() {
        daemon?.close()
    }

    private func isServed(_ request: ControlRequest) -> Bool {
        switch request {
        case .list, .end: true
        case .watch, .create, .claim: request.isSupported(by: supports)
        case .endAll, .colors: false
        // What an agent asks of its delegate, and Beam of the user, never
        // a device.
        case .paste, .screen, .confirm, .confirms, .decide: false
        case .host, .agents, .folders, .listing: true
        }
    }

    /// Reads the answer off the main thread, and sends it on `stream` if
    /// that is still open.
    private func answer(_ request: ControlRequest, on stream: UInt32, of connection: DeviceConnection) {
        let reads = reads
        Self.reading.async { [weak self, weak connection] in
            guard let answer = reads.answer(request), let frame = try? DaemonFrame(.control, encoding: answer) else {
                return
            }
            DispatchQueue.main.async {
                guard let self, let connection else { return }
                self.send(frame, to: connection, on: stream)
            }
        }
    }

    private func connect() {
        let socket: Int32
        do {
            if let beamd {
                let (connected, process) = try DaemonSocket.connect(to: path, starting: beamd)
                socket = connected
                if let process { reap(process) }
            } else {
                socket = try DaemonSocket.connect(to: path)
            }
        } catch {
            Logger.serve.error("could not reach beamd at \(self.path, privacy: .public): \(error, privacy: .public)")
            return
        }
        let daemon = DaemonConnection(descriptor: socket)
        daemon.onFrame = { [weak self] frame in self?.heard(frame) }
        daemon.onClose = { [weak self] in self?.disconnected() }
        self.daemon = daemon
        // The first frame makes it a control connection, and the answer
        // says what this beamd takes.
        asking = [nil]
        send(.list)
    }

    private func send(_ request: ControlRequest) {
        guard let frame = try? DaemonFrame(.control, encoding: request) else { return }
        daemon?.send(frame.bytes)
    }

    private func heard(_ frame: DaemonFrame) {
        guard let event = try? frame.decode(ControlEvent.self) else {
            Logger.serve.error("closing beamd's control connection, which sent what is no event")
            daemon?.close()
            return
        }
        switch event {
        case .sessions(let sessions, let supports):
            let firstAnswer = self.supports == nil
            self.supports = supports
            if firstAnswer, ControlRequest.watch.isSupported(by: supports) { send(.watch) }
            guard !asking.isEmpty, let asker = asking.removeFirst() else { return }
            let features = (supports ?? []).intersection(Self.served).union(Self.answered)
            let answer = ControlEvent.sessions(sessions, supports: features)
            guard let frame = try? DaemonFrame(.control, encoding: answer) else { return }
            send(frame, to: asker.connection, on: asker.stream)
        case .report:
            for stream in streams { send(frame, to: stream.connection, on: stream.number) }
        case .started, .changed, .ended:
            for stream in streams where stream.watches { send(frame, to: stream.connection, on: stream.number) }
        case .host, .agents, .folders, .listing:
            Logger.serve.error("closing beamd's control connection, which sent what only beam-serve answers")
            daemon?.close()
        case .screen, .confirm, .confirmed:
            // Sent only for requests beam-serve never makes.
            break
        }
    }

    private func send(_ frame: DaemonFrame, to connection: DeviceConnection, on stream: UInt32) {
        guard serves(stream, on: connection) else { return }
        guard connection.send(frame, on: stream, unlessPast: inFlight) else {
            Logger.serve.info("closed the control stream of a device that fell behind")
            return close(stream, on: connection)
        }
    }

    /// beamd went away, so there is nothing to answer from. A device opens
    /// its control stream again, and beamd is started again for it.
    private func disconnected() {
        daemon = nil
        supports = nil
        asking = []
        let gone = streams
        streams = []
        for stream in gone { stream.connection.close(stream.number) }
    }

    private func letGoIfUnused() {
        guard streams.isEmpty else { return }
        daemon?.close()
    }

    private func reap(_ process: pid_t) {
        Logger.serve.info("started beamd, pid \(process)")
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
}
