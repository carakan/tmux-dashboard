# Pane picker ("panel") audit — after the Rust migration

Reference point: `b146048` (last commit before the Rust half landed on master),
current master after pulling: `1339e5b` (70 commits ahead). The pane picker
lives in `scripts/pane.sh` (fzf wiring) and `scripts/.pane-render` (snapshot +
tree / picks / flat / legend / status / agents / cycle / header).

Method: diffed `scripts/pane.sh`, `scripts/.pane-render` and `scripts/mru.sh`
between `b146048` and `1339e5b`; ran the real renderer against the live tmux
server with a dump-only `fzf` shim (no pane switched); replayed the state
filter and the timer refresh; then pinned each defect with a test.

## Findings (fixed)

| # | finding | evidence | fix |
|---|---|---|---|
| F1 | **MRU rank used the first occurrence of a pane id.** The append-only log holds duplicates between picker opens (hooks append on every switch; prune only runs when the picker opens), and the renderer's awk prelude kept the first hit while ranking. | live log newest `%4`, renderer ranked `%3` first; tree order diverged from `mru.sh list` | prelude reads the log into an array and walks it backwards, so the newest occurrence wins (`scripts/.pane-render`) |
| F2 | **The "pane you came from" marker picked the wrong pane.** `(!(id in lastseen) \|\| r < lastr)` short-circuits: every row is a new id, so the condition was always true and the last row in `tmux list-panes` order won, not the best MRU rank. | current `%4`, next MRU `%2`, marker and `start:pos(9)` landed on `%17` (`main:5.3`) | `(lastid == "" \|\| r < lastr)` |
| F3 | **Session/window lines jumped to the excluded current pane.** `srank/star` and `wrank/wtar` were updated before the `excl_current` check (regression from the "current pane read-only" commit `c932083`; before it the exclusion came first). When the current pane was the most recent (always just after switching to it), Enter on the session or window row was a no-op and the pick re-recorded the current pane. | live session row target `main:1.4` = the current pane; the ops window row also targeted the current pane | ordering still counts the current pane (its group keeps its MRU place), but `star`/`wtar` are chosen from pickable panes only; a session whose only pane is current falls back to its own target |
| F4 | **Session aggregates omitted `wait` and `parked`.** The legend and the status segment showed both; the tree session line dropped them. | parked `%3` + waiting `%5` → session line showed neither | counts for `wait` (`t`) and `parked` (`p`) added and rendered after `ask` |
| F5 | **`ctrl-x` filter cycle skipped `stuck`, `wait` and `parked`.** It went all → ask → running → done → idle → dead, so three renderable states were unreachable from the picker. | cycle test | full cycle in the status segment order: all → stuck → ask → running → done → idle → wait → parked → dead → all |
| F6 | **Legend ignored the active state filter.** It read every pane in `pane_statuses`, so a filtered tree advertised states it could not show (contradicting its own comment). | `TMUX_FZF_PANE_STATE=wait` header listed busy/done/idle | legend derives its state set from the filtered `panes_raw` |
| F7 | **The header froze at picker start.** After a `ctrl-x` cycle the active filter was invisible and the legend kept the pre-filter states. | — | new `.pane-render header <action>` mode prints title + live legend + active stop + keys; pane.sh builds its header from it and the `ctrl-x` bind chains `execute-silent(cycle)+reload(auto)+transform-header(header)` (ordered, no race) |
| F8 | **Docs listed the state set without `stuck`** (README `TMUX_FZF_PANE_STATE` rows, "Filtering by agent state", `.status` header comment) and documented the short cycle. | README | docs aligned to the eight states and the full cycle |

## State coverage after the fix (every stage)

| stage | stuck | ask | running | done | ready (was idle) | wait | parked | dead |
|---|---|---|---|---|---|---|---|---|
| tree pane row (`state_glyph`) | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| tree session counts | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ (F4) | ✓ (F4) | ✓ |
| picks view (typed query) | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| flat list (kill/swap/break/resize) | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| header legend | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ (follows filter, F6) |
| `ctrl-x` cycle | ✓ (F5) | ✓ | ✓ | ✓ | ✓ | ✓ (F5) | ✓ (F5) | ✓ |
| `.status` segment | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| `agents` contract / navigation | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | skipped by design |

Ordering/navigation invariants restored:

- Tree order = hierarchical MRU by **last** occurrence (F1), current pane
  included in the ordering but never a pick target (by design), and every
  session/window line targets the most recent **pickable** pane in its group
  (F3).
- The `` marker and `start:pos(N)` land on the most recent non-current pane
  (F2), falling back to tmux `{last}` when MRU is off or empty.
- `TMUX_FZF_MRU=0` is still plain list order; the session line target now
  follows the pickable rule there too.

## Verification

- `test/cases/pane.t.sh` — 106 checks, including new cases: duplicate MRU log
  ranks last occurrence first, marker ignores row order, session/window targets
  are pickable when the current pane is the newest, session counts for
  parked/wait, legend follows the filter.
- `test/cases/state-filter.t.sh` — 26 checks: full cycle order for all eight
  states, `header` mode names the active filter, join header has no filter key.
- Full suite `test/run.sh`: 25 passed, 0 failed. One pre-existing, unrelated
  `FAIL` line remains in `test/cases/preview.t.sh` (it expects `setsid`,
  which macOS does not ship; the case has no `finish` call, so it does not
  count against the run — it fails on clean `1339e5b` too).
- Live: real fzf in a scratch tmux session with the real `ctrl-x` bind chain —
  header changed from `(all)` to `(stuck)` … `(running)` and the legend
  followed the panes left on screen.
- `test/compare-panel.sh [ref] [query]` — the live before/after harness used
  for the audit: runs `scripts/pane.sh switch` from a git-archive of `ref`
  and from the working tree against the real tmux server, captures the list,
  argv, header, binds and MRU ordering (fzf replaced by a recorder shim that
  cancels, so nothing is switched), then replays the captured argv into real
  fzf inside a scratch tmux server sized like the popup for a live screen
  capture. `./test/compare-panel.sh b146048 omp` prints both trees, the diff,
  the target order, header/binds, the filtered picks views and both renders.

## Remaining tasks (backlog, not done)

1. **`join` filter key.** Join keeps its tree static while typing (marked rows
   must survive), so it has no `ctrl-x`. Adding one means `reload-sync` with
   `--id-nth=3` (already in place for join's timer refresh) — worth it only if
   filtering during multi-select is wanted.
2. **Multi-state cycle stops.** `TMUX_FZF_PANE_STATE` accepts a comma list
   (`ask,wait`); the cycle stops are single states. A few preset stops
   (`ask,wait` "needs you") could be added between `dead` and `all`.
3. **Blinking `ask` in session counts.** Pane rows pulse the ask glyph on the
   tick; the session aggregate uses the steady bold colour. Same fix pattern
   as `render_tick`'s `C_ASK`/`C_ASK_B` swap, if the count should pulse too.
4. **`render_tick` frame substitution is global.** It replaces every braille
   frame in the cached text; a git branch name containing one would animate.
   Narrow the substitution to the glyph slots (or keep as-is — practical risk
   is nil).
5. **MRU log growth between opens.** Prune only runs at picker start; a long
   session with many switches can grow the log before the next open. Cap on
   record is impossible without rewriting (breaks the single O_APPEND write) —
   record what matters is bounded by prune; no action unless it bites.
