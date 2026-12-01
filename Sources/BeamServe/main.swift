import BeamCore
import BeamProtocol
import Darwin
import Foundation
import Network
import SystemConfiguration
import os

// beam-serve: what a paired device connects to, and the only process of
// Beam's that listens on the network. launchd keeps it running while Remote
// Access is on. See docs/sessions.md.

// A connection that goes away mid-write is an error to handle, not a signal
// that ends every device's.
signal(SIGPIPE, SIG_IGN)

func fail(_ message: String) -> Never {
    Logger.serve.fault("\(message, privacy: .public)")
    exit(EXIT_FAILURE)
}

// Beam.app, from beam-serve's place in it: Contents/Helpers/beam-serve.
guard let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() else {
    fail("could not tell where beam-serve is")
}
let bundle = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let version = Bundle(url: bundle)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
// The name Sharing gives the Mac, which is what a person calls it.
let name = SCDynamicStoreCopyComputerName(nil, nil) as String? ?? ""
let home = NSHomeDirectory()
let shell = getpwuid(getuid())?.pointee.pw_shell.map { String(cString: $0) } ?? "/bin/zsh"
let environment = ProcessInfo.processInfo.environment

// Beam's way to it. One answering there is a beam-serve already serving,
// and this one would fail to have the port and forget it.
let socketPath = ServeSocket.path(in: DaemonSocket.directory())
if let running = try? DaemonSocket.connect(to: socketPath) {
    close(running)
    Logger.serve.info("another beam-serve is serving \(socketPath, privacy: .public)")
    exit(EXIT_SUCCESS)
}
let build: ServeBuild
let socket: Int32
do {
    build = try ServeBuild(executable: executable)
    socket = try DaemonSocket.listen(at: socketPath)
} catch {
    fail("could not listen at \(socketPath): \(error)")
}

let key: NoiseHandshake.PrivateKey
do {
    key = try HostKeyFile.standard.loadOrCreate()
} catch {
    fail("could not read the host key: \(error)")
}
let store = DeviceStore.standard
let devices: PairedDevices?
do {
    devices = try store.load()
} catch {
    // Served as it is, and never written over: nobody can pair until it
    // reads again.
    Logger.serve.fault("could not read the paired devices: \(error, privacy: .public)")
    devices = nil
}

let portFile = PortFile.standard
let saved = portFile.load()
let listener: NWListener
do {
    listener = try NWListener(using: .tcp, on: saved.flatMap { NWEndpoint.Port(rawValue: $0) } ?? .any)
} catch {
    fail("could not make a listener: \(error)")
}

// Written in order, off the main queue, which never waits on the disk.
let files = DispatchQueue(label: "beam-serve.files")
let server = Server(
    key: key, devices: devices, listener: listener, daemon: DaemonSocket.path(in: DaemonSocket.directory()),
    beamd: bundle.appending(path: "Contents/Helpers/beamd").path,
    reads: .mac(
        name: name, version: version, home: home, state: .standard, shell: shell, environment: environment),
    setup: PaneSetup(environment: environment, home: home, bundle: bundle, shell: shell)
) { devices in
    files.async {
        do {
            try store.save(devices)
        } catch {
            Logger.serve.error("could not write the paired devices: \(error, privacy: .public)")
        }
    }
}
server.onReady = { port in
    guard port != saved else { return }
    files.async {
        do {
            try portFile.save(port)
        } catch {
            Logger.serve.error("could not write the port: \(error, privacy: .public)")
        }
    }
}
// launchd starts it again, and that start takes whichever port the system
// gives, which a paired device learns only by pairing again.
server.onFailed = {
    files.sync { portFile.forget() }
    exit(EXIT_FAILURE)
}
let local = ServeSocketListener(
    listener: socket, build: build, server: server, name: DeviceName(name),
    addresses: { HostAddresses.current(port: $0) })
server.onChange = { local.changed() }
server.start()
Logger.serve.info("serving from \(bundle.path, privacy: .public)")
// Every handler runs on the main actor, so the main queue has to be drained
// on the main thread. dispatchMain() would exit that thread and leave the
// queue to a worker.
CFRunLoopRun()
