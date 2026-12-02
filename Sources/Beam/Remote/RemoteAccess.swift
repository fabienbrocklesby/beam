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
/// not this one at this place, or when none answers and this is not the build
/// it registered last. That shows the user launchd's notification again.
final class RemoteAccess {
    nonisolated enum State: Sendable {
        case off
        case on
        /// Registered, and waiting for the user to allow it in Login Items.
        case awaitingApproval

        init(_ status: SMAppService.Status) {
            switch status {
            case .enabled: self = .on
            case .requiresApproval: self = .awaitingApproval
            default: self = .off
            }
        }
    }

    private nonisolated static let plist = "dev.beam.serve.plist"
    /// The build last registered, so a beam-serve not up yet is not taken
    /// for one launchd cannot start.
    private nonisolated static let registeredKey = "RemoteAccessRegisteredBuild"
    /// launchd and the helper's file are asked off the main thread, in order.
    private static let queue = DispatchQueue(label: "dev.beam.terminal.remote")
    private let helper: URL
    /// beam-serve's socket, where it answers Beam.
    let socket: String
    /// As last read, since launchd is not asked on the main thread.
    private(set) var state = State.off {
        didSet { onChange?() }
    }
    /// Each time `state` is read again.
    var onChange: (() -> Void)?

    init(bundle: Bundle) {
        helper = bundle.bundleURL.appending(path: "Contents/Helpers/beam-serve")
        socket = ServeSocket.path(in: DaemonSocket.directory())
    }

    /// Reads whether it is on, and when it is, makes sure the beam-serve that
    /// answers is this build at this place.
    func start() {
        Self.queue.async { [weak self, helper, socket] in
            let state = Self.repair(helper: helper, socket: socket)
            DispatchQueue.main.async { self?.state = state }
        }
    }

    /// Reads it again, as after the user may have allowed it in Login Items.
    func refresh() {
        Self.queue.async { [weak self] in
            let state = State(SMAppService.agent(plistName: Self.plist).status)
            DispatchQueue.main.async { self?.state = state }
        }
    }

    /// Where the user allows it, when macOS waits for them to.
    func openLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }

    func set(on: Bool) {
        Self.queue.async { [weak self, helper] in
            let service = SMAppService.agent(plistName: Self.plist)
            do {
                if on {
                    try service.register()
                    Self.registered(helper: helper)
                } else {
                    try service.unregister()
                }
            } catch {
                Logger.app.error("could not turn Remote Access \(on ? "on" : "off"): \(error, privacy: .public)")
            }
            let state = State(service.status)
            DispatchQueue.main.async { self?.state = state }
        }
    }

    /// How it stands, after registering it again when the one at `helper` is
    /// not what launchd runs (`ServeBuild.isRegistered`). Waiting for the
    /// user's approval in Login Items is left alone.
    private nonisolated static func repair(helper: URL, socket: String) -> State {
        let service = SMAppService.agent(plistName: plist)
        let status = service.status
        guard status == .enabled else { return State(status) }
        let own: ServeBuild
        do {
            own = try ServeBuild(executable: helper)
        } catch {
            Logger.app.fault("could not read beam-serve in the bundle: \(error, privacy: .public)")
            return .on
        }
        var running: ServeBuild?
        if case .build(let build) = try? ServeSocket.ask(.build, at: socket, timeout: 2) {
            running = build
        }
        let last = UserDefaults.standard.data(forKey: registeredKey).flatMap {
            try? JSONDecoder().decode(ServeBuild.self, from: $0)
        }
        guard !own.isRegistered(answering: running, lastRegistered: last) else { return .on }
        Logger.app.info("beam-serve is not this build at this place, so it is registered again")
        do {
            try service.unregister()
            try service.register()
            registered(helper: helper)
        } catch {
            Logger.app.error("could not register beam-serve again: \(error, privacy: .public)")
        }
        return State(service.status)
    }

    /// Remembers that the build at `helper` is the one registered.
    private nonisolated static func registered(helper: URL) {
        do {
            let build = try ServeBuild(executable: helper)
            UserDefaults.standard.set(try JSONEncoder().encode(build), forKey: registeredKey)
        } catch {
            Logger.app.error("could not note which beam-serve is registered: \(error, privacy: .public)")
        }
    }
}
