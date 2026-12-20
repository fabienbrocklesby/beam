import Foundation

/// The rules for agents that ask each other: which agent is good at what,
/// when to ask and how to hand off, for the agents to read, and a short
/// frontmatter of limits Beam enforces (`AgentRules`). Markdown, because
/// agents read it.
public struct AgentRulesFile: Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    /// `~/.config/beam/agents.md`, beside Beam's settings.
    public static var standard: AgentRulesFile {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        return AgentRulesFile(url: home.appendingPathComponent(".config/beam/agents.md"))
    }

    /// What the file says now; nil when there is none or it cannot be read,
    /// and then Beam's defaults hold. Blocks on the disk.
    public func text() -> String? {
        try? String(contentsOf: url, encoding: .utf8)
    }

    /// Writes Beam's defaults unless a file is already there, so opening the
    /// rules always finds something to edit and never loses a user's file.
    /// Blocks on the disk.
    public func createIfMissing() throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            try Data(Self.template.utf8).write(to: url, options: .withoutOverwriting)
        } catch CocoaError.fileWriteFileExists {
            return
        }
    }

    /// Beam's defaults. Kimi joins the table once it can be asked.
    public static let template = """
        ---
        agents: claude, codex, antigravity   # who may be asked
        depth: 2                             # a delegate may ask one more, no further
        open: 3                              # delegates open at once, whoever asked
        confirm: always                      # ask the user first: always, first (per workspace) or never
        ---

        # How agents work together in Beam

        Beam lets the agent you are talking to ask another agent for help, or hand
        the work over. Edit this file to change who does what. Agents read it each
        time they think about asking.

        ## Who is good at what

        | Agent | Ask it for | Model and effort |
        |---|---|---|
        | Claude | planning and design, changes across many files, UI and copy, long tool heavy work, docs | its default, high |
        | Codex | precise work from a clear spec, hard bugs, maths and algorithms, an adversarial review of a plan or diff, long unattended runs | its default, high |
        | Antigravity | very large inputs (a whole repo, long logs), images, PDFs and video, research with Google search | its default |

        ## When to ask

        - A second opinion from a different model: before a risky change, on a
          plan, on a diff, or after a fix has failed twice.
        - A task that sits squarely in another agent's column above.
        - Not for anything you would finish yourself in a few minutes, and never to
          get around a permission prompt or the user's instructions.

        ## How to ask

        - Say who you are, what you need, and what to send back.
        - Give it the files and context it needs; it has not seen your
          conversation.
        - For a review, tell it not to edit files. One agent writes in a folder at
          a time.
        - Tell the user in one line that you asked, whom, and why.

        ## When to hand off

        When the rest of the task belongs to another agent. Write a brief: the
        goal, what is done, what is left, the files, how to check it. Then stop and
        tell the user.

        """
}
