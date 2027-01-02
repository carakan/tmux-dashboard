# Performance tasks — detailed plan

Companion to `PERF-AUDIT.md`. Measurements on 2027-01-01, macOS, tmux 3.8,
9 pane directories, 5 omp panes (transcripts 54/101/200 MB), fzf 0.77,
baseline `dbe5865`.

Goal: the pane picker (`scripts/pane.sh switch`) opens **instantly** with the
pane list on screen; the process/agent enrichment (states, subprocess tree,
git badges) lands behind it; a keystroke or the 2 s board refresh never blocks
on slow subprocess work; the status segment (`scripts/.status` →
`.pane-render status`) stops paying the same costs.

## Baseline numbers

| measurement | value |
|---|---|
| `tmzfzf-board snapshot` cold cache, real omp sessions | 0.98 s |
| `tmzfzf-board snapshot` cold cache, no omp sessions | 0.24 s |
| `tmzfzf-board snapshot` warm | 0.15–0.20 s |
| `.pane-render refresh` warm / first invocation | 0.19 s / 1.18 s |
| `.pane-render tick` (picker cache set) | 0.006 s |
| `.pane-render auto` (picker cache set) | 0.005 s |
| `.pane-render header` | 0.008 s |
| `mru.sh prune` | 0.031 s |
| `.pane-render quick` (after PERF-1) | 0.056–0.084 s |
| seeded open (5-file copy + header) | ~0.010 s |

Subprocess timeline of a cold snapshot (wrappers around `tmux`/`ps`/`git`):
3 tmux calls = 0.08 s; **~0.88 s gap** inside the pane loop (350 ms spinner
re-sample sleeps + serial captures); 9 `git status` calls spawn together and
finish in ~70 ms. Cold cache vs no-omp delta = **0.74 s of transcript parse**.

How to re-measure:

```sh
cargo build --release --manifest-path rust/tmfzf-board/Cargo.toml
B=rust/tmfzf-board/target/release/tmfzf-board
time $B snapshot >/dev/null                             # warm
X=$(mktemp -d); time XDG_CACHE_HOME=$X $B snapshot >/dev/null; rm -rf $X  # cold
time bash scripts/.pane-render refresh >/dev/null
time bash scripts/.pane-render quick  >/dev/null
TMUX_FZF_PANE_CACHE=$(mktemp -d) bash scripts/.pane-render refresh >/dev/null
```

For a subprocess breakdown, wrap `tmux`, `ps`, `git`, `sleep` with logging
shims (see `test/cases/perf.t.sh` for the pattern) and put the shim dir first
on `PATH`.

## Root causes (ordered by impact)

1. **Open blocked on a full snapshot** — `scripts/pane.sh` ran
   `tree="$("$CURRENT_DIR/.pane-render" refresh)"` before fzf started; every
   keystroke (`change:reload(auto)`) re-rendered synchronously when the
   stamp was stale (`render_cached` → `render_fresh`). *Fixed: PERF-1.*
2. **350 ms blocking sleep in the spinner rotation check** —
   `rust/tmfzf-board/src/main.rs:1858` (`std::thread::sleep(350ms)`) and the
   bash twin `scripts/.pane-render:1595` (`sleep 0.35`) inside the pane loop.
   Runs serially: 350 ms × ambiguous panes per refresh; a frozen spinner pays
   it on **every** 2 s refresh and every status tick.
3. **Cold omp transcript parse (0.74 s)** — `main.rs:1580-1655` falls back to
   `std::fs::read_to_string(&tr)` + full line scan when the v4 memo is absent
   or the transcript was rewritten; live transcripts reach 200 MB.
4. **Serial per-pane captures** — `main.rs:1815` (and the second capture at
   `:1860`), bash `.pane-render:1525`; each `tmux capture-pane` spawn is
   ~25 ms, run one pane after another.
5. **Startup chrome / caches** — `mru.sh prune` 31 ms; git badges re-queried
   every 30 s TTL (parallel, ~70 ms wall); `ps` pass ~50 ms; negligible once
   (1)–(4) are done.

---

## PERF-1 — instant picker open + background refresh — **DONE (`781a84c`)**

Goal: fzf paints immediately from files; the enriched board arrives via a
reload.

What landed:
- `scripts/.pane-render:2787` `persist_picker_cache` — `render_fresh` writes
  `tree/picks/legend/stamp/index` to
  `${XDG_CACHE_HOME:-~/.cache}/tmux-fzf/pane-picker/` (temp+rename).
- `scripts/.pane-render:2922` `render_quick [query]` — minimal pane rows
  from one `tmux list-panes -a` call plus the current-pane probe; no ps,
  git, capture, transcripts, Rust snapshot.
- `scripts/pane.sh:107-128,170` — seed fzf from the persistent cache (or
  `quick`) and add `start:reload('$render_cmd' refresh {q})` so the full
  board replaces the seed; `every(2):reload(refresh)` and
  `every(0.1):reload(tick)` unchanged.
- `scripts/.pane-render:2805` `spawn_refresh` — lock dir with stale-lock
  reclaim (10 s); `render_cached` (`:2854`) serves cached rows (or quick)
  and never recomputes synchronously.
- Tests: `test/cases/pane-open.t.sh` (29 checks), `pane.t.sh` seeds the
  picker cache around switch/join (`seed_picker_cache` in `test/lib.sh`),
  `state-filter.t.sh` / `state-lifecycle.t.sh` seeded alike.

Known limits / follow-ups: the seed is gated on its age
(`TMUX_FZF_PANE_SEED_MAX_AGE`, default 120 s) and the tmux server identity
(a `server` file) — a stale or foreign cache seeds `quick` instead of
flashing rows (L3, fixed); the ctrl-x filter persists with the tree it
filtered and is cleared by an unfiltered render (L4, fixed). `quick` does
not persist to `pane-picker/` (the first full refresh does); a direct
`.pane-render auto` without `TMUX_FZF_PANE_CACHE` spawns a refresh into a
temp dir its EXIT trap removes (only a CLI-usage edge case).

## PERF-2 — remove the 350 ms sleep from the snapshot — **DONE (`e46a7e7`)**

Goal: `compute_snapshot` never blocks; same bash + Rust rules.

What landed:
- Both halves drop the serial sleep and the serial second capture; one
  capture per pane per refresh for warm-trusted panes. (The L1 fix below
  adds back ONE shared batch re-capture for panes with no trusted sample.)
  The persistent sample
  `${XDG_CACHE_HOME:-~/.cache}/tmux-fzf/cap/<pid>` is 3 lines:
  `timestamp`, `busy token`, `capture fingerprint` (FNV-1a/32 of the capture,
  byte-identical across bash `cap_fingerprint` and Rust `cap_fingerprint`).
- Decision when a capture shows a busy token (previous sample age ≤ 30 s):
  - token differs → `running`
  - token same, fingerprint differs → `running` (screen still changing)
  - token same, fingerprint same → frozen remnant → falls to `done`
  - no sample / age > 30 s / legacy 2-line sample → the pane joins the
    one-shot re-capture batch (L1 fix): after the analysis pass the
    snapshot runs ONE bounded second-capture batch for exactly those panes
    after a single shared 0.35 s sleep (8-wide pool shape, never one sleep
    per pane), applying the old verdicts — identical re-capture → frozen
    remnant → `done`, different screen still busy → `running`, spinner gone
    → `done` — and writes the re-captured token+fingerprint as the pane's
    fresh 3-line sample, so the next refresh judges it without a re-sample.
    A snapshot with no cold pane pays no sleep and no second capture.
- CPU stuck check on `running` unchanged. Sample written atomically
  (temp+rename) in both halves.
- Files: `rust/tmfzf-board/src/main.rs` (`cap_fingerprint`, capture block
  ~1850-1905), `scripts/.pane-render` (`cap_fingerprint`, block ~1570-1655),
  `test/cases/perf.t.sh` section 2, `test/lib.sh` (`fnv32`, `cap_seed`,
  `age_cap_sample`), frozen-spinner fixtures seeded in the affected cases
  (ack, inbox, notify, pane, pane-actions, spinner, state-filter,
  state-lifecycle, status, structural, why, omp-adapter).
- Measured: warm snapshot 0.15–0.20 s → **0.113 s**; cold capture-path
  snapshot (HOME empty) 0.73–1.2 s → **0.32 s**; full suite 46/46 green.
- Note: tests were run against a stale release binary at first — rebuild
  with `cargo build --release` after Rust edits (see PERF-5+ stale binary).
- Tests: perf.t.sh asserts the sleep stub's calls (no sleep at all on the
  warm-trusted path; exactly one 0.35 s batch sleep per snapshot that has
  cold panes, however many), single capture per warm pane, second capture
  for exactly the cold panes, rotating / frozen / screen-change / stale /
  cold / legacy / structural cases resolving on the first refresh, 3-line
  format both halves, FNV reference vectors in `cargo test`; spinner, pane
  and the rest of the suite stay green.
- L1 measured cost: the batch sleep is paid once per snapshot regardless of
  the number of cold panes (1 vs 3 cold frozen busy panes: +~350 ms once,
  no per-pane scaling); each cold pane adds one ~25 ms capture, first cycle
  only — the next refresh is warm-trusted and pays nothing.

## PERF-3 — bound the cold transcript parse — **DONE (`f977628`)**

What landed:
- Rust (`rust/tmfzf-board/src/main.rs`): `TRANSCRIPT_TAIL_DEFAULT` = 3 MiB,
  `transcript_tail_bytes()` reads `TMUX_FZF_TRANSCRIPT_TAIL_BYTES` (positive
  integer, default otherwise); `omp_derive_tail_at` seeks to
  `size - window`, checks the byte before the window is a newline (aligned)
  or drops the partial first line through the first newline, feeds the
  complete lines through `DeriveState` → `finalize`. The memo stores
  absolute offsets (`memo_off = window_start + dropped + fed`,
  `memo_size = window_start + read`), so the incremental path resumes an
  append at EOF unchanged. A window with no assistant signal that did not
  start at 0 falls back to a `BufReader` streaming full parse. The old
  `read_to_string` fallback is gone; `omp_derive_consumed`/`omp_derive` are
  `#[cfg(test)]` now. Two unit tests: noise larger than the window with the
  signal at the end (same pair as full parse, absolute offsets, append
  resumes at EOF); signal only at the file start (fallback derives with
  full-parse offsets).
- Bash twin (`scripts/.pane-render`): `omp_derive [drop]` reads stdin
  (optional drop-first-line), `omp_derive_tail` computes the size with
  `wc -c`, checks the byte before the window with `tail -c +N | head -c 1 |
  od`, parses `tail -c +N` (no `dd`, no GNU-only flags), and falls back to
  the full parse when the window yields no signal; `omp_adapt` calls
  `omp_derive_tail`.
- Tests: `test/cases/omp-adapter.t.sh` 44 KB synthetic transcript with
  `TMUX_FZF_TRANSCRIPT_TAIL_BYTES=2048`, signal-at-end and
  signal-older-than-window on both halves (26 → 47 checks); `cargo test` 32
  passed; rust.t.sh 13, pane.t.sh 111, perf.t.sh 40; full suite 46/46.
- Measured (real 110 MB transcript, cold `XDG_CACHE_HOME`): Rust snapshot
  0.18–0.23 s → 0.043–0.050 s (~4×), memo-hit 0.027–0.038 s unchanged; bash
  cold refresh 0.45–0.57 s → 0.23 s (~2.2×), warm ~0.19 s; memo line
  identical (`v4 <mtime> 110315764 110315764`, absolute offset = file size).
- README documents `TMUX_FZF_TRANSCRIPT_TAIL_BYTES` (3145728).

Known limits: a signal older than the window is invisible until a newer
event arrives — with one exception the L2 fix added: a cold parse whose
window carries no pending ask scans the 16 MiB before it for an `"name":"ask"`
or `"toolName":"todo"` marker and re-parses the region a marker sits in, so
an unanswered ask or the newest todo progress within that scan is restored
(a marker deeper than the cap stays invisible); the `!saw_asst` fallback
covers files whose signal lies entirely outside the window. The bash memo
is now the v4 shape (absolute offset + serialized state), so appends resume
at the file end in both halves. `omp_replay` (tasks view, `agent-tasks.sh`)
still full-reads — out of scope.

Goal: a memo miss or rewritten transcript no longer reads/scans 50–200 MB.

Files/lines:
- Rust: `main.rs:674-935` (`DeriveState`, `feed_line`, `finalize`,
  `feed_complete_lines`, `omp_derive_consumed`), `:1578-1655` (memo read /
  fallback `read_to_string` / memo write), `:588` `omp_transcript`.
- Bash twin: `scripts/.pane-render:411-603` (`omp_transcript`,
  `omp_derive`, `omp_adapt`, awk fallback).

Design:
1. Keep the v4 incremental memo path byte-for-byte (append resumes at
   stored offset).
2. Replace only the fallback `read_to_string(&tr)` + full forward scan with
   a bounded tail read:
   - `tail_bytes` = `TMUX_FZF_TRANSCRIPT_TAIL_BYTES` env or default 2–4 MB.
   - `File::seek(SeekFrom::Start(size.saturating_sub(tail_bytes)))`, read the
     window; if the start is > 0, drop the bytes up to and including the
     first `\n` (a partial line).
   - Feed the window's complete lines through `feed_complete_lines` →
     `finalize`.
   - If `!saw_asst` and the window did not start at 0 → fall back to the
     old full parse (rare, keeps odd files correct).
   - Memo on success with `memo_off = mo + consumed` where the base is the
     window start offset: the stored offset must be an absolute file offset
     so subsequent appends resume at the file end (document the arithmetic;
     `memo_size` = bytes parsed through, typically file size).
   - Stream with `BufReader` instead of `read_to_string` so memory stays
     bounded even in the fallback.
3. Bash fallback: apply the same tail rule (e.g. `tail -c` + drop partial
   first line) if simple; otherwise note it stays full-parse (Rust is the
   default path when the binary exists).

Tests:
- Rust unit test: a transcript whose early noise exceeds the window with
  the signal at the end derives the same pair as the full parse; a file
  larger than the window with the assistant message only at the very start
  still derives (fallback) or documents the tradeoff.
- `test/cases/omp-adapter.t.sh`: add a large synthetic transcript (prepend
  filler lines before the fixture, set a small `TMUX_FZF_TRANSCRIPT_TAIL_BYTES`)
  asserting the same state/detail.
- `test/cases/rust.t.sh` parity snapdump must stay green; `cargo test`;
  full `test/run.sh`.

Acceptance: cold-cache snapshot with real transcripts drops from ~0.98 s to
< 0.4 s (measure); fixture output unchanged.

Risks: a todo result or pending ask older than the window is not seen until
a newer event arrives (progress bar / ask missing on a very long session);
the fallback full parse on `!saw_asst` covers pathological files. Keep the
window configurable and document it.

## PERF-4 — snapshot subprocess budget — **DONE (`09ad8c4`, merged `e03ea37`)**

Goal: remove serial per-pane `capture-pane` spawns; trim avoidable spawns.

What landed:
- Rust (`rust/tmfzf-board/src/main.rs`): `build_snapshot` is a two-phase loop
  — phase A runs every pre-capture layer (decision, transcript adapter,
  fresh sidecar, title hint, native-process check) into per-row facts and
  collects the unresolved capture jobs; phase B captures them concurrently
  (`thread::scope`, `CAP_POOL = 8`, chunked); phase C feeds the capture
  texts through the busy/ask logic in row order, collects the deferred CPU
  stuck checks, answers all of them from one `ps -o pid= -o time= -p …`
  batch (`cpu_seconds_batch` + `cpu_idle_judge` replace `cpu_seconds` +
  `cpu_idle_long`), then runs the finish/ack/snooze tail in row order.
- Bash twin (`scripts/.pane-render`): `compute_snapshot` restructured into
  the same three passes — pass 1 pre-capture layers; phase B slot-bounded
  background captures writing per-pane temp files; pass 2 capture analysis
  with the batched CPU map (`stuck_map_get`/`stuck_cpu_total`/`cpu_judge`);
  pass 3 the tail in the original row order.
- Tests: `perf.t.sh` section 3 asserts capture overlap in both halves
  (≥3 captures, each agent pane exactly once, ≥2 concurrent pairs, the
  STATUS block keeps row order; 40 → 52 checks); ps stubs in `test/lib.sh`
  and ack/omp-adapter/why learn the batched `-o pid= -o time= -p` form;
  fixed a pre-existing second-boundary flake in "the stale sample is
  refreshed" (post-hoc `date` → pre-captured clock).
- Measured (best-of-3, stub tmux/ps): rust snapshot warm 26–28 ms → 14 ms;
  rust multi-ambiguous (6 agent panes) 641–645 ms → **120 ms** (5.4×); bash
  refresh (rust snapshot) 672–685 ms → 174 ms; bash refresh (bash loop)
  624–825 ms → 265 ms.
- Left alone, with reasons: the separate current-pane `display-message`
  probe (`#{pane_active}` is per-window and a custom `TMUX_FZF_PANE_FORMAT`
  may not carry the marker); Rust quota `date` spawns (on the `quota`
  subcommand, not the snapshot path); the `{last}` probe.

Files/lines:
- Rust: state loop `main.rs:1425-1992`; capture at `:1815` (and `:1860`
  until PERF-2 removes the second); `tmux_cmd` `:1127`; `ps` at `:1156`
  (`cpu_idle_long`) and `:1336`; git parallel spawn `:2018-2070` (already
  concurrent — leave).
- Bash: compute_snapshot `.pane-render:1031-1760`; capture `:1525`.

Design (two-phase state loop):
1. Phase A per pane: run all layers that precede capture — structured
   `.decision`, omp transcript adapter, fresh sidecar, title hint, snooze,
   native-process decision. Collect panes still unresolved (need capture).
2. Phase B: capture those panes **concurrently** — Rust: bounded worker
   pool (e.g. 8 `std::thread`s, std only); bash: background subshells
   writing per-pane temp files, bounded, then `wait`.
3. Phase C: feed the capture texts through the existing busy/ask/done/stuck
   logic in original pane order; output blocks unchanged.
4. Avoidable spawns: `list-panes` already carries `#{pane_active}` (current
   pane) — consider dropping the separate `display-message` for current;
   batch CPU seconds (`ps -o time= -p pid1,pid2,...`) instead of one `ps`
   per agent; keep `{last}` probe.

Tests:
- Extend `test/cases/perf.t.sh`: stub `tmux capture-pane` with a delay and
  start/end log (like the git concurrency test); assert ≥ 2 captures overlap
  when several panes need capture; assert parity between Rust and bash
  (snapdump / `test/cases/rust.t.sh`).
- Full `test/run.sh`, `cargo test`, rebuild release.

Acceptance: warm snapshot with several ambiguous panes drops by the serial
capture cost (~25 ms × panes); with concurrency, wall time ≈ one capture
latency; no output or ordering change.

## PERF-5+ — not scoped (keep in mind)

- **Status segment**: `.pane-render status` runs the same snapshot each
  `status-interval`; everything in PERF-2/3/4 helps it automatically. If the
  segment still ticks slowly, consider a cheaper status-only snapshot
  (skip git badges/transcript details — only counts are needed).
- **Git badge TTL**: 30 s TTL, 9 parallel `git status` ≈ 70 ms wall every
  30 s; acceptable; could move to a background refresh or longer TTL.
- **`mru.sh prune`** (31 ms) at picker start: could be backgrounded with the
  first refresh.
- **`render_tree` + `render_picks` awk passes**: both run in `render_fresh`
  and `quick`; measure (currently a few ms) before investing.
- **`tick` reload rate**: `every(0.1):reload(tick)` → 10 bash spawns/s at
  ~6 ms each; fzf handles it; consider `every(0.15/0.2)` only if CPU shows
  up.
- **Bash fallback (`TMUX_FZF_NO_RUST=1`)**: default users run the Rust
  binary for `snapshot`; keep parity in the bash path for tests and unusual
  installs.
- **Stale binary trap**: `test/cases/rust.t.sh` only skips when the release
  binary is absent, not when it is older than `main.rs`; remember to
  `cargo build --release` after Rust edits (or add a staleness skip).

## Verification checklist (after every task)

```sh
cargo test --manifest-path rust/tmfzf-board/Cargo.toml
cargo build --release --manifest-path rust/tmfzf-board/Cargo.toml
bash -n scripts/pane.sh scripts/.pane-render test/lib.sh
test/run.sh pane         # plus pane-open, perf, spinner, state-filter, state-lifecycle
test/run.sh              # full suite (45 cases, ~5 min)
```

House rules: bash 3.2 compatible, no new dependencies, no `eval`
(`no-eval.t.sh`), comments explain *why*, atomic cache writes (temp+rename).
