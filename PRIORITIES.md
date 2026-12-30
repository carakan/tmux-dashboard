# Priorities

A working order for everything still **Open** in `FUTURE-WORK.md`, reviewed
against the code on 2026-12-30. Source entries are cited by their section and
number (e.g. `fleet 4` = `## From nicknisi/fleet` item 4). Sizes are rough
effort classes: **S** = a session, **M** = a day or two, **L** = multi-day.

Priority: **P0** start next, **P1** after P0, **P2** later, **P3** backlog.

## Baseline — already shipped (do not re-scope)

- **States**: `stuck`, `ask`, `running`, `done`, `ready`, `wait`, `parked`,
  `dead`; native-process glyph `` (blue, static) for non-shell foreground
  commands; `done` ages to `ready` after `TMUX_FZF_DONE_SECS`; CPU-judged
  stuck; omp transcript adapter (`ask`/`working`/`done`, todo progress
  bar); v2 sidecar contract; capture heuristic fallback; state filter
  (`ctrl-x`).
- **UI**: tree + pickable rows, glyph legend of visible states, git branch/
  dirty badge, agent subprocess tree, read-only current-pane annotation,
  preview + fullscreen alt-v, compact mobile layout for clients under 140
  cols or 30 rows (`96%×88%`, preview off, minimal style), live sidebar
  (`agent-hub.sh sidebar open`), Rust board/popup, status segment
  (`scripts/.status`), MRU ordering (`scripts/mru.sh`).
- **Agents**: 13 agent kinds by process-tree walk; `agent-hub.sh`
  `list [--json]`, `state`, `send`, `wait`, `spawn`, `focus`, `close`,
  `graph`, `orchestrator set|clear`, `sidebar`, `workspace`, `snapshot`,
  `restore`, `name`; `agent-tasks.sh` + `tasks.sh`; `prompts.sh` (global);
  `review.sh`; `search.sh`; `revive.sh`; `cleanup.sh`; `quota.sh`;
  `keybinding.sh`.
- **Notes for the backlog itself**: `fleet 5` says `agent-hub.sh list` is
  human text only — `list --json` exists at `scripts/agent-hub.sh:39-55`;
  only the richer observation surface (state --json, wait predicates, watch)
  is missing. A per-session snooze prototype existed in a throwaway clone
  and is **not** in master (`paneboard 17` stays Open).

## P0 — "Needs you" (`󱠢`) is the attention state

`󱠢` is Nerd Font `md-hand_wave_outline` (U+F1822). Today the state exists
internally as `ask` with the pulsing bell `🔔` (`TMUX_FZF_GLYPH_ASK` /
`TMUX_FZF_COLOR_ASK`), fed by `ask_re` phrases (`scripts/.pane-render:232`),
a v2 sidecar `ask<US>detail`, or the omp transcript's unanswered `ask` tool
call. Make it the single, visible "needs you" vocabulary everywhere, then
close the loop around it (detect → show → notify → answer → acknowledge).

| # | Task | Source | Size | Notes |
|---|---|---|---|---|
| 1 | **Rename the user-visible state to `needs you`, default glyph `󱠢`** | — | S | Keep the wire name `ask` in sidecar/agents contract (back-compat); change default `G_ASK=󱠢` in `scripts/.pane-render:590` + Rust `DFLTG` in `tmfzf-board/src/main.rs`, legend label `needs you`, README table/tests (`pane.t.sh`, `state-filter.t.sh`, `status.t.sh`). `TMUX_FZF_GLYPH_ASK` still re-skins it. |
| 2 | **Structural confirmation/menu detection** | recon 2 | S | `❯ N.` selection lines, `Esc to cancel`, `⏺`/`·` activity glyphs in `ask_re`/`busy_re` (bash + Rust) — catches permission and plan menus phrased outside the current list. |
| 3 | **Pane-title hints** | fleet 1 | S | Read `#{pane_title}` in the pane fetch: Codex `Action Required` → ask, braille prefix → running (fast, no capture). |
| 4 | **State-gated send and kill** | fleet 2 | S | `agent-hub.sh send` refuses on `ask`/`stuck`/`running` unless `TMUX_FZF_SEND_FORCE=1`; re-validate target before writing; picker kill confirms on non-done. |
| 5 | **Notifications on transitions (desktop + phone)** | wainmann 6, paneboard 19 | M | Diff states against a cache on the `.status` tick (no daemon): `TMUX_FZF_NOTIFY=1`, suppress focused pane + snoozed panes, once per transition; desktop (`osascript`/`notify-send`/tmux bell) and phone push (`ntfy`/Telegram) from the same event. |
| 6 | **Per-session snooze** | paneboard 17 | S | `snoozes.json` expiry honoured by tree, segment, and notifications like `parked`; `z` in the pane tree. |
| 7 | **Acknowledge on view** | fleet 4 | M | `pane-focus-in` / `after-select-pane` hook touches an ack cache so an agent you are looking at stops counting until its next transition; `agent-hub ack`. |
| 8 | **Unread-completion inbox + off-screen notices** | samleeney 9, zazencodes 4 | S/M | Persistent done counter per session + menu entry that lists/clears; transition line in the board/sidebar fed by snapshot diffs. |
| 9 | **Provenance: `agent-hub why <pane>`** | fleet 6 | M | Which layer won (sidecar / transcript / capture / CPU), ages, cached CPU samples — the debugging tool for every needs-you misclassification. |
| 10 | **Structured decisions + decider** | pmtui 2, pmtui 3 | M/L | Question + options + risk class, answer routing, held answer sets; goal-aware read-only consult. Gated on 2; later. |

## P1 — Desktop UI enhancements + mobile-first TUI

The compact mobile layout exists (client < 140 cols or < 30 rows); the work
is finishing it across every picker and closing the gap between the board
and a desktop user's expectations.

| Task | Source | Size | Notes |
|---|---|---|---|
| **Urgency-ordered agent navigation** | fleet 3 | S | `agent-nav.sh` cycles in pane order today; add an attention-ranked `next` (stuck > needs-you > done > ready) or order `M-j/M-k` by the segment's rank. |
| **Mobile-first audit of every picker** | — | S/M | Compact geometry currently lives in `.envs` for the default pickers; verify menu, session, window, pane, search, prompts, tasks, copy-mode, command all collapse under the same thresholds; hide subprocess tree + git badge below ~50 cols; one-line legend. |
| **Clickable status entries** | fleet 7 | M | `MouseDown1Status`/`MouseDown3Status` + `#{mouse_status_range}`: click switches to that agent, right-click acks it (needs P0 #7). |
| **Context usage / model / effort chip** | recon 1 | M | After the Claude adapter (P1 detection); `45k/1M` yellow >75%, red >90% in preview header/board. |
| **Auto dark/light theme** | paneboard UI pass | S | macOS `defaults read -g AppleInterfaceStyle`; OSC where available; re-drive `TMUX_FZF_COLOR_*`. |
| **Repo grouping of worktree siblings** | fleet 8 | M | Optional grouping key in tree/board using git common dir from the existing badge cache. |
| **Tags filter** | recon 3 | S | `@tmfzf-tag` pane option written by `spawn --tag k:v`, filter in pickers/`list`. |
| **Header totals, age column, PR marker** | paneboard UI pass | S/M | Gated on adapters (`gh` call for PR, transcript/sidecar mtime for age). |
| **Listening ports per agent** | fleet 9 | S | `lsof` on slow tick, shown in preview. |
| **User-tunable detection rules** | fleet 10 | M | Optional rules file parsed with awk; only once a miss is reported. |
| **Tamagotchi view** | recon 5 | L | Second board view; room grouping shared with fleet 8. |

Note: notifications to a phone belong with P0 #5 (a TUI cannot render on a
locked phone; a push endpoint is the mobile notification surface).

## P2 — Multi-agent collaboration

**How it works today**: `scripts/.pane-render agents` publishes one line per
agent pane — id, target, path, kind, state, parent, orchestrator flag, agent
pid, detail (`scripts/.pane-render:1822`). `agent-hub.sh` acts on it:
`spawn <kind> [dir]` opens a new window and writes `@tmfzf-parent` plus a
lineage record (`agent-hub.sh:137`, cache `tmux-fzf-lineage`, tail 200);
`graph [pane]` prints the spawn tree (`:181`); `orchestrator set|clear
[pane]` stores `@tmfzf-orchestrator <pane> <agent pid>` per session (`:325`);
`send <pane> <text>` types raw text + Enter (`:112`); `wait <pane> [secs]`
polls state every 2 s, exits 0 when not running/gone, 1 on timeout
(`:120`); `focus`, `close`, `workspace`, `snapshot`/`restore`, `name`;
`list --json` is the machine-readable contract (`:39`). Coordination is
convention only (README "Agents that know each other": name peers in task
text, delegate with `spawn`, report role changes with `orchestrator set`).
Task awareness is read-only per agent (`agent-tasks.sh`: sidecar `.tasks`
contract + omp transcript todo replay) — there is no shared list, no claims,
no message envelope, no worktree isolation, no driver loop.

| Task | Source | Size | Notes |
|---|---|---|---|
| **Shared task list with claims and dependencies** | wainmann 8 | M | The coordination foundation: one sidecar/JSON store (claim lock file), `agent-hub task add/claim/done/list`, tree/board marks, dependency edges; replaces free-form task text. |
| **Message protocol: envelope, rate bound, reachability, broadcast** | pmtui 6, paneboard 18, fleet 2 | M | Sender/window/turn id in the message; 6-per-10-min per-peer bound; tri-state reachability (`send` returns delivered/queued/refused); broadcast to marked sessions skipping panes with a draft/dialog open. |
| **Worktree isolation + land protocol + collision marks** | wainmann 5, pmtui 5, paneboard 15 | M | `spawn --worktree`; per-job worktree, child lands its own commit, land/cherry-pick with confirm; warn when two agents edit the same file / a done agent left uncommitted work. |
| **Child jobs (headless) + scheduler** | pmtui 4, pmtui 7 | L | One-shot runs with request/receipt, result from event stream, live-child bound; daily HH:MM tasks per folder. |
| **Autopilot: goal, autonomy dial, nudge loop** | pmtui 1 | L | `scripts/autopilot.sh` a bash watcher (reference-coordinator pattern): goal file in cache, cadence, flock lease, human-presence check (tmux clients), no-progress breaker. |
| **Decision and turn audit** | pmtui 8 | M | Per-session decision history + rotated status log alongside `prompts.sh` send history. |
| **Fork conversation / answer without attaching** | wainmann 4, wainmann 3 | M | Fork via CLI resume; quick-prompt mode that answers from the picker without switching. |
| **Hook-pushed state (optional hooks)** | samleeney 8 | M | Ship/point to Claude/Codex hooks writing the existing `.status`/`.tasks` sidecars — detection stops depending on scraping; pairs with adapters below. |
| **Remote tmux sync / migration** | samleeney 11, Hare | — | P3/P4: outside the single-server design; revisit if a multi-machine need appears. |

## P3 — Prompt & agent management (global + per project)

**How it works today**: `prompts.sh` stores one file per name under
`${XDG_CACHE_HOME}/tmux-fzf-prompts/` (global only), plus a send history (50
cap); picker keys enter/alt-s/alt-c/alt-e/alt-d; MRU ordering; CLI
`save|list|send|quick|forget` (`scripts/prompts.sh`). No project scoping, no
templates, no agent-facing skills text beyond the README one-liner.

| Task | Source | Size | Notes |
|---|---|---|---|
| **Scoped prompt store: global + per project** | — | S/M | Keep global in `tmux-fzf-prompts/`; add `projects/<key>/` where key derives from `git rev-parse --show-toplevel` (fallback: pane path); `prompts.sh save/list/send/forget [--scope project\|global]`; picker groups "This project" then "Global"; `TMUX_FZF_PROMPTS_SCOPE=project\|global\|both` (default both). Existing prompts migrate as global. |
| **Prompt templates / variables** | — | S/M | `${pane}`, `${path}`, `${session}`, `${branch}` substituted at send time. |
| **Agent-facing skills / instruction packs per project** | pmtui 9, Hare | M | Install protocol text (README contract) into a project dir or prompt store, global or project scope; `agent-hub skills install`. |
| **Prompt / decision audit** | pmtui 8 | M | Extend send history with per-session outcomes and decision records. |
| **Goal / brief / directive files** | pmtui 1–3 | M | Per-project goal and decider directive feeding autopilot/decider (depends on P2 autopilot). |
| **Agent names and auto-naming** | zazencodes 5 | S/M | `@tmfzf-name` pane option + stable kebab-case name; `agent-hub name` already does AI window naming — add a stable name and caller mark in `list`. |

## P4 — Everything else

| Priority | Task | Source | Size |
|---|---|---|---|
| P1 | Claude / Codex / OpenCode / pi transcript adapters (+ `unknown` fallback) | paneboard 13, zazencodes 1 | M |
| P1 | Observation contract extension: `state --json`, `wait` predicates/multi-target with exit 124, `watch --jsonl`, versioned envelope (`list --json` already exists) | fleet 5 | M |
| P2 | Roster + pending restore across tmux server restarts (`↺ N` in status) | zazencodes 2 | M |
| P2 | Resume from the Claude transcript store in revive picker | recon 4 | M |
| P2 | Task definitions on the pane (`@tmfzf-task` option, survives cache loss) | zazencodes 3 | S |
| P2 | Collision + leftover-work marks (dirty tree under done) | paneboard 15 | M |
| P2 | Cost and waiting reports (`agent-hub report day\|week`) | paneboard 20 | M |
| P2 | Wait/park triage with window scope (only if session-keyed files misfire) | samleeney 10 | S |
| P2 | Fork conversation into a new pane | wainmann 4 | M |
| P2 | Answer without attaching (quick-prompt mode) | wainmann 3 | S |
| P2 | Auto dark/light theme, header totals, age column, PR marker, repo grouping | paneboard UI pass, fleet 8 | S–M |
| P3 | Restart on an empty context | wainmann 7 | S |
| P3 | Hidden-window pre-sizing (only with observed resize jank) | zazencodes 7 | S |
| P3 | Cleanup proposals (after names exist) | zazencodes 6 | M |
| P3 | Saved-prompt scoping extras (templates, skills) | — / pmtui 9 | S–M |
| P3 | Listening ports, tags, user-tunable rules, tamagotchi | fleet 9/10, recon 3/5 | S–L |
| P4 | Remote tmux sync, multi-machine migration | samleeney 11, Hare | — |

## Suggested order

1. **P0 #1–#4** — `󱠢 needs you` display, structural + title detection, send
   gate. Small, lands the vocabulary.
2. **P0 #5–#8** — notifications (desktop + phone), snooze, acknowledge,
   inbox/off-screen notices. Completes the attention loop.
3. **P1** — mobile-first audit, urgency-ordered nav, `why` provenance, then
   Claude/Codex adapters + hooks (unlocks context/usage/cost/age/PR).
4. **P2** — shared task list → message protocol → worktree/land → child
   jobs → autopilot.
5. **P3** — prompt scoping + templates + agent skills.
6. **P4** — resilience and long-tail items as they surface in usage.
