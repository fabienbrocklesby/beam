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
    /// As a phone asks: what it will show, not all there is.
    private let scrollback = 100

    /// A device of `key`, confirmed by opening a view of `pane`, which has
    /// shown the shell's start. Nil when either did not happen, which is
    /// recorded.
    private func viewing(
        _ pane: PaneID, as key: Key, on host: TestHost, saying hello: ClientHello = ClientHello(),
        offset: UInt64? = nil
    ) async throws -> (device: TestDevice, socket: TestSocket, stream: UInt32)? {
        let request = try DaemonFrame(
            .view, encoding: ViewRequest(pane: pane, size: phoneSize, scrollback: scrollback, offset: offset))
        guard let (device, socket) = try await host.confirmed(key, saying: hello, opening: request) else {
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

    /// Waits until the view on `stream` has printed `text`. Looks only at
    /// what is new each time: a view can be sent megabytes.
    @discardableResult
    private func see(
        _ text: String, on stream: UInt32, of device: TestDevice, through socket: TestSocket,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async -> Bool {
        let wanted = Array(text.utf8)
        var looked = 0
        return await socket.wait(for: "\"\(text)\"", sourceLocation: sourceLocation) {
            device.receive(socket.take())
            let output = device.output(on: stream)
            defer { looked = output.count }
            return output[max(0, looked - wanted.count)...].firstRange(of: wanted) != nil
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

    /// What a phone does with the QR Beam shows: pairs with its code, then
    /// views and types, until Beam revokes it.
    @Test func aDevicePairedWithACodeFromBeamTypesUntilBeamRevokesIt() async throws {
        let phone = Key()
        try await withBeamd { beamd in
            let pane = try await beamd.session()
            try await withHost(beamd: beamd) { host in
                let app = try TestApp(serving: host)
                defer { app.stop() }
                guard case .offer(let text?) = try await app.answer(to: .invite) else {
                    Issue.record("no offer")
                    return
                }
                let offer = try PairingOffer(parsing: text)
                #expect(offer.key.rawRepresentation == host.key.publicKey.rawRepresentation)
                #expect(offer.addresses.map(\.port) == [host.port])
                let hello = ClientHello(code: offer.code, name: DeviceName("Phone"))
                guard let (device, socket, view) = try await viewing(pane, as: phone, on: host, saying: hello) else {
                    return
                }
                await see("ready", on: view, of: device, through: socket)
                try type("echo $((6 * 7))\n", on: view, of: device, through: socket)
                await see("42", on: view, of: device, through: socket)

                try app.ask(.revoke(key: phone.publicKey.hex))
                await socket.wait(for: "the revoked device to be hung up on") { socket.isClosed }
                let (again, next) = host.device(phone)
                next.send(try again.hello())
                await next.wait(for: "to be refused") { next.isClosed }
                again.receive(next.take())
                #expect(again.reply == HostReply(refusing: .unpaired))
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

    // MARK: A session a device makes

    @Test func aSessionADeviceMakesHasAPanesEnvironmentAndItsAgentTyped() async throws {
        let phone = Key()
        try await withBeamd { beamd in
            let home = beamd.shell.home
            // A claude that says how it was started, and a Beam.app with the
            // hooks helper and terminfo.
            let bin = home.appending(path: "bin")
            let helpers = home.appending(path: "Beam.app/Contents/Helpers")
            for folder in [bin, helpers, home.appending(path: "Beam.app/Contents/Resources/terminfo")] {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            for program in [bin.appending(path: "claude"), helpers.appending(path: "beam")] {
                try Data("#!/bin/sh\necho \"claude with $# arguments\"\n".utf8).write(to: program)
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
            }
            var environment = beamd.shell.variables
            environment["PATH"] = bin.path + ":/usr/bin:/bin"
            let setup = PaneSetup(
                environment: environment, home: home.path, bundle: home.appending(path: "Beam.app"), shell: "/bin/sh")
            try await withHost(devices: paired(phone), beamd: beamd, setup: setup) { host in
                guard let (device, socket) = try await host.confirmed(phone) else {
                    Issue.record("the device was not let in")
                    return
                }
                let control: UInt32 = 1
                let events = { device.frames(on: control).compactMap { try? $0.decode(ControlEvent.self) } }
                await socket.wait(for: "the sessions") {
                    device.receive(socket.take())
                    return !events().isEmpty
                }
                let pane = PaneID()
                let create = ControlRequest.Create(
                    pane: pane, folder: home.path, environment: ["BEAM_PANE_ID=\(PaneID())", "SNEAKY=1"],
                    size: phoneSize, agent: .claude)
                for request in [ControlRequest.watch, .create(create)] {
                    socket.send(try device.send(try DaemonFrame(.control, encoding: request), on: control))
                }
                await socket.wait(for: "the session to start") {
                    device.receive(socket.take())
                    return events().contains { event in
                        guard case .started(let session) = event else { return false }
                        return session.pane == pane
                    }
                }
                let request = ViewRequest(pane: pane, size: phoneSize, scrollback: scrollback, offset: nil)
                let (view, bytes) = try device.open(with: try DaemonFrame(.view, encoding: request))
                socket.send(bytes)
                await see("claude with 2 arguments", on: view, of: device, through: socket)
                try type(
                    #"echo "pane=$BEAM_PANE_ID sneaky=$SNEAKY term=$TERM""# + "\n", on: view, of: device,
                    through: socket)
                await see("pane=\(pane) sneaky= term=xterm-ghostty", on: view, of: device, through: socket)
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

                let request = try DaemonFrame(
                    .view, encoding: ViewRequest(pane: pane, size: phoneSize, scrollback: scrollback, offset: held))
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

    // MARK: Falling behind

    /// Prints megabytes and then `done`: far more than the network holds
    /// for a device that does not read.
    private let flood = "head -c 3000000 /dev/zero | tr '\\0' y; echo; echo done\n"

    // A device that far behind would come back to a new view in any case,
    // and the screen is less to send than what it missed.
    @Test func aViewOfADeviceThatStopsReadingIsClosedAndHoldsNothingUp() async throws {
        let phone = Key()
        let tablet = Key()
        try await withBeamd { beamd in
            let pane = try await beamd.session()
            try await withHost(devices: paired(phone, tablet), beamd: beamd) { host in
                guard let (device, socket, view) = try await viewing(pane, as: phone, on: host) else { return }
                await see("ready", on: view, of: device, through: socket)
                try type(flood, on: view, of: device, through: socket)
                socket.pause()

                // The session goes on meanwhile.
                guard let (other, otherSocket, otherView) = try await viewing(pane, as: tablet, on: host) else {
                    return
                }
                await see("done", on: otherView, of: other, through: otherSocket)

                socket.resume()
                await socket.wait(for: "the view to close") {
                    device.receive(socket.take())
                    return device.events.contains(.closed(view))
                }
                #expect(device.output(on: view).count < 3_000_000)
                #expect(!socket.isClosed)

                let request = try DaemonFrame(
                    .view,
                    encoding: ViewRequest(
                        pane: pane, size: phoneSize, scrollback: scrollback, offset: device.held(on: view)))
                let (again, bytes) = try device.open(with: request)
                socket.send(bytes)
                await see("done", on: again, of: device, through: socket)
                #expect(device.output(on: again).starts(with: ReplaySequence.reset))
            }
        }
    }

    // What a device asks for is answered, so one that took no answers and
    // was still read could have the host hold answers without end.
    @Test func aDeviceThatStopsReadingIsNotReadUntilItCatchesUp() async throws {
        let phone = Key()
        let tablet = Key()
        var limits = Server.Limits()
        limits.inFlight = .max
        try await withBeamd { beamd in
            let pane = try await beamd.session()
            try await withHost(devices: paired(phone, tablet), limits: limits, beamd: beamd) { host in
                guard let (device, socket, view) = try await viewing(pane, as: phone, on: host) else { return }
                await see("ready", on: view, of: device, through: socket)
                try type(flood, on: view, of: device, through: socket)
                socket.pause()

                guard let (other, otherSocket, otherView) = try await viewing(pane, as: tablet, on: host) else {
                    return
                }
                await see("done", on: otherView, of: other, through: otherSocket)
                // The read the host had already asked for.
                try type("echo first\n", on: view, of: device, through: socket)
                await see("first", on: otherView, of: other, through: otherSocket)
                try type("echo typed\n", on: view, of: device, through: socket)
                // Typed after the phone's line, and seen only once the
                // session has run what came before it.
                try type("echo clock\n", on: otherView, of: other, through: otherSocket)
                await see("clock", on: otherView, of: other, through: otherSocket)
                #expect(!other.text(on: otherView).contains("typed"))

                socket.resume()
                await see("clock", on: view, of: device, through: socket)
                await see("typed", on: otherView, of: other, through: otherSocket)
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
