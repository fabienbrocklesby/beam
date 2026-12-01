import BeamCore
import Foundation
import ServiceManagement
import os

/// Remote Access on this Mac: beam-serve, which launchd keeps running while
/// it is on, through `SMAppService`. Off until the user turns it on.
///
/// A registration from an ad hoc signed Beam pins the build it was made
/// from: once that file is replaced or moved launchd can no longer start it,
/// and `status` still says enabled. So at each launch Beam asks the
/// beam-serve that answers which build it is, and registers again when it is
/// not this one at this place, which shows the user launchd's notification
/// again.
final class RemoteAccess {
    private nonisolated static let plist = "dev.beam.serve.plist"
    /// launchd and the helper's file are asked off the main thread, in order.
    private static let queue = DispatchQueue(label: "dev.beam.terminal.remote")
    private let helper: URL
    private let socket: String
    /// As last read, for menus, which ask often.
    private(set) var isOn = false

    init(bundle: Bundle) {
        helper = bundle.bundleURL.appending(path: "Contents/Helpers/beam-serve")
        socket = ServeSocket.path(in: DaemonSocket.directory())
    }

    /// Reads whether it is on, and when it is, makes sure the beam-serve that
    /// answers is this build at this place.
    func start() {
        Self.queue.async { [weak self, helper, socket] in
            let isOn = Self.repair(helper: helper, socket: socket)
            DispatchQueue.main.async { self?.isOn = isOn }
        }
    }

    func set(on: Bool) {
        Self.queue.async { [weak self] in
            let service = SMAppService.agent(plistName: Self.plist)
            do {
                if on {
                    try service.register()
                } else {
                    try service.unregister()
                }
            } catch {
                Logger.app.error("could not turn Remote Access \(on ? "on" : "off"): \(error, privacy: .public)")
            }
            let isOn = service.status != .notRegistered
            DispatchQueue.main.async { self?.isOn = isOn }
        }
    }

    /// Whether it is on, after registering it again when the beam-serve that
    /// answers, if any, is not the one at `helper`. Waiting for the user's
    /// approval in Login Items counts as on, and is left alone.
    private nonisolated static func repair(helper: URL, socket: String) -> Bool {
        let service = SMAppService.agent(plistName: plist)
        let status = service.status
        guard status == .enabled else { return status != .notRegistered }
        let own: ServeBuild
        do {
            own = try ServeBuild(executable: helper)
        } catch {
            Logger.app.fault("could not read beam-serve in the bundle: \(error, privacy: .public)")
            return true
        }
        if case .build(let running) = try? ServeSocket.ask(.build, at: socket, timeout: 2), running == own {
            return true
        }
        Logger.app.info("beam-serve is not this build at this place, so it is registered again")
        do {
            try service.unregister()
            try service.register()
        } catch {
            Logger.app.error("could not register beam-serve again: \(error, privacy: .public)")
        }
        return service.status != .notRegistered
    }
}
