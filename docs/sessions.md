# Sessions that survive quit

Quitting Beam, or Beam crashing, leaves every shell and agent running.
Relaunching puts each pane back exactly as it was: the same process, the same
screen, the same scrollback.

## Shape

```
Beam.app                          beamd                        session
 Ghostty surface (pane P)          one per user, on demand       login shell, agents
   pty  <->  beam-attach  <------>  session P: pty master  <-->  pty slave
             (C byte pump)          + libghostty-vt terminal
 DaemonClient  <-- control -------> sessions, latest agent report per pane
 beam hook (agent hooks)  -- report --^
 a viewer  <-- view (framed) ------> the same session, at the session's size
```

- **beamd** (`Contents/Helpers/beamd`, Swift) owns every pane's pty and keeps
  its screen in a headless libghostty-vt terminal fed with all of the session's
  output. It knows nothing about workspaces, and of agents only what it is
  told to pass on. It serves any number of clients at once.
- **beam-attach** (`Contents/Helpers/beam-attach`, C) is the command each
  Ghostty surface runs. It puts its own tty in raw mode and pumps bytes between
  that tty and the session, so Ghostty renders, encodes keys and answers
  queries exactly as it would for a plain shell.
- **Beam** decides what a pane runs and when a session ends. libghostty-vt
  never enters `Beam`, and GhosttyKit never enters `beamd`.

## Lifecycle

**Daemon.** One socket, `$TMPDIR/beamd-<protocol version>.sock`, mode 0600
(read from the environment: Foundation's temporary folder ignores `$TMPDIR`).
At launch Beam connects to it. If nothing answers, Beam binds and listens on
the path itself, then spawns beamd in its own session with that listening
socket as an inherited descriptor. Connections queue in the kernel until beamd
accepts them, so there is no readiness wait. beamd exits once it has no
sessions and no Beam connected. A new protocol version means a new socket
path, so a newer Beam never talks to an older beamd; that older beamd's
sessions keep running until they end, unseen.

**One Beam.** beamd serves every control connection it is given, so a second
Beam on the same beamd would hear what the first hears. It would also end
every session its own state file does not name, which are the first one's. So
before it starts its terminal engine, Beam takes an exclusive `flock` on
`beam-<protocol version>.lock` beside the socket and writes its process ID
there (`InstanceLock`). A Beam that finds the lock held brings the holder
forward and exits. The kernel drops the lock however the holder ends, and
the file is opened close-on-exec so beamd, which outlives Beam, never keeps
it. If the lock cannot be taken at all, or its holder is not a running app,
Beam starts anyway: not opening is the worse failure.

**Create and attach are one step.** A surface runs `beam-attach`. It sends
beamd its pane ID (`BEAM_PANE_ID`), window size, working directory and whole
environment. If the session exists it attaches; if not, beamd creates it by
spawning `$SHELL` as a login shell (argv[0] `-zsh`) in a new session with the
pty as its controlling terminal, with exactly that environment and directory.
beamd forks, and the child calls `setsid` and takes the pty with `TIOCSCTTY`
before it execs, as Ghostty does: `posix_spawn` opens files before it starts
the session, so its child never gets a controlling terminal, and without one
Ctrl+C, Ctrl+Z and resizes reach nobody. beamd keeps its own slave descriptor
open until the child has started (closing it first resets the window size to
0x0) and sets `IUTF8`, as Ghostty does.
beam-attach already runs under the `/usr/bin/login -flp` that Ghostty wraps
every macOS command in, so the environment is a login one and carries
Ghostty's `TERM`, `TERMINFO` and `GHOSTTY_RESOURCES_DIR`. Agent commands are
still typed through the surface's `initial_input`, which reaches the session
through the pump.

**Clients.** A session has at most one pane's terminal, attached through
beam-attach, and any number of viewers. A newer terminal for the same pane
replaces the older one. A viewer is a client with no terminal of the
session's size, a phone for one: it opens a `view` connection, is told the
size, and draws the session at that size. A view attaches to a session that
runs and never starts one: a view of a pane with no session is sent `ended`
and closed. A session can also be started with nobody attached, by `create`
on a control connection, which carries what beam-attach would have sent and
what the pane would have typed.

**Size.** A pty has one size, so one client owns it. The first client to
attach to a session nobody owns takes it, and after that it changes hands
only by a claim: a `claim` frame from a viewer, or `claim(pane)` on a control
connection for the pane's own terminal. It is never inferred from input: a
terminal writes a focus report by itself, and that reads as typing. The size
stays as it is when its owner leaves. A viewer that only observes never owns
it, and nothing it sends is taken.

No client sizes a session past 2000 columns by 1000 rows: whatever it asks,
beamd takes it as that. A size can be written as 65535 by 65535 and beamd's
terminal keeps eight bytes a cell, so the grid one client asked for would
otherwise cost every session its beamd.

A pane's terminal is live while its grid, columns and rows, is the session's.
Otherwise it is held: sent nothing, and nothing it writes is taken. When the
sizes meet again it is given the screen, as on an attach. A viewer is always
sent the session at the session's size, with each change of size in its
place among the output.

**Back pressure.** Only a pane's terminal holds the pty back: once it has a
megabyte of output still to take, beamd stops reading the pty until it has
taken it, and whatever is printing waits. A viewer is never worth a stall. One
that falls a megabyte behind, past what was still to be sent of its replay,
is closed with no `ended` and comes back to a replay, which it can bound to
the screen and so many rows above it.

**Replay.** When a pane's terminal attaches and takes the size, which it does
unless a viewer owns it, beamd resizes the session's pty and terminal to the
client's size first, so the agent redraws once at the right size. Then it
writes: a full reset (clearing the screen and scrollback, which also wipes the
"Last login" line `login` printed for beam-attach), then the formatter's VT
output of the terminal (scrollback, styles, modes, scrolling region,
tabstops, kitty keyboard flags, pwd as OSC 7, cursor), then OSC 4 for any
palette entry an app changed, then the title, then the terminal's unfinished
escape sequence if a read ended inside one, then live output. The formatter's
own palette option writes all 256 entries, which would replace Beam's theme,
so it stays off. beamd's terminal clusters graphemes (mode 2027) by default,
as a pane's does, so both agree on how wide an emoji is and the replayed
cursor lands in the pane's column. beamd handles a session's reads and its
attach on one serial queue, so no output falls between the replay and the
stream. Replayed modes
make Ghostty report its colour scheme and focus straight away; those reports
reach the agent, as they would in a fresh terminal.

A line that wrapped is written whole, so the pane wraps it again and it is
still one line there, reflowing on a resize as it does in beamd's terminal.
The one exception is a screen whose program has turned wrapping off (mode 7):
its modes go out ahead of its rows, where a whole line would pile up in the
last column, so each row goes out by itself.

The formatter writes only the screen in front. While a full screen program
(vim, less, Claude Code) has the alternate screen, the replay carries both:
after the reset come the primary screen's rows, scrollback and cursor, then
mode 1049 on, then the alternate screen as above. So the shell's output is
still there when the program quits. beamd reads the primary screen from a
copy of its terminal, made through a libghostty-vt snapshot and taken off the
alternate screen with mode 1049 off, which leaves the session's own terminal
alone. Those rows are written without the terminal's modes and margins: they
are the program's, not the shell's, and the formatter writes the screen in
front expecting margins that are still unset.

**Queries.** While a pane's terminal is attached and live, Ghostty answers
terminal queries (device attributes, cursor position, size, colours) through
the pump, and beamd drops its own terminal's answers. With no pane attached,
or with the pane held, beamd's terminal answers them, so an agent that
queries the terminal never hangs: device attributes, the cursor position, and
the size in cells and in pixels, which is the session's. A viewer never
answers: a program that hears two answers takes the second for typing. A
program that asked for size reports (mode 2048) gets them from whichever of
the two is answering.

beamd's terminal answers the colour queries (OSC 10 and 11) with the colours
of the client the session is sized for, since that is where it is being read:
a viewer's, when it owns the size and gave its own as it attached, and
otherwise Beam's theme, which beamd is given on a control connection
(`colors`) and keeps for every session. Until it has been given any, those
two go unanswered and the program falls back to its default. Beam does not
send its theme yet.

**Detach.** Quitting Beam or a crash frees the surfaces, Ghostty hangs up
beam-attach, and beamd sees the attach connection close. The session keeps
running. Nothing else detaches a session.

**End.** Beam ends a session when its pane leaves the workspace store
(closing a pane or a workspace), never when a surface is merely freed.
Beam > Quit and End Sessions ends all of them, then quits. When a session's
shell exits on its own, beamd reaps it and closes the attach connection,
beam-attach exits, and beamd sends Beam `ended`, on which the pane closes,
shown or not. Only `ended` closes it, never its terminal's own exit: when
beamd itself dies every terminal exits, and the panes must stay. They then
say the process exited and close on a key, as every pane does under a beamd
too old to be watched. A pane whose shell ended before it reached a prompt or
was typed into stays the same way, or a mistake in a shell's startup files
would close every saved workspace at launch. A viewer is sent `ended` too, so it can tell the end
from a connection that dropped. A client that was being sent output is sent
the last of it before its connection closes.
The end waits for the pane's terminal alone. A viewer that has not taken the
last of the output is kept until it has, or hangs up, and the session is over
and no longer listed meanwhile: one that has stopped reading holds nothing but
beamd itself.

**Restore.** Beam asks beamd for its live sessions before rebuilding panes.
A pane with a live session attaches with no initial input. A pane without one
starts a new session and types its resume command (after a reboot or logout,
every pane takes this path). Live sessions with no pane in
a state file that loaded are ended; if the state file failed to load, they are
left alone.

**Delegates.** A session one agent asked for on another's behalf carries a
`delegation`. Beam watches beamd for them, and splits each in beside its
caller's pane, which then attaches like any other. One that started while Beam
was not running gets its pane at the next launch, before anything is ended.
beamd alone knows which sessions are delegates, so Beam saves nothing about
it: after a reboot a delegate's pane resumes its conversation as a plain one.

**Fallback.** If beam-attach cannot reach beamd, it says so in one line and
execs `$SHELL` as a login shell itself, so the pane still works; that pane
just does not survive quit. If Beam itself cannot reach or start beamd at
launch, or beamd goes away before it answers, every pane runs its shell
directly: agents start without hooks, and quitting asks when a process is
running.

## Protocol

Every connection opens with one frame naming its kind: `u8 kind, u32 length
(little endian), payload`.

| Kind | From | Payload, then |
|---|---|---|
| attach (1) | beam-attach | A `WindowSize` (four little-endian u16: cols, rows, width px, height px), then NUL-terminated: pane ID, cwd, one `KEY=value` per environment variable. Then client frames `input` (2) and `resize` (3); beamd writes raw output back, and closes the connection when the session ends. |
| control (4) | Beam, or any other client | A `ControlRequest` as JSON. Every message after it, both ways, is another control frame. From the client: `list`, `end(pane)`, `endAll`, and where beamd names them, `watch`, `create`, `claim(pane)` and `colors`. From beamd: `sessions([session], supports)` and `report(AgentReport)`, and to a connection that sent `watch`, `started(session)`, `changed(session)` and `ended(pane)`. |
| report (5) | `beam hook` | One `AgentReport` as JSON. beamd closes the connection after it. |
| view (6) | a viewer | A `ViewRequest` as JSON: the pane, the viewer's size, and optionally its colours, the most rows of scrollback to replay, and whether it only observes. Then client frames `input` (2), `resize` (3) and `claim` (7, no payload). beamd sends `resized` (9: the size's eight bytes, then one byte, whether this viewer owns it) first and again whenever either changes, `output` (8) for the replay and everything after it, and `ended` (10) before it closes at the session's end. |

Control messages are framed rather than newline-delimited, so both sides
read every connection with the same frame reader. The framing and the
control and view messages live in `BeamProtocol`, the attach header and the
non-blocking `Writer` both sides send with in `BeamCore`, all with tests.
beam-attach writes the same bytes from C.

beamd reads everything a client sent before it hung up, whether or not it
could still answer: Beam asks for every session to end and quits in the same
breath.

**Sessions as they are listed.** A session in a `sessions` answer, or in
`started` and `changed`, carries its pane, its agent's latest reports, and
then, all optional: its folder, its title, the agent it was made to run, its
size, the kind of client that owns the size (`pane` or `viewer`, absent when
nobody does), and whether `create` made it.

- The folder is where its shell last said it was (OSC 7, OSC 9;9 or OSC 1337
  CurrentDir), as a path. An address is read as a pane's terminal reads it,
  so beamd and the pane name the same folder: it must name its machine, and
  that machine must be `localhost` or exactly what `gethostname` returns. A
  shell reached over ssh therefore changes nothing. Until the shell says, the
  folder is where it started, which is home when the folder asked for has
  gone, and a report the shell takes back means there again.
- The title is what a program last set (OSC 0 or 2), absent until one does.
- `started` is sent after the attach that started the session, so it already
  says the pane owns the size. A session made by `create` starts with no
  owner.
- `changed` is sent a turn of the main queue after the change, and only when
  the listing differs from the one last announced: an agent animating its
  title is announced as where it came to rest. A connection that has not
  taken what it was sent is sent no `changed` until it has, and then one for
  each session that changed meanwhile, as it is listed by then. So a
  `changed` is always the latest listing, and never every step on the way.

**Clients of different ages.** The beamd of an older Beam.app keeps running
after an update, and each side hangs up on a message it cannot read. So no
message changes shape. A `sessions` answer names what this beamd takes beyond
the first three requests (`supports`: `watch`, `create`, `claim`, `colors`,
and `view` for the connection kind), and a client sends nothing else. The
three session events go only to a connection that asked with `watch`. What a
listed session carries beyond its reports is optional, and an older Beam
skips it. A view request skips keys it does not know, and `resized` and
`ended` may grow at their end.

## Agent state

`BEAM_SOCKET` names beamd's socket, so hooks in a session that outlived Beam
still land. beamd keeps the latest `started` report and the latest state
report per session, sends them with `sessions` when Beam connects, and relays
new ones to every control connection. A relaunched Beam therefore shows which
agents finished or are waiting while it was quit. There are no notifications
while Beam is not running. `AgentNotifier` still clears delivered
notifications at launch: the sidebar shows the state then.

## Shell integration

Ghostty injects its shell integration only into a command it recognises as a
shell, and `beam-attach` is not one. Beam adds the zsh injection to the pane
environment itself, as Ghostty does: `ZDOTDIR` points at a bundled
`shell-integration/zsh`, an inherited `ZDOTDIR` moves to
`GHOSTTY_ZSH_ZDOTDIR`, and `GHOSTTY_SHELL_FEATURES` matches what Ghostty sets.
That keeps the OSC 7 working directory, prompt marks (which drive
close confirmation) and titles. bash and fish users get no shell integration
under beamd yet.

The directory `ZDOTDIR` names is Beam's own (`Resources/shell-integration/zsh`
in this repository). Its `.zshenv` first sources Ghostty's, found through
`BEAM_GHOSTTY_ZDOTDIR`, which puts `ZDOTDIR` back and reads the user's files
as before. Then, in an interactive shell, it defines `claude` and `codex` as
functions that run the real program with the arguments Beam adds when it
types the command itself (`AgentHooks.typed`), so an agent typed by hand
reports its state too. They are defined before the user's own files run: a
function of the user's with the same name replaces them, and that function
can pass `--settings "$BEAM_CLAUDE_SETTINGS"` or `-c "$BEAM_CODEX_HOOKS"`
itself. A second zsh started inside the pane has no wrappers, since zsh
functions are not inherited.

The formatter writes no prompt marks, so a replayed idle shell would read as
a running command and ask before closing (with Ghostty's default
`confirm-close-surface`). beamd ends the replay with OSC 133;B when its own
terminal has the cursor at the prompt.

## Known limits

- Prompt marks on replayed rows are not carried, only the cursor's, so
  jumping between prompts does not reach history from before a reattach.
- Bell, clipboard writes and desktop notifications an agent sends while
  detached are dropped.
- Sessions do not survive logout or reboot. libghostty-vt snapshots could
  make the screen survive later; the processes cannot.
- One pane's terminal per session: a second for the same pane replaces the
  first. Viewers are not limited.
- Beam does not yet send its theme, or take the size back for a pane that is
  held. Nothing sends beamd a view yet either.
- An `end(pane)` that reaches beamd before that pane's beam-attach has
  attached finds no session, so the session the attach then creates stays
  until the next launch ends it as an orphan.
- A done state the user looked at before quitting shows again after a
  relaunch (beamd keeps the report), until the pane is looked at again.
- An agent that exits while Beam is quit keeps its pane's command, so the
  next launch without that session (after a reboot) resumes it.
- Quit and End Sessions asks first only for processes running in panes that
  have been shown; sessions of workspaces not yet shown end without asking.
- A Beam older than the lock holds none, so a newer one started beside it
  does not stand down.
- A second Beam that stands down drops the files it was asked to open.

## Testing

- `BeamProtocol`: framing, control and view messages (held to the JSON an
  older Beam and beamd speak).
- `BeamCore`: attach header, who owns a session's size, the
  folder a shell reports, report store, pane environment (zsh injection),
  restore choice (attach or resume), the instance lock.
- `BeamTerminalTests`: libghostty-vt's answers, events and copies.
- `BeamDaemonTests`: the replay through a real libghostty-vt terminal; a
  session with a pane and viewers, over socket pairs on a real pty running a
  shell scripted for the tests; beamd's connections against a daemon in the
  test process, on a real socket.
- By hand, through beam-attach: stream a long Claude Code response, resize
  mid-stream, scroll back, paste an image path, use an IME, Ctrl+C, Ctrl+Z,
  quit and relaunch mid-stream, close a pane, Quit and End Sessions.
- `make bench` runs Beam with its own `TMPDIR`, so it gets its own beamd, and
  ends that beamd's sessions when it is done.
- Memory: beamd's footprint counts toward the 4-pane budget.
