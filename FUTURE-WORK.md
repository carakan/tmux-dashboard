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