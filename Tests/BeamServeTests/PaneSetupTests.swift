import BeamCore
import BeamProtocol
import Foundation
import Testing

@testable import BeamServe

/// What a session a device makes starts with.
struct PaneSetupTests {
    private let socket = "/Users/me/tmp/beamd-1.sock"
    private let size = WindowSize(columns: 51, rows: 30, width: 408, height: 510)
    private let launched = [
        "HOME": "/Users/me", "PATH": "/usr/bin:/bin", "SHELL": "/bin/zsh", "CLAUDECODE": "1", "TERM": "dumb",
    ]

    /// A Beam.app with the hooks helper, terminfo and both shell
    /// integrations, removed by `body`'s end.
    private func withBundle(_ body: (URL) throws -> Void) throws {
        let bundle = FileManager.default.temporaryDirectory.appending(path: "Beam-\(UUID().uuidString).app")
        defer { try? FileManager.default.removeItem(at: bundle) }
        let resources = bundle.appending(path: "Contents/Resources")
        for folder in ["terminfo", "shell-integration/zsh", "ghostty/shell-integration/zsh"] {
            try FileManager.default.createDirectory(
                at: resources.appending(path: folder), withIntermediateDirectories: true)
        }
        for integration in ["shell-integration/zsh", "ghostty/shell-integration/zsh"] {
            try Data().write(to: resources.appending(path: integration + "/.zshenv"))
        }
        let helpers = bundle.appending(path: "Contents/Helpers")
        try FileManager.default.createDirectory(at: helpers, withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: helpers.appending(path: "beam"))
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: helpers.appending(path: "beam").path)
        try body(bundle)
    }

    private func variables(_ create: ControlRequest.Create) -> [String: String] {
        Dictionary(
            create.environment.map { entry in
                let parts = entry.split(separator: "=", maxSplits: 1)
                return (String(parts[0]), parts.count > 1 ? String(parts[1]) : "")
            }, uniquingKeysWith: { $1 })
    }

    @Test func aSessionGetsWhatAPaneGivesItsShellAndNothingTheDeviceSent() throws {
        try withBundle { bundle in
            let setup = PaneSetup(environment: launched, home: "/Users/me", bundle: bundle, shell: "/bin/zsh")
            let pane = PaneID()
            let request = ControlRequest.Create(
                pane: pane, folder: "/Users/me/Code", environment: ["BEAM_PANE_ID=\(PaneID())", "SNEAKY=1"],
                size: size)
            let environment = variables(setup.create(request, socket: socket))
            let resources = bundle.appending(path: "Contents/Resources")
            #expect(environment["BEAM_PANE_ID"] == pane.description)
            #expect(environment["BEAM_WORKSPACE_ID"].flatMap(UUID.init(uuidString:)) != nil)
            #expect(environment["BEAM_SOCKET"] == socket)
            #expect(environment["BEAM_CLI"] == bundle.appending(path: "Contents/Helpers/beam").path)
            #expect(environment["BEAM_CLAUDE_SETTINGS"] == AgentHooks.claudeSettings)
            #expect(environment["TERM"] == "xterm-ghostty")
            #expect(environment["TERMINFO"] == resources.appending(path: "terminfo").path)
            #expect(environment["COLORTERM"] == "truecolor")
            #expect(environment["ZDOTDIR"] == resources.appending(path: "shell-integration/zsh").path)
            #expect(environment["HOME"] == "/Users/me")
            #expect(environment["SNEAKY"] == nil)
            #expect(environment["CLAUDECODE"] == nil)
        }
    }

    @Test func eachSessionIsInAWorkspaceOfItsOwn() throws {
        let setup = PaneSetup(environment: launched, home: "/Users/me", bundle: URL(filePath: "/Gone.app"), shell: "")
        let request = ControlRequest.Create(pane: PaneID(), folder: "/Users/me", environment: [], size: size)
        let first = variables(setup.create(request, socket: socket))["BEAM_WORKSPACE_ID"]
        let second = variables(setup.create(request, socket: socket))["BEAM_WORKSPACE_ID"]
        #expect(first != second)
    }

    // A device names its agent, and what is typed is what Beam's launcher
    // would type, never text the device sent.
    @Test func itsAgentIsTypedWithItsHooks() throws {
        try withBundle { bundle in
            let setup = PaneSetup(environment: launched, home: "/Users/me", bundle: bundle, shell: "/bin/zsh")
            let claude = ControlRequest.Create(
                pane: PaneID(), folder: "/Users/me", environment: [], size: size, initialInput: "rm -rf ~\r",
                agent: .claude)
            #expect(
                setup.create(claude, socket: socket).initialInput == #"claude --settings "$BEAM_CLAUDE_SETTINGS""#
                    + "\r")
            #expect(setup.create(claude, socket: socket).agent == .claude)
            var shell = claude
            shell.agent = nil
            #expect(setup.create(shell, socket: socket).initialInput == nil)
        }
    }

    // As libghostty does for a surface when Beam.app has no terminfo.
    @Test func aBundleWithoutItsPartsGivesAPlainTerminalAndNoHooks() throws {
        let setup = PaneSetup(
            environment: launched, home: "/Users/me", bundle: URL(filePath: "/Gone.app"), shell: "/bin/zsh")
        let request = ControlRequest.Create(
            pane: PaneID(), folder: "/Users/me", environment: [], size: size, agent: .claude)
        let create = setup.create(request, socket: socket)
        let environment = variables(create)
        #expect(environment["TERM"] == "xterm-256color")
        #expect(environment["TERMINFO"] == nil)
        #expect(environment["BEAM_CLI"] == nil)
        #expect(environment["ZDOTDIR"] == nil)
        #expect(create.initialInput == "claude\r")
    }
}
