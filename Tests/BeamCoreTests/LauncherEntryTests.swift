import BeamCore
import BeamProtocol
import Testing

struct LauncherEntryTests {
    @Test func everyAgentComesBeforeAPlainShell() {
        #expect(LauncherEntry.all.map(\.name) == ["Claude", "Codex", "Gemini", "Antigravity", "Kimi", "Shell"])
    }

    @Test func anAgentTypesItsCommandAndAShellNothing() {
        #expect(LauncherEntry.agent(.antigravity).command == "agy")
        #expect(LauncherEntry.agent(.antigravity).title == "New Antigravity Pane")
        #expect(LauncherEntry.shell.command == nil)
    }

    /// The name a launcher is saved under.
    @Test func anEntryIsSavedUnderItsAgentsNameOrShell() {
        #expect(LauncherEntry.all.map(\.rawValue) == ["claude", "codex", "gemini", "antigravity", "kimi", "shell"])
        #expect(LauncherEntry.all.map { LauncherEntry(rawValue: $0.rawValue) } == LauncherEntry.all)
        #expect(LauncherEntry(rawValue: "agy") == nil)
    }
}
