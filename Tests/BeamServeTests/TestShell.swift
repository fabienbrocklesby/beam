import Foundation

/// The shell a session runs under test, in a home of its own: a script with
/// no prompt and no echo that runs each line typed as `sh` runs it, so what
/// comes back is only what a test asked for. It prints `ready` once it
/// listens.
struct TestShell {
    /// `ask` writes a query to the terminal and prints what comes back, up
    /// to the character that ends the answer.
    private static let script = #"""
        #!/bin/sh
        ask() {
            stty -icanon min 1 time 0
            printf "$1"
            IFS= read -r -d "$2" -t 5 reply
            stty icanon
            echo "heard:${reply#?}"
        }
        stty -echo
        echo ready
        while IFS= read -r line; do eval "$line"; done
        """#

    /// Its home, and where it starts.
    let home: URL
    /// What a session that runs it is started with.
    let environment: [String]

    init() throws {
        // Short, so a socket in it fits an address.
        home = FileManager.default.temporaryDirectory.appending(path: "beam-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let shell = home.appending(path: "shell")
        try Data(Self.script.utf8).write(to: shell)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shell.path)
        environment = ["SHELL=\(shell.path)", "HOME=\(home.path)", "PATH=/usr/bin:/bin", "TERM=xterm-256color"]
    }

    /// `environment` by name.
    var variables: [String: String] {
        Dictionary(
            environment.map { entry in
                let parts = entry.split(separator: "=", maxSplits: 1)
                return (String(parts[0]), String(parts[1]))
            }, uniquingKeysWith: { $1 })
    }

    func remove() {
        try? FileManager.default.removeItem(at: home)
    }
}
