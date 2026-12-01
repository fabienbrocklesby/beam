import BeamProtocol
import Foundation
import Testing

@testable import BeamServe

/// A device's control streams, answered through beam-serve from a real beamd
/// and over TCP.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ControlTests {
    typealias Key = NoiseHandshake.PrivateKey

    /// What a device's first stream, opened with `list` by `confirmed`, was
    /// sent.
    private let stream: UInt32 = 1

    private func events(on stream: UInt32, of device: TestDevice) -> [ControlEvent] {
        device.frames(on: stream).compactMap { try? $0.decode(ControlEvent.self) }
    }

    private func answers(on stream: UInt32, of device: TestDevice) -> [[ControlEvent.Session]] {
        events(on: stream, of: device).compactMap { event in
            guard case .sessions(let sessions, _) = event else { return nil }
            return sessions
        }
    }

    private func ask(
        _ request: ControlRequest, on stream: UInt32, of device: TestDevice, through socket: TestSocket
    ) throws {
        socket.send(try device.send(try DaemonFrame(.control, encoding: request), on: stream))
    }

    @Test func aDeviceIsToldTheSessionsAndWhatItMayAsk() async throws {
        let phone = Key()
        try await withBeamd { beamd in
            let pane = try await beamd.session()
            try await withHost(devices: paired(phone), beamd: beamd) { host in
                guard let (device, socket) = try await host.confirmed(phone) else {
                    Issue.record("the device was not let in")
                    return
                }
                await socket.wait(for: "the sessions") {
                    device.receive(socket.take())
                    return !answers(on: stream, of: device).isEmpty
                }
                #expect(answers(on: stream, of: device).first?.map(\.pane) == [pane])
                guard case .sessions(_, let supports) = events(on: stream, of: device).first else { return }
                #expect(supports == [.watch, .create, .claim, .view, .host, .agents, .folders, .listing])
            }
        }
    }

    @Test func aDeviceIsAnsweredWhatOnlyTheHostKnows() async throws {
        let phone = Key()
        try await withBeamd { beamd in
            try await withHost(devices: paired(phone), beamd: beamd) { host in
                guard let (device, socket) = try await host.confirmed(phone) else {
                    Issue.record("the device was not let in")
                    return
                }
                let requests = [
                    ControlRequest.host, .agents, .folders, .listing(folder: "/Users/me/Code"),
                    .listing(folder: "/Users/me/Gone"),
                ]
                for request in requests { try ask(request, on: stream, of: device, through: socket) }
                let answers: () -> [ControlEvent] = {
                    events(on: stream, of: device).filter { event in
                        guard case .sessions = event else { return true }
                        return false
                    }
                }
                await socket.wait(for: "the answers") {
                    device.receive(socket.take())
                    return answers().count == requests.count
                }
                #expect(
                    answers() == [
                        .host(name: "Studio", version: "0.3.0", home: "/Users/me"), .agents([.claude, .codex]),
                        .folders([ControlEvent.Folder(name: "beam", path: "/Users/me/Code/beam")]),
                        .listing(folder: "/Users/me/Code", subfolders: ["beam", "site"]),
                        .listing(folder: "/Users/me/Gone", subfolders: nil),
                    ])
            }
        }
    }

    @Test func aDeviceThatWatchesHearsTheSessionItMadeStartAndEnd() async throws {
        let phone = Key()
        try await withBeamd { beamd in
            try await withHost(devices: paired(phone), beamd: beamd) { host in
                guard let (device, socket) = try await host.confirmed(phone) else {
                    Issue.record("the device was not let in")
                    return
                }
                await socket.wait(for: "the sessions") {
                    device.receive(socket.take())
                    return !answers(on: stream, of: device).isEmpty
                }
                try ask(.watch, on: stream, of: device, through: socket)
                let pane = PaneID()
                let create = ControlRequest.Create(
                    pane: pane, folder: beamd.shell.home.path, environment: beamd.shell.environment,
                    size: WindowSize(columns: 51, rows: 30, width: 408, height: 510))
                try ask(.create(create), on: stream, of: device, through: socket)
                await socket.wait(for: "the session to start") {
                    device.receive(socket.take())
                    return events(on: stream, of: device).contains { event in
                        guard case .started(let session) = event else { return false }
                        return session.pane == pane
                    }
                }
                try ask(.end(pane: pane), on: stream, of: device, through: socket)
                await socket.wait(for: "the session to end") {
                    device.receive(socket.take())
                    return events(on: stream, of: device).contains(.ended(pane: pane))
                }
            }
        }
    }

    // Ending every session and Beam's colours are Beam's to say.
    @Test func aRequestOnlyBeamMakesClosesTheStream() async throws {
        let phone = Key()
        try await withBeamd { beamd in
            let pane = try await beamd.session()
            try await withHost(devices: paired(phone), beamd: beamd) { host in
                let endAll = try DaemonFrame(.control, encoding: ControlRequest.endAll)
                guard let (device, socket) = try await host.confirmed(phone, opening: endAll) else {
                    Issue.record("the device was not let in")
                    return
                }
                await socket.wait(for: "the stream to close") {
                    device.receive(socket.take())
                    return device.events.contains(.closed(stream))
                }
                let (listing, bytes) = try device.open(with: try DaemonFrame(.control, encoding: ControlRequest.list))
                socket.send(bytes)
                await socket.wait(for: "the sessions") {
                    device.receive(socket.take())
                    return !answers(on: listing, of: device).isEmpty
                }
                #expect(answers(on: listing, of: device).first?.map(\.pane) == [pane])
            }
        }
    }

    @Test func withNoBeamdAControlStreamIsClosed() async throws {
        let phone = Key()
        try await withHost(devices: paired(phone)) { host in
            guard let (device, socket) = try await host.confirmed(phone) else {
                Issue.record("the device was not let in")
                return
            }
            await socket.wait(for: "the stream to close") {
                device.receive(socket.take())
                return device.events.contains(.closed(stream))
            }
        }
    }
}
