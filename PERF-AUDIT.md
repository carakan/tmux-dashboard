# Pane render performance audit

Measured on 2027-01-01 against `dbe5865` (macOS, tmux 3.8, 9 pane dirs, 5 omp
panes, fzf 0.77). Goal: the pane picker opens **instantly** (pane list on
screen) and the process/agent detail (states, subprocess tree, git badges)
arrives after, never blocking a keystroke.

## What was measured

```
tmzfzf-board snapshot   cold cache, real omp sessions   0.98 s   <-- first open
tmzfzf-board snapshot   cold cache, no omp sessions     0.24 s
tmzfzf-board snapshot   warm cache                      0.15-0.20 s
.pane-render refresh    warm                            0.19 s
.pane-render refresh    first invocation                1.18 s
.pane-render refresh    fresh picker cache, warm tmp/OS  0.19 s
.pane-render tick       picker cache set                0.006 s
.pane-render auto       picker cache set                0.005 s
.pane-render header     warm                            0.008 s
mru.sh prune                                         0.031 s
```

Subprocess timeline of a cold snapshot (wrapper around `tmux`/`ps`/`git`):
tmux 3 calls = 0.079 s; **0.88 s gap** inside the pane loop before the git
pass; 9 `git status` calls spawn together and finish in ~70 ms.
With `HOME` emptied (no sidecars, capture path): several **350 ms** gaps —
one per spinner re-sample — interleaved with 25 ms `tmux capture-pane`
spawns.

## Root causes, in order of pain

1. **The picker waits for the whole snapshot before fzf opens.**
   `scripts/pane.sh:108` runs `tree="$("$CURRENT_DIR/.pane-render" refresh)"`
   synchronously; `refresh` recomputes everything (`compute_snapshot` ->
   `snapshot_rust`, then tree+picks+legend, writing cache). First open after
   a cache miss costs 0.7-1.2 s of blank screen. Every 2 s the fzf
   `every(2):reload(refresh)` runs the same full snapshot synchronously in
   the reload; a keystroke whose `auto` sees a stale stamp also re-renders
   synchronously (`render_cached` -> `render_fresh`).
2. **`std::thread::sleep(350ms)` in the spinner rotation check**
   (`rust/tmfzf-board/src/main.rs:1858`, bash twin `.pane-render:1582`).
   For every pane whose capture looks busy and whose cached sample is
   missing/stale/identical, the snapshot sleeps 350 ms and captures again —
   serially, inside the pane loop. Genuine busy panes with a frozen spinner
   pay it on **every** refresh. This is what makes refreshes janky.
3. **Cold omp transcript parse: 0.74 s.**
   Cold cache with real omp sessions 0.98 s vs 0.24 s without them. The v4
   memo (`main.rs:1580-1655`) resumes appends from the stored offset, but a
   cache miss / rewrite falls back to `read_to_string` of the whole file and
   a full line pass — live transcripts here are 54 MB, 101 MB, 200 MB.
4. **Serial per-pane subprocess work.**
   `tmux capture-pane` per ambiguous pane (~25 ms each) is spawned
   sequentially; `ps` once (~50 ms) is fine; `git status` for 9 dirs every
   30 s TTL is already spawned in parallel (~70 ms wall) — not a problem.
   Rust also spawns `date` (`main.rs:2309-2332`) for formatting.
5. **Startup chrome before fzf:** `mru.sh prune` 31 ms, `header` 8 ms,
   `.envs` 2 ms — negligible once (1) is fixed.

## Tasks

Detailed specs, file:line anchors, tests and acceptance criteria live in
`PERF-TASKS.md`.

- **PERF-1 — Instant open, background refresh (progressive render).
  DONE (`781a84c`).** The picker seeds fzf from
  `${XDG_CACHE_HOME:-~/.cache}/tmux-fzf/pane-picker/` (or `.pane-render
  quick`, one `list-panes` call) and adds `start:reload(refresh)` for the
  full board; `render_cached` (`auto`) serves the cache and spawns one
  locked background refresh, never a synchronous recompute. Test:
  `test/cases/pane-open.t.sh` (29 checks), `pane.t.sh` 111, full suite 46/46.
- **PERF-2 — Remove the 350 ms sleep from the snapshot (bash + Rust parity).
  DONE (`e46a7e7`).** No `sleep`/`thread::sleep` in the snapshot path; the
  per-pane `cap/<pid>` sample is 3 lines (timestamp, busy token, FNV-1a/32
  screen fingerprint); same token + same fingerprint across refreshes →
  frozen (done), differing token/fingerprint → running, missing/stale →
  provisional running (next refresh decides); one capture per pane per
  refresh. Warm snapshot 0.15–0.20 s → 0.113 s; cold capture path 0.73–1.2 s
  → 0.32 s. Full suite 46/46 green.
- **PERF-3 — Bound the cold transcript parse. DONE (`f977628`).** A memo
  miss or rewritten transcript reads only the last
  `TMUX_FZF_TRANSCRIPT_TAIL_BYTES` (default 3 MiB) in both halves — the
  partial first line is dropped, the memo keeps absolute offsets so appends
  still resume at EOF, and a window with no assistant signal falls back to a
  streamed full parse. Rust cold snapshot 0.18–0.23 s → 0.043–0.050 s; bash
  cold refresh 0.45–0.57 s → 0.23 s. `omp-adapter.t.sh` 47 checks, full
  suite 46/46.
- **PERF-4 — Snapshot subprocess budget. DONE (`09ad8c4`, merged `e03ea37`).**
  Both halves run the state loop in two phases: pre-capture layers, then a
  bounded concurrent `capture-pane` pool (Rust `thread::scope`, 8 at a
  time; bash slot-bounded subshells), then the busy/ask/done/stuck analysis
  in the original row order with one batched `ps` CPU sample for every
  deferred stuck check. Rust warm snapshot 26–28 ms → 14 ms; six ambiguous
  agent panes 641–645 ms → 120 ms (~5.4×); bash refresh 672–685 ms → 174 ms
  (rust snapshot) / 265 ms (bash loop). `perf.t.sh` 52 checks (overlap
  proven in both halves), rust parity 13, full suite 46/46. The current-pane
  probe, quota `date` spawns and `{last}` probe were left alone with reasons
  in PERF-TASKS.md.

## Not render latency (stays open in FUTURE-WORK)

- zazencodes 7 — **Hidden-window pre-sizing** (resize jank between agents).
- fleet 9 — **Listening ports per agent** (`lsof` on the slow tick).
- Everything else in `PRIORITIES.md` P1-P4 is feature work, not render speed.
