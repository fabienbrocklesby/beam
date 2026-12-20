import BeamCore
import BeamProtocol
import Foundation
import Testing

/// The limits Beam enforces when one agent asks another, from the rules
/// file's frontmatter. The body is for the agents and Beam does not read it.
struct AgentRulesTests {
    @Test func theShippedFileReadsAsTheDefaults() {
        let rules = AgentRules(parsing: AgentRulesFile.template)
        #expect(rules == .defaults)
        #expect(rules.agents == [.claude, .codex, .antigravity])
        #expect(rules.depth == 2)
        #expect(rules.open == 3)
        #expect(rules.confirm == .always)
    }

    @Test func eachLimitIsRead() {
        let text = """
            ---
            agents: codex
            depth: 1
            open: 5
            confirm: never
            ---
            # How agents work together
            """
        #expect(AgentRules(parsing: text) == AgentRules(agents: [.codex], depth: 1, open: 5, confirm: .never))
        #expect(AgentRules(parsing: text.replacing("never", with: "first")).confirm == .first)
    }

    @Test func commentsAndSpacingAreIgnored() {
        let text = """
            ---
              agents :  claude ,codex   # who may be asked
            depth:2# no further

            open: 4
            ---
            """
        #expect(
            AgentRules(parsing: text) == AgentRules(agents: [.claude, .codex], depth: 2, open: 4, confirm: .always))
    }

    // An agent is named as the rules name it or as it is typed; one Beam
    // does not know is left out, not a failed file.
    @Test func agentsAreKnownByNameOrCommand() {
        let text = "---\nagents: Claude, agy, codex, cursor\n---\n"
        #expect(AgentRules(parsing: text).agents == [.claude, .antigravity, .codex])
        #expect(AgentRules(parsing: "---\nagents:\n---\n").agents == [])
    }

    // A typo must never lift a limit: a value Beam cannot read keeps its
    // default, and the default asks the user.
    @Test func aValueBeamCannotReadKeepsItsDefault() {
        let text = """
            ---
            depth: two
            open: -1
            confirm: sometimes
            ---
            """
        #expect(AgentRules(parsing: text) == .defaults)
    }

    @Test func aFileWithoutFrontmatterHasTheDefaults() {
        #expect(AgentRules(parsing: "# Just notes\n\nagents: codex\n") == .defaults)
        #expect(AgentRules(parsing: "---\nagents: codex\n") == .defaults)
        #expect(AgentRules(parsing: "") == .defaults)
    }

    // The body is for the agents: Beam reads nothing in it, whatever it says.
    @Test func theBodyChangesNoLimit() {
        let text = "---\nopen: 1\n---\nopen: 9\ndepth: 9\n"
        #expect(
            AgentRules(parsing: text)
                == AgentRules(agents: [.claude, .codex, .antigravity], depth: 2, open: 1, confirm: .always))
    }
}

struct AgentRulesFileTests {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var file: AgentRulesFile { AgentRulesFile(url: folder.appendingPathComponent(".config/beam/agents.md")) }

    @Test func aMissingFileIsWrittenWithBeamsDefaults() throws {
        try file.createIfMissing()
        let text = try String(contentsOf: file.url, encoding: .utf8)
        #expect(text == AgentRulesFile.template)
        #expect(AgentRules(parsing: text) == .defaults)
    }

    @Test func anExistingFileIsLeftAlone() throws {
        try FileManager.default.createDirectory(
            at: file.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let mine = Data("---\nconfirm: never\n---\nMine.\n".utf8)
        try mine.write(to: file.url)
        try file.createIfMissing()
        #expect(try Data(contentsOf: file.url) == mine)
    }

    @Test func theStandardFileSitsBesideBeamsSettings() {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        #expect(AgentRulesFile.standard.url == home.appendingPathComponent(".config/beam/agents.md"))
    }

    // Plain text for the agents, as the user edits it: no dashes Beam's own
    // writing rules forbid, and nothing past what fits a few turns of context.
    @Test func theTemplateIsShortPlainMarkdown() {
        #expect(AgentRulesFile.template.utf8.count < 4096)
        #expect(!AgentRulesFile.template.contains("\u{2013}"))
        #expect(!AgentRulesFile.template.contains("\u{2014}"))
        #expect(AgentRulesFile.template.hasPrefix("---\n"))
    }
}
