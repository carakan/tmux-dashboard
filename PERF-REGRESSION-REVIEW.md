# PERF regression review — dbe5865..48cb992

Reviewed: b8e0b03/ae85681/0faeefd/bb55932/48cb992 (docs), 781a84c (PERF-1),
e46a7e7 (PERF-2), f977628 (PERF-3), 09ad8c4 + merge e03ea37 (PERF-4). The
brief's commit list is accurate; the merge adds nothing beyond its parents.
Method: full range diff per code file, old-vs-new fixture runs in a sandbox,
full suite in both render paths.

## Summary

The series keeps its promises on speed and the suite is green 46/46 in both
paths (rust snapshot and `TMUX_FZF_NO_RUST=1` bash fallback, verified here).
The perceived "lost functionality" is four real behavior changes, three of
them documented in PERF-TASKS.md and one (L4) not: frozen spinners now stay
"busy" one extra refresh cycle instead of resolving inside the same refresh
(L1); a pending question or todo progress older than the 3 MiB transcript tail
window is silently dropped (L2 — permanent, and worse on the bash fallback
path than the rust one); the picker's first paint is no longer a live snapshot
but a file-seeded stale-or-minimal list with the full board arriving ~0.2–1 s
behind (L3); and a ctrl-x-filtered tree persists into the next open's seed
while the filter itself does not (L4). None of these is a dropped feature in
the "code deleted" sense — every removed mechanism has a successor — but L1
and L2 are user-noticeable state changes and L2's recurrence on the bash path
is a rust/bash divergence the parity tests cannot see.

## Confirmed losses

| id | what | evidence | severity | fix |
|----|------|----------|----------|-----|
| L1 **FIXED** | **Frozen spinner takes one extra refresh cycle to clear (PERF-2).** Old: busy capture + no/stale/identical sample → `sleep 0.35` + second capture inside the same snapshot; frozen → `done` on the spot. New (`scripts/.pane-render:1766-1805`, rust `main.rs` phase C): missing/stale/legacy sample → `running` **provisionally**; `done` only on the next refresh (≤2 s at the default rate, or the next status tick). While it lasts: the board row shows the busy spinner, the status segment counts it running, kill-confirmation treats it as busy — on **every** finished turn. | `/tmp/frozen-demo.sh` against the stub %4 fixture: old (dbe5865) refresh 1 = `done`, refresh 2 = `done`; new (48cb992) refresh 1 = `running`, refresh 2 = `done`; rust path identical (`/tmp/frozen-demo-rust.sh`). Re-pinned tests say it outright: `test/cases/structural.t.sh:109-111` ("a cold sample reads running provisionally first and clears on the next refresh"), `perf.t.sh` "a cold sample reads running provisionally", `cap_seed %4` added to `pane.t.sh`/`spinner.t.sh`/`state-*.t.sh` where the old fixtures needed no seed. | MEDIUM (transient but high-frequency — the exact case the 350 ms sleep existed for; PERF-TASKS documents the decision table, not the user-visible latency) | Keep one capture per pane and no in-loop sleep. When pass 2 / phase C finds a busy pane with **no trusted sample**, record it and run a single bounded second capture batch for just those panes after ~350 ms wall (concurrent pool job, not a serial sleep), then apply the old frozen/rotating verdict from the two fresh captures. Cost: one ~25 ms capture per cold busy pane, first cycle only; risk: low — the two-capture window equals the old sleep window. **Landed:** bash `compute_snapshot` and rust `build_snapshot` phase C collect the untrusted busy panes (`resample_idx/pid/fp`, rust `resample`+`resample_fp`) and, after the analysis pass, run ONE bounded second-capture batch (same 8-wide pool shape, one shared 0.35 s sleep — never one per pane) applying the dbe5865 verdicts: identical re-capture → frozen remnant → `done`; different screen still busy → `running`; spinner gone → `done`. The re-captured token+fingerprint feed the next refresh's sample, so it stays trusted. Trusted panes pay no second capture and no sleep; the rust deferred stuck check now guards on `running` so a re-captured `done` is not stuck-judged. Tests: `perf.t.sh` 2/2b (cold/stale/legacy → done on the first refresh, rotating → running, one batch sleep for N cold panes, trusted panes captured once, structural ⏺ path, rust parity), `spinner.t.sh` 3. |
| L2 | **Pending ask / todo progress older than the tail window is lost (PERF-3).** On a memo miss or rewrite only the last `TMUX_FZF_TRANSCRIPT_TAIL_BYTES` (3 MiB default; `main.rs:960,991`, `.pane-render:641`) is parsed. The `!saw_asst` fallback fires only when the window carries **no** assistant signal at all; one newer assistant message inside the window masks an older unanswered ask (or newest-todo progress bar) forever. Old full parse: `ask␟Should I push?`. New tail parse: `done␟All tests pass.` | Bash proof `/tmp/perf3` (old `omp_derive` vs new `omp_derive_tail`, window 2048 B): old = `ask/Should I push?`, new = `done/All tests pass.` Rust proof: scratch-crate test `pending_ask_older_than_window_is_lost` passes (full = ask pair, tail = done pair). **Recurrence asymmetry:** rust's v4 memo carries `asked/answered/ask_id` (`main.rs:872-890`), so memo-hit appends preserve the ask — loss recurs only on cache loss/rewrite; the bash v3 memo (`.pane-render` `omp_adapt`, key `v3 <mtime> <size>`, no offset) cold-re-parses the window on **every append**, so the bash fallback path loses the ask as soon as it ages past the window. The rust/bash parity tests miss this (fixtures sit inside the window). | HIGH for omp users on the 50–200 MB transcripts that motivated PERF-3 (permanent + silent; the ask is the board's headline signal). PERF-TASKS lists it under "Known limits" but rates it as a rare-session edge; the bash-path recurrence makes it routine there. | (1) Bump the bash memo to the v4 shape (mtime+size+absolute offset+serialized state) so appends resume instead of re-parsing the window — matches rust and speeds the bash append path further. (2) For the cold parse, when the window derives a verdict with **no pending ask** and the window is not the file start, run a bounded backward scan (8–16 MiB chunks) for `"name":"ask"` toolCall markers before finalizing; fall back to the full parse only when a marker is found. Cost: one bounded backward scan on ask-less cold parses only; risk: low — the scan is bounded and the normal path is unchanged. **Fixed** (uncommitted, l2fix worktree): the bash memo is now the v4 shape (absolute offset + serialized 13-field state), so appends resume at the file end in both halves; the cold parse scans the 16 MiB before the window for `"name":"ask"` / `"toolName":"todo"` and re-parses the region a marker sits in (`scan_older_signal`, rust; `omp_scan_marker` + `omp_derive_tail`, bash), restoring the older pending ask or todo progress and never resurrecting an answered ask. Bounded: no full read unless a marker is found, and a marker deeper than the cap stays invisible. Tests: omp-adapter 47 → 72 checks, rust unit tests 32 → 35. |
| L3 | **The picker's first paint is no longer a live full-board snapshot (PERF-1).** `scripts/pane.sh:116-131` seeds fzf from the persistent cache (`${XDG_CACHE_HOME:-~/.cache}/tmux-fzf/pane-picker`, 5 files, **existence-checked only — no age check**) or from `quick` (one `list-panes`: names/targets only — no state glyphs, no subprocess tree, no git badges, no detail, minimal legend); the full board rides `start:reload(... refresh {q})` ~0.2–1 s behind. `render_cached`/`auto` (`.pane-render:3069`) serves what is on disk and spawns one locked background refresh instead of recomputing synchronously. The persistent cache is per-user, shared across tmux servers and unbounded: after a server restart or a long absence the seed can show a different server's panes (or days-old rows) until the refresh lands. | Code: `pane.sh:117-118` (no stamp-age condition), `render_cached` serve+`spawn_refresh`, `render_quick`. `pane-open.t.sh`: "quick carries no glyphs or subprocess rows", "a stale auto serves the cached rows at once". PERF-TASKS "Known limits" documents the no-age-limit flash. | LOW–MEDIUM (transient by design — the point of PERF-1 — but it is the most visible change: what you see at open is a file read, and the first open on a fresh cache is a minimal list) | Write the tmux server identity (e.g. the server's `#{pid}`/start time) into the persistent cache next to the stamp; at seed time, fall back to `quick` when the identity differs or the stamp is older than a bound (e.g. 120 s). Cost: one extra file write per render, one read at open; risk: low — instant open is preserved, only the worst stale flashes (server restart, days-old cache) are dropped. **Fixed:** the seed gate landed — the persistent cache stores the server identity (a `server` file, `tmux display-message -p '#{socket_path} #{pid}'`, written by `persist_picker_cache`) and `pane.sh` seeds only when the identity matches a live probe and the stamp is within `TMUX_FZF_PANE_SEED_MAX_AGE` (default 120 s); otherwise it seeds `quick`, and caches without the file degrade to quick. Tests: `pane-open.t.sh` section 4. |
| L4 | **A ctrl-x-filtered tree persists into the next open's seed, but the filter does not.** `persist_picker_cache` (`.pane-render:3002-3011`) copies `tree picks legend stamp index` — not `state_filter` (which lives in the per-open temp dir, `.pane-render:2918-2920`). End a session filtered to e.g. `stuck` and the next open seeds the filtered tree, then the first refresh replaces it with the full board. Old behavior: every open rendered a full tree. Not listed in PERF-TASKS. | `/tmp/filter-demo.sh`: refresh under `state_filter=done` persists a 1-row tree and no `state_filter` file; the next open's refresh renders 13 rows. | LOW (transient cosmetic inconsistency) | Add `state_filter` to the persisted set and to `pane.sh`'s seed copy + seed condition so the seed matches what the last render showed (the filter then survives across opens — a small feature change, arguably desirable); or skip persisting while a filter is active so only full trees persist. Cost: one file either way; risk: low. **Fixed:** `persist_picker_cache` persists the effective state filter (`state_filter`, cleared whenever a render is unfiltered so a stale filter is never inherited) and `pane.sh` copies it into the new picker cache dir on seed, so the seeded tree and filter agree and the start:reload refresh re-applies it; caches without the file seed unfiltered. Tests: `pane-open.t.sh` section 5. |

## Suspected / needs a decision

- **S1 — `TMUX_FZF_PANE_REFRESH=0` semantics changed.** Old `render_cached`:
  `now - stamp > 0` is true on nearly every keystroke → synchronous
  re-render. New: serve + background refresh (the `every(N)` bind is off at
  0). The board still updates, but only via keystroke-triggered background
  refreshes. Not discussed in PERF-TASKS. Probably an improvement; flag if
  anyone relies on "0 = fully static".
- **S2 — batched CPU stuck check reads children from the snapshot-time `ps`**
  (`ps_tmp`, `.pane-render:1841-1857`; rust `ps.children`, `main.rs:2150-2162`)
  instead of a live `pgrep -P` at check time. Children spawned after the
  snapshot are missed; children that exited are counted. The code comment
  claims "one refresh moment earlier" — it is the same refresh, a few hundred
  ms earlier. Negligible against the 600 s threshold; noted for accuracy, no
  decision needed unless someone pins exact child accounting.
- **S3 — cap-sample trusted age window `[1,30]` s → `[0,30]` s** (old required
  age ≥ 1 s; new trusts age-0 samples, both halves). One-line divergence,
  consistent across paths, negligible impact.
- **S4 — legacy 2-line cap samples are rejected** (`cap_trusted=0`,
  `.pane-render:1768-1779`). One-shot migration: every busy pane after
  upgrade goes through the one-shot re-capture batch (the L1 fix) inside
  its first refresh — a frozen remnant clears on the spot and the sample
  is replaced by the three-line form. Transient.
- **S5 — `spawn_refresh`'s lock only serializes keystroke-spawned refreshes.**
  The `every(2)` timer refresh (`render_fresh`, no lock) can run concurrently
  with a background refresh: two snapshots briefly overlap, duplicated
  subprocess work, possible cache thrash. Consider making the timer refresh
  take the same lock (or an in-flight marker).
- **S6 — the seeded `index` (opening cursor row) is from the last render**,
  not this open; if panes moved since, the cursor marks the wrong row until
  the refresh lands. The old code also used the last render's index, but that
  render happened at open time. Minor; folds into the L3 fix if desired.

## Deliberate tradeoffs (documented, not regressions)

- **PERF-2** — no sleep, one capture per pane for warm-trusted panes; the
  decision table is spelled out in PERF-TASKS (PERF-2 section). L1's latency
  half is fixed: a busy pane with no trusted sample joins ONE bounded
  second-capture batch after a single shared 0.35 s sleep (never per pane)
  and gets the old frozen/rotating verdict inside the same snapshot.
- **PERF-3** — "a signal older than the window is invisible until a newer
  event arrives" and the `!saw_asst` fallback are documented known limits;
  `TMUX_FZF_TRANSCRIPT_TAIL_BYTES` is configurable and in the README. L2's
  severity on the bash path is the one under-documented piece.
- **PERF-1 known limits** — persistent cache has no age limit; `quick` does
  not persist to `pane-picker/` (the first full refresh does); a direct
  `.pane-render auto` without `TMUX_FZF_PANE_CACHE` spawns a refresh into a
  temp dir its EXIT trap removes (verified: `spawn_refresh` guards on the dir;
  `persist_picker_cache` still lands in the persistent dir, so even that edge
  self-heals). All three are in PERF-TASKS.
- **PERF-4 left-aways, with reasons in PERF-TASKS** — the separate
  current-pane `display-message` probe (`.pane-render:1146`), the `{last}`
  probe (`:1160`), and the rust `date` spawns (`main.rs:2589-2612` — quota
  subcommand formatting only, not the snapshot path, which uses `SystemTime`
  at `:1346`). Verified still present and unchanged.
- **`omp_replay`** (`scripts/agent-tasks.sh:43`, tasks view) still full-reads
  the transcript — explicitly out of scope; verified byte-unchanged in range.
- Everything else in the range is docs (PERF-AUDIT/PERF-TASKS/FUTURE-WORK) or
  test re-pinning; `main.tmux`, hooks, `.status`, `agent-hub.sh` are untouched.
  Env vars: all pre-existing ones still honored (`TMUX_FZF_STUCK_SECS`,
  `TMUX_FZF_DBG_STUCK`, `TMUX_FZF_PANE_REFRESH`, `TMUX_FZF_NO_RUST`, …);
  `TMUX_FZF_TRANSCRIPT_TAIL_BYTES` is new, documented, honored in both halves
  with identical invalid-value fallback. Cap-sample format 2→3 lines is
  internal (only `.pane-render`/rust read it; no external consumer). Exit
  codes and the snapdump/agents/status stdout shapes are unchanged.

## Performance proposals (no further feature loss)

1. **Status-only snapshot** (PERF-5+ item): `.pane-render status` runs the
   full snapshot every `status-interval`; skip git badges and transcript
   details (counts only) for a cheaper segment tick.
2. **Background `mru.sh prune`** (31 ms, on the critical path to fzf) —
   PERF-5+ item; less critical now that open does not wait on a snapshot.
3. **Git badge TTL** — move to a background refresh or lengthen the 30 s TTL
   (PERF-5+ item; currently ~70 ms wall every 30 s, parallel).
4. **Share the refresh lock** (S5): make the `every(2)` timer refresh take the
   `.refresh.lock` (or an in-flight marker) so timer and keystroke refreshes
   never overlap.
5. **L2 fix** (bash memo v4 parity + bounded backward ask scan on cold parses)
   — also makes the bash append path faster (resume instead of window reparse).
6. ~~**L1 fix** (one-shot early recheck of cold busy panes)~~ — **done**: the
   one-shot re-capture batch restores the old frozen verdict; one shared
   0.35 s batch sleep + one ~25 ms capture per cold busy pane, first cycle
   only (see the L1 row above).
7. **L3 fix** (server identity / age bound on the seed) removes the worst
   stale flashes at the cost of one file per render.

## Verification run

- Full suite, rust path: `bash test/run.sh` → 46 passed, 0 failed.
- Full suite, bash fallback: `TMUX_FZF_NO_RUST=1 bash test/run.sh` → 46
  passed, 0 failed.
- Focused cases in both modes (spinner, pane, pane-open, omp-adapter, why,
  rust, state-filter, state-lifecycle, status, structural, ack, inbox,
  notify, pane-actions, native-busy, title-hints, snooze, tasks, perf): all
  pass.
- Leaked env scrubbed before runs (`TMUX_FZF_STUCK_SECS STUB_PS_CPU
  TMUX_FZF_DBG_STUCK TMUX_FZF_NO_RUST TMUX_FZF_WATCH_DEBUG
  TMUX_FZF_TRANSCRIPT_TAIL_BYTES`).
- Rust binary: the worktree had none; the dev repo's release binary (built
  2027-01-02 10:52:54, newer than `main.rs` at 10:52:11, repo at the same
  commit 48cb992, clean tree) was copied to
  `rust/tmfzf-board/target/release/tmfzf-board` for the test runs.
- Old-vs-new fixtures: `/tmp/old-checkout` (`git archive dbe5865`),
  `/tmp/frozen-demo.sh`, `/tmp/frozen-demo-rust.sh`, `/tmp/filter-demo.sh`,
  `/tmp/perf3` (bash derive comparison), `/tmp/rust-proof` (scratch crate,
  `cargo test tail_loss_proof` → 1 passed).