import Darwin
import Foundation

// Beam and beam-serve each start beamd when none answers.
extension DaemonSocket {
    /// A blocking socket connected to the beamd at `path`, and the process
    /// started for it when nothing answered there: `beamd`, handed the
    /// socket it serves. The caller reaps that process.
    public static func connect(to path: String, starting beamd: String) throws -> (socket: Int32, started: pid_t?) {
        if let running = try? connect(to: path) { return (running, nil) }
        // Beam and beam-serve can both find nothing there at once. One starts
        // beamd while the other waits and then connects to it: a second start
        // would unlink the first's socket and strand its sessions.
        let lock = try startLock(for: path)
        defer { Darwin.close(lock) }
        if let running = try? connect(to: path) { return (running, nil) }
        let listener = try listen(at: path)
        defer { Darwin.close(listener) }
        let process = try start(beamd, listener: listener)
        // Queued until beamd accepts it, so there is no start to wait for.
        return (try connect(to: path), process)
    }

    /// An exclusive `flock` on a file beside `path`, held until the
    /// descriptor is closed or its process ends, so a starter that crashes
    /// holds nobody up.
    private static func startLock(for path: String) throws -> Int32 {
        let lock = open(path + ".lock", O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw Failure.system("open", errno) }
        while flock(lock, LOCK_EX) != 0 {
            let error = errno
            guard error == EINTR else {
                Darwin.close(lock)
                throw Failure.system("flock", error)
            }
        }
        return lock
    }

    /// Starts beamd in a session of its own, so it outlives whoever started
    /// it and no terminal's hangup reaches it, with `listener` as descriptor
    /// 3 and nothing else of the caller's.
    private static func start(_ beamd: String, listener: Int32) throws -> pid_t {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        for (descriptor, flags) in [(0, O_RDONLY), (1, O_WRONLY), (2, O_WRONLY)] {
            posix_spawn_file_actions_addopen(&actions, Int32(descriptor), "/dev/null", flags, 0)
        }
        if listener == 3 {
            posix_spawn_file_actions_addinherit_np(&actions, 3)
        } else {
            posix_spawn_file_actions_adddup2(&actions, listener, 3)
        }
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        let flags = POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
        posix_spawnattr_setflags(&attributes, Int16(flags))
        var signals = sigset_t()
        sigemptyset(&signals)
        posix_spawnattr_setsigmask(&attributes, &signals)
        sigfillset(&signals)
        posix_spawnattr_setsigdefault(&attributes, &signals)

        var process: pid_t = 0
        let argv = [strdup(beamd), nil]
        let environment = ProcessInfo.processInfo.environment.map { strdup("\($0)=\($1)") } + [nil]
        defer { for pointer in argv + environment { free(pointer) } }
        let result = posix_spawn(&process, beamd, &actions, &attributes, argv, environment)
        guard result == 0 else { throw Failure.system("posix_spawn", result) }
        return process
    }
}
