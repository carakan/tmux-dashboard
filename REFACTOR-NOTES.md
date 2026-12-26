# tmux-fzf refactor — completion record (2026-12-15)

The technical-debt cut is **done and committed**; the suite is at **91/91**.
This document is kept as a record of what changed, why, and the empirical
facts future edits should not re-derive.

## What was cut (all committed)

- **`.pane-render` batch 1 — shared `awk_prelude`.** One BEGIN block builds
  the agent-name (`aname`/`apid`), state (`stat`) and MRU rank (`rank`) maps;
  `render_flat`/`render_tree`/`render_picks` all reuse it instead of three
  copies of the parse.
  - **Gotcha:** prelude counters must NOT be bare `n`/`i`/`p` — `render_picks`
    keeps its row count in `n`. They are `na`/`ia`, `nst`/`is`, `ir`. The
    comment in the file says so; don't "simplify" the names back.
- **`.pane-render` batch 2 — field 3 = pane id, `ids` cache deleted.** Every
  emitted row carries the pane id (`%N`) in field 3 (via `id_of[tgt] = id`);
  `render_ids()` and the `ids` cache file are gone. Pane ids are stable
  across S:W.P index shifts, so `--id-nth=3` join tracking improved and one
  cache file + one awk lookup died.
- **`.pane-render` batch 3 — status-loop fork cuts.** `$(< file)` behind `-f`
  guards, one `busy_re` ERE for the capture-pane busy heuristic (phrases
  included), accumulation straight into `pane_statuses`, builtin legend loop.
  The 2-second refresh and every keystroke recompute no longer fork
  `cat`/`grep` 3–5× per pane.
- **`scripts/pane.sh` — MRU from the picked row.** The switch branch reads the
  pane id off field 3 of the picked row with a `^%[0-9]+$` guard, instead of
  the deleted `ids` cache. Version parse is now
  `read -r fzf_version _ < <(fzf --version 2>/dev/null)` (no `head`/`awk`
  forks); unset folds to 0 through the existing numeric guards.
- **`.envs` — dead `TMUX_FZF_POPUP_PINNED` removed** (nothing read it).
- **`scripts/window.sh` — link/move merged** into one branch running
  `tmux "$action"-window` (they differed only in the subcommand; both
  computed a dead `last_win_num`). **Rename via `tmux command-prompt -I`**
  with prefill, replacing the mkfifo+split-window apparatus whose fixed
  `/tmp` path collided across servers.
- **`scripts/session.sh` — detach list in one fork** (`list-sessions -F` +
  awk set filter; the old `grep "^$multi-line-list"` only ever matched one
  attached name). **New/rename via `command-prompt`**:
  `new-session -d -s '%%' ; switch-client -t '%%'` and
  `rename-session -t '$target' '%%'`.
- **`scripts/menu.sh` — single-pass parser.** The head/tail/wc fork-loop
  (4 forks per pair) is one `awk 'NR % 2 == 1'`; the lookup is an exact-match
  awk (`$0 == t { if ((getline) > 0) print; exit }`) instead of
  `sed -n "/$target/{n;p;}"`, which treated the item as a regex. Execution
  (`tmux -c {}` / `tmux popup … {}`) unchanged.
- **`scripts/process.sh` — signal map.** The 7-branch `_kill` elif chain is a
  nested case; pid+user come from one `read -r user pid _rest <<< …` instead
  of two awk forks.
- **`scripts/clipboard.sh` — printf format bug fixed.** `printf "$contents"`
  let a `%` in clipboard text act as a format spec; the `\n` literals now
  live in the string (`$'…'`) and the printf is `'%s'`.

## Tests

- **Fixtures fixed:** the tmux stub hardcoded macOS `$HOME`
  (`/Users/carakan/...`) while the restyle `~`-substitution uses the real
  `$HOME`. The stub heredoc is unquoted, so the path is now `$HOME/dev/…` —
  both machines agree. Baseline went 82/84 → 84/84 → **91/91**.
- **New checks (all green):**
  - Field-3 contract: every tree and picks row's field 3 matches `^%[0-9]+$`
    except `[cancel]` (field 3 `cancel`).
  - `[cancel]` records no MRU entry (the id must be one the stub lists —
    `pane.sh` prunes dead panes on every open).
  - `tick` re-renders from the cache alone: zero tmux calls.
  - Cache staleness: fresh stamp → no tmux calls; stale stamp → recompute.
  - Legend shows only states on screen (negative assertion for ⏳❓⏸).
  - Already covered, verified present: MRU record happy path (`pick
    recorded`), `TMUX_FZF_SWITCH_CURRENT=1`, parked state, path styles
    (basename/full; fish is the default in the flat-list test).

## Second pass (post-completion audit, 2026-12-15)

A fresh audit of the hot paths found and cut the forks the first pass
missed; suite stayed 91/91, and the awk/bracket-strip changes were smoke
tested against real tmux:

- **`.pane-render` `render_cached`** forked `cat` on *every keystroke*
  (change:reload → auto → cached). Now a builtin `read -r -d ''` +
  `printf '%s'` — the pattern `render_tick` already used.
- **`pane.sh`**: legend/index `cat` → `$(< file)` (both already `-f`
  guarded); the switch chain's three `sed | xargs` forks → parameter
  expansion (`"${target%%:*}"`, `"${target%%.*}"`) + direct tmux calls;
  `target_win`/`target_swap` seds → expansion; the break branch's
  `display-message | sed` pair and `list-windows | sort | head | sed` →
  bash strip + a max-index loop.
- **`window.sh`**: the `[session]` strip sed pair → bash; `src_win` and
  `target_swap` seds → `"${…%%: *}"`. (The multi-line `target=` sed in the
  kill path stays: per-line semantics need it.)
- **`session.sh`**: `[session]` strip → bash; both `[current]` seds →
  `${target_origin/\[current\]/$current_session:}` — also fixes a latent
  bug: a session name containing `/` or `&` broke the sed delimiter /
  replacement. (The multi-line `target=` sed stays, same reason.)
- **`.preview`** (runs on every cursor move): the flat-line `sed 's/: .*$//'`
  → `"${1%%: *}"`; `xargs -I{} tmux capture-pane` → direct call.
- **`keybinding.sh`**: `sed '1s/^/[cancel]\n/'` prepend → printf through a
  variable; the two `grep -o` probes → `[[ == *… ]]`; `awk | sed | xargs`
  → one awk (`sub(/^ +/, "")` folded in) + xargs.

Deliberately kept: `session.sh:60` and `window.sh:54` multi-line `target=`
seds (per-line cut semantics), the join `grep | sort | xargs` (multi-select),
the window-kill `sort -r | while` (multi-select), `main.sh:11`'s sed (one
fork, one launch).

## Third pass (coverage + two real bugs, 2026-12-15)

Six rewritten scripts had no tests at all (menu, process, clipboard,
session, window, keybinding). Each got a case file; the suite went from
91 to 188 checks over 10 cases. Two tests immediately caught real bugs
the first two passes had shipped:

- **session.sh detach listed nothing**: the attached-set awk keyed
  `k[name ":"]` but compared against names with the colon already
  stripped — the intersection was always empty. Fixed to `k[name]`.
- **`&` in the `[current]` replacement**: bash's `${var/pat/repl}`
  treats `&` in the replacement as the matched text — the same trap as
  sed, so the first-pass "fix" for names with `/` or `&` still broke on
  `&` (session `a&b` resolved to `a[current]b`). Both scripts now splice
  the prefix literally: `[[ "$t" == "[current]"* ]] && t="$cur:${t#…}"`
  (session.sh ×2, window.sh ×1).

Fork cuts that came with the pass: process.sh's per-open head+sed →
parameter expansion; menu.sh's `xargs -I{}` → direct tmux call (the
command is one line by construction); clipboard.sh's two-per-entry tr
forks → bash substitution, pick seds → per-line bash, and the
xargs-into-`sh -c` paste pipes → read loops (which also removed a
quoting hazard: an index with a quote would have been re-parsed).

Test-harness facts learned the hard way:
- A stub generated by `{ echo …; } > file` has no shebang and its lines
  execute as commands; generate stubs with a heredoc containing printf.
- The tool shell's `$$` (~2³⁰+n) is NOT killable from a child process
  here ("No such process") — pid-namespace artifact. The process
  fixture uses a live `sleep 30 &` child pid instead.
- `head -1` on the tmux log grabs the setup calls (list-windows,
  display-message); assert the action with `tail -1` or `grep <subcmd>`.

## Fourth pass (spinner lag, 2026-12-17)

Reported: the switch picker's fzf loading indicator ("spinner on the input")
flashed/lagged while typing, while the tree's per-pane busy glyphs animated
smoothly.

Root cause (live fzf 0.76.0): `--spinner` is a *streaming input indicator* —
it animates only while a reload is in flight, at ~9fps. The tick reload
finishes in ~20ms, so it draws 0–1 frames: isolated flashes, read as lag. The
tree glyphs are smooth because their frames are *content* — every tick
re-emits the list with the next glyph, riding the real redraws.

First attempt: sleep-fill the tick (`sleep 0.08; … tick`) to keep a reload in
flight. It smoothed the indicator but froze the tree in `--tmux` popup mode —
the sleep-filled reload spans the whole 0.1s interval, so fzf supersedes it
with the next tick before it completes, and the tick that re-emits the tree
barely runs (spin counter stuck at 1). Inline fzf did not show this; only the
popup/proxy path does.

Final fix: hide the indicator, keep the tick fast. The picker passes
`--no-spinner` (fzf >= 0.76) and the tick is a bare
`every(0.1):reload(.pane-render tick {q})` again. The tree's busy glyphs are
the spinner; they advance every tick with no in-flight reload needed. Verified
live (spin counter cycles each tick in the popup picker) and the suite is
green. The user's global config themes their own pickers' spinner
(`spinner:#568ea3`) — untouched; only this picker hides its indicator, because
fzf's in-flight indicator and the tree glyph compete for one reload slot.

## Fifth pass (previous panel marker, 2026-12-17)

The switch picker marks "the pane you came from" — the pane Enter returns
to — and opens the cursor on it. The marker used to be a bold-blue return
arrow (U+21A9) derived only from the MRU log, so `TMUX_FZF_MRU=0` (recording
becomes a no-op, rank stays empty) lost the marker entirely.

Two changes:

1. **Restyle**: bold-blue U+21A9 → bold-yellow left arrow (U+F060,
   `nf-fa-arrow_left`). In awk it is written as UTF-8 octal escapes
   (`mark_g = "\357\201\240"`): a literal PUA character does not survive some
   edit paths, and the awk program is a single-quoted bash string that cannot
   contain `'`.

2. **MRU-independent fallback**: `compute_snapshot` now also queries tmux's
   own previously-active pane — `tmux display-message -p -t '{last}'
   '#{pane_id}'` (what `last-pane` selects) — and passes it to awk as
   `lastpane`. When MRU recency yields no `lastid` (log off or empty) the
   `END` block falls back to it, guarded to a real pickable row
   (`lastpane in b`) that is not the current pane (`lastpane != id_of[cur]`).
   MRU still wins when recency exists.

The marker is baked into the cached tree at render time, so it persists
across ticks for free (`render_tick` only substitutes spin frames). Verified
live: with MRU off the marker sits on tmux's `{last}` pane and the cursor
opens there; the suite adds `MRU=0 marks tmux's last pane` (the stub answers
`STUB_LAST`). 10 cases / 190 checks green.

## Sixth pass (per-entity SWITCH_CURRENT, 2026-12-17)

`TMUX_FZF_SWITCH_CURRENT` was one global boolean: non-empty re-admitted the
current pane, window and session to all three pickers; unset excluded all
three. No way to include the current pane but not the current session.

Added per-entity overrides `TMUX_FZF_SWITCH_CURRENT_PANE` / `_WINDOW` /
`_SESSION`, resolved by one helper in `.envs` (`tmux_fzf_include_current`)
that every picker shares: per-entity `1` includes that entity's current, `0`
excludes it, unset/empty falls back to the global (non-empty includes —
legacy, even `"0"`); nothing set excludes. A per-entity `0` overrides a
global `1` — that is the point: mix include/exclude per picker.

Wiring: `session.sh` and `window.sh` gate their current-item strip on the
helper. `.pane-render` computes `excl_current` once in `compute_snapshot`
via the helper; both awk sites (`render_tree`, `render_picks`) read it, so
the pane path shares the same resolution. `session.sh` now computes
`current_session` unconditionally — the `[current]` row splice needs it even
when the current session stays listed. `render_flat` (kill/swap/break/resize)
is untouched by design: it splices a `[current]` row, not `excl_current`, so
the switch never applied there.

Tests: window and session each get an include (`=1`, global unset) and an
override (`=0` with global `1`) case. The pane tree renders byte-identically
for included vs excluded in the fixture (the current pane's row is the same
either way; only pickability differs), so the pane case is a parity smoke
test (`_PANE=1` reproduces the global `=1` tree); the helper is verified
directly and by the window/session cases. 10 cases / 195 checks.

## Documentation (env var reference, 2026-12-17)

README gained a consolidated **Environment variables** section: a detailed
table of every user-configurable knob — including `TMUX_FZF_SPINNER_CHARS`,
previously undocumented — plus the plugin-set internals and the deprecated
ones (`OPTIONS`, `BIN`, `PREVIEW_FOLLOW`, `POPUP_PINNED`). `SPINNER_CHARS`
was also added to the in-context pane-tree table. Docs only; the suite is
unaffected (10 cases / 195 checks). The GFM tables were render-verified with
marked: an escaped `\|` inside a code span is the literal pipe, an unescaped
`|` splits the cell — so the ORDER default uses `\|` and its meaning spells
"Pipe-separated" instead.

## Seventh pass (agent features, 2026-12-25)

Five agent-plane-inspired additions, all daemon-free:

- **done vs idle split.** The sidecar's exact `done` is now its own state: ✓
  bold green = a finished turn not yet looked at; ○ green = inferred idle (no
  running turn). Previously both rendered as the same green ✓. Session counts
  and the legend show both.
- **State filter.** `TMUX_FZF_PANE_STATE` (comma separated) restricts the tree
  and pickable rows to the listed states; `apply_state_filter` drops
  non-matching panes from `panes_raw` inside `render_fresh` only — flat and
  status stay unfiltered. `ctrl-x` in the switch picker cycles
  all→ask→running→done→idle→dead via a `state_filter` file in the picker cache
  dir, which wins over the env for the rest of the run.
- **Status-bar counter.** `.pane-render` gained a `status` mode
  (`render_status`) and `scripts/.status` wraps it for a `status-right`
  `#(…)` segment: colored per-state totals from the same snapshot.
- **Cleanup.** `scripts/cleanup.sh` kills dead panes then pane-less sessions
  and reports counts; also the pane picker's "cleanup" action.
- **Agent navigation.** `.pane-render` gained an `agents` mode (agent pane ids
  in server order, dead excluded); `scripts/agent-nav.sh` cycles prev/next
  with wrapping and selects window+pane; `main.tmux` binds M-k/M-j in the root
  table.

Trap worth remembering: `pane_statuses` is a variable holding CONTENT, not a
path — awk must `split(ENVIRON["pane_statuses"], …)`, not
`getline < ENVIRON[…]` (the filename idiom the ps/mru files use). The first
cut got this wrong and the filter silently emptied every tree.

Tests: pane.t.sh re-pinned for the glyph split; new status.t.sh,
state-filter.t.sh, cleanup.t.sh, agent-nav.t.sh. lib.sh's tmux stub learned
`#{pane_id}` (STUB_PANE_ID) and `#{session_name}:#{window_index}` for the nav
tests. Suite: 14 cases.

## Eighth pass (tier 2/3, 2026-12-25)

Quota viewer, revive, background tasks (wired into the menu), plus one
opt-in bundle — `scripts/agent-hub.sh` — kept out of `main.tmux` per the
user's explicit instruction (tier 3 = opt-in only).

- **quota.sh** — Claude: sed-extract `accessToken`/`subscriptionType` from
  `~/.claude/.credentials.json`, curl `api.anthropic.com/api/oauth/usage`
  with `anthropic-beta: oauth-2025-04-20`; parse `limits[]` (kind/percent/
  resets_at/scope.model.display_name) or the fixed `five_hour`/`seven_day`/
  `seven_day_opus` fallback with awk (no jq). 401 → "login expired". Codex:
  `codex -s read-only -a never app-server` in the background, JSON-RPC
  `initialize` → `account/read` (null `.account` = signed out) →
  `account/rateLimits/read` (`primary`/`secondary`: usedPercent,
  windowDurationMins 300→5h / 10080→week, resetsAt epoch). Reset times via
  runtime GNU/BSD date detection; a killed background server after 15 s
  (no `timeout` on macOS) yields "no answer".
- **.revive-record + revive.sh** — recording rides a guarded `pane-exited`
  hook (same per-event grep guard as the MRU hooks; `pane-exited` fires
  while the pane still exists so `#{pane_*}` formats expand — `pane-died`
  does not). Kind = exact/basename agent_re match, else the tmux-agent-status
  sidecar proves an agent (+ capture-pane for the real name), else skipped.
  History file capped at 50. The picker lists the newest 20 and relaunches:
  claude `--continue`, codex `resume`, other kinds a plain shell; session
  reused via `has-session -t "=ses"`. fzf hidden-index trick: idx column
  hidden with `--with-nth=2..`, full line returns, `cut -f` maps back.
- **tasks.sh** — registry `$XDG_CACHE_HOME/tmux-fzf-tasks`
  (`id\tcmd\tpath\tpane`); `add` = `new-window -d -P -F '#{pane_id}' -c dir`
  + record + print the pane id. State = pane-exists check; ports best-effort
  via pane_pid + one level of children + `lsof -iTCP:LISTEN`. Actions:
  focus/restart (re-links the registry to the new pane)/remove.
- **agent-hub.sh (opt-in)** — `list`/`state`/`send`/`wait`/`spawn`
  (lineage log `$XDG_CACHE_HOME/tmux-fzf-lineage`)/`focus`/`close`/`graph`/
  `sidebar open|close` (window named `agents` running a 2 s redraw loop, id
  in `$XDG_CACHE_HOME/tmux-fzf-sidebar`)/`workspace …` (membership = session
  option `@tmux_fzf_ws`)/`snapshot`+`restore` (list-panes TSV → recreate
  sessions/windows/pane counts + `select-layout`, then fzf -m relaunch of
  recorded agents)/`name` (claude -p suggestion, else directory basename).
- **.pane-render agents mode extended** to `id\ttarget\tpath\tkind\tstate`
  per agent pane (dead excluded). Trap: `agent_names` lines are
  `rootpid\x1fagentpid\x1fname` — the name is `substr(rest, q + 1)`, not
  `substr(rest, 1, q - 1)` (the first cut emitted pids as kinds; a live
  smoke caught it). `agent-nav.sh` reads field 1 only — unaffected.
- **test/lib.sh** — stub gained `list-sessions`, `set-option`/`show-option`
  (state in `$SANDBOX/opt.<ses>`), `new-window` → STUB_NEW_PANE, and the
  `#{session_name}`/`#{pane_pid}`/`#{pane_current_path}` format expansions.
  Traps: (1) the stub heredoc is UNQUOTED — a runtime `case "$*"` expanded
  at write time and silently answered every query with one session; escape
  as `case "\$*"`. (2) Every case MUST call `stub_tmux` or the real tmux
  leaks into the case (bit tasks + revive first run). (3) `tail -r` is NOT
  portable — this box's uutils/coreutils tail 0.8 rejects `-r`; revive.sh
  now reverses in pure bash (`rev_lines`, arrays are fine on bash 3.2).
  (4) lib.sh scrubs `STUB_*` too: an exported STUB_TMUX_LOG from an earlier
  sandbox leaked into later runs and broke pane.t.sh's `.preview` capture.
- **main.sh** — default ORDER extended with `quota|tasks|revive`; dropping
  an entry hides the feature (documented).

Suite: 18 cases (new: quota, tasks, revive; agent-nav re-pinned for the
extended agents output). Live smokes: quota popups, tasks add/picker,
sidebar open/close, snapshot/restore, workspace tag/destroy, hook install
+ fire.

## Ninth pass (UI enhancements ported from AgentsTmux, 2026-12-25)

Reviewed ahmad9059/AgentsTmux (a Rust tmux sidebar: folder-grouped agent
lists, animated status indicators, per-row git branch, usage panel with
bars) for primary-UI ideas; ported four, all into the existing fzf board:

1. **Re-skinable indicator vocabulary** (their `@sidebar_icon_*` /
   `@sidebar_color_*`): `TMUX_FZF_GLYPH_<STATE>` / `TMUX_FZF_COLOR_<STATE>`
   (ANSI/256 or `#RRGGBB`), resolved once per process by `resolve_styles()`
   in `.pane-render` and exported as `C_*`/`G_*`; the awk renderers, the
   legend and the status segment all read the one resolved table.
2. **Attention blink** (their blinking waiting dot): the `ask` color
   alternates bold↔dim on the animation tick via the spin counter's parity;
   `render_tick` swaps the cached color pair — no tmux call, no new timer.
3. **Git context badge** (their branch row): a ` ⎇branch±` segment on panes
   whose directory is a git work tree, from one cached
   `git status --porcelain -b --untracked-files=no` per directory per refresh
   (30 s TTL; non-repos cached negative), appended in tree, picks and flat.
4. **Menu usage header** (their usage panel, compacted): `quota.sh --report`
   feeds `main.sh`'s `fzf --header` when a provider reports limits; the
   "not logged in"/"not installed" lines are filtered, so an agent-less
   machine gets no header at all. `TMUX_FZF_MENU_USAGE=0` opts out;
   `TMUX_FZF_QUOTA_TIMEOUT` caps the probe at 6 s for the header.

Not ported, on purpose: folder-grouped headers (the tree is already
session ▸ window grouped), the pet, desktop notifications/sounds (the revive
recorder and the sidecar cover the attention path), and the ratatui sidebar
(the opt-in `agent-hub.sh` is this plugin's sidebar analogue).

Bugs the new test case (`test/cases/ui.t.sh`) caught while wiring this:
`spin_advance` never updated `spin_counter`, so the blink parity lagged a
tick; `resolve_styles` set `C_RUNNING` while every renderer reads `C_RUN`;
the test stub put the new path knob inside a single-quoted printf format,
where a runtime env knob can never expand; and cases inherited the live
`$HOME`'s tmux-agent-status sidecar, so a leftover sidecar row changed a
pane's state under unrelated assertions — `test/lib.sh` now exports a
sandbox `HOME`.

## Tenth pass (rust/tmfzf-board bootstrap, 2026-12-25)

Bootstrapped the optional Rust half after the AgentsTmux feasibility review:
`rust/tmfzf-board` (ratatui 0.30.2, crossterm 0.29, edition 2024, standalone
`[workspace]` so no parent workspace can absorb it) with three modes — the
live board TUI (default), `status` (one-shot plain summary), `--help`. It
consumes the bash contract `.pane-render agents` (`id target path kind state`,
\x1f-separated) verbatim: detection, sidecar resolution and state inference
stay in bash; the binary renders, animates locally at 10 fps (4-tick blink on
`ask`) and refreshes the snapshot every 2 s. `Enter` runs
`tmux switch-client -t <target>`.

`agent-hub.sh sidebar open` now launches the built binary when
`rust/tmfzf-board/target/release/tmfzf-board` exists and keeps the bash watch
loop as fallback; `agent-hub.t.sh` only asserts the `new-window` shape, so the
suite is unaffected (19/19 after the wiring).

Clipboard follow-up in the same pass: `y` yanks the selected agent's captured
pane content and `c` opens a tmux-buffer history (`Enter` copies a buffer);
both land in the `tmfzf-yank` tmux buffer and, when reachable, the system
clipboard through the user's `clipcopy` chain. Empirical: on this box the
tmux server env carries no DISPLAY/WAYLAND_DISPLAY and tmux does not forward
pane-originated OSC 52, so xclip-based copies from pane processes cannot land
— the board probes DISPLAY/WAYLAND_DISPLAY first and reports "tmux buffer
only" plus the retrieve command instead of claiming a copy. Note also that
xclip forks to the background and exits 0 even when its child cannot open
the display, so exit status alone cannot detect that; the env probe is the
honest check.

Numbers: warm-registry release build ≈ 9 s, binary ≈ 991 KB; a cold registry
build was not measured on this box. Still open, deliberately: per-platform
release binaries and any fzf-picker replacement. (The quota parser moved to
Rust in the eleventh pass below.)

## Eleventh pass (status segment + quota parsers migrated to Rust, 2026-12-25)

Continuing the bash→rust migration: the two fragile one-shot computations
moved into `tmfzf-board` as `segment` (the colored status-segment line, port
of `render_status` + `resolve_styles`: same order, same re-skinable table,
same trailing-space trim, no trailing newline) and `parse-claude` /
`parse-codex` (the awk shape-sniffers: jstr/jnum equivalents, `limits[]`
chunk split on `},\s*{`, fixed five_hour/seven_day fields, codex
primary/secondary slots with windowDurationMins→label mapping).

Delegation points keep the awk path as fallback: `scripts/.status` execs the
binary when present, `quota.sh` pipes bodies to it when present. The bash
orchestration that is platform-awkward stays in bash: curl timeouts, the
codex app-server spawn with its kill loop, and `fmt_reset`'s date(1) GNU/BSD
split.

Verified byte-identical against the awk originals: the live segment, claude
fixed-field and `limits[]` fixtures, and a codex rateLimits line. Suite
19/19 exercises the Rust paths (the tests run against the built binary).

## Twelfth pass (menu usage footer + cancellation feedback, 2026-12-25)

The launcher menu (`main.sh`) now keeps a usage log — one outcome per line at
`${XDG_CACHE_HOME:-~/.cache}/tmux-fzf-menu-usage`, capped at the last 500 —
and renders the three most-used entries plus a cancelled counter in fzf's
footer strip (`★ window ×2 · session ×2 · quota ×1 · cancelled ×1`), so the
bottom of the main window carries the recency signal without moving any list
entry. Cancellations are logged and announced (`tmux-fzf: menu cancelled` on
the status line) instead of closing in silence.

New case `test/cases/menumain.t.sh` (7 checks: footer content and ordering
with recency tie-break, untouched list, pick logged + dispatched, cancel
logged + announced, silent footer on a fresh install). Suite 20/20.

## Thirteenth pass (graphical board + rust migration tests, 2026-12-25)

The board gained a bottom strip: plan-quota gauges (threshold-colored, 30 s
refresh cadence, capped at four windows) beside sparklines of the running and
asking counts over a 60-sample ring at the refresh cadence. `fetch_quota`
parses `quota.sh --report` with a 3 s cap; the strip degrades to a plain
"no provider reports limits" line when no provider answers.

Migration tests: five unit tests in the crate (json scanners, object/arr
extraction, chunk splitting against the awk separator, env-style overrides
incl. malformed hex, blink phase) and `test/cases/rust.t.sh` (eight checks:
segment parity default and re-skinned, NO_RUST fallback parity, quota report
parity on both response shapes, status counts pinned to one snapshot, and
the crate's unit tests as a gated check). Suite 21/21.

New knobs: `TMUX_FZF_AGENTS_SNAPSHOT` (read a captured agents snapshot
instead of a live one — pins counts in tests) and `TMUX_FZF_NO_RUST=1`
(force the awk path everywhere the binary would be used).

## Fourteenth pass (MRU everywhere + rust mru subcommand, 2026-12-26)

The pane-only recency log became a per-namespace store under
`${XDG_CACHE_HOME}/tmux-fzf-mru/<ns>`, one append-only log per picker
(session, window, command, copymode, keybinding, process, tasks, revive,
clipboard, sidebar, menu and their `-action` menus). Every pick is recorded
and every picker suggests the last-used entry: `mru.sh suggest <ns>` hoists
the last key to the top of the candidate list and `mru.sh footer <ns>` adds
the `★ last: …` strip to fzf's footer. The menus' separate usage log and the
old pane log migrate into the store on first use; the single-argument
`mru.sh record <pane_id>` hook form keeps working.

`mru record/last/top/footer/prune/file` moved into the binary as
`tmfzf-board mru …` and `mru.sh` delegates to it; `TMUX_FZF_NO_RUST=1`
forces the awk path and the migration test pins both to the same bytes.
Prune stays in bash on purpose: the pane namespace filters dead panes
through `tmux list-panes`, which the binary deliberately does not reach
for. New crate tests cover the top ordering (count desc, recency, key) and
the record roundtrip; all 21 case files green, twice.

Two traps found on the way: `printf '%5\n'` in a stub script is a width
conversion, not the literal `%5` (the stub tmux died with "invalid format
character" and the prune live-set came back empty); and an order assertion
about list construction must clear the namespace first, because an earlier
pick in the same case legitimately hoists.

## Fifteenth pass (compute_snapshot + previewer in rust, 2026-12-26)

`compute_snapshot` moved into the binary as `tmfzf-board snapshot`: the
tmux list-panes pass, the process-tree agent walk, the sidecar resolution
including the wait-expiry cleanup and status-file rewrite, and the per-
directory git badge cache with its 30 s negative caching. It prints labeled
blocks (CUR/LAST/EXCL/MRU/PS lines, PANES/AGENTS/STATUS/GIT blocks) that
`.pane-render` parses back into the same globals the bash body fills, so
one `snapdump` mode dumps both paths for the parity check — byte-identical
on the live server and in the stub sandbox. The ps parse was the trap:
`splitn(3)` on a pid/ppid/stat/command line makes the ppid field the args
source; the command is field four and may carry spaces.

The previewers (`scripts/.preview`, `.preview-session`) now run the capture
through `tmfzf-board preview <target>`: the preview window is narrower than
the pane, so the binary folds long lines to `TMUX_FZF_PREVIEW_WIDTH` (a
conservative slice of the client, exported by `.envs`) — word fold, hard
split for overlong words, SGR re-emitted at each continuation — instead of
letting the right edge clip. `.preview-session` is now a two-line delegate
to `.preview`; the session target extraction is identical.

## Sixteenth pass (quota orchestration + CI releases, 2026-12-26)

The quota orchestration moved into `tmfzf-board quota`: credentials probe,
the curl call with `TMUX_FZF_QUOTA_TIMEOUT`, the codex app-server spawn with
a reader thread and the same 150×100 ms bounded wait the bash kill loop
uses, and the reset formatting. The JSON shapes stay in parse-claude/
parse-codex (now split into `*_rows` producers the stdin wrappers and the
orchestration share) so both halves parse identically. quota.sh delegates
the whole report to the binary and keeps the awk/curl/kill-loop body for
`TMUX_FZF_NO_RUST=1`; quota.t.sh pins report, expired-login and
codex-not-logged-in parity.

Three traps: rust `Command` output keeps the trailing newline bash's
`$(...)` strips, so the `-w '%{http_code}'` status code landed as an empty
string ("no response (network?)") until trimmed; GNU `date -d` understands
the RFC 3339 offset while the BSD branch must strip it — stripping on the
GNU side read the instant as local time, four hours off; and the bash status
loop emitted a pid-less `idle` for empty input lines while the rust port
skipped them, fixed by guarding the bash loop. The git badge also stops at
the first `...` (`${gbr%%...*}`), the tracking/ahead suffix is not part of
it.

`.github/workflows/ci.yml`: every push and PR runs cargo test, the stubbed
plugin suite and bash -n over the scripts; tag `v*` builds the board for
linux x86_64/aarch64 and macOS x86_64/arm64 and uploads tarballs with an
install README. Suite 21/21 twice.

## Seventeenth pass (agent work in the tasks picker, 2026-12-26)

The tasks entry now shows what the agents are doing, not only the custom
registry: `scripts/agent-tasks.sh` discovers one task list per agent pane —
the `.tasks` sidecar contract (`state<US>text`, todo|doing|done) first, and
when the agent keeps its own store, a replay of it: omp session transcripts
under `~/.omp/agent/sessions/<path-with-dashes>/` carry the todo tool calls,
and the newest transcript for the pane's directory is replayed (init/list
replaces the list, append adds, done marks). tasks.sh renders the agent
groups with per-agent progress (`✔d/t`) above the registry, and picking an
agent task focuses its pane.

Traps found on the way, all in the replay awk: the per-item `delete order;
delete state` wiped the items added one step earlier (the reset belongs to
the whole call); the init branch reset without adding (it must fall through
to the add loop); JSON array elements are separated by a bare `","`, not
`", "`; and the contract separates state from text with the unit separator,
so the awk's `print a, b` (tab) was unreadable by the bash consumer. Also:
this machine's bash ships a `ps` builtin that shadows PATH for shell
callers — stub `ps` fixtures only reach processes that exec PATH directly
(the rust binary), never a bash `ps` call; and the case sandbox's
XDG_CACHE_HOME is not `$HOME/.cache`, so fixtures must be written under
`$XDG_CACHE_HOME`. Suite 21/21 twice; live smoke shows the dotfiles omp
pane at ✔2/2 from its own transcript.

## Eighteenth pass (the remaining computations move to rust, 2026-12-26)

The last bash-only computations moved into the rust half as new
subcommands; each keeps its former bash body as the `TMUX_FZF_NO_RUST=1`
fallback, and parity checks in tasks.t.sh, revive.t.sh and agent-nav.t.sh
pin the two halves line for line:

- `agent-tasks`: discovery and the omp transcript replay. The agents
  contract is read back from the binary's own snapshot blocks (self-exec
  `snapshot`), so the inputs are exactly what `.pane-render` sees and there
  is no second source of truth. The replay port keeps the awk's semantics
  trap for trap: the known-text map survives an init, a done naming an
  unknown item marks nothing.
- `tasks`: the registry rows with their live state — liveness is list-panes
  membership, the port is pane pid plus children through one ps pass and
  lsof's LISTEN rows, the port being what follows the last colon of the
  NAME column; the state string is `running :<port>`, space included.
- `revive`: the row shaping and the age buckets. The parity check freezes
  the ages an hour old first, because a live `s ago` column races the clock
  between the two runs.
- `cycle <direction> <pane>`: the wrap-around agent pick; agent-nav
  delegates the choice and keeps the select-window/select-pane side effects.

Unit tests now pin the replay semantics, the cycle wrap, the age buckets
and the contract left-trim (11 total). Suite 21/21 twice; the live smoke
still shows the dotfiles omp pane at ✔2/2 from its own transcript.

## Nineteenth pass (peers: parent links and the orchestrator role, 2026-12-26)

Reviewed zazencodes/tmux-agent-plane for the "agents that know about each
other" idea and took its two structural mechanisms, minus the daemon: the
parent link and the per-project orchestrator role now ride on plain tmux user
options. `agent-hub.sh spawn` writes `@tmfzf-parent` onto the new pane;
`agent-hub.sh orchestrator set|clear [pane]` stores `<pane> <agent pid>` in
the session option `@tmfzf-orchestrator`. The snapshot appends both options
as the last two PANES fields in the rust half and in the bash body alike, and
the agents contract grew three fields (parent, role, agent pid); the role
counts only on the row of the pane it names while that agent process still
runs, so a replacement never inherits it and a stranger cannot clear it.
`agent-hub.sh list --json` is the machine-readable peer view; the README
gained a "How it is implemented" overview and an "Agents that know each
other" section, and FUTURE-WORK.md records the tap and tmux-agent-status
features left on the shelf.

Two traps cost time here. A case stub whose `printf` format ends in `%%s`
emits a literal "%s" and, with two arguments, bash repeats the whole format:
the stub silently doubled every pane row. And a stub `set-option` loop whose
recording branch forgets `shift` spins forever on the value argument, which
reads as a hung case, not a stuck loop.

## Twentieth pass (quicksilver menus, 2026-12-26)

The main menu and the user menu now search like a quicksilver: each line
carries a unit separator and a dim ANSI subtitle — the sub-options an entry
opens in main.sh, the paired command in menu.sh — so the query matches the
subtitle too ("detach" expands session, "nano" expands open readme) while
the bright part stays the feature or choice, and `--preview` peeks the
subtitle or command before the jump. fzf matches the whole line by default
and `--with-nth` would have restricted matching to the displayed field, so
the subtitle rides on the line and is stripped back off on accept
(`%%sep*` for the feature, code-point removal for the command). Verified
against real fzf 0.76: `--filter detach` and `--filter codex` return the
expected lines.

## Twenty-first pass (expanded sub-items, preview panel dropped, 2026-12-26)

The quicksilver menus lost their preview panel and gained expanded children:
every feature entry now lists its sub-options as dim child lines
(`session › detach`), so one pick dispatches `scripts/<feature>.sh <action>`
directly and the hop through the sub-picker disappears. The accept path
strips the dim codes, splits on ` › ` for child lines, and falls back to the
unit separator for feature lines; the MRU log keeps recording the feature.
The preview panel was removed from both menus on request — the dim subtitle
and the expanded children already carry what the preview would have shown.
A case asserting "no preview" must match `--preview=`, not `--preview`:
`FZF_DEFAULT_OPTS` from scripts/.envs carries `--preview-window`, which a
loose glob swallows.

## Twenty-second pass (sub-items expand on typing, 2026-12-26)

The expanded child lines no longer sit in the first frame: `scripts/.menu-gen`
emits feature lines while `FZF_QUERY` is empty and adds the `feature › sub`
children once it is not, and the menu feeds that one generator to both the
first frame and a `change:reload` binding — fzf exports FZF_QUERY to every
child process, reload commands included, so the expansion happens per
keystroke and folds back when the query is cleared. The catalog (item,
description, sub-options per entry) travels in TMUX_FZF_MENU_CATALOG.

## Twenty-third pass (the live pane outranks the sidecar, 2026-12-26)

A hook-written sidecar that stops firing pinned its last state forever: one
`ask` from yesterday held the blinking red ❓ on a working agent and hid the
spinner. Both halves now resolve state in one order — parked, then the timed
wait, then what the pane shows (spinner → running, question on screen → ask),
then the sidecar's exact state only while its file is fresh
(`TMUX_FZF_STATUS_TTL`, default 900s, mtime-based; the bash stat flags are
probed once because GNU and BSD disagree), then idle. The ask vocabulary
doubles as a self-refreshing capture heuristic: a question scrolls out of the
pane once it is answered.

The investigation also exposed an environment leak that had been skewing
every manual probe: the tool shell exported TMUX_FZF_DIR at the installed
clone, so the rust half's child `.pane-render` was months-old code while the
repo was new. test/lib.sh now pins TMUX_FZF_DIR to the repo for every case,
and the pane and status cases were re-pinned to the new precedence (a done
sidecar on a busy pane loses to the spinner; the same sidecar on an idle pane
still replaces inference, glyph and legend included).

## Twenty-fourth pass (a bell for the agents that need you, 2026-12-26)

The ask state now wears a bell (🔔) instead of a question mark and pulses on
every surface that refreshes: the tree and the board alternate bold/dim per
animation frame as before, and the status-bar segment flips between bold and
dim through a shared pulse counter (`$XDG_CACHE_HOME/tmux-fzf/seg-spin`) that
both halves bump on every render — whichever half wrote the bar last, the
next refresh pulses. The counter is a file, not a daemon: one read, one
increment, parity out.

Two test-hygiene facts came out of shipping it: the rust migration case was
running against the live server, whose state flips under the case itself (the
pane running the case is busy), so it now installs the stub server up front;
and cleanup.t.sh's fixture taught us to keep fixtures inside the case sandbox,
never a shared path.

## Twenty-fifth pass (the finished icon again, 2026-12-26)

Shipping "the live pane outranks the sidecar" broke the finished icon: a
finished turn leaves its spinner frame in the last output lines, and a capture
that outranks everything reads those remnants as working, so a done pane wore
⣽ and the ✓ disappeared. The capture was outranking not stale sidecars — the
TTL already handles those — but fresh ones, which are the exact truth. The
precedence is now: fresh sidecar exact state wins; a stale sidecar says nothing
and the capture takes over; and a capture busy match is re-sampled once after
0.35s because a running TUI rotates its braille frame while a frozen remnant
does not — frozen means the finished icon, rotating means working.

The stub server gained the distinction: %3's spinner rotates on every capture,
%4's is frozen, so both branches have a case behind them.

## Empirical facts (verified, do not re-derive)
- A finished agent turn leaves its spinner frame on screen; a single capture
  cannot tell it from a running turn, but two captures 0.35s apart can.
- The rust half's fetch() runs `{plugin_dir}/scripts/.pane-render agents`, so
  a wrong plugin_dir silently swaps the inference under the binary; probe with
  the env pinned, not assumed.
- A case that tests against the live tmux server is flaky by construction:
  the pane running the case is itself an agent pane and flips busy/idle
  between the two halves of any parity check.
- fzf exports FZF_QUERY (and FZF_ACTION, FZF_KEY, …) to every child
  process, which is what makes change:reload generators query-aware.
- fzf 0.76: `--with-nth` transforms display AND matching; `--nth` restricts
  fields of the transformed line. To show one field but search two, keep
  both fields on the raw line and hide one with dim ANSI instead.
- The ps builtin shadows PATH in every bash child on this machine: a bare
  `ps` inside a script never sees a stub `ps` on PATH. The bash halves must
  call `command ps`; the rust binary's `Command::new("ps")` already does.
- Test fixtures never hardcode the user: the process case's ps stub and row
  assertion pinned `carakan`, but the same-user branch compares the column
  against `whoami` and the runner's user is `runner`. Use `$(whoami)`.
- The GitHub ubuntu runners' awk counts CHARACTERS (UTF-8 wide) where this
  machine's mawk counts bytes: any `substr` offset computed from `index()`
  over a multibyte needle (the " · " detail separator) must measure the
  needle (`length(" · ")`), never hardcode its byte width — a hardcoded 4
  ate the first path character in every pick list on CI (suite run 51956552191).

- **`command-prompt` takes `-t target-client`, NOT `-c`** (`-c` → "unknown
  flag"). `TMUX_FZF_CLIENT_ARG` carries `-c`, so pin the client with a
  separate `cp_client="-t $TMUX_FZF_CLIENT"`.
- **Bare `;` is the command separator in tmux-parsed command strings**
  (command-prompt templates, source-file lines). `\;` is NOT — it becomes a
  literal token and the rest of the sequence dies.
- **`tmux -c <string>` runs the string through the user's login shell** (not
  as tmux commands) — that is what menu.sh's `tmux -c {}` relies on.
- **`$(< file 2>/dev/null)` returns EMPTY even when the file exists** (bash
  5.3): the optimization applies only when the stdin redirection is the sole
  redirection. Use `-f` guards + bare `$(< file)`.
- `command-prompt` with no attached client → "no current client"; via
  `run-shell -b` it falls back to the most recently active client, which is
  why `cp_client` pinning matters with multiple clients.
- fzf: `--with-nth` transforms before `--nth`; `--id-nth` indexes original
  fields; `reload` drops multi-select marks, `reload-sync` preserves them;
  `{}` in preview = the original line.
- **tmux `{last}` is a valid target specifier** — `display-message -p -t
  '{last}' '#{pane_id}'` returns the previously-active pane's id, with or
  without `-c <client>`. `#{pane_last_id}` / `#{window_last_id}` are NOT
  format vars (empty).
- **The `.pane-render` awk program is a single-quoted bash string** — any
  `'` inside it (even in a comment) ends the string early and bash then
  parses awk source. Write glyphs as octal escapes (`\357\201\240`), never
  literal apostrophes.
- **tmux validates hook names** — `set-hook -ag pane-died`, `pane-exited`,
  `after-split-window`, `after-new-window`, `after-kill-pane` all exist; a
  bogus name fails silently (as does `set-hook` on tmux < 3.2 without
  popups). Guard installs with a per-event grep so re-sourcing is a no-op.
- **`tail -r` is GNU/BSD only** — uutils/coreutils tail (0.8) errors
  "unexpected argument '-r'". Reverse files in pure bash when a script must
  run anywhere; the count form (`tail -50`) is fine everywhere.
- **`codex app-server` speaks JSON-RPC over stdio** — `initialize` first,
  then `account/read` / `account/rateLimits/read`; `.account` null means
  signed out. `windowDurationMins`: 300 = 5 h, 10080 = week.
- **Claude quota endpoint** — `GET https://api.anthropic.com/api/oauth/usage`
  with the OAuth token from `~/.claude/.credentials.json`
  (`.claudeAiOauth.accessToken`) + `anthropic-beta: oauth-2025-04-20`;
  401 = expired token. Response: `limits[]` or fixed
  `five_hour`/`seven_day`/`seven_day_opus` with utilization + resets_at.

- **A stub's single-quoted printf format blocks env knobs**: the stub tmux's
  `list-panes` format in `test/lib.sh` is single-quoted, so a `${STUB_X:-…}`
  inside it never expands at stub runtime — a knob must travel as a `%s`
  argument computed from a variable line above the printf.
- **Tests need a hermetic HOME**: the tmux-agent-status sidecar lives under
  `$HOME/.cache`; a case inheriting the live HOME reads live sidecar rows and
  a pane's state (and therefore its subprocess listing) changes under
  unrelated assertions. `test/lib.sh` exports `HOME="$SANDBOX/home"`.
- **cargo -q ends its output with a blank line**: `| tail -1` grabs the
  blank, not the test result; grep for `test result:` instead.
- **The state inference flips between live calls**: two consecutive
  `.pane-render agents` runs can disagree about a pane's state, so any test
  comparing two live observations of it must retry until they agree or pin
  both sides to one captured snapshot.
- **ratatui 0.30 delegates widgets to ratatui-widgets**: `Sparkline` has no
  `::new`; use `Sparkline::default().data(iter).max(n)` with items that are
  `Into<SparklineBar>` (`&u64` qualifies), and `Color::DarkRed` does not
  exist — dim it instead.
- **Per-case tmux stubs override lib.sh's**: a case that replaces the stub
  must special-case `#{pane_in_mode}`, or `main.sh` keeps `copy-mode` in the
  menu and the first stub pick becomes `copy-mode` instead of the first
  ORDER entry.
- **awk's line-joining hides newlines from shape-sniffers**: quota.sh's awk
  builds `body` by concatenating `$0`, so its `[ ]*` separators never see
  newlines; a Rust parser reading the same JSON on stdin does, and a splitter
  that skips only spaces/tabs mis-chunks multi-line `limits[]`. Skip any
  whitespace after the comma.
- **AgentsTmux indicator vocabulary** (for re-reference): running = braille
  spinner, background = orbiting dot, waiting/attention = blinking `●`/`◌` on
  a 4-tick phase, idle = `○`, error = `◉`, unknown = `·`; colors via
  `@sidebar_color_*` (256 or hex); per-agent git branch row; a usage panel
  with 5h/week bars at the bottom of the sidebar.

## Deliberately NOT changing (decided, don't re-litigate)

- Version gates (`have_timer` ≥0.73, `have_identity` ≥0.71,
  `have_spinner` ≥0.76): ~12 documented lines, cheap, keep.
- `mru.sh`, `main.tmux`, `main.sh`, `copy-mode.sh`, `keybinding.sh`,
  `command.sh`: audited, fine as-is.
- Picks mode stays (it's the query-filtered list; not debt).
- Menu commands remain shell commands (`tmux -c {}`), not tmux commands.

## UX change to flag (revertable)

Window/session naming now opens a tmux `command-prompt` line instead of a
30% split-window with a fifo. If the user dislikes it, the old apparatus is
recoverable from git history (one block per script).

## Workflow reminders

- Commit: `git -c commit.gpgsign=false commit …` (no gpg key on this box;
  the eval `commit` namespace fails with "gpg failed to sign the data").
- Push: `git -c credential.helper='!gh auth git-credential' push
  https://github.com/carakan/tmux-fzf master`, then `git fetch -q origin`
  here, then `git pull --ff-only -q origin master` in
  `~/.tmux/plugins/tmux-fzf`.
- Portable to macOS: no GNU-only flags, no `flock`, no `tac`; ONE-TRUE-TO-RULE
  awk (no command getline); bash 3.2 compatible (no associative arrays).
- fzf ≥ 0.53 baseline; user runs 0.75. Keep README tiers in sync with code.
- Reviewer subagent is broken here (429) — audits are personal.