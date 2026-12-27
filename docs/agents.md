# Agents that ask each other

An agent in a Beam pane can ask another agent for help, or hand it the rest of
the work. Claude Code can have Codex review its plan, Codex can have
Antigravity read a long log, and you see all of it: the second agent, the
delegate, is an ordinary live session in a pane beside the one that asked.

It works between Claude Code, Codex and Antigravity, in any direction.

## Turning it on

Agents > Let Agents Ask Each Other. It is off until you do, and it reaches the
panes you open from then on: an agent already running keeps what it started
with.

If you have just updated from a Beam before 0.3.0, sessions still running from
it cannot do this, and Beam tells you so. Choose Beam > Quit and End Sessions
when you are ready to end them, then open Beam again.

Then ask in your own words:

> Have Codex review this diff before you commit it.

> Hand the rest of this to Claude.

An agent may also decide to ask by itself, by the rules below. Either way Beam
asks you first, showing who wants to ask whom, the folder and the prompt. If
Beam is in the background, a notification says so. The agent waits a little
under three minutes for your answer.

## What you see

- **The delegate's pane** opens beside its caller's, split across the longer
  side. The next one splits the last delegate, so the caller keeps its space.
- **An ask leaves you where you are.** The answer goes back to the agent that
  asked, so a finished ask raises no mark and no notification.
- **A handoff moves on.** The agent that handed over stops, and the new one's
  pane takes the focus.
- **Its name says who it works for:** "Codex, for Claude" in Cmd+P and the
  sidebar's tooltip.
- **A delegate that needs you** is marked in the sidebar like any other agent,
  and Cmd+Shift+U goes to it. Its caller tells you too, and carries on once you
  have answered in the delegate's pane.

You can type into a delegate at any time. The first prompt of your own takes it
over: its caller is told, and can send it nothing more. Close its pane and its
session ends, as with any pane.

Quit Beam and they carry on. When it opens again, delegates started meanwhile
have their panes. The exception is a new delegate you have to allow: with Beam
closed there is nobody to ask, and the agent is told so.

## Your rules

Agents > Edit Agent Rules… opens `~/.config/beam/agents.md`, written with Beam's
defaults the first time. It starts with the limits, which Beam enforces:

```
---
agents: claude, codex, antigravity   # who may be asked
depth: 2                             # a delegate may ask one more, no further
open: 3                              # delegates open at once, whoever asked
confirm: always                      # ask the user first: always, first (per workspace) or never
---
```

- `confirm: first` asks before the first delegate in each workspace, then
  allows the rest until Beam quits.
- `depth: 1` stops delegates asking anyone themselves.
- A line Beam cannot read keeps its default, so a typo never lifts a limit.

The rest of the file is for the agents: who is good at what, which model and
effort suit a task, when to ask, how to write a brief. The agent that asks, or
hands over, picks the model and effort by it, and what it leaves out is your own
default. Name a model there to have it used. Agents read it each time they think about asking, so an edit
counts from the next ask, in panes already open too. Beam gives it to them as it
is, and enforces none of it.

## What a delegate may do

A delegate starts as if you had typed its command in that folder, with your own
settings for that agent. Beam never adds an option that skips permissions, so a
delegate asks you for whatever it would have asked you for anyway. If you have
set an agent to skip permissions everywhere, it skips them as a delegate too.

The one question Beam answers for you is Antigravity's, whether to trust the
folder: a delegate starts where its caller already works, so Beam trusts that
folder for that session. Nothing is saved in Antigravity's settings.

It works in the same folder as its caller, on the same files. The default rules
tell agents that only one writes at a time, but nothing enforces that. Each
delegate is a whole second agent, and counts against that agent's own plan or
usage.

## How it works

Turned on, each agent Beam starts is given one more option: an MCP server,
`beam mcp`, the helper inside Beam.app. It has six tools:

| Tool | What it does |
|---|---|
| `agents` | Who can be asked, which delegates are open, and your rules |
| `ask` | Starts an agent on a prompt and waits for its answer, or sends a follow up to one already asked |
| `wait` | Waits for a delegate's answer, or until it needs you |
| `read` | A delegate's screen as text |
| `close` | Ends a delegate and closes its pane |
| `handoff` | Starts an agent on a brief, and leaves it the work |

An agent reaches only the delegates it asked for, never your other panes. Answers
come from the delegate's own hooks, not from reading its screen, and
[beamd](sessions.md) keeps track of who asked whom.

Beam writes nothing to `~/.claude`, `~/.codex` or `~/.gemini`. Turned off, a new
agent gets no server, no option and no extra process.

An agent you type yourself is included in zsh. In another shell, pass it the
option:

```sh
claude --mcp-config "$BEAM_CLAUDE_MCP" --settings "$BEAM_CLAUDE_SETTINGS"
codex -c "$BEAM_CODEX_HOOKS" -c "$BEAM_CODEX_MCP"
agy --add-dir "$BEAM_AGY_DIR" --settings "$BEAM_AGY_SETTINGS"
```

## Known limits

- An agent that asks before it uses a tool asks before it uses Beam's too, the
  first time. In Claude Code, "don't ask again" settles it for that folder.
- Claude Code or Codex, new to a folder, may first ask whether to trust it, and
  Codex asks once to trust Beam's hooks (press `t` in `/hooks`). Until you
  answer, the delegate reports nothing. Its caller is told after half a minute.
- Say no to a permission in a Claude Code delegate's pane and its caller goes on
  waiting: Claude Code does not report a no. Type what it should do instead, and
  that answer goes back to the caller, or close the pane.
- Claude Code moves a call that lasts over two minutes to the background, and
  picks up the answer when it comes.
- Beam refuses an effort an agent does not have, but cannot check a model's
  name. Antigravity starts on your default when it does not know one, and says
  so in its pane.
- A prompt or brief can be 64KB at most, and an answer is cut at 32KB. Use a file
  for more.
- After the Mac restarts, a delegate's pane resumes its conversation as an
  ordinary pane: who it worked for is not kept.
- Gemini and Kimi cannot ask or be asked yet.
