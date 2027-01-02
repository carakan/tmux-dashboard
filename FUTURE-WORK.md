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

## From nicknisi/fleet — candidate features (evaluated, undecided)

A shallow clone of `https://github.com/nicknisi/fleet` (v0.33.0): a
single-binary Bun/TypeScript dashboard for agent sessions in tmux. Its state comes from
event hooks — a Claude Code plugin with five events (`hooks/hooks.json`)
plus Codex and pi installers write per-pane `.status` and
`.events.jsonl` files — which a three-layer engine fuses with pane
scraping into a seven-state model feeding a TUI dashboard, a persistent
client-following sidebar, a popup, and a clickable second status row. The
architecture differs from this repo everywhere — a compiled binary and
hook-pushed state versus bash plus an optional Rust board and fzf pickers
deriving state from sidecars, transcripts and capture — but the feature
overlap is large. What it overlaps this repo already carries — do not
rebuild: the agent list and its states including done/ready
(`scripts/.pane-render`), the sidebar (`scripts/agent-hub.sh:198`), the
popup preview (`scripts/.preview-full:54`), the status segment
(`scripts/.status`), hook-less process-table discovery — thirteen agent
kinds at `scripts/.pane-render:756`, more than fleet's ten
(`src/agents/discovery.blood:209`) — NO_COLOR (`scripts/.envs:105`),
revive of dead agent panes (`main.tmux:66`, `scripts/revive.sh`), and MRU
ordering (`scripts/mru.sh`). What follows is what fleet has and this repo
does not, ordered by value per cost. All ten are proposals, not decisions.

1. **Pane-title state hints.** Fleet's detection manifests carry title
   rules matched against `#{pane_title}`: Codex's `Action Required`
   retitles read permit and a braille title prefix reads busy, and since
   the title rides the fast `list-panes` cycle it lands in ~500ms without
   a scrape (README "Hook-less agents", "Three-Layer State Engine"). This
   repo never reads `#{pane_title}` — no hit in `scripts/.pane-render` or
   the Rust board — so a CLI that signals by retitling is caught only by
   the slower capture path. Where it lands: add `#{pane_title}` to the
   pane-list fetch and map known title patterns to ask/running hints that
   expire exactly like the sidecar hints do
   (`scripts/.pane-render:284`). Cost: small. Recommendation: later.
   **Open** — not implemented.

2. **State-gated send and kill with target revalidation.** Fleet's send
   refuses sessions sitting on a permission prompt, a question or dead,
   rechecks the target's identity, lifecycle and screen at submission and
   retains the draft on failure (`src/cli/send.blood:31`, README "Send
   Mode"); kill reaps only finished, idle or dead panes and cancels when
   the confirmed target disappeared or respawned (README "Kill Session").
   Here `agent-hub.sh send` types whatever it is handed
   (`scripts/agent-hub.sh:112`) and the pane picker's kill acts with no
   state check and no confirm (`scripts/pane.sh:64`). Where it lands:
   `cmd_send` consults `cmd_state` first — refuse on ask/stuck/running
   with a `TMUX_FZF_SEND_FORCE=1` override so orchestration scripts keep
   working — and the picker's kill confirms on any non-done state.
   Cost: small. Recommendation: later. **Open** — not implemented.

3. **Urgency-ordered agent navigation.** Fleet's `n` / `fleet next`
   sorts the needs-attention agents by state rank — permit, then question,
   then ready — and cycles through them from the current pane
   (`src/cli/next.blood:4`). Here `M-j`/`M-k` cycle agents in the server's
   own pane order (`scripts/agent-nav.sh:1`), so the most-stuck agent is
   as many hops away as the quietest; the attention rank the segment
   already uses (`scripts/.pane-render:1616`) is not applied to
   navigation. Where it lands: order `agent-nav.sh`'s candidate list by
   that rank, or add an `agent-hub.sh next` that jumps to the most urgent
   unvisited agent, leaving the M-j/M-k pair spatial. Cost: small.
   Recommendation: later. **Open** — not implemented.

4. **Acknowledge: looking at an agent clears its attention.** A fleet
   ready agent drops to idle the moment you see it — by switching to it,
   clicking its dashboard row or status chip, reaching the pane through
   tmux itself (a `pane-focus-in` hook), `fleet ack`, or the `✕ clear`
   chip that dismisses every ready agent at once — and an `Acknowledged`
   event stops a lagging hook re-asserting ready
   (`src/state/acknowledge.blood:8`, README "Acknowledge"). Nothing here
   acknowledges: done becomes ready purely on a timer
   (`TMUX_FZF_DONE_SECS`, `scripts/.pane-render:508`) and a pane you have
   already looked at keeps counting until the window lapses. Where it
   lands: the `after-select-pane` hook already fires on every focus
   (`main.tmux:56`); have it touch a per-pane ack cache that the tree,
   segment and board honour like parked expiry. Cost: small-to-medium.
   Recommendation: later. **Open** — not implemented.

5. **A scriptable observation contract.** Fleet's observe verbs (`list`,
   `status --json`, `watch --jsonl`, `capture`, `wait`) are a stable
   read-only surface: one selector grammar (`%pane`, `@window`,
   `session:win`, `session`) across all of them, a versioned JSON
   envelope with explicit outcomes (ok, no_agents, no_match, ambiguous,
   stale_data, tmux_unavailable), numeric exit codes including 124 on
   `wait` timeout, and `wait --state X --any --timeout` blocking on a
   predicate across several targets (README "Scripting & JSON API"). Here
   `agent-hub.sh list/state` are human text, the snapshot is TSV, and
   `cmd_wait` blocks a single pane until it is not running and exits 1 on
   timeout (`scripts/agent-hub.sh:120`). Where it lands: `--json` on
   `state`/`list` printed with pure bash (this repo adds no jq
   dependency), `cmd_wait` widened with state predicates and multiple
   targets exiting 124 on timeout, and a watch loop diffing sidecar mtimes
   into change lines. Cost: medium. Recommendation: later.
   **Open** — not implemented.

6. **Provenance: why this state.** Fleet's `d` overlay (and
   `fleet explain`) prints the fused decision — hook, discovery and scrape
   candidates with their ages, the winning source, the matched rule id,
   decision timestamps, whether the working timeout fired — rendered from
   the last refresh without re-scraping (README "Keybindings"). This
   repo's inference stack is deeper — sidecar precedence
   (`scripts/.pane-render:1021`), the transcript adapter, the capture
   heuristic, CPU-judged stuck (`scripts/.pane-render:1106`) — but the
   only user-visible trace is `TMUX_FZF_DBG_STUCK`; when the segment says
   stuck or ask, nothing says which layer decided. Where it lands:
   `agent-hub.sh why <pane>` printing the decision path — which layer won,
   the sidecar mtime and its expiry, the last transcript event, the CPU
   samples the stuck check already caches (`scripts/.pane-render:929`).
   Cost: medium. Recommendation: later. **Open** — not implemented.

7. **Clickable status entries.** Fleet's status row binds
   `MouseDown1Status` and `MouseDown3Status` in the root table to
   `fleet switch` / `fleet ack`, using tmux's `#{mouse_status_range}` to
   know which chip was hit — left-click jumps to the agent, right-click
   acknowledges it in place, a `✕ clear` chip dismisses every ready chip
   and a `☰` button opens the sidebar (`src/cli/statusline.blood:51`,
   README "Tmux Status Bar Integration"). This repo's segment is plain
   text with no mouse binding anywhere in `scripts/` or `main.tmux`. Where
   it lands: guarded root `MouseDown1Status`/`MouseDown3Status` bindings
   that resolve `#{mouse_status_range}` against the segment's own layout
   and jump or ack the matching pane. Cost: medium. Recommendation:
   later. **Open** — not implemented.

8. **Repo grouping of sibling worktrees.** Fleet's `g` toggles a view
   grouping agents that share a git common dir under one repo header
   instead of by tmux session, keeping the cursor stable across the
   regroup (`src/state/repo_groups.blood`); the JSON git object carries
   `repoId` and `repoSiblingCount` for the same data (README "Scripting &
   JSON API"). Here git badges are per pane — branch and dirtiness from a
   per-repo cached git call (`scripts/.pane-render:1170`) — and the tree
   groups by session and window only, so a worktree fleet reads as
   unrelated rows. Where it lands: an optional grouping key on the tree
   and the board keyed on the git common dir, reusing the per-repo cache;
   it shares its data source with the open collision entry (15 above).
   Cost: medium. Recommendation: later. **Open** — not implemented.

9. **Listening ports per agent.** Fleet runs `lsof` per pane pid on its
   slow tick and shows a `⌁3000` chip in the preview
   (`src/state/refresh.blood:212`, README "Preview Pane"). Nothing here
   maps a pane to the port it serves. Where it lands: one `lsof` per
   unique pane pid on the slow path only, surfaced in the preview header
   or the agents contract's detail field. Cost: small. Recommendation:
   later. **Open** — not implemented.

10. **User-tunable detection rules.** Fleet ships each agent class's
    screen rules as an ordered first-match-wins manifest and lets a user
    drop `~/.config/fleet/detection/<agent>.json` that inherits a
    built-in via `extends` and applies append/replace/disable operations
    keyed on stable rule ids; a bad regex warns and is dropped, detection
    never throws (README "Custom detection", `src/state/detection.blood`).
    This repo's capture heuristic is hard-coded bash — the `TMUX_FZF_*`
    knobs re-skin glyphs and colours but no rule is editable. Where it
    lands: an optional rules file consulted by the capture fallback layer,
    append/disable by id, parsed with awk so no jq dependency. Cost:
    medium. Recommendation: later, and only once an undetected pattern
    actually shows up in issues. **Open** — not implemented.

Skipped outright, with reasons: the Bun single-binary rewrite and
marketplace install (architecture, not a feature — this repo is bash plus
an optional Rust board with a `TMUX_FZF_NO_RUST` fallback, wired by TPM);
the per-CLI hook installers (`fleet install`, `install codex`,
`install pi` — this repo installs no hooks into CLIs; the open
hook-pushed-state entry (8 above) is where fleet's `hooks/` would land,
and its five-event set, atomic status writes (`hooks/lib.sh:31`), the
`stop_reason` tool_use/end_turn split (`hooks/stop.sh:11`) and the
notification sub-type split (`hooks/notification.sh:19`) are reference
material for that entry, not a feature of their own); hook-less discovery
(already here and broader — thirteen agent kinds at
`scripts/.pane-render:756` against fleet's ten at
`src/agents/discovery.blood:209`, found by a process-tree walk with no
manifest to maintain); the sidebar, popup and status row (covered by
`scripts/agent-hub.sh:198`, `scripts/.preview-full:54` and
`scripts/.status`; fleet's client-following sidebar and sub-48-column
reflow are refinements, and `.envs` already adapts the picker layout to
the invoking client's geometry, `main.tmux:36`); the header summary strip
(the segment is the same per-state counts, `scripts/.status:1`); the
three-minute working timeout (a wall-clock version of the CPU-judged
stuck check at `scripts/.pane-render:1106`, which is strictly sharper);
auto dark/light theme (already an open entry in the paneboard UI pass —
fleet's only new datum is that on macOS
`defaults read -g AppleInterfaceStyle` (`src/terminal/theme.blood:387`)
reads the system appearance with no OSC round trip, the exact blocker that
entry recorded); the notification refinements — silent toasts,
focused-pane suppression, once-per-transition re-arm, `@fleet_bell` off
by default (inputs to wainmann entry 6 and paneboard entry 19 above, not
new features); agent and session naming (entry 5 above is open and
`scripts/agent-hub.sh:432` already derives a window name via `claude -p`;
fleet's `R` rename and auto-name detail column add nothing beyond it);
passthrough mode (the same gap as wainmann entry 3 above — answering
without attaching — and fleet's LIVE keystroke echo is a richer take on
it; the command-prompt shape is this repo's grain); orphan status-file
reconcile (`fleet reconcile` — sidecar expiry already neutralises orphans
at `scripts/.pane-render:284` and `scripts/cleanup.sh` sweeps dead panes
and empty sessions; what is left is disk hygiene, not correctness); a
doctor command (the wiring is self-healing — per-event hook guards at
`main.tmux:56` — and every failure mode is visible: a missing segment, an
unbuilt board); a theme palette file (the `TMUX_FZF_COLOR_*` and
`TMUX_FZF_GLYPH_*` table re-skins every role); NO_COLOR (honoured at
`scripts/.envs:105`); and the empty-state distinctions, scroll indicators,
hover underlines and spinner animation (fzf and the board already carry
them, or they are chrome this repo's pickers do not have).

## From gavraz/recon — candidate features (evaluated, undecided)

A shallow clone of `https://github.com/gavraz/recon` (v0.7.0): a single
Rust binary (ratatui + crossterm) that manages Claude Code sessions in tmux
— a table dashboard, a tamagotchi pixel-art view, and the verbs `launch`,
`new`, `resume`, `next`, `json`, `park`/`unpark` and `config`
(`src/cli.rs:14`). It polls every 2 seconds (CLAUDE.md) and derives
everything from three reads: `tmux list-panes` plus `tmux capture-pane` for
state (`src/session.rs:1124`), `~/.claude/sessions/{PID}.json` for the
process-to-session join (`src/session.rs:465`), and
`~/.claude/projects/*/*.jsonl` for tokens, model and timestamps
(`src/session.rs:706`). The architecture differs from this repo everywhere
— one compiled binary scraping the pane versus bash plus an optional Rust
board and fzf pickers deriving state from sidecars, transcripts and capture
— and it is Claude-only: a pane counts as an agent when its command is
`claude`, a version number or `node` (`src/session.rs:1233`), while this
repo walks the process tree for thirteen agent kinds
(`scripts/.pane-render:756`). What it overlaps this repo already carries —
do not rebuild: the agent list and its states (`scripts/.pane-render`), the
capture heuristic with claude's spinners and "esc to interrupt"
(`scripts/.pane-render:226`) and the ask vocabulary
(`scripts/.pane-render:232`), git branch and dirtiness badges
(`scripts/.pane-render:1168`), the sidebar (`scripts/agent-hub.sh:198`),
the popup preview (`scripts/.preview-full:54`), the status segment
(`scripts/.status`), revive of closed agents with `claude --continue`
(`main.tmux:66`, `scripts/revive.sh:77`), the layout snapshot/restore
(`scripts/agent-hub.sh:360,373`), MRU ordering (`scripts/mru.sh`), window
naming (`scripts/agent-hub.sh:432`), and the popup-verb tmux.conf ships
(this repo: the launch key at `main.tmux:40`). What follows is what recon
has and this repo does not, ordered by value per cost. All five are
proposals, not decisions.

1. **Per-agent context usage, model and effort.** recon parses each live
   session's JSONL for `message.model`, the effort level and the cumulative
   input/output tokens (`src/session.rs:706`, incrementally from the
   previous file size), maps the model id to a display name and a per-model
   context window (`src/model.rs:31,50` — a table synced from Anthropic's
   models overview, 1M versus 200k per model, not per tier), and renders
   the ratio as `45k / 1M` coloured yellow past 75% and red past 90%
   (`src/session.rs:122`; the view mode draws it as a per-agent context
   bar, `src/view_ui.rs:328`). Nothing here shows a session's context
   budget or its model: the transcript adapter is omp-only
   (`scripts/.pane-render:293`), the claude adapter is open (paneboard
   entry 13, zazencodes entry 1), and the quota probe is provider rate
   limits, not session context (`README.md:538`). Where it lands: the
   claude transcript adapter publishes usage and model through the v2
   sidecar channel (`state<US>detail`, `scripts/.pane-render:298`) and the
   preview header and the board row render the ratio; the window table is
   data that belongs beside the glyph tables. Cost: medium. Recommendation:
   later — gated on the claude adapter, and "about to fill the context" is
   the one attention signal the segment does not carry. **Open** — not
   implemented.

2. **Structural prompt detection: selection menus and Esc-to-cancel.**
   recon's pane_status (`src/session.rs:1124`) matches structure, not
   phrasing: "Esc to cancel" on the last non-empty line reads Input, a line
   starting with a Claude activity glyph (the dingbat range, the record
   symbol ⏺ and the middle dot ·, `src/session.rs:1176`) that contains "…"
   reads Working, and any "❯ N." selection line — a permission or
   plan-approval menu — reads Input. This repo's heuristics are phrase
   lists: `busy_re` carries the braille and dingbat frames plus
   "esc to interrupt" and "Thinking", `ask_re` carries "do you want",
   "[y/N]", "allow this" and friends (`scripts/.pane-render:226,232`), and
   no detection script or the Rust board contains ⏺, ❯ or "Esc to cancel"
   at all. A prompt whose wording the list misses reads idle here and Input
   in recon. Where it lands: the same two regexes gain the structural
   checks (a line-initial digit after ❯, the cancel string), pinned in
   `test/cases/pane.t.sh` and mirrored in the Rust half; it is the
   phrase-list end of the spectrum fleet entry 10 above proposes editable
   rules for. Cost: small. Recommendation: later — cheap, but it only pays
   when the current list actually misses a prompt, and none has been
   reported. **Open** — not implemented.

3. **Tags: user-defined key:value metadata per session.** recon's
   `launch --tag role:reviewer` writes `RECON_TAGS` into the tmux session
   environment at creation (`src/tmux.rs:49`), reads it back per session
   (`src/session.rs:947`), and `recon json --tag` filters to the sessions
   matching every tag (`src/app.rs:428`) — a scriptable way to address a
   subset of the fleet ("answer every reviewer"). Nothing here carries user
   metadata on a pane: the pane options that exist (`@tmfzf-parent`,
   `@tmfzf-orchestrator`, written at `scripts/agent-hub.sh:152`) are
   bookkeeping the hub itself reads. Where it lands:
   `agent-hub.sh spawn --tag k:v` writing an `@tmfzf-tag` pane option —
   options as data, the house pattern — plus a filter on `list` and
   `state`; the orchestrator and workspace commands
   (`scripts/agent-hub.sh:255,325`) are where a tag filter would earn its
   keep, and paneboard entry 18's broadcast-to-marked needs exactly this
   marking in durable form. Cost: small. Recommendation: later. **Open** —
   not implemented.

4. **Resuming from the transcript store, not just the revive cache.**
   recon's resume picker (`src/history.rs:35`) scans
   `~/.claude/projects/*/*.jsonl` — the source of truth — drops live
   sessions, files older than seven days and zero-token files, reads each
   survivor's last megabyte for its model, branch and token count
   (`src/history.rs:325`), and resumes by session id in the original
   conversation's cwd (`src/tmux.rs:79`, `claude --resume <id>` with the id
   recorded in `RECON_RESUMED_FROM`). This repo's revive relaunches
   recently closed agents from its own cache — `claude --continue` for
   claude (`scripts/revive.sh:77`), the same for snapshot restores
   (`scripts/agent-hub.sh:420`) — so a conversation that died before the
   `pane-exited` hook could record it (a tmux server death records nothing)
   or older than the cache's 50-line cap (`scripts/revive.sh:22`) is
   resumable only by hand, with a remembered id. The gap is narrow — the
   store scan is claude-only and a multi-agent version has no single store
   to scan — but the source-of-truth framing and the per-session metadata
   are the honest upgrade over a capped cache. Where it lands: a second
   source in revive.sh's picker for claude conversations the cache never
   recorded, labelled by age. Cost: medium. Recommendation: later — revive
   covers the common case; this is the long tail. **Open** — not
   implemented.

5. **The tamagotchi view.** recon's `view` mode renders every agent as a
   pixel-art creature — an egg for New, an animated happy blob for
   Working, a pulsing orange blob for Input, a sleeping Zzz blob for Idle
   (`src/view_ui.rs:25-186`), animated out of phase per session so the
   creatures do not blink in lockstep (`src/view_ui.rs:310`) — grouped into
   rooms per git repository: worktrees of one repo share a room via the
   `--git-common-dir` canonical name, a monorepo sub-directory gets its own
   room (`src/session.rs:582,628`; `src/view_ui.rs:258`, tests at `:795`
   and `:818`), paginated four rooms at a time with zoom, and a per-agent
   context bar under each creature (`src/view_ui.rs:328`). It is built for
   a side monitor — glance and know who is working, sleeping or crying for
   attention (docs/view-mode.md). This repo's board is text: live rows, the
   segment, the tree — no visual mode and no room grouping; the grouping
   data is fleet entry 8 above, open, and the creature rendering has no
   counterpart in `rust/tmfzf-board`. Where it lands: a second view mode in
   the Rust board over the snapshot it already parses — the sprites are a
   static table and the state vocabulary exists — with the room grouping
   shared with fleet entry 8 and the collision entry (paneboard 15). Cost:
   large. Recommendation: later — decoration first, and the board's
   audience has not asked for it; the room grouping underneath is worth
   doing regardless. **Open** — not implemented.

Skipped outright, with reasons: park and unpark (`src/park.rs` — every live
session's id, tmux name and cwd written to one file, unpark resuming each
with `claude --resume`) are snapshot/restore with an extra step: the layout
snapshot and the relaunch of the recorded agents already exist
(`scripts/agent-hub.sh:360,373`), and the restart-survival gap is zazencodes
entry 2, open; `recon next` and the in-TUI `i`/Tab jump to the first Input
agent (`src/app.rs:132`) are a working instance of the open fleet entry 3
(urgency-ordered navigation), not a new gap; `recon json` (`src/app.rs:428`
— the full session state as JSON, tags and room id included) is the same
scriptable-observation surface as fleet entry 5, open, and its schema is
reference material for it; the lsof open-fd link from a pane pid to its
JSONL (`src/session.rs:896` — the authoritative process-to-transcript join,
covering an in-app `/resume` that neither argv nor an environment variable
records) and the `~/.claude/sessions/{PID}.json` join itself
(`src/session.rs:465,1194`) are the implementation of zazencodes entry 1's
open Claude session-file adapter, not a feature beside it, and this repo's
process-tree walk already finds the panes more broadly than recon's
command-name allowlist; the incremental JSONL parse keyed on the previous
file size (`src/session.rs:706`) is already here as the transcript memo
(`scripts/.pane-render:477`, size- and mtime-keyed); the canonical-repo-name
and sub-project split (`src/session.rs:582,628`) are the reference
implementation for fleet entry 8's grouping key; the two-field new-session
form (`src/new_session.rs:15` — name and cwd, defaulted from the current
directory) is `agent-hub.sh spawn <kind> <directory>`
(`scripts/agent-hub.sh:137`) in this repo's fzf grain; the launch flags,
the unique-name suffixing and the session-name sanitisation
(`src/tmux.rs:25,144,188` — an allowlist plus a leading-dash strip against
flag injection) fold into spawn, the sanitisation travelling with the open
naming entry (wainmann 5); the configurable table columns (`src/config.rs`
— TOML column order and widths, fail-fast validation,
`config --available-columns`) have no surface here: the segment, the tree
and the board layouts are fixed contracts and the picker geometry belongs
to `.envs`, and a TOML config file would be a second mechanism fighting the
`TMUX_FZF_*` environment knobs this repo documents; the New/egg state (zero
tokens on an untouched session) is a state-model footnote — this repo's
running/ask/done/stuck plus the done-to-ready timer (`TMUX_FZF_DONE_SECS`,
`scripts/.pane-render:507`) cover the same ground without a transcript
read; the per-session animation phase offset and the input-first room
sorting (`src/view_ui.rs:310,723`) are view chrome that travels with entry
5, not features of their own; and the live e2e suite
(`tests/e2e_states.sh` — real tmux sessions against real claude, ~2 minutes,
jq required) is a testing approach, not a feature: this repo's
fixture-driven `test/cases/*.t.sh` cases pin the render contracts without a
running agent.

## From hung-phan/pmtui — candidate features (evaluated, undecided)

A shallow clone of `https://github.com/hung-phan/pmtui` (beta, 8 stars): a Rust supervisor and
dashboard for persistent AI coding sessions — it keeps one `claude` or `codex` agent per project
directory at work on a goal a person writes, and asks the person only when a decision needs one.
Two programs: `pmtui`, a ratatui dashboard, and `pmd`, an optional driver daemon that nudges
Autopilot sessions on a cadence (`src/bin/pmd.rs:1-8`). Sessions live on a private tmux socket with
their own registry (`~/.config/pmd/registry.json`) and per-session state files — `state.json` is the
driver's report, `needs-you.json` the worker's open decisions, `brief.md` and `directive.md` the goal
and the decider's standing rule, `checkpoint.json` bounded continuity (`docs/DESIGN.md` §1;
`src/job.rs:82`). The architecture differs from this repo everywhere — a compiled supervisor plus
dashboard plus optional daemon over durable state files versus bash plus an optional Rust board and
fzf pickers deriving state from sidecars, transcripts and capture, inside the user's own tmux
server — but the feature overlap is large. What it overlaps this repo already carries — do not
rebuild: the agent list and its states (`scripts/.pane-render`), the v2 sidecar contract and the
transcript adapter (`scripts/.pane-render:293-304,968-988`), the capture heuristic with its busy and
ask vocabularies (`scripts/.pane-render:226,232`), CPU-judged stuck
(`scripts/.pane-render:1106-1112`), git branch and dirtiness badges
(`scripts/.pane-render:1168-1180`), the sidebar (`scripts/agent-hub.sh:198`), the popup preview
(`scripts/.preview-full:54`), the status segment with per-state counts (`scripts/.status`),
spawn/send/wait/focus/close/graph (`scripts/agent-hub.sh:137,112,120,160,166,181`), the orchestrator
role and recorded lineage (`scripts/agent-hub.sh:325,152,181`), snapshot/restore
(`scripts/agent-hub.sh:360,373`), revive with `claude --continue` (`main.tmux:67`,
`scripts/revive.sh:77`), MRU ordering (`scripts/mru.sh`), per-agent task lists
(`scripts/agent-tasks.sh`), the background task registry (`scripts/tasks.sh`), saved prompts with
send history (`scripts/prompts.sh`), scrollback search (`scripts/search.sh`), and the attention-first
ordering (the paneboard UI pass, implemented). What follows is what pmtui has and this repo does
not, ordered by value per cost. All nine are proposals, not decisions.

1. **Autopilot: a goal, an autonomy dial, and a cadence-driven nudge loop.** pmtui's core: each
   session carries a mode, Standard or Autopilot, and on Autopilot the running `pmd` nudges the
   idle session toward its goal on a cadence the person sets, 60s to 24h
   (`src/job_engine/nudge.rs:24-25`, default 300s at `:51`), following one operating loop — apply
   control changes, ensure the terminal, read the worker's report, route its decisions, observe its
   state, nudge when due and the terminal is safe (SPEC §5 "The Operating Loop"). One driver per
   project is a flock lease with nothing stale to reconcile (`src/lease.rs:1-8`); a human is proven
   present by tmux clients plus a short-lived attach-intent marker, because terminal liveness alone
   never means a human (`src/chat_lock.rs:1-14`); a no-progress circuit breaker asks whether the
   last N nudges changed anything (`src/job_engine/progress.rs:1-2`, stale-plan streak at
   `src/job_engine/nudge.rs:294`); and `reference-coordinator.sh:1-12` proves the loop itself can
   be a bash script — boot from state, do exactly one unit of work, write atomically, exit — no
   LLM and no Rust required. This repo has no goal, no cadence and no driver anywhere: a grep for
   goal, brief, directive, autopilot, nudge and cadence across `scripts/` and `main.tmux` hits only
   comments; the orchestrator role (`scripts/agent-hub.sh:325`) marks a lead, it drives nothing, and
   the parked/wait sidecars mute, they do not nudge. Where it lands: a `scripts/autopilot.sh`
   watcher loop launched the way the sidebar loop is (`scripts/agent-hub.sh:219`), reading a
   per-session goal file from the cache directory (options as data), checking `cmd_state`
   (`scripts/agent-hub.sh:62`) and human attachment before it types, and sending a nudge built from
   the goal and the pane's published detail to idle sessions whose cadence is due; a
   `TMUX_FZF_AUTOPILOT` knob, off by default. Cost: large. Recommendation: later — this is pmtui's
   centre of gravity and entries 2–3, 7–8 hang off it. **Open** — not implemented.

2. **Structured decisions: stops with options, a risk class, and answer routing.** A worker raises
   a stop — one persisted decision point carrying the question, the options, the kind, the risk
   class and the evidence (`src/pmstate/mod.rs:1-6`); a pure policy layer decides escalation versus
   auto-flow from the risk class and the always-hard kinds (`src/policy.rs:11,22,37`); the
   dashboard's answer surface shows the whole question and each option uncropped, the person
   selects or types, and the answers of one decision set are held until the set closes, then sent
   together (SPEC §5, §7); the decisions that stay with a person are enumerated — publish, merge,
   deploy, credentials, destructive, security, completion (SPEC §7). This repo has the ask state
   and its question text rides the published v2 detail (`scripts/.pane-render:298,968-988`), but
   answering is raw text through `cmd_send` (`scripts/agent-hub.sh:112`) — no options, no risk
   class, no suppression of an already-answered question, no decision history; wainmann entry 3
   (answer without attaching) is the composer half of this. Where it lands: extend the v2 sidecar
   contract to carry a structured ask — question and options as US-delimited fields, the contract
   already carries detail — plus an `agent-hub.sh answer` that types the chosen option, and a
   per-session decision cache that keeps an answered question from being re-raised. Cost: medium.
   Recommendation: later. **Open** — not implemented.

3. **The decider: a read-only, goal-aware consult that answers routine decisions.** pmtui's
   Autopilot answers routine decisions itself: a read-only decider consults the goal and the
   project, selects only from the options the product gives, and every answer is validated
   independently — a malformed, refused or interrupted answer escalates that one decision and no
   sibling (`src/advise/consult.rs:36,136,161` — clamp_goal, Grant, is_consultable;
   `skills/pmtui-decider/SKILL.md`; SPEC §7). The three layers — the fixed boundary, the goal-aware
   answer, the engine's own permission — never pass one through another, and the person's directive
   can only make the decider stricter (`docs/GUIDE.md` "Set the directive"). This repo has nothing:
   every ask reaches a human, and there is no autonomy layer to consult. Where it lands: a
   `scripts/decider.sh` read-only `claude -p`/`codex exec` consult over a routine ask, gated on
   entry 2's structured decisions and entry 1's goal, its verdict delivered through
   `agent-hub.sh send` or escalated into the ask state. Cost: medium. Recommendation: later — gated
   on entries 1–2. **Open** — not implemented.

4. **Child jobs: headless one-shot runs with a request/receipt protocol and result harvest.** A
   worker asks for a child job with one command that publishes a request into its own session
   state, waits a bounded time, and reads the result — the result comes from the run's event
   stream, never from a file on disk and never from an idle guess (`src/stream_json.rs:1-8`; SPEC
   §3 "Child Jobs"). Requests and receipts live under `spawn-requests/` with a 7-day retention
   (`src/spawn/mod.rs:30,53`); one global bound of 16 live children queues over the bound instead
   of refusing (`src/spawn/mod.rs:37,40`); a broker — the open dashboard or a headless
   `pmtui broker` — claims and launches them, and a receipt this build cannot read is held, never
   treated as absent (INTERFACES §1); the coordinator skill keeps a queue of children across wakes
   (`skills/pmtui-coordinator/SKILL.md`, `skills/pmtui-spawn/SKILL.md`), and the spawn and cancel
   verbs carry per-form exit-code tables an agent branches on (INTERFACES §1). This repo:
   `agent-hub.sh spawn` (`scripts/agent-hub.sh:137`) launches an interactive agent in a new window —
   no headless form, no request or receipt files, no result harvest, no bound, no queue. Where it
   lands: a `scripts/jobs.sh` — agents publish request files into the cache directory (options as
   data), a claim loop launched like the sidebar loop runs `claude -p`/`codex exec` in a dedicated
   window, parses the final result event, and writes the receipt; `agent-hub.sh spawn --job` prints
   the pane id and `--status`/`--cancel` list and stop; the bound counts live children, never rows.
   Cost: large. Recommendation: later. **Open** — not implemented.

5. **Job worktree isolation and the land protocol.** In a git repository each job works in its own
   worktree on branch `pm/<id>-<hash>` cut from the checkout's HEAD at launch, is told to commit
   there, and then lands its own commit on the branch the project checkout was on at launch — never
   pushing and never discarding anyone's work (`src/worktree.rs:99,107`; SPEC "Job Isolation and
   Integration"); the person's `a` cherry-picks one listed child's commit with confirmation,
   refusing a dirty checkout or an already-present commit, and aborting on a conflict
   (`src/worktree.rs:221`); a dirty worktree keeps its row and its branch whatever the outcome
   (`src/worktree.rs:181`). The spawn-into-a-worktree half is a working instance of wainmann entry
   5 (worktree spawn, open) — cite that entry; the land-and-cherry-pick protocol on top of it is
   the part new here. Where it lands: beside entry 4's jobs (one worktree per job) and, for
   interactive spawns, wainmann entry 5's `spawn --worktree`; the apply step is a confirmed
   cherry-pick offered from the job row. Cost: medium. Recommendation: later — gated on entry 4 for
   jobs; wainmann entry 5 stands alone. **Open** — not implemented.

6. **The agent-to-agent message protocol: envelope, per-peer bound, reachability tri-state.**
   Agents message each other through one command whose delivery wears an envelope naming the sender
   and the command that replies; a peer carries no authority, a reply is just another message, and
   the sender is bounded at six messages per peer per ten minutes — the bound lives in the sender's
   own state and never rides in the envelope (`src/message.rs:15,17,90`; `docs/DESIGN.md` §3;
   INTERFACES §2). `message --list` reports what each session is doing AND whether its pane can
   take a message now, with `working` a tri-state where null means not known, never idle
   (INTERFACES §2); delivery goes through the same pane gate a human's `s` uses. This repo:
   `agent-hub.sh send` (`scripts/agent-hub.sh:112`) types raw text — no envelope, no bound (two
   agents can exchange politeness forever), no reachability hint; `agent-hub.sh list`
   (`scripts/agent-hub.sh:39`) shows the state but not whether a human is attached or a dialog is
   up. paneboard entry 18 (broadcast to marked sessions) is the multi-target gap, not this protocol.
   Where it lands: an optional sender envelope in `cmd_send` — the caller's pane is already known
   (`#{pane_id}`, and `@tmfzf-parent` records the lineage at `scripts/agent-hub.sh:152`) — plus a
   per-sender bound file in the cache; a reachability hint on `list` from the same snapshot the tree
   reads. Cost: small-to-medium. Recommendation: later. **Open** — not implemented.

7. **The scheduler: daily HH:MM tasks per folder.** A scheduled task is a folder, a local time of
   day, a task text and an on/off switch — it needs no session and firing one makes no session
   (`src/scheduler.rs:21,66`; SPEC "Scheduler view"); `pmd` watches the time and publishes a request
   for a child job at most once per scheduled day, skipping a day it sees more than an hour late
   (`src/schedule.rs:16,39` — GRACE_S 3600), and a broker — the dashboard or a headless
   `pmtui broker` — runs the job whenever it next claims, so neither process alone is enough
   (`docs/GUIDE.md` "The Scheduler view"). This repo: `tasks.sh` (`scripts/tasks.sh:1-10`) is an
   immediate background-task registry — nothing fires on a clock anywhere. Where it lands: a task
   file (folder, HH:MM, task, on/off) in the cache directory plus a due check inside an existing
   loop — the sidebar watcher or a dedicated one — that calls `agent-hub.sh spawn` when due, with a
   per-day publication marker and the same one-hour grace. Cost: medium. Recommendation: later — a
   scheduled task fires a job, so it rides entry 4. **Open** — not implemented.

8. **The decision and turn audit.** `v` opens a per-session audit — a Decisions tab (each decision,
   the decider, the outcome, the reason, the duration) and a Turns tab (each nudge, the report that
   answered it, the elapsed time, what the supervisor did, and each held-back wake with its
   reasons); the audit records inputs and outcomes, never the model's hidden reasoning
   (SPEC §8; `src/job.rs:419,446,485` — record_event, record_decision, record_decider_run); every
   status line also lands in a rotated `pmtui.log` beside the registry (SPEC "Status Log"). This
   repo: `prompts.sh` keeps a send history — every send appended, capped, re-sendable (wainmann
   entry 2, implemented) — but nothing records asks, answers, or who decided what, and an ask's
   detail is gone once the question scrolls out of the pane. Where it lands: an append-only
   per-session log in the cache directory written by the answer path (entry 2) and the decider
   (entry 3), surfaced by an `agent-hub.sh audit` subcommand; the rotated status log folds into the
   same file. Cost: medium. Recommendation: later — gated on entries 2–3. **Open** — not implemented.

9. **Agent-facing skills: published protocol text, installed per project.** Five skill texts ship
   with pmtui and install per project or per user with `npx skills add` — `pmtui-worker` (the
   wake-loop protocol: read the nudge, handle pending context, reload the checkpoint, reconcile
   slow work, report by overwriting the decision marker — `skills/pmtui-worker/SKILL.md:1-40`),
   `pmtui-spawn`, `pmtui-message`, `pmtui-coordinator` and `pmtui-decider` — and the agent picks one
   from the shape of its work, never the person (README "Skills"); pmtui writes no skill files, it
   embeds them for its tests and the consult (`src/skills.rs:11`), and a session without the worker
   skill still runs on a shorter nudge protocol (`pmd doctor` warns about a missing one). This
   repo's agent-side contract is prose — a README one-liner (`README.md:619-624`) and "Agents that
   know each other" (`README.md:513-521`) — not installable files; an agent learns the hub verbs
   when its user pastes them in. Where it lands: a `skills/` directory in the plugin — one SKILL.md
   per protocol: the hub verbs, the lineage and orchestrator conventions, and later jobs and
   messaging — plus README install instructions; the contract already exists, the skill is its
   distribution form. Cost: small. Recommendation: later — the base verbs work from the one-liner
   today; the skill pays when entries 4 and 6 give agents more protocol to carry. **Open** — not
   implemented.

Skipped outright, with reasons: remote sessions on another host (`src/remote/mod.rs:1-8`, GUIDE
"Sessions on another machine" — a whole remote fleet with delegated lifecycle verbs, ssh
ControlMaster multiplexing measured at 1.86s cold versus 0.10s warm, four "silence is not death"
guards, and `RowKey = (host, id)` addressing) are a working instance of samleeney entry 11 at far
greater depth than that entry's status-sync scope — reference material for it, not a new feature;
the fork (`f`, `src/bin/pmtui/fork_core.rs`, SPEC "To Fork a Session" — the source must be
human-free and stably idle, the conversation identity proven, the child staged) is a working
instance of wainmann entry 4, its source checks and staging the reference details for that entry;
the answer-without-attaching composer and its send gate — the pre-send pane re-read proving the
composer accepts (claude's box found structurally, the dim hint told from a draft by style, the
survey refused), codex's second Enter with a read-back proof keyed `SUBMIT_UNPROVEN`
(`src/tmux/mod.rs:45`), bounded retries, and the `input.lock` held across recheck, paste and Enter
(DESIGN §2) — are a working instance of fleet entry 2 (state-gated send with target revalidation)
and wainmann entry 3, the gate the reference implementation for both; the turn-end signal — claude's
`Stop`, `StopFailure` and version-gated `Interrupt` counted as turn ends, one byte each, and codex
reporting its own thread-id through its `notify` hook (`src/state/codex_identity.rs:1-5`) — is a
working instance of samleeney entry 8 (hook-pushed state) and the open claude/codex adapters of
paneboard entry 13 and zazencodes entry 1, and DESIGN §6's measured "do not read `#{pane_title}`
for busy" is evidence bearing on fleet entry 1; the notification transports — program transports
that latch off on a failed delivery, OSC 777 written only when stderr is a terminal, edge-triggered
and seeded silently, excluding stuck and paused rows (`src/escalation/transport.rs:1-7`,
`src/bin/pmtui/app/needy_notify.rs:8,19,27`) — are the working instance of wainmann entry 6 (notify
on ask and stuck), with paneboard entry 19 (phone push) still the open gap; `pmd doctor`
(PASS/WARN/FAIL/SKIP with `--json`, `src/doctor/mod.rs:25`) was already evaluated and skipped in
the fleet section — the wiring is self-healing here, and the tmux-version check only matters if
this repo ships the hooks or skills that need tmux 3.0; the registry's id-versus-label separation
with rename (an empty name restores the id) is the reference for zazencodes entry 5 (agent naming);
the create form's directory completion (ghost tail plus candidate list, DESIGN §7) has no fzf
counterpart worth building — the picker's completion is native; the quick switcher (`/`) is the pane
picker, and the M-k/M-j agent cycle is already bound (`main.tmux:76-77`); the five-lane Tasks board
is presentation chrome over the same state the board already orders attention-first (the paneboard
UI pass, implemented); the Settings view and `pmtui.json` are a second mechanism fighting the
`TMUX_FZF_*` environment knobs this repo documents — the recon config entry's reasoning applies
verbatim; mouse and keybar chips are fzf-native and fleet entry 7 respectively; the theme system
(`src/theme.rs` roles, the measured 4.5:1 selection background, `src/attention.rs:1-8`) is covered
by the `TMUX_FZF_COLOR_*`/`TMUX_FZF_GLYPH_*` table — the fleet section's theme reasoning applies
verbatim; the update machinery — install.sh as the version authority, the self-exec on binary
replacement between sweeps (`src/selfexec.rs:1-6`), the daily background check — is a binary-install
story this TPM plugin does not have; pause and resume (pause ends the agent, resume must start it
again, DESIGN §4) are covered by the parked/wait sidecars for "muted on purpose" and by kill plus
revive (`main.tmux:67`, `scripts/revive.sh:77`) for "stopped and restored"; the no-progress signals
(repeated plans, empty budgets, no-op wakes — `src/job_engine/progress.rs:1-2`,
`src/job_engine/nudge.rs:294`) are autopilot-conditional, and on the terminal side the CPU-judged
stuck check (`scripts/.pane-render:1106-1112`) is strictly sharper than a wall-clock inactivity
window; the headless broker is an architectural detail of entries 4 and 7, not a feature; the
rotated status log folds into entry 8; and the attach ergonomics — `window-size latest` before
attach, `PR_SET_PDEATHSIG` on the foreground attach, orphan-client detection via `#{client_pid}`
spawner liveness — fix a terminal-handoff race this repo does not have, its attach being native
tmux.

## From Tigerdwgth/Hare — candidate features (evaluated, undecided)

A shallow clone of `https://github.com/Tigerdwgth/Hare` (~47 stars, MIT,
Node ≥22.18; the documents under `docs/` are in Chinese): a self-hosted
multi-agent dashboard — "the next-generation ADE" — one web console for the
Claude Code, Codex and OpenCode sessions running on many dev machines in zmx,
named after 狡兔三窟, "a cunning hare has three burrows" (README.md:12-16).
The architecture differs from this repo everywhere — a per-machine
Node/TypeScript daemon that scans zmx sessions, opens PTY terminals for the
browser, turns agent hook events into session status, reports CPU/memory/GPU
load and offers MCP tools and a CLI over a local socket, plus a central relay
owning login, ownership, pins, in-memory messaging, migration orchestration
and notification delivery, plus a React desktop/mobile frontend and a macOS
menu bar app (README.md:35-50) — versus bash plus an optional Rust board and
fzf pickers inside one tmux server deriving state from sidecars, transcripts
and capture. Sessions live in zmx, not in the daemon, so restarting the daemon
never ends one (README.md:47). Much of Hare is multi-machine by construction:
the relay, the web and mobile UI, the Feishu doc sync and the menu bar app sit
outside this repo's single-server fzf-picker design, and are listed under
"Skipped outright" or cross-referenced rather than proposed. What it overlaps
this repo already carries — do not rebuild: the agent list and its states
including stuck (`scripts/.pane-render:226,232,1106`) and the done→ready timer
(`:507-509`), the omp transcript adapter and the v2 sidecar contract
(`:292-304`), git branch and dirtiness badges (`:1168-1180`), the sidebar and
its live loop (`scripts/agent-hub.sh:198,219`), the popup preview
(`scripts/.preview-full:54`), the status segment (`scripts/.status:1`), the
peer verbs and the agents contract (`scripts/agent-hub.sh:39,62,112,120,137,160,
166,181,325`; `README.md:513-521`), snapshot/restore
(`scripts/agent-hub.sh:360,373`) and revive via the pane-exited hook
(`main.tmux:64-69`, `scripts/revive.sh:77`), MRU ordering (`scripts/mru.sh`),
window naming via `claude -p` (`scripts/agent-hub.sh:432`), the quota probe
(`scripts/quota.sh`; `README.md:533-545`), scrollback search
(`scripts/search.sh`), and topmost-agent-wins when agents nest — the
process-tree walk is a BFS that records the outermost agent per pane and lists
descendants under it (`scripts/.pane-render:895-906`). What follows is what
Hare has and this repo does not, ordered by value per cost. All four are
proposals, not decisions.

1. **Auto-continue on capacity and rate-limit errors ("the whip").** Hare
   watches the PTY output of every Codex session it created: when the last 2048
   bytes match "model at capacity" or "exceeded retry limit, last status: 429
   too many requests" (lib/codex-whip.js:5-11), it writes `continue\r` into
   the pane — the same effect as typing continue yourself (README.md:249-257).
   The engineering is in the failure modes: the buffer is cleared on a hit so
   a stale error never re-fires on unrelated output; a 30-second cooldown per
   session (README.md:361); errors already on screen when monitoring attaches
   do not count; and a re-attach that repaints the whole screen is refused by
   the caller, which does not consume the cooldown, so a real error right after
   it is not masked (lib/codex-whip.js:36-66). Codex started by hand in the
   user's own terminal is left alone by design (README.md:253). This repo has
   nothing: a grep for capacity, 429 and "too many requests" across scripts/
   and main.tmux hits zero lines — the capture heuristics judge spinners and
   question phrasing (`scripts/.pane-render:226,232`) and the stuck check
   judges CPU (`:1106`), but a codex sitting on a capacity error just sits
   there, reading idle or done. Where it lands: the per-pane cycle already
   captures every screen for the busy/ask heuristics; add the two regexes to
   the codex-kind branch of that path, a per-pane cooldown file in the existing
   cache root, and the gated `send-keys continue Enter`, behind an opt-in
   `TMUX_FZF_WHIP=1` — off by default, like every knob here. Cost:
   small-to-medium. Recommendation: later. **Open** — not implemented.

2. **A dangerous-command guard.** Hare installs an optional PreToolUse hook
   that checks every Bash command before Claude Code runs it and blocks a
   match with exit 2 and the reason on stderr, so the agent hears why
   (hooks/guard.js:56-86; README.md:375-381). Two rule kinds: substring
   matches against a configurable `dangerousPatterns` list — defaults
   `rm -r /`, `git push --force`, `git push -f`, `git reset --hard`,
   `DROP TABLE`, `DROP DATABASE`, `mkfs`, `dd if=`, `> /dev/sda` — and an
   `rm -rf` target analysis that blocks only system directories and the user's
   home: expanding `~`/`$HOME`/`${HOME}`, treating a trailing `/*` as emptying
   the directory, and letting relative paths through
   (hooks/guard.js:7-14,18-27,31-58). The setup wizard offers it beside three
   other optional hooks (lib/agent-hooks.js:95-101). This repo ships no hooks
   into any CLI at all — a grep for dangerous and guard across scripts/ and
   main.tmux hits only unrelated comments — and the open hook entry (samleeney
   8) is about state, not safety. Where it lands: `scripts/guard.sh`,
   registered by the user in `~/.claude/settings.json`, the pattern list from
   an environment variable or a cache file (options as data, the house
   pattern), stdin parsed with the pure-bash JSON reader this repo already
   uses, exit 2 plus a reason on match; the README's agent-contract section
   carries the install line. The install story would be shared with samleeney
   entry 8 if that lands; the guard works without it. Cost: small.
   Recommendation: later. **Open** — not implemented.

3. **Quota probes beyond claude and codex.** Hare's top bar shows the
   remaining weekly allowance of Claude Code, Codex, agy, Grok Build, Grok Bot
   and OpenCode Go accounts, plus Codex accounts held by a self-hosted
   claude-relay-service, opening to five-hour limits, other windows and reset
   times, with per-account and whole-bar hiding (README.md:97). The collectors
   are one module per account family — lib/account-quota/collector.mts:12 maps
   claude/codex/agy/grok/opencode, and :19-24 wires the CRS sources; OpenCode
   reads its console and zen endpoints with rolling/weekly/monthly windows
   (lib/account-quota/opencode.mts:10-17). This repo covers the big two and no
   more: scripts/quota.sh reads claude's OAuth usage endpoint (session and
   weekly limits, Max per-model) and codex's app-server rateLimits (five-hour
   and weekly with reset times), parsed by the Rust board with the awk fallback
   (`README.md:533-545`); an agy, Grok or OpenCode Go account has no probe.
   Where it lands: one more collector branch per CLI in quota.sh, reusing the
   existing curl/JSON-RPC and parse-once shape, each new account additive, and
   a missing or logged-out CLI degrading to one explanatory line exactly as
   today. Cost: small. Recommendation: later — it pays only on machines that
   run those CLIs. **Open** — not implemented.

4. **User-defined launch commands.** Hare lets each machine configure
   `launchOptions`: a label plus an argv list run without a shell, up to 20
   entries, validated on the daemon and again at the relay, shown beside the
   built-in agents in the new-session form; the canonical use is the same agent
   under a different model configuration, e.g. `claude --settings
   /path/to/settings.json`, the endpoint and key staying in that file on the
   machine (lib/launch-options.mts:1-16; README.md:352). This repo's
   `agent-hub.sh spawn` validates the kind against a fixed 13-name list
   (`scripts/agent-hub.sh:140-143`) and hands it to `tmux new-window` as the
   command, so a wrapper binary or a model-flagged launch has no entry point;
   state inference would still work for it — the process-tree walk matches
   whatever the wrapper execs (`scripts/.pane-render:756,895`) — so the gap is
   only the spawn guard. Where it lands: widen the check to accept any command
   found on PATH (`command -v`), keeping the 13-name list as the default
   mapping, or if the typo guard is preferred, a `TMUX_FZF_SPAWN_COMMANDS`
   environment override — options as data, no config file; the
   second-mechanism argument of the recon config entry applies. Cost: small.
   Recommendation: later. **Open** — not implemented.

Skipped outright, with reasons: the multi-machine session list with its
cross-machine project folders, pins, ownership, sharing and Transfer-to
(README.md:58,62,63) — the relay's per-user ledger and web list; this repo is
one tmux server for one user and its tree groups by session and window, and
the grouping question that matters here is fleet entry 8's repo key, open, not
user-defined folders; direct terminal over Tailscale with short-lived tickets
and 10-second failover (README.md:60), the several-relay cluster (README.md:
61), the SOCKS5/CA/insecure-TLS configuration (README.md:354-356) and the
sign-in lockout, frame embedding and public-HTTPS rules (README.md:335-345) —
relay transport and account plumbing with no counterpart inside a tmux server;
the React desktop page, the mobile `/m` page with its key row and QR pairing,
the full terminal's paste-and-drop attachment cards and the "⤓ Latest" jump
(README.md:59,67-69,71-72) — web chrome over the same state, this repo's
surfaces being the fzf pickers, the popup preview (`scripts/.preview-full:54`)
and the Rust board; Feishu/Lark doc sync, the project docs panel, the project
page, the HTML dashboards and the file browser (README.md:65-66;
docs/feishu-doc-sync.md, docs/project-docs.md, docs/project-page.md) — a
document-reading surface this repo's pickers do not have; the usage-statistics
view — ccusage run hourly at low priority reading the CLIs' own logs,
normalised because claude's `daily[].modelBreakdowns[]` and codex's
`daily[].costUSD/models{}` schemas disagree (lib/usage-collector.js:1-8),
reported idempotently by (user, machine, agent, date, model) and aggregated by
machine, user, harness or model with daily trends (README.md:96,230-248) — a
working instance of paneboard entry 20 (cost and waiting reports, open), and
ccusage is the ready-made cost aggregator that entry's cost half can ride
instead of transcript parsing; session messaging (README.md:87;
docs/session-messaging.md §0; lib/messaging/protocol.js:9-24 — the
messaging/1, msg-push/1, migrate/2, project/1 and spawn-session/1 capabilities
negotiated at register) — a working instance of pmtui entry 6, the peer verbs
already being here (`scripts/agent-hub.sh:39,62,112,120`; `README.md:513-521`);
what Hare adds is delivery discipline, not a new surface: messages queue at
the relay and are delivered only when the target is idle, gated again at the
moment of delivery and held when it is busy, waiting on permission, a plain
shell or someone is typing, multi-line bodies go in as bracketed paste, and
the reply is pushed back — the Stop hook carries the last assistant message
(≤8000 chars, hooks/status.js:24-30) and the daemon pastes it into the
sender's session for the turn that consumed the delivered message, so the
sender never waits (docs/session-messaging.md §0) — which is fleet entry 2's
gate and wainmann entry 3's composer applied to agent-to-agent traffic, and
`send` taking up to ten targets (lib/messaging/protocol.js:24) is paneboard
entry 18's multi-target gap; the read-output redaction on the source machine
before it leaves is a privacy detail for entry 6; cross-machine migration
(README.md:88; docs/machine-load-and-migration.md §0,§2.3) — a working
instance of samleeney entry 11 (remote hosts, open, out of scope until agents
run on a remote server): the per-agent conversation copies (claude's
`projects/<encoded cwd>/<id>.jsonl` plus its sidecar directory and
`file-history/`, codex's rollout files, opencode's official export/import),
the git-repo-only target resolution (same path, then a same-origin repo under
the workspace root, then clone), uncommitted and unpushed work travelling into
a fresh `hare/migrate/<id>` worktree on the target, freeze-source-first behind
a relay lease, the `migratedTo` marker that keeps the source machine's crash
recovery from resurrecting the conversation, the 30-day archive and the
append-only migrations.jsonl journal with its torn-tail repair are reference
material for that entry; load awareness (README.md:89; lib/machine-stats.js;
docs/machine-load-and-migration.md §4.1) — machine-level CPU, memory (macOS
corrected for reclaimable pages), GPU via nvidia-smi with busId and a gpuError
on driver failure, disk and installed CLI versions, sampled every 15 seconds
and sent only on change with a 60-second floor, plus the placement recommender
— hard conditions as greyed-out blockers, soft scores with written reasons —
is multi-machine orchestration; the single-machine analogue here is the
per-pane CPU judgment under the stuck check (`scripts/.pane-render:1106`),
which is strictly sharper for the question this repo asks; session titles
(README.md:70; lib/agent-titles.mts:19-23,359) — a working instance of
zazencodes entry 5 (agent names and auto-naming, open): the title an agent CLI
already generated is read from the agent's own files rather than synthesised,
only Claude reports whether a human typed a name so a generated title may fill
an automatic id and nothing else, "newer" is decided by a changed value and
never by a clock, a one-second settle covers Claude's registry showing the
default name for up to 0.1 seconds at every start (measured on 2.1.358), and
titles never appear in notifications because auto titles summarise the prompt
(README.md:50) — this repo already derives a window name through `claude -p`
(`scripts/agent-hub.sh:432`), and the read-the-agent's-own-title rule with its
settle measurement is reference material for entry 5; crash recovery and
restore (README.md:95; lib/agent-restore.js:17-28,35-60) — a working instance
of zazencodes entry 2 (roster and pending restore, open) and recon entry 4
(resume from the store, open): the daemon recreates lost tracked sessions in
zmx at startup and resumes the recorded conversation id, restore commands are
per-agent `{id}` templates with a user-overridable config (claude's
`--dangerously-skip-permissions --resume {id}`), liveness is proven by the
`~/.claude/sessions/*.json` pid-plus-sessionId registration cross-checked
against a `ps` scan with `zmx attach` argv excluded so a stale startup command
never reads as live, and the claude workspace-trust dialog is waited out after
a restore (lib/terminal/claude-workspace-trust.mts) — this repo's revive
relaunches with `--continue` per cwd (`scripts/revive.sh:77`) behind the
pane-exited hook (`main.tmux:64-69`), and the recorded-id,
custom-launcher-template and liveness-proof details are reference material for
the two open entries; the status-light model (README.md:78;
hooks/status.js:13-23,101-102; lib/ws-client.js:775) — five states with a
Needs-you grouping, unread completions marked read across devices and a "(2) "
tab title, fed by the hook event sets (UserPromptSubmit and tool heartbeats →
running; Stop/StopFailure/Interrupt/SessionEnd/PermissionRequest → done; the
permission_prompt/idle_prompt/elicitation_dialog notifications → waiting;
AskUserQuestion, ExitPlanMode and request_user_input → ask) — the event
vocabulary is reference material for samleeney entries 8 and 9, both open, and
the approval-versus-question split is a state-model footnote: this repo's
single ask state plus the done→ready timer (`scripts/.pane-render:507-509`)
covers the same ground, and the split is precisely the distinction pmtui entry
2's structured decisions would carry; pixel town (README.md:80;
packages/server/frontend/src/PixelView.jsx:1-20 — every session a pixel
character whose movement follows its state, translated into the town
subsystem's window messages) — a working instance of recon entry 5 (tamagotchi
view, open), web-based, and the board-side view mode entry 5 proposes remains
the open shape here; the notification transports — Web Push and a Feishu
group-bot card on needs-confirmation, finished and asked, carrying the session
name, the state and the machine name only (README.md:79; docs/notifications.
md) — working instances of wainmann entry 6 and paneboard entry 19, both open,
the name-and-state-only content rule being a privacy detail for both; the
macOS menu bar light and the notch island (README.md:81;
packages/menubar-macos/README.md — modelled on Claude Island/Vibe Notch,
Apache-2.0, the notch outline derived in NotchShape.swift; auto-expand on a
new needs-you with a 30-second per-session dedup, no message content, no tool
arguments, session names in the menu but never in the island) — a separate
Swift app watching the relay; its auto-expand is the notification story
(wainmann entry 6), and a menu bar app over this repo's sidecars is possible
but against its grain — everything lives inside tmux, and the segment and the
board already carry the at-a-glance state; `hare doctor` (README.md:161-175) —
already evaluated and skipped in the fleet section: the wiring is self-healing
here and every failure mode is visible; Hare's per-check fixes matter because
its daemon carries Node, node-pty, zmx, service and TLS dependencies this repo
does not; the MCP tools and the `hare msg`/`hare docs`/`hare project`/
`hare machines` CLI over a local unix socket (README.md:47;
lib/messaging/protocol.js:9-24) — reference material for pmtui entry 9
(agent-facing skills, open): the agent-side contract already exists as the hub
verbs (`README.md:619-625`), and Hare's per-CLI stdio-MCP registration is one
distribution form of it; the hook installers and the hook runtime
(lib/agent-hooks.js:95-101,130-140,246-263 — claude's settings.json, codex's
hooks.json written through the app-server trust flow, the OpenCode plugin,
agy's ~/.gemini/config/hooks.json; hooks/status.js:8-9 — read stdin, fork a
detached worker, exit at once, keep stdout clean, swallow every error so the
agent is never blocked) — reference material for samleeney entry 8, the
never-block-the-agent shape being the contract any future hook here must meet;
the setup wizard, the install script's private Node and zmx handling, the
service install, the upgrade with rollback, the traffic statistics, the
English/Simplified-Chinese interface language, the accent-colour presets and
their derived palettes (README.md:106-175,230-248,269-374;
docs/traffic-stats.md, docs/i18n.md, docs/appearance.md) — the installation
and account story, and the theme reasoning of the fleet and recon sections
applies verbatim: the `TMUX_FZF_COLOR_*`/`TMUX_FZF_GLYPH_*` table re-skins
every role; and the Tailcat pairing — one-time-code file send and receive,
`pair task` with per-request approval, `pair share` with `--always`/`--trust`,
and `pair ssh-on` (README.md:147-159; docs/tailcat.md) — multi-machine file
and task transport, a working instance of samleeney entry 11's remote-host
story at the file level.

## From jonmosco/tmux-canopy — candidate features (evaluated, undecided)

A shallow clone of `https://github.com/jonmosco/tmux-canopy` (HEAD `85beeb3`,
plus the `legacy` branch at `172ce40`) at `~/development/tmux-canopy`: bash
over tmux 3.9's native `side-status` panel — "a customizable overlay for
tmux 3.9's native side panel" that "needs no dedicated pane, fzf or
background daemon" (README.md:3-11). Canopy 1.0 renders the session/window/
pane tree, badges and bottom drawers as native tmux format rows inside
`side-status-format` (tmux-canopy.tmux:29-33 gates on that option;
lib/views.sh `view_rows`/`view_command` and lib/drawer.sh `drawer_view`/
`drawer_command` build the rows), browsed from a dedicated `canopy` key
table with the cursor in `@canopy_cursor` and Enter running
`switch-client -t` (lib/views.sh). The legacy branch is the precedent this
repo actually needs: a dock that was a real tmux pane running fzf inside it
— `tmux split-window -d -h -b -f -l "$width" -t "$target_pane" -P -F
'#{pane_id}' ''` tagged `@tmux_canopy_slot 1`, width 42 by default,
clamped and resized on each open (`ensure_slot_for_window`,
`sync_sidebar_slots`, scripts/lib.sh), focus toggled between dock and
content with `select-pane` plus a remembered target option and zoom restore
(scripts/toggle), closed by signalling the pane's process group then
`kill-pane`, sweeping stray slots and keeping a window alive only while a
content pane remains (`close_sidebar_pane`, `cleanup_sidebar_slots`,
`sidebar_empty_window_condition`, scripts/lib.sh) — and the dock ran fzf
itself (scripts/sidebar:102), with a popup fallback on narrow clients
(`TMUX_CANOPY_POPUP`, the popup-threshold/width/height settings of the
legacy tmux-canopy.tmux). prefix + T toggled it, prefix + Alt-t moved focus,
and it "follows you across sessions and keeps your selection and folded
branches" (legacy README). What it overlaps this repo already carries — do
not rebuild: the agent states and glyphs (`scripts/.pane-render`), the live
board loop and its timer refresh (`scripts/pane.sh:163-201`), the
sidecar/transcript/capture state pipeline, the unread inbox and decisions
(`scripts/inbox.sh`, `scripts/decisions.sh`), the agents contract and
navigation (`scripts/agent-hub.sh`, `scripts/agent-nav.sh`), the task
registry (`scripts/tasks.sh`), the preview popup (`scripts/.preview-full`),
the status segment (`scripts/.status`), MRU ordering (`scripts/mru.sh`), the
`TMUX_FZF_GLYPH_*`/`TMUX_FZF_COLOR_*` re-skin table, and the compact-client
tier (`scripts/.envs:20-31`). One environment fact shapes entry 1: this
machine runs tmux 3.8a, where `tmux show-options -gv side-status` reports
`invalid option` — canopy 1.0's sidebar needs tmux ≥ 3.9, the pane form
works everywhere. What follows is proposals, not decisions.

1. **Switch the pickers between the popup and a native tmux sidebar** (the
   requested option). Today every picker opens as an `fzf --tmux` popup:
   the plugin prepends `--tmux center,62%` (`TMUX_FZF_POPUP_WIDTH`,
   scripts/.envs:83-89) to `FZF_DEFAULT_OPTS`, the launch key runs `main.sh`
   detached via `run-shell -b` (main.tmux:40), and the pane tree's fzf call
   is scripts/pane.sh:220 (README "Popup Window": every picker is a popup,
   default geometry `center,62%`). tmux-canopy demonstrates both sides of
   the switch, honestly named: its 1.0 sidebar is **not** a pane — it is
   tmux's native `side-status` vertical status line, drawn and laid out by
   tmux itself, enabled with `set -g side-status left` plus
   `side-status-width` (README quick start) and toggled by a user binding
   `bind-key T if-shell -F '#{==:#{side-status},off}' 'set side-status
   left' 'set side-status off'` (README "Upgrading from Canopy 0.x"); the
   tree and drawers are format rows (lib/views.sh, lib/drawer.sh), and the
   drawer section is resizable 3-10 rows, pinnable and toggleable per
   session (`@canopy_drawer_open`, `@canopy_drawer_height`,
   `@canopy_drawer_pinned`; lib/drawer.sh `drawer_command`). Its legacy
   branch is the pane form sketched above — a real split pane hosting fzf,
   per-window, with toggle, focus, resize-clamp and cleanup — and it kept
   both modes side by side via `popup-threshold` (legacy
   tmux-canopy.tmux settings list).
   Where it lands: a new knob — `TMUX_FZF_UI=popup|sidebar` (default
   `popup`) plus `TMUX_FZF_SIDEBAR_WIDTH` (columns, default 42, canopy's
   legacy default) and `TMUX_FZF_SIDEBAR_POSITION=left|right` — consumed in
   the `plugin_opts` block of scripts/.envs:83-93: in sidebar mode drop the
   `--tmux center,62%` prepend (fzf would live in a pane's tty, and fzf
   ignores `--tmux` outside tmux anyway — README "Popup Window"), keep `-m`
   and the preview; the compact tier keeps the popup. A new
   `scripts/.sidebar` owns the pane lifecycle on the canopy-legacy pattern:
   find or create the per-window slot pane (`#{==:#{@tmux_fzf_slot},1}`,
   `split-window -d -h [-b] -f -l $width -P -F '#{pane_id}'`), tag it, and
   run `main.sh` inside it — every picker (menu, session/window/pane trees,
   tasks, review) inherits for free, because they all read
   `FZF_DEFAULT_OPTS` from scripts/.envs and none of them needs to know the
   geometry. main.tmux:40's binding gains an `if-shell` guard so the launch
   key toggles: open the sidebar when none exists, close it or hand focus
   back to the content pane when one does (canopy's toggle/focus pattern,
   scripts/toggle). Two forms, in order: transient — the slot pane dies with
   the picker, closest to today's popup; cleanup is `kill-pane` when fzf
   exits (the pane.sh trap already removes the cache dir, scripts/pane.sh
   :23-25) plus a window-empty condition so a dock-only window dies like
   canopy's. Persistent — the pane stays and the live board (the
   `every(N):reload` loops, scripts/pane.sh:190,197) keeps refreshing as a
   dock, Enter jumps and returns focus through a remembered target option
   (canopy's dock model); a larger behavior change, a later extension.
   Resize stays the user's `resize-pane`, optionally clamped on open like
   `sync_sidebar_slots`.
   Cost: medium — one new script (~150 lines), an .envs branch, a main.tmux
   guard, and tests; the pickers themselves do not change.
   Tradeoffs: a hosted pane eats ~42 columns of width and reshapes the
   window; focus management needs the toggle key or guard; per-window slots
   multiply across windows (canopy scopes them per window and re-clamps on
   each open); the popup costs no layout and Esc always closes it. The
   side-status route (canopy 1.0 proper) needs tmux ≥ 3.9 — this machine is
   3.8a, `side-status` an invalid option — and would replace the fzf board
   with native format rows, a rewrite rather than a port; it stays a later
   tier if ever.
   Recommendation: implement — the pane-hosted variant, opt-in, popup stays
   default; it delivers the requested switch without touching the board.
   **Open** — not implemented.

2. **Pinned (favorite) rows and foldable window branches** (canopy's `f`
   and `Space`; lib/views.sh `view_toggle` writes `@canopy_favorite_window`/
   `@canopy_favorite_session` and `@canopy_folded`, pinned entries sort
   first in the outline and sessions views, and the favorites view lists
   them; the legacy dock "keeps your selection and folded branches").
   Where it lands: a pin log beside `scripts/mru.sh` in the shared cache
   namespace (pins are stable identity, recency is not); a `p` bind on the
   tree picker in the `execute-silent+reload+transform-header` shape the
   ctrl-x and z binds already use (scripts/pane.sh:180-188); the tree
   renderer sorts pinned sessions/windows to the top and marks them with a
   re-skinnable ★ (`TMUX_FZF_GLYPH_*` table). Folding is a per-window flag
   that hides the pane rows under a window header — the tree builder in
   `scripts/.pane-render` already groups rows per window, so it is a row
   filter, not a new layout.
   Cost: small-to-medium. Recommendation: implement — pins survive restarts
   and complement the MRU ordering, and folding turns a twenty-pane tree
   into the windows you care about. **Open** — not implemented.

3. **An alerts view: windows flagged by tmux's own bell, activity and
   silence** (canopy's `alerts` view; lib/views.sh filters rows on
   `#{window_bell_flag}`/`#{window_activity_flag}`/`#{window_silence_flag}`,
   README view table). Nothing in this repo reads those flags — grep finds
   no `bell_flag`/`activity_flag`/`silence_flag` in scripts/ — and the
   unread inbox covers agent completions only, so a non-agent pane that
   beeped while you looked away stays invisible.
   Where it lands: a new `alerts` mode in `scripts/.pane-render` reusing the
   tree row renderer over the same snapshot, filtered to flagged windows;
   reached from the menu catalog (`menu_desc`/`menu_subs`, main.sh:25,50) or
   a root-table binding next to the agent-nav M-k/M-j pair (main.tmux:84-85).
   Cost: small. Recommendation: implement — a filter over data the renderer
   already collects. **Open** — not implemented.

4. **Per-pane command execution tracking with exit status, failures first**
   (canopy's tasks drawer: "Latest tracked command in each pane, failures
   first, then running and successful commands", README drawer table; the
   `examples/task` wrapper records executable, timing and exit code from OSC
   133, `@canopy_tasks_min_duration` hides short commands, lib/providers.sh
   collects). This repo's `tasks.sh` is a registry of long-running dev
   servers and watchers, and `.pane-render` infers running/done from capture
   and transcripts — there is no exit-code ledger and no failures-first
   ordering by command outcome.
   Where it lands: the same sidecar slot pattern the v2 sidecar contract
   already uses — a `scripts/.task-record` wrapper or an OSC 133 hook on the
   existing main.tmux hook machinery writes each pane's command result to
   the cache; `.pane-render` reads it as an extra detail on pane rows and a
   failures-first sort.
   Cost: medium. Recommendation: later — the capture heuristics already
   separate running from done; exit codes are exact but need a wrapper or
   shell integration the user must adopt. **Open** — not implemented.

5. **Machine stats: CPU, memory, disk, load and uptime** (canopy's system
   drawer module; README: "CPU, memory, root disk use, load and uptime on
   the tmux server", "System uses local macOS or Linux tools"). The quota
   probe (`scripts/quota.sh`) covers agent usage limits and `.status` agent
   counts; machine load appears nowhere.
   Where it lands: the one-line menu header slot main.sh already builds for
   the quota report, or an optional `.status` segment; a one-shot
   `vmstat`/`df`/`uptime` read on picker open or status refresh — no daemon
   (canopy's own refresh.sh pauses monitors for hidden drawers; the
   equivalent here is simply reading only when something is visible).
   Cost: small-to-medium. Recommendation: later — one number is noise next
   to per-pane state; bundle it if asked. **Open** — not implemented.

6. **A doctor command for dependencies, bindings and caches** (canopy's
   `lib/doctor.sh`, and the legacy "run `canopy doctor` to check
   dependencies, bindings, and hooks", legacy README). The version gates
   here are real but scattered: the fzf timer/identity/spinner gates in
   scripts/pane.sh:35-50, the tmux ≥ 3.3 popup requirement in README "Popup
   Window", and the hand-documented binding collisions (main.tmux's M-k/M-j
   override note, :81-82).
   Where it lands: `scripts/doctor.sh` — check the fzf and tmux versions
   against those gates, whether the launch key and M-k/M-j are occupied,
   and whether the cache dirs are writable; print a verdict; reference it
   from the README's troubleshooting, not from a binding.
   Cost: small. Recommendation: later — cheap and it answers the
   "picker does not open" class of support, but nothing is broken today.
   **Open** — not implemented.

Skipped outright, with reasons: the side-status native-rows sidebar as a
separate entry (it is entry 1's route B — tmux ≥ 3.9 required, this machine
is 3.8a where `side-status` is an invalid option, and adopting it replaces
the fzf board with native format rows, canopy 1.0's own rewrite rather than
a port); the agent-lifecycle drawer reading legacy pane reports
(lib/providers.sh agents — WAIT/needs-input and `+N` children), because the
agents contract, the ask state, nested topmost-wins detection and the
unread inbox already cover what agents need attention here; the rename and
confirm prompts in the sidebar (conf/prompts.conf, lib/prompts.sh) — the
menu already dispatches rename for windows and sessions (main.sh
`menu_desc`); the theme and palette layer (lib/palettes.sh, the Dracula
view-theme.sh) — the `TMUX_FZF_GLYPH_*`/`TMUX_FZF_COLOR_*` table re-skins
every mark; mouse row-click routing (lib/mouse.sh, the
MouseDown1SideStatus bindings) — it exists only for native rows, and fzf
already handles mouse inside a picker; the timed `set-hook -B` refresh
monitors (lib/refresh.sh) — the board refreshes through `every(N):reload`
while open and `.status` refreshes on tmux's own cadence, and monitors only
matter for a hidden drawer this repo does not have; the compact-width tier
(`@canopy_compact_width` compared against `#{side-status-width}`) —
scripts/.envs:20-31's compact-client tier already does this; the
popup-plus-less snapshot expander (lib/drawer.sh `drawer_popup`) —
scripts/.preview-full already opens its own popup on alt-v; the SSH drawer
— .pane-render already parses the ssh destination onto native process rows;
the module/provider API for third-party drawers (MODULES.md) — a large
architecture with no demonstrated demand here; and the unload/ownership
tracking of `side-status-format` (`@canopy_installed`/`@canopy_original`) —
needed only by the side-status route; the pane variant owns its own pane.
