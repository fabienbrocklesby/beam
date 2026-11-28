import BeamCore
import BeamProtocol
import Foundation
import Testing

@testable import BeamServe

/// A device's views of sessions, through beam-serve to a real beamd and
/// over TCP.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ViewTests {
    typealias Key = NoiseHandshake.PrivateKey

    private let phoneSize = WindowSize(columns: 51, rows: 30, width: 408, height: 510)

    /// A device of `key`, confirmed by opening a view of `pane`, which has
    /// shown the shell's start. Nil when either did not happen, which is
    /// recorded.
    private func viewing(
        _ pane: PaneID, as key: Key, on host: TestHost, offset: UInt64? = nil
    ) async throws -> (device: TestDevice, socket: TestSocket, stream: UInt32)? {
        let request = try DaemonFrame(.view, encoding: ViewRequest(pane: pane, size: phoneSize, offset: offset))
        guard let (device, socket) = try await host.confirmed(key, opening: request) else {
            Issue.record("the device was not let in")
            return nil
        }
        // The first stream a device opens.
        let stream: UInt32 = 1
        let shown = await socket.wait(for: "the view to show") {
            device.receive(socket.take())
            return !device.frames(on: stream).isEmpty
        }
        return shown ? (device, socket, stream) : nil
    }

    /// Waits until the view on `stream` has printed `text`.
    @discardableResult
    private func see(
        _ text: String, on stream: UInt32, of device: TestDevice, through socket: TestSocket,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async -> Bool {
        await socket.wait(for: "\"\(text)\"", sourceLocation: sourceLocation) {
            device.receive(socket.take())
            return device.text(on: stream).contains(text)
        }
    }

    private func type(_ text: String, on stream: UInt32, of device: TestDevice, through socket: TestSocket) throws {
        socket.send(try device.send(DaemonFrame(.input, payload: Array(text.utf8)), on: stream))
    }

    // MARK: Seeing and typing

    @Test func aViewShowsTheSessionAndTakesWhatIsTyped() async throws {
        let phone = Key()
        try await withBeamd { beamd in
            let pane = try await beamd.session()
            try await withHost(devices: paired(phone), beamd: beamd) { host in
                guard let (device, socket, view) = try await viewing(pane, as: phone, on: host) else { return }
                await see("ready", on: view, of: device, through: socket)
                #expect(device.output(on: view).starts(with: ReplaySequence.reset))
                try type("echo $((6 * 7))\n", on: view, of: device, through: socket)
                await see("42", on: view, of: device, through: socket)
            }
        }
    }

    @Test func aViewOfAPaneWithNoSessionIsToldItEnded() async throws {
        let phone = Key()
        try await withBeamd { beamd in
            try await withHost(devices: paired(phone), beamd: beamd) { host in
                guard let (device, socket, view) = try await viewing(PaneID(), as: phone, on: host) else { return }
                await socket.wait(for: "the view to close") {
                    device.receive(socket.take())
                    return device.events.contains(.closed(view))
                }
                #expect(device.frames(on: view).map { try? ViewEvent($0) } == [.ended])
            }
        }
    }

    // MARK: Coming back

    // A phone that locks loses its connection. It comes back saying how
    // much of the view it holds, and is sent only what it missed.
    @Test func aDeviceThatComesBackIsSentOnlyWhatItMissed() async throws {
        let phone = Key()
        let tablet = Key()
        try await withBeamd { beamd in
            let pane = try await beamd.session()
            try await withHost(devices: paired(phone, tablet), beamd: beamd) { host in
                guard let (gone, goneSocket, goneView) = try await viewing(pane, as: phone, on: host) else { return }
                await see("ready", on: goneView, of: gone, through: goneSocket)
                let held = gone.held(on: goneView)
                goneSocket.close()

                guard let (other, socket, view) = try await viewing(pane, as: tablet, on: host) else { return }
                try type("echo later\n", on: view, of: other, through: socket)
                await see("later", on: view, of: other, through: socket)

                guard let (back, backSocket, backView) = try await viewing(pane, as: phone, on: host, offset: held)
                else { return }
                await see("later", on: backView, of: back, through: backSocket)
                #expect(!back.text(on: backView).contains("ready"))
            }
        }
    }

    // An offset the host cannot send on from is a new view, counted on from
    // that offset, and its replay clears the screen first.
    @Test func aDeviceThatComesBackFromAPlaceNotKeptIsShownTheScreenAgain() async throws {
        let phone = Key()
        try await withBeamd { beamd in
            let pane = try await beamd.session()
            try await withHost(devices: paired(phone), beamd: beamd) { host in
                guard let (gone, goneSocket, goneView) = try await viewing(pane, as: phone, on: host) else { return }
                await see("ready", on: goneView, of: gone, through: goneSocket)
                let held = gone.held(on: goneView)
                goneSocket.close()

                // Not where a frame begins.
                guard let (back, socket, view) = try await viewing(pane, as: phone, on: host, offset: held - 1)
                else { return }
                await see("ready", on: view, of: back, through: socket)
                #expect(back.output(on: view).starts(with: ReplaySequence.reset))
            }
        }
    }

    // A view closed on purpose is done with: the device dropped the screen.
    @Test func aViewTheDeviceClosesIsNotKept() async throws {
        let phone = Key()
        try await withBeamd { beamd in
            let pane = try await beamd.session()
            try await withHost(devices: paired(phone), beamd: beamd) { host in
                guard let (device, socket, view) = try await viewing(pane, as: phone, on: host) else { return }
                await see("ready", on: view, of: device, through: socket)
                let held = device.held(on: view)
                socket.send(try device.close(view))

                let request = try DaemonFrame(.view, encoding: ViewRequest(pane: pane, size: phoneSize, offset: held))
                let (again, bytes) = try device.open(with: request)
                socket.send(bytes)
                await see("ready", on: again, of: device, through: socket)
                #expect(device.output(on: again).starts(with: ReplaySequence.reset))
            }
        }
    }

    @Test func aViewIsKeptOnlySoLong() async throws {
        let phone = Key()
        var limits = Server.Limits()
        limits.kept = 0
        try await withBeamd { beamd in
            let pane = try await beamd.session()
            try await withHost(devices: paired(phone), limits: limits, beamd: beamd) { host in
                guard let (gone, goneSocket, goneView) = try await viewing(pane, as: phone, on: host) else { return }
                await see("ready", on: goneView, of: gone, through: goneSocket)
                let held = gone.held(on: goneView)
                goneSocket.close()

                guard let (back, socket, view) = try await viewing(pane, as: phone, on: host, offset: held)
                else { return }
                await see("ready", on: view, of: back, through: socket)
                #expect(back.output(on: view).starts(with: ReplaySequence.reset))
            }
        }
    }

    // One view of a pane for a device, or an offset would mean a place in
    // each: a new request takes over, on whichever connection the old one
    // lives.
    @Test func aDevicesSecondViewOfAPaneTakesOverTheFirst() async throws {
        let phone = Key()
        try await withBeamd { beamd in
            let pane = try await beamd.session()
            try await withHost(devices: paired(phone), beamd: beamd) { host in
                guard let (old, oldSocket, oldView) = try await viewing(pane, as: phone, on: host),
                    let (new, socket, view) = try await viewing(pane, as: phone, on: host)
                else { return }
                await oldSocket.wait(for: "the first view to close") {
                    old.receive(oldSocket.take())
                    return old.events.contains(.closed(oldView))
                }
                try type("echo $((6 * 7))\n", on: view, of: new, through: socket)
                await see("42", on: view, of: new, through: socket)
                #expect(!oldSocket.isClosed)
            }
        }
    }
}
