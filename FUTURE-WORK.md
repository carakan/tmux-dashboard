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
   **Implemented** for omp as `scripts/.pane-render` +
   `rust/tmfzf-board/src/main.rs`: the transcript adapter derives
   ask/working/done from the session JSONL (an unanswered question reads
   ask, a todo task in progress reads working, a finished turn reads done),
   publishes the pair as the v2 sidecar, and both sidecar readers (the
   renderer and `agent-hub.sh state`) tolerate v2; v1 sidecars and the
   capture heuristic stay the fallback, and a transcript-less or non-omp
   pane falls through unchanged. Pinned by `test/cases/omp-adapter.t.sh`.
   The Claude/Codex session-file adapters remain open.
2. **Roster and pending restore across tmux server restarts.** It keeps a
   roster of every agent window and, when the tmux server dies, turns it into
   a pending restore the status bar offers (`↺ N`); nothing restores until
   asked. Here `agent-hub.sh snapshot/restore` covers the layout but only by
   hand and only within one server. Copy: persist a roster line per agent
   pane (session, window, cwd, kind, name) in the snapshot cache and offer a
   restore action when the recorded panes are gone. **Open** — not implemented.
3. **Task definitions on the pane.** Its background tasks store name, folder,
   command, starter and start time as tmux pane options with `remain-on-exit`,
   so the registry survives cache loss and finished tasks keep their exit
   status. Here the registry lives in `$XDG_CACHE_HOME/tmux-fzf-tasks` and a
   lost cache loses the registry. Copy: write `@tmfzf-task` on the pane at
   `tasks.sh add` and rebuild from live panes when the file is missing.
   **Open** — not implemented.
4. **Off-screen transition notices.** It shows the latest done/blocked
   transition on every open sidebar for five seconds and sends desktop
   notifications when the agent finishes off screen. Here a finished turn is
   only visible by looking. Copy: a watcher is against this repo's grain, so
   the cheap version is a transition line in the board TUI's history panel,
   fed by diffing consecutive snapshots' STATUS blocks. **Open** — not implemented.
5. **Agent names and auto-naming.** It gives every agent a stable kebab-case
   name (spawn-time, `rename self`, or a small background model) and marks the
   caller in its own list. Here agents are addressed by kind and directory.
   Copy: a `@tmfzf-name` pane option plus `agent-hub.sh name`, and the
   contract already carries the agent pid to bind it to a process. **Open** — not implemented.
6. **Cleanup proposals.** Its `clean` workflow has a background agent propose
   which sessions and tasks are finished, with reasons, and a human approves
   the list. Here cleanup is a blunt sweep of dead panes and empty sessions.
   Copy later, once names exist, as an opt-in menu action.
   **Open** — not implemented.
7. **Hidden-window pre-sizing.** It resizes hidden windows to the layout they
   will be shown at, so moving between agents resizes nothing. A fit concern
   for the picker users feel most; copy into `agent-hub.sh focus` or the
   switcher if resize jank ever shows up in issues. **Open** — not implemented.

## From samleeney/tmux-agent-status

8. **Hook-pushed state.** Its Claude/Codex/Devin integrations are hooks that
   write the status files from the agent's own lifecycle events — no scraping
   at all. This repo borrows the sidecar contract but still writes most state
   by inference. Copy: ship optional hooks (`SessionEnd`, `Stop`,
   `Notification`) that write the same `.status`/`.tasks` sidecars, so agents
   with hooks never depend on the heuristic. **Open** — not implemented.
9. **Unread-completion inbox.** Completions stay in a persistent inbox until
   acknowledged, separate from live status. Copy: a `done` counter file per
   session and a menu entry that lists and clears it. **Open** — not implemented.
10. **Wait/park triage with window scope.** Its wait and park modes are
    per-window and survive pane swaps; this repo has parked/wait sidecar files
    but no window-scoped wait. Copy into `agent-hub.sh wait` if the flat
    session-keyed files ever misfire. **Open** — not implemented.
11. **Remote tmux sync.** It syncs status over SSH sessions
    (`update-remote-status.sh`). Out of scope until someone runs agents on a
    remote server; the sidecar contract already travels with the files.
   **Open** — not implemented.

## From junegunn/fzf

12. Nothing structural: the option-sharing and `FZF_DEFAULT_OPTS` guidance
    this repo documents is all fzf exposes that is useful here. Re-check only
    when fzf adds a native agent-aware feature. **Implemented** as
    `scripts/.envs`: plugin defaults are prepended to `FZF_DEFAULT_OPTS` and
    the user's own options appended last (last-occurrence wins), documented
    in the README's Fzf Behavior section.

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
   and progress from the detail field. **Partially implemented** — the v2
   contract and the omp transcript adapter landed with entry 1, and the
   board now renders the published detail: after the state glyph, dimmed
   and ellipsis-cut, on the tree, the pickable rows, the flat list and the
   status segment, and the `working` detail carries a plan-progress
   mini-bar (`▰▰▱▱ 2/5 task`) counted from the todo result's phases. Open:
   the adapters for the other agents (claude, opencode, pi) and the
   `unknown` fallback for unrecognized record types.
14. **A stuck state with process judgment.** It separates stuck from working:
    a tool call with no result for too long, three tool errors in a row, a
    model gone silent — and a long tool call is judged by its processes: one
    still using CPU stays working, one with no CPU and no network for ten
    minutes is stuck. Worth copying: today a hung build and a busy build both
    wear ⣽, and a silently dead agent reads as working until its sidecar
    expires. Copy: the snapshot already forks for the capture; add a CPU and
   network check over the pane's process tree (`ps`) plus a re-skinable
   stuck glyph in both halves. **Implemented** as `scripts/.pane-render` +
   `rust/tmfzf-board/src/main.rs`: `cpu_idle_long` demotes a frozen spinner to
   a re-skinable ⚠ (`TMUX_FZF_GLYPH_STUCK`/`TMUX_FZF_COLOR_STUCK`) when the
   process tree burns no CPU; pinned by `test/cases/pane.t.sh`.
15. **Collision and leftover-work marks.** It warns when two agents edit the
    same file, even from different worktrees of one repository, and marks —
    or escalates to "needs you" — a finished session that left work
    uncommitted or unpushed. Worth copying: a fresh ✓ today means "a turn
    ended", not "a turn ended safely"; a dirty tree under a done mark hides
    work that will be lost. Copy: `git status --porcelain` plus ahead/behind
    per agent pane at snapshot time, a set intersection across panes for
   collisions, and a ⚠ suffix on the done glyph (or a done→ask escalation
   behind an opt-in) from the same data. **Open** — not implemented.
16. **Scrollback search across every pane.** `f` greps the scrollback of all
    panes and jumps to the match in copy mode. Worth copying: the pickers
    search names and commands, never what the agents printed — "which pane
    said that error" is manual today. Copy: a scripts/search.sh that fzf-greps
    `capture-pane -p -S -<n>` across panes and on pick switches the client and
    searches forward in copy mode; a menu entry and a key, no daemon.
   **Implemented** as `scripts/search.sh`: fzf-greps every pane's captured
   scrollback once and on the pick switches the client and searches forward in
   copy mode; menu entry in the default `TMUX_FZF_ORDER`, pinned by
   `test/cases/search.t.sh`.
17. **Per-session snooze.** `z` mutes a session for half an hour or a stated
    duration; snoozed sessions drop out of the notifications and the counters
    until the deadline. Worth copying: an agent parked on purpose still counts
    in the segment and still rings. Copy: an expiry timestamp in a cache file
   next to the sidecars (its snoozes.json is the shape), honored by the
   tree, the segment and the notification hooks exactly like parked. **Open** — not implemented.
18. **Broadcast replies to marked sessions.** `space` marks sessions, `r`
    writes one message to all of them; a session with a dialog open or a
    half-typed draft is skipped and stays marked so nothing is answered by
    accident. Worth copying: agent-send.sh addresses one agent, so answering
    four waiting agents is four trips. Copy: a multi-target agent-send.sh plus
   board-side marking; the draft-skip rule ports as-is — read the pane's
   input before sending. **Open** — not implemented.
19. **Phone push on the transitions that matter.** It pushes over ntfy or
    Telegram when a session needs attention. Worth copying: the desktop
    notification path (alert-silence → tmux-bell-notify) covers silence only;
    a finished agent three rooms away rings nothing. Copy: a scripts/push.sh
    reading an ntfy topic or a telegram token and chat from the tmux
   environment, called from the same hook that fires the desktop
   notification — event-driven, no polling. **Open** — not implemented.
20. **Cost and waiting reports.** `paneboard report [day|week|Nd]` breaks
    cost, tokens, time spent waiting for the human and stuck counts down by
    agent and repository, and lists the questions agents asked more than once
    with where they came from and the last answer sent. Worth copying: quota
    covers provider limits only; the agentic-work costs (wall time, waiting,
    repetition) are invisible. Copy: an agent-hub.sh report over the MRU log
   plus the transcript adapters of 13; the repeated-question mining needs
   those adapters, hence last. **Open** — not implemented.

## From C0rWin/paneboard — UI pass (evaluated)

The UI sweep after 14 and 16 landed: what of paneboard's dashboard
(`view.go`, `theme.go`) was cloned into this repo now, and what was
evaluated and left on the shelf. Cloned, because it was cheap and parity
-safe in both halves (bash `.pane-render`, rust `tmfzf-board`):

- **Attention-first ordering.** paneboard's counters lead with ⚠ stuck and
  ❓ needs-you before the working glyph; the status segment here now leads
  with stuck and ask the same way instead of running-first. **Implemented**
  in `scripts/.pane-render` `render_status` + rust `print_segment`: stuck and
  ask lead the per-state counts in both halves.
- **The stuck vocabulary.** ⚠ in bold red (re-skinable like every other
  glyph, `TMUX_FZF_GLYPH_STUCK` / `TMUX_FZF_COLOR_STUCK`), matching
  paneboard's stuck color role, wired into tree, flat lists, legend,
  session lines, the segment and the board — entry 14's state, not a new
  one invented here. **Implemented** via `TMUX_FZF_GLYPH_STUCK`/
  `TMUX_FZF_COLOR_STUCK` in `scripts/.pane-render`: the ⚠ glyph and color are
  re-skinable like every other mark and wired into tree, lists, legend,
  segment and board.

Evaluated and deferred, with reasons:

- **Automatic dark/light theme** (`theme.go`'s `HasDarkBackground()` and
  the two palettes). Deferred: this repo's colors arrive as ANSI codes
  through the tmux environment, and a tmux status script cannot ask the
  client terminal for its background without an OSC round trip tmux does
  not proxy; the `TMUX_FZF_COLOR_*` table already covers every role the
  palettes override. **Open** — not implemented.
- **Header totals** (cost and tokens summed, closest-to-limit named in the
  header). Deferred: the numbers come from transcripts, so the header is
  gated on 13; the status segment already carries the per-state counts the
  header would otherwise summarize. **Open** — not implemented.
- **The progress mini-bar** (`miniBar(done, total)` from the plan).
  **Implemented** through entry 13's detail field: the `working` detail
  carries a `▰▰▱▱ 2/5` bar and the done/total counts, drawn from the todo
  replay, inside the published detail — a v1/v2 reader that splits at the
  first separator keeps working.
- **The PR marker** (`prMark`, open/merged badges). Deferred: it needs a
  `gh` call per repo pane; the git badges here already cover branch and
  dirtiness, which is what the tree shows today. **Open** — not implemented.
- **The age column** (seconds since last activity). Deferred: honest ages
  need transcript or sidecar mtimes; a wall-clock guess next to a spinner
  would be the one column this repo could not trust. **Open** — not implemented.
- **The 40%-of-terminal list width** (`listWidth`). Not copied: the
  picker geometry already belongs to `.envs` and the pinned `--tmux`
  options, and a second owner would fight the first. **Open** — not implemented.

## From wainmann/agent-manager — candidate features (evaluated, undecided)

The clone lives at `~/development/agent-manager` (a Go TUI over its own
private tmux server). What it overlaps this repo already carries — do not
rebuild: the agent list and its states, `spawn`/`send`/`wait`/`focus`/`close`
(`agent-hub.sh`), the per-agent task lists (`agent-tasks.sh`), the background
task registry (`tasks.sh`), resuming a closed conversation (`revive.sh`), MRU
ordering (`mru.sh`), state and stuck inference, the quota probe. What follows
is what agent-manager has and this repo does not, ordered by value per cost.
Entries 1 and 2 are implemented below; the rest are proposals, not decisions.

1. **Diff review with line comments, sent back as one review round** (their
   `ctrl+r`, `c`, `C`, `d`; docs/usage.md "Diff review"). **Implemented** as
   `scripts/review.sh`: changed files with +/- counts, whole-file context
   preview tinted through delta, per-line drafts in a per-repo cache that
   survives restarts, stable ids an agent can mark handled, and alt-c sending
   the drafts as one numbered prompt. Their scope cycling (uncommitted /
   vs-target / commit / staged) and the side-by-side layout remain the
   expensive second iteration; the repo defaults to the work tree vs HEAD.

2. **Saved prompts** (their Saved prompts; docs/usage.md). **Implemented** as
   `scripts/prompts.sh`: one file per name under the cache, a picker with the
   send history (every send appended, capped, re-sendable verbatim), recency
   ordering from the MRU log, and `save`/`list`/`send`/`quick`/`forget` on the
   shell side. Their `spawn --saved` has no counterpart here: agent-hub's
   `spawn` takes free text already.

3. **Answer without attaching** (their `space` quick-prompt mode). Type a
   message into the selected session's pane while staying in the list.
   Where it lands: `agent-hub.sh send` already types text from a shell; the
   missing piece is an in-picker binding — `alt-s` on the pane and session
   pickers opens `tmux command-prompt` and sends what was typed to the
   selected target. The picker's popup leaves the status line free, so no
   nesting is needed.
   Cost: small. Recommendation: implement. **Open** — not implemented.

4. **Fork a conversation into a new pane** (their `f`; docs/usage.md "Forking
   sessions"). Continue the same conversation in a separate named session,
   sharing the source's directory and worktree.
   Where it lands: `revive.sh` already relaunches with `--continue`; a fork is
   the same launch into a new window while the original lives on. The
   conversation id agent-manager captures is not tracked here, and `--continue`
   per cwd is the closest honest approximation.
   Cost: small-to-medium. Recommendation: later — revive covers the common
   need. **Open** — not implemented.

5. **Worktree spawn** (their worktree sessions: `--worktree`,
   `<repo>-worktrees/<name>`, branch `am/<name>`). Spawn the agent into its
   own git worktree so parallel agents do not collide on one checkout.
   Where it lands: an option on `agent-hub.sh spawn` — `git worktree add`
   plus a spawn in the new path; the lineage graph already records parent and
   child, so the worktree link belongs beside it.
   Cost: medium. Recommendation: later. **Open** — not implemented.

6. **Notifications on ask and stuck** (their Notifications settings). A
   terminal notification when an agent needs you, beyond the pulsing bell
   inside the pickers.
   Where it lands: the status script already runs on tmux's cadence; it can
   diff each pane's state against a cache — the stuck cache directory is the
   natural home — and fire a bell or `notify-send` on a transition into ask or
   stuck, opt-in through `TMUX_FZF_NOTIFY=1`.
   Cost: small-to-medium. Recommendation: later. **Open** — not implemented.

7. **Restart on an empty context** (their `R`). Same name, directory and CLI,
   fresh conversation.
   Where it lands: one more action in revive.sh — kill plus relaunch without
   `--continue`.
   Cost: small. Recommendation: later, bundled with 4. **Open** — not implemented.

8. **Cross-agent shared task list with claims and dependencies** (their
   `task` and `reserve`).
   Where it lands: agent-tasks.sh is per-agent (sidecar or capture). A shared
   registry with claim and dependency edges belongs to agent-hub as the
   coordination home.
   Cost: medium-to-large. Recommendation: later — only valuable once agents
   coordinate through this repo. **Open** — not implemented.

Skipped outright, with reasons: mouse drag-reorder and the foldable group
tree (fzf's mouse is scroll and click at best; a drag handle has no fzf
equivalent), model and effort pickers probed from each CLI at runtime (a
static list plus free input beats a per-CLI probe this repo cannot keep
current), SSH connections (this repo is one tmux server by definition), the
computer-stats footer (the board already carries live state), and theme
symbol modes (the glyph table already re-skins every mark).