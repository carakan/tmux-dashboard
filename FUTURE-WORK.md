# Future work

Features observed in the sibling plugins while reviewing them for ideas, kept
here instead of half-built. Each entry says what the other project does, why
it is worth copying, and where it would land in this repo. Nothing here is
promised; the list is a backlog, ordered by value per unit of risk.

## From zazencodes/tmux-agent-plane

1. **Published-signal state instead of screen scraping.** Its per-kind adapters
   read each CLI's own store (Claude/Codex session files, publisher JSON that
   opencode/pi plugins write, Grok's leader socket, fx's `sessions --json`)
   and derive working/blocked/idle plus a blocked `detail` from it, instead of
   inspecting the pane. Here the state inference is a capture-pane heuristic
   with a sidecar contract in front. Copy: extend the sidecar contract to a
   v2 `state<US>detail` and add adapters that read omp transcripts (the todo
   replay already parses them: doing→working, a question→ask) and, later,
   Claude/Codex session files; keep the heuristic as the fallback.
2. **Roster and pending restore across tmux server restarts.** It keeps a
   roster of every agent window and, when the tmux server dies, turns it into
   a pending restore the status bar offers (`↺ N`); nothing restores until
   asked. Here `agent-hub.sh snapshot/restore` covers the layout but only by
   hand and only within one server. Copy: persist a roster line per agent
   pane (session, window, cwd, kind, name) in the snapshot cache and offer a
   restore action when the recorded panes are gone.
3. **Task definitions on the pane.** Its background tasks store name, folder,
   command, starter and start time as tmux pane options with `remain-on-exit`,
   so the registry survives cache loss and finished tasks keep their exit
   status. Here the registry lives in `$XDG_CACHE_HOME/tmux-fzf-tasks` and a
   lost cache loses the registry. Copy: write `@tmfzf-task` on the pane at
   `tasks.sh add` and rebuild from live panes when the file is missing.
4. **Off-screen transition notices.** It shows the latest done/blocked
   transition on every open sidebar for five seconds and sends desktop
   notifications when the agent finishes off screen. Here a finished turn is
   only visible by looking. Copy: a watcher is against this repo's grain, so
   the cheap version is a transition line in the board TUI's history panel,
   fed by diffing consecutive snapshots' STATUS blocks.
5. **Agent names and auto-naming.** It gives every agent a stable kebab-case
   name (spawn-time, `rename self`, or a small background model) and marks the
   caller in its own list. Here agents are addressed by kind and directory.
   Copy: a `@tmfzf-name` pane option plus `agent-hub.sh name`, and the
   contract already carries the agent pid to bind it to a process.
6. **Cleanup proposals.** Its `clean` workflow has a background agent propose
   which sessions and tasks are finished, with reasons, and a human approves
   the list. Here cleanup is a blunt sweep of dead panes and empty sessions.
   Copy later, once names exist, as an opt-in menu action.
7. **Hidden-window pre-sizing.** It resizes hidden windows to the layout they
   will be shown at, so moving between agents resizes nothing. A fit concern
   for the picker users feel most; copy into `agent-hub.sh focus` or the
   switcher if resize jank ever shows up in issues.

## From samleeney/tmux-agent-status

8. **Hook-pushed state.** Its Claude/Codex/Devin integrations are hooks that
   write the status files from the agent's own lifecycle events — no scraping
   at all. This repo borrows the sidecar contract but still writes most state
   by inference. Copy: ship optional hooks (`SessionEnd`, `Stop`,
   `Notification`) that write the same `.status`/`.tasks` sidecars, so agents
   with hooks never depend on the heuristic.
9. **Unread-completion inbox.** Completions stay in a persistent inbox until
   acknowledged, separate from live status. Copy: a `done` counter file per
   session and a menu entry that lists and clears it.
10. **Wait/park triage with window scope.** Its wait and park modes are
    per-window and survive pane swaps; this repo has parked/wait sidecar files
    but no window-scoped wait. Copy into `agent-hub.sh wait` if the flat
    session-keyed files ever misfire.
11. **Remote tmux sync.** It syncs status over SSH sessions
    (`update-remote-status.sh`). Out of scope until someone runs agents on a
    remote server; the sidecar contract already travels with the files.

## From junegunn/fzf

12. Nothing structural: the option-sharing and `FZF_DEFAULT_OPTS` guidance
    this repo documents is all fzf exposes that is useful here. Re-check only
    when fzf adds a native agent-aware feature.

## From C0rWin/paneboard

A Go daemon-plus-popup ("an inbox for the coding agents running in your
tmux") that reads the transcripts agents already write to disk — no hooks, no
wrappers — and shows status, plan, cost, git and PR state per session. It is
not vendored here: the port is a re-implementation in this repo's bash/rust
grain, event-driven and read-only like everything else. Entries 13–20, value
per risk first; 13 gates 20.

13. **Transcript-derived state, plan and progress.** Its per-agent adapters
    (omp, claude, opencode, pi) derive status, the agent's plan with the
    current step, the tool running now, the last reply, subagents and cost
    from the transcript on disk, pick up sessions running before install, and
    show `unknown` with the unrecognized record types instead of guessing
    when a format changes. Worth copying: this repo's state is a
    capture-pane heuristic with a sidecar in front, and entry 1 wants exactly
    this published signal — paneboard is a working reference parser, and its
    omp adapter reads the same todo replay the tasks lines already parse.
    Copy: extend the sidecar contract to a v2 `state<US>detail` written by
    adapters, keep the heuristic as the fallback, and let the board show plan
    and progress from the detail field.
14. **A stuck state with process judgment.** It separates stuck from working:
    a tool call with no result for too long, three tool errors in a row, a
    model gone silent — and a long tool call is judged by its processes: one
    still using CPU stays working, one with no CPU and no network for ten
    minutes is stuck. Worth copying: today a hung build and a busy build both
    wear ⣽, and a silently dead agent reads as working until its sidecar
    expires. Copy: the snapshot already forks for the capture; add a CPU and
    network check over the pane's process tree (`ps`) plus a re-skinable
    stuck glyph in both halves.
15. **Collision and leftover-work marks.** It warns when two agents edit the
    same file, even from different worktrees of one repository, and marks —
    or escalates to "needs you" — a finished session that left work
    uncommitted or unpushed. Worth copying: a fresh ✓ today means "a turn
    ended", not "a turn ended safely"; a dirty tree under a done mark hides
    work that will be lost. Copy: `git status --porcelain` plus ahead/behind
    per agent pane at snapshot time, a set intersection across panes for
    collisions, and a ⚠ suffix on the done glyph (or a done→ask escalation
    behind an opt-in) from the same data.
16. **Scrollback search across every pane.** `f` greps the scrollback of all
    panes and jumps to the match in copy mode. Worth copying: the pickers
    search names and commands, never what the agents printed — "which pane
    said that error" is manual today. Copy: a scripts/search.sh that fzf-greps
    `capture-pane -p -S -<n>` across panes and on pick switches the client and
    searches forward in copy mode; a menu entry and a key, no daemon.
17. **Per-session snooze.** `z` mutes a session for half an hour or a stated
    duration; snoozed sessions drop out of the notifications and the counters
    until the deadline. Worth copying: an agent parked on purpose still counts
    in the segment and still rings. Copy: an expiry timestamp in a cache file
    next to the sidecars (its snoozes.json is the shape), honored by the
    tree, the segment and the notification hooks exactly like parked.
18. **Broadcast replies to marked sessions.** `space` marks sessions, `r`
    writes one message to all of them; a session with a dialog open or a
    half-typed draft is skipped and stays marked so nothing is answered by
    accident. Worth copying: agent-send.sh addresses one agent, so answering
    four waiting agents is four trips. Copy: a multi-target agent-send.sh plus
    board-side marking; the draft-skip rule ports as-is — read the pane's
    input before sending.
19. **Phone push on the transitions that matter.** It pushes over ntfy or
    Telegram when a session needs attention. Worth copying: the desktop
    notification path (alert-silence → tmux-bell-notify) covers silence only;
    a finished agent three rooms away rings nothing. Copy: a scripts/push.sh
    reading an ntfy topic or a telegram token and chat from the tmux
    environment, called from the same hook that fires the desktop
    notification — event-driven, no polling.
20. **Cost and waiting reports.** `paneboard report [day|week|Nd]` breaks
    cost, tokens, time spent waiting for the human and stuck counts down by
    agent and repository, and lists the questions agents asked more than once
    with where they came from and the last answer sent. Worth copying: quota
    covers provider limits only; the agentic-work costs (wall time, waiting,
    repetition) are invisible. Copy: an agent-hub.sh report over the MRU log
    plus the transcript adapters of 13; the repeated-question mining needs
    those adapters, hence last.

## From C0rWin/paneboard — UI pass (evaluated)

The UI sweep after 14 and 16 landed: what of paneboard's dashboard
(`view.go`, `theme.go`) was cloned into this repo now, and what was
evaluated and left on the shelf. Cloned, because it was cheap and parity
-safe in both halves (bash `.pane-render`, rust `tmfzf-board`):

- **Attention-first ordering.** paneboard's counters lead with ⚠ stuck and
  ❓ needs-you before the working glyph; the status segment here now leads
  with stuck and ask the same way instead of running-first.
- **The stuck vocabulary.** ⚠ in bold red (re-skinable like every other
  glyph, `TMUX_FZF_GLYPH_STUCK` / `TMUX_FZF_COLOR_STUCK`), matching
  paneboard's stuck color role, wired into tree, flat lists, legend,
  session lines, the segment and the board — entry 14's state, not a new
  one invented here.

Evaluated and deferred, with reasons:

- **Automatic dark/light theme** (`theme.go`'s `HasDarkBackground()` and
  the two palettes). Deferred: this repo's colors arrive as ANSI codes
  through the tmux environment, and a tmux status script cannot ask the
  client terminal for its background without an OSC round trip tmux does
  not proxy; the `TMUX_FZF_COLOR_*` table already covers every role the
  palettes override.
- **Header totals** (cost and tokens summed, closest-to-limit named in the
  header). Deferred: the numbers come from transcripts, so the header is
  gated on 13; the status segment already carries the per-state counts the
  header would otherwise summarize.
- **The progress mini-bar** (`miniBar(done, total)` from the plan).
  Deferred: same gate — it draws the todo replay, which is 13's detail
  field, not the capture heuristic's.
- **The PR marker** (`prMark`, open/merged badges). Deferred: it needs a
  `gh` call per repo pane; the git badges here already cover branch and
  dirtiness, which is what the tree shows today.
- **The age column** (seconds since last activity). Deferred: honest ages
  need transcript or sidecar mtimes; a wall-clock guess next to a spinner
  would be the one column this repo could not trust.
- **The 40%-of-terminal list width** (`listWidth`). Not copied: the
  picker geometry already belongs to `.envs` and the pinned `--tmux`
  options, and a second owner would fight the first.