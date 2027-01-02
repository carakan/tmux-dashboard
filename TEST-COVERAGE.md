# TEST-COVERAGE.md — tmux-fzf test & coverage report

- Repo HEAD: `18d428c` — "test: behavioural coverage for command.sh and copy-mode.sh (splash model run)"
- Report date: 2026-12-29
- Environment: macOS (darwin 25.6.0, x86_64); system bash 5.3.20 (`/usr/local/bin/bash`). All numbers below were produced by running the suites on this machine on this date; nothing is estimated except where explicitly marked.

## 1. How to run the tests

### Bash half

```sh
test/run.sh            # run every case
test/run.sh mru        # run cases matching "mru" (word-boundary match)
```

- `test/run.sh` iterates `test/cases/*.t.sh`, runs each with `bash <case>`, and
  prints `cases: N passed, M failed` at the end. Exit status is 0 only if all
  cases exit 0.
- Each case sources `test/lib.sh`, which builds a hermetic sandbox per case:
  a stub `bin/` dir prepended to `PATH` (stub `tmux`, `fzf`, `curl`, etc.),
  `XDG_CACHE_HOME` and `HOME` pointed at a fresh temp dir, `TMUX_FZF_DIR`
  pinned to the repo, and all plugin/fzf/tmux-side variables scrubbed. No
  live tmux server and no real fzf are required.
- Cases report via `assert_eq` / `assert_contains` (from lib.sh) and print one
  `  ok   <name>` line per check; a case's final `finish <name>` line prints
  `ok <name> (N checks)` or `FAIL <name> (...)`.
- Caveats found while running:
  - The filter matches case *names* on word boundaries: a pattern must be a
    prefix of the name or equal to one of its hyphen-delimited segments (e.g.
    `state` matches `state-filter` and `state-lifecycle`, `hub` matches
    `agent-hub`); a bare substring inside a segment does not match, so
    `test/run.sh review` runs only `review.t.sh`. A pattern matching no case
    prints `no test case matches '<pattern>'` and exits non-zero.
    (Fixed 2026-12-29: the filter used to be a plain substring match, so
    `test/run.sh review` also ran `preview.t.sh`.)
  - Three cases (`prompts.t.sh`, `preview.t.sh`, `review.t.sh`) did not call
    `finish` until 2026-12-29, when each was given a final `finish` call
    (gap G2, now fixed); internal `FAIL` lines now flip their exit status.

### Rust half

```sh
cd rust/tmfzf-board && cargo test -q          # 19 unit tests
test/run.sh rust                              # bash<->rust parity case
```

- `test/cases/rust.t.sh` compares the Rust board binary against the awk/bash
  originals and runs `cargo test` itself when cargo is present. It **skips**
  (prints `skip: rust board not built`, exits 0) when
  `rust/tmfzf-board/target/release/tmfzf-board` is absent; build it with
  `cargo build --release` in `rust/tmfzf-board` first. On this machine the
  binary was already built, so the case ran (13 checks, all ok).

## 2. Totals (verified by running, 2026-12-29)

| Suite | Command | Duration | Result |
|---|---|---|---|
| Bash cases | `test/run.sh` | ~240 s | `cases: 30 passed, 0 failed` |
| Rust unit tests | `cargo test -q` (in `rust/tmfzf-board`) | ~16 s | `test result: ok. 19 passed; 0 failed` |
| Rust parity case | inside `test/run.sh rust` | — | 13 checks, all ok |

- 30 case files in `test/cases/`; every case exited 0.
- Sum of the per-case check counts printed by the harness: **533 checks**
  (532 ok + 1 FAIL). The single FAIL — `preview.t.sh`: "the watcher never
  launched in a tmux popup" — did not flip the case to failed because that
  case did not call `finish` (gap G2, fixed 2026-12-29), so the runner counted
  it as passed.
- **Update (G3 fixed, 2026-12-29):** with the portable `.preview-full` launch
  (setsid only where the binary exists) the single FAIL becomes an ok, so the
  totals are **533 checks / 533 ok, 0 FAIL** — no FAIL line remains anywhere.
  Re-verified: `test/cases/preview.t.sh` exits 0 (12 checks) and
  `test/run.sh preview` reports `cases: 1 passed, 0 failed`; the full suite
  was not re-run (the other 29 cases were already 0-failed).
- **Update (G1 fixed, 2026-12-29):** the new `test/cases/main-tmux.t.sh` adds
  21 checks (all ok), so the totals become **31 cases / 554 checks, 0 failed**
  (533 + 21). Verified directly: `bash test/cases/main-tmux.t.sh` exits 0 and
  `PATH="/usr/bin:$PATH" test/run.sh main-tmux` reports `cases: 1 passed,
  0 failed`; the full suite was not re-run (the other 30 cases were already
  0-failed).
- **Update (G4 fixed, 2026-12-29):** the new `test/cases/session-preview.t.sh`
  adds 18 checks (all ok), so the totals become **32 cases / 572 checks, 0
  failed** (554 + 18). Verified directly: `bash test/cases/session-preview.t.sh`
  exits 0 and `PATH="/usr/bin:$PATH" test/run.sh session-preview` reports
  `cases: 1 passed, 0 failed`; the full suite was not re-run (the other 31
  cases were already 0-failed).

- **Update (G5 fixed, 2026-12-30):** the new `test/cases/pane-actions.t.sh`
  adds 43 checks (all ok), so the totals become **33 cases / 615 checks, 0
  failed** (572 + 43). Verified directly: `bash
  test/cases/pane-actions.t.sh` exits 0 and `PATH="/usr/bin:$PATH"
  test/run.sh pane-actions` reports `cases: 1 passed, 0 failed`; `test/run.sh
  pane` reports `cases: 2 passed, 0 failed` (the new case prefix-matches
  "pane"; pane.t.sh itself still passes). The full suite was not re-run (the
  other 32 cases were already 0-failed).
- **Update (L2 fixed, 2027-01-02):** the transcript-adapter L2 fix
  (PERF-REGRESSION-REVIEW.md row L2: bounded ask/todo marker scan on cold
  parses + the bash memo upgraded to the rust v4 shape) grows
  `omp-adapter.t.sh` from 47 to 72 checks (all ok in both the rust path and
  the `TMUX_FZF_NO_RUST=1` bash-fallback path) and the rust unit tests from
  32 to 35 (`cargo test --manifest-path rust/tmfzf-board/Cargo.toml`: 35
  passed, 0 failed). The full suite was re-run on both paths
  (`bash test/run.sh` and `TMUX_FZF_NO_RUST=1 bash test/run.sh`, stdin
  `/dev/null` — the preview watcher needs a non-tty stdin to exit): **46
  cases passed, 0 failed** on each. The affected cases individually: rust 13,
  pane 111, perf 52, ack 47, why 83 — all ok on both paths.
- Check counts come from each case's `finish` summary. Note: a few checks are
  grouped — e.g. `no-eval.t.sh` counts 10 per-file "sources .envs" assertions
  but prints one `ok` line for them ("grouped as one"), so printed `ok` lines
  can undercount the summary number.

## 3. Coverage matrix

Method key: **direct** = a case invokes the script itself; **indirect** = a
case invokes a script that calls it (call-site cited); **static** = only
checked by `no-eval.t.sh` greps, never executed.

Status key: *covered* = exercised behaviourally; *static only* = no behavioural
test; *no test* = neither.

| Script | Exercised by | How | Status |
|---|---|---|---|
| `main.sh` | menumain.t.sh; ui.t.sh; no-eval.t.sh | direct (runs `main.sh` with stubs: footer, cancel feedback, usage log, quota header present/absent, dispatch to `scripts/session.sh` incl. sub-action); static (sources `.envs`, no-eval grep) | covered |
| `main.tmux` | main-tmux.t.sh | direct (runs the real `main.tmux` against a dedicated knob-driven `tmux` stub: plugin-dir resolution order — global env over the shell env var, shell fallback, `$HOME` default; the unconditional `set-environment -g TMUX_FZF_DIR`; the default `F` launch bind carrying `TMUX_FZF_CLIENT{,_WIDTH,_HEIGHT}` + `main.sh`; `TMUX_FZF_LAUNCH_KEY` from global or shell env; `M-k`/`M-j` agent-nav binds; per-event MRU hook guards incl. re-source idempotence; the `pane-exited` revive guard; old-tmux set-hook failure stays exit 0 and quiet) | covered |
| `scripts/.envs` | envs.t.sh; preview.t.sh | direct (sources it, asserts `FZF_DEFAULT_OPTS` construction: desktop geometry, preview command, user-option ordering, compact-client detection at 82x42 / short-wide / non-numeric, `TMUX_FZF_PREVIEW=0`); preview.t.sh asserts the option arrays (alt-v bind survives `PREVIEW=0`, fold width) | covered |
| `scripts/.menu-gen` | menumain.t.sh | direct (run with `TMUX_FZF_MENU_CATALOG`, empty query and `FZF_QUERY=detach`); also indirect through `main.sh` runs | covered |
| `scripts/.pane-render` | pane.t.sh; state-filter.t.sh; state-lifecycle.t.sh; spinner.t.sh; ui.t.sh; omp-adapter.t.sh; agent-hub.t.sh; rust.t.sh; title-hints.t.sh; agent-nav.t.sh (indirect); tasks.t.sh (indirect) | direct: `refresh`/`agents`/`flat`/`status`/`snapdump`/`auto`/`tick`/`cycle` subcommands across those cases; indirect: agent-nav.t.sh → `agent-nav.sh:26`, tasks.t.sh → `tasks.sh:78` → `agent-tasks.sh:91` | covered (widest surface) |
| `scripts/.preview` | pane.t.sh; envs.t.sh | direct (pane.t.sh:413-418 runs it on a tree line, a flat line, `[cancel]`); envs.t.sh asserts `.envs` builds `--preview "$REPO_ROOT/scripts/.preview {}"` | covered |
| `scripts/.preview-full` | preview.t.sh | direct (alt-v bridge: records selection file, popup launch, later press retargets, lock reuse) — the popup-launch check FAILed on this machine until G3 was fixed 2026-12-29 (portable launch: `setsid` only when the binary exists) | covered |
| `scripts/.preview-session` | session-preview.t.sh | direct (delegates to `.preview` verbatim: session header line, bare name, tree line resolved before the unit separator, `[cancel]`/`[current]` exit 0 with no capture); `.envs` builds `TMUX_FZF_PREVIEW_SESSION_OPTIONS` (default preview command + alt-v bind; `PREVIEW=0` and compact clients drop `--preview`, keep the bind); `session.sh` switch/link pickers pass the array to fzf | covered |
| `scripts/.preview-watch` | preview.t.sh | direct (renders pane; closes on `q`/Esc, missing selection file, closed stdin, dead picker) | covered |
| `scripts/.revive-record` | revive.t.sh | direct (revive.t.sh:20,21,28 invoke it; asserts agent exits recorded, kind/path carried, unrecognised command marked in sidecar); the `pane-exited` hook that installs it (main.tmux:66-69) is untested | covered |
| `scripts/.status` | status.t.sh; rust.t.sh | direct (status.t.sh:11,24,30: per-state counts, only-present states, fixed order); rust.t.sh asserts `TMUX_FZF_NO_RUST=1` fallback renders the same segment | covered |
| `scripts/agent-hub.sh` | agent-hub.t.sh; omp-adapter.t.sh; state-lifecycle.t.sh | direct (orchestrator set/clear, `list`, `list --json`, `spawn`, `state`); subcommands `send`/`wait`/`focus`/`close` (README:514) have no test | covered (partial — see G6) |
| `scripts/agent-nav.sh` | agent-nav.t.sh | direct (prev/next across sessions, wrap, dead-pane skip, from non-agent pane; `TMUX_FZF_NO_RUST=1` variant) | covered |
| `scripts/agent-tasks.sh` | tasks.t.sh | direct (tasks.t.sh:92) + rust/bash parity (tasks.t.sh:126-128); indirect via `tasks.sh:78` | covered |
| `scripts/cleanup.sh` | cleanup.t.sh; pane-actions.t.sh | direct (sweep kills dead panes + paneless sessions, reports count, plain sessions untouched); the pane-picker "cleanup" dispatch (`pane.sh:94-96`) is exercised by pane-actions.t.sh (G5 fixed 2026-12-30) | covered |
| `scripts/clipboard.sh` | clipboard.t.sh | direct (copyq history listing `%`-safe, paste sequence, tmux-buffer fallback) | covered |
| `scripts/command.sh` | command.t.sh | direct (`[cancel]` first, `command-prompt -I` prefill with first token, MRU record/suggest/footer end-to-end) | covered |
| `scripts/copy-mode.sh` | copy-mode.t.sh | direct (`[cancel]` first, `send-keys -X <target>` = first word of pick, MRU end-to-end) | covered |
| `scripts/keybinding.sh` | keybinding.t.sh | direct (`[cancel]` prepend, copy-mode trigger condition, list-keys field stripping) | covered |
| `scripts/menu.sh` | menu.t.sh | direct (`TMUX_FZF_MENU` pair parsing, regex-safe command lookup, direct tmux execution, popup branch) | covered |
| `scripts/mru.sh` | mru.t.sh; command.t.sh; copy-mode.t.sh; menumain.t.sh; session.t.sh; window.t.sh; revive.t.sh | direct (per-namespace logs, recency suggestions, prune walk, legacy single-arg form, rust/awk parity for delegated subcommands); indirect/end-to-end MRU wiring through those pickers | covered |
| `scripts/pane.sh` | pane.t.sh; state-filter.t.sh; state-lifecycle.t.sh; pane-actions.t.sh | direct: `switch` (37 invocations), `kill` (flat list + `[current]`), `join` (static tree while typing), popup geometry, `TMUX_FZF_PANE_STATE` filter + ctrl-x cycle, done/ready lifecycle; `break`, `swap`, `layout`, `resize` and the `cleanup` dispatch (pane.sh:64,94-96) covered by pane-actions.t.sh (G5 fixed 2026-12-30) | covered |
| `scripts/process.sh` | process.t.sh | direct (ps header stripping, action dispatch, signal map, kill vs sudo split-window branches) | covered |
| `scripts/prompts.sh` | prompts.t.sh | direct (saved prompts one-file-per-name, append-only send log, recency ordering, history re-send verbatim) | covered |
| `scripts/quota.sh` | quota.t.sh; rust.t.sh; ui.t.sh (indirect) | direct (Claude OAuth usage + Codex rate limits with stubbed curl/codex, expired-login and not-logged-in parity); rust.t.sh parser parity on two response shapes; indirect: `main.sh` menu-header probe under ui.t.sh | covered |
| `scripts/review.sh` | review.t.sh | direct (file list with +/- counts, per-line drafts in cache file, assembled numbered review round) | covered |
| `scripts/revive.sh` | revive.t.sh | direct (lists newest exits, relaunch: claude `--continue`, codex resume picker, fresh otherwise, session reuse, `TMUX_FZF_NO_RUST=1` parity) | covered |
| `scripts/search.sh` | search.t.sh | direct (first frame = tagged capture of every pane, query re-greps capture, pick switches client + copy-mode forward search; `--gen` generator mode; `change:reload` wiring) | covered |
| `scripts/session.sh` | session.t.sh; menumain.t.sh (indirect) | direct (current-session exclusion, action dispatch, detach attached-only filter, `[current]` replacement for `/` and `&` names); indirect dispatch from `main.sh` under menumain.t.sh:105-113 | covered |
| `scripts/tasks.sh` | tasks.t.sh | direct (registry of long-running commands with live state; picker focuses/restarts/removes via two fzf prompts) | covered |
| `scripts/window.sh` | window.t.sh | direct (link/move through merged branch, current-window exclusion, kill/rename/swap/switch dispatch, `[current]` replacement, `TMUX_FZF_WINDOW_FORMAT`) | covered |

Summary: 31 of 31 entries covered behaviourally. `no-eval.t.sh` adds a static
layer over `main.sh` + `scripts/*.sh` (the glob misses the dotfile helpers):
no `eval` of user options, the removed `TMUX_FZF_OPTIONS`/`TMUX_FZF_BIN` knobs
stay gone, the 10 listed entry points source `.envs`, and preview options are
always expanded as arrays. (All 20 `scripts/*.sh` do source `.envs`; no-eval
checks 10 of them — G7.)

## 4. Per-case table

Check counts are from the 2026-12-29 run (`finish` summaries; the three cases
without `finish` were counted by running them individually).

| Case file | Checks | What it asserts |
|---|---|---|
| agent-hub.t.sh | 15 | Agents contract: `spawn` writes the parent link, `orchestrator set/clear` writes the role, contract validates the role against the agent process on the named pane. |
| agent-nav.t.sh | 14 | M-k/M-j agent navigation: prev/next across sessions with wrap, dead panes skipped, from a non-agent pane next starts at first / prev at last; rust-vs-awk parity. |
| cleanup.t.sh | 8 | One sweep kills every dead pane and session left without one, reports the count; plain sessions untouched. |
| clipboard.t.sh | 7 | copyq history listing (one flattened `%`-safe line per entry), paste sequence, tmux-buffer fallback branch. |
| command.t.sh | 13 | Picker lists `[cancel]` first, records the pick under the "command" MRU namespace, prefills `command-prompt -I` with the first token; cancel/empty run nothing; MRU hoist + footer label end-to-end. |
| copy-mode.t.sh | 18 | Picker lists `[cancel]` first, records under "copymode" MRU, runs `send-keys -X <target>` where target is the pick's first word; cancel/empty send nothing; MRU end-to-end. |
| envs.t.sh | 11 | `.envs` option construction: desktop geometry + `:follow` default first, user options last; compact-client detection (82x42 phone, wide-but-short, non-numeric fallback); `TMUX_FZF_PREVIEW=0` drops the split but keeps the alt-v fullscreen bind. |
| keybinding.t.sh | 7 | `[cancel]` prepend, copy-mode trigger condition, field-stripping that turns a list-keys row into the command tmux runs. |
| main-tmux.t.sh | 21 | main.tmux TPM entry point: plugin-dir resolution order (global env overrides the shell env var; shell env fallback; `$HOME` default), the unconditional `set-environment -g TMUX_FZF_DIR`, the default `F` launch bind with client geometry + `main.sh`, `TMUX_FZF_LAUNCH_KEY` overrides (global and shell), `M-k`/`M-j` binds, per-event MRU hook guards incl. re-source idempotence, the `pane-exited` revive guard, exit 0 + silence when the pane-exited set-hook fails. |
| menu.t.sh | 9 | `TMUX_FZF_MENU` pair parsing (choices only reach fzf), regex-safe command lookup, direct tmux execution, popup branch. |
| menumain.t.sh | 18 | `main.sh` launcher menu: most-used footer at the bottom, cancellation feedback, usage log; `.menu-gen` catalog expansion on query; pick dispatches `scripts/session.sh` (and `… detach` sub-action). |
| mru.t.sh | 16 | MRU bookkeeping: per-namespace append-only logs, recency suggestions, prune walk, legacy single-argument form, rust/awk parity for delegated subcommands. |
| no-eval.t.sh | 12 | Static invariants: no `eval` of options / removed knobs; the 10 listed entry points source `.envs` (grouped as one line); preview options always expanded as arrays. |
| omp-adapter.t.sh | 26 | omp transcript adapter: unanswered question → `ask`, open turn with todo in progress → `working`, finished turn → `done` aging to `ready`; v2 sidecar (`state<US>detail`) published for consumers; v1 sidecar still drives; adapter fires only on omp kind; capture heuristic stays the fallback. |
| pane-actions.t.sh | 43 | The pane.sh structural actions end to end: `layout` emits `select-layout tiled` from the exact five-layouts+cancel list (cancel silent); `resize` direction list `left/right/up/down/[cancel]`, horizontal sizes `1 2 3 5 10 20 30 [cancel]`, vertical `1 2 3 5 10 15 20 30 [cancel]`, emitting `-L 10`, `-R 5`, `-U 3`, `-D 20`, cancel at either picker silent; `swap`'s second picker drops the first target's line and keeps the other panes + `[cancel]`, `dev:2.2`→`dev:2.3` emits `swap-pane -s dev:2.2 -t dev:2.3`; `break` targets `dev:4` = highest window index + 1; the `cleanup` dispatch runs `scripts/cleanup.sh` (dead pane killed + counted report; idle "nothing to clean"). Every run exits 0 with silent stdout. **G5 fixed 2026-12-30.** |
| pane.t.sh | 109 | End-to-end pane picker: session ▸ window › pane tree (hierarchical MRU order, agent status glyphs, ANSI styling), recorded pick, fzf plumbing (geometry via `FZF_DEFAULT_OPTS`, tree flags, preview argv), `kill` flat list with `[current]`, `join` tree static while typing, popup geometry, `.preview` parses tree/flat/cancel lines. |
| preview.t.sh | 12 | `.preview-full` bridge records selection (target + picker pid) and launches the watcher in a popup; later press retargets; `.preview-watch` closes on q/Esc, missing selection file, closed stdin, dead picker; `.envs` arrays (alt-v bind survives `PREVIEW=0`; fold width = real preview width). **G3 fixed 2026-12-29 (portable `.preview-full` launch): all 12 checks pass; the case exits 0.** |
| process.t.sh | 16 | ps header stripping, action dispatch, signal map, same-user (kill) vs other-user (sudo split-window) branches. |
| prompts.t.sh | 15 | Saved prompts: one file per name, append-only send log, recency ordering from the MRU log, picker history lines re-send verbatim, forget removes. (Calls `finish` since 2026-12-29.) |
| quota.t.sh | 16 | Claude OAuth usage endpoint + Codex app-server rate limits: read-only lines per window, rust-vs-awk parity, expired-login and codex-not-logged-in parity. |
| review.t.sh | 13 | Diff review: file list with +/- counts, per-line drafts surviving in a cache file, assembled numbered review round sent as one prompt. (Calls `finish` since 2026-12-29.) |
| revive.t.sh | 8 | Agent pane exits recorded via `.revive-record`; picker lists newest and relaunches (claude `--continue`, codex resume picker, fresh otherwise); original session reused when it exists; rust/bash parity. |
| rust.t.sh | 13 | Rust migration contract (see section 5). |
| search.t.sh | 13 | Cross-pane scrollback search: first frame carries the tagged capture of every pane, query re-greps the capture keeping only matches, pick switches client and searches forward in copy mode; `--gen` frame shapes. |
| session-preview.t.sh | 18 | `.preview-session` delegates to `.preview` verbatim (session header line, bare name, tree line resolved before the unit separator; `[cancel]`/`[current]` exit 0 with no capture); `.envs` builds `TMUX_FZF_PREVIEW_SESSION_OPTIONS` (default preview command + alt-v bind; `PREVIEW=0` and compact clients drop `--preview`, keep the bind); `session.sh` switch/link pickers pass the array to fzf. **G4 fixed 2026-12-29: all 18 checks pass; the case exits 0.** |
| session.t.sh | 15 | Current-session exclusion, action dispatch, detach attached-only filter, `[current]` replacement for names containing `/` and `&`. |
| spinner.t.sh | 6 | Spinner vocabulary: full omp braille frame set (⠇⠋⠙⠸⡆⢰⣄⣠) and plugin frames rotate a pane to running; frozen-frame demotion holds; current-pane annotation animates on the tick. |
| state-filter.t.sh | 26 | `TMUX_FZF_PANE_STATE` filters tree and pickable rows to listed states; ctrl-x cycles the filter in the switch picker; cycle file beats environment; flat list and status counts stay unfiltered. |
| state-lifecycle.t.sh | 38 | Old `idle` is `ready` with its own icon; `done` glyph shown only for `TMUX_FZF_DONE_SECS` (default 60s) after finishing, then `ready`; inferred finishes (`pane_last_output_time`), sidecar done mtime, marker fallback for tmux < 3.8; done/ready split in tree, legend, filter, agent-hub contract. |
| status.t.sh | 14 | `.status` per-state agent counts for a status segment: colored glyphs and totals from the same snapshot the pane tree uses, only present states, fixed order. |
| tasks.t.sh | 16 | Task registry with live state; picker focuses, restarts or removes; `agent-tasks.sh` rust-vs-awk parity. |
| title-hints.t.sh | 14 | Title hints (fleet's title rules, the fast path): the new field 14 (`#{pane_title}`) is read before the capture heuristic — `Action Required` reads ask (and beats a rotating-spinner capture), a braille-prefixed title reads running, a frozen title stays running (the hint is not a rotation test; the stuck check still applies), an ordinary title falls through to the capture heuristic, a fresh sidecar done outranks the title, the list-panes format asks tmux for `#{pane_title}`, and both halves agree on the titled rows (snapshot parity). |
| ui.t.sh | 15 | AgentsTmux port: re-skinable glyph/color vocabulary per state, attention blink on the animation tick, git branch/dirty badge on pane rows, plan-quota menu header present with credentials and absent without. |
| window.t.sh | 14 | Window picker: link/move through the merged branch, current-window exclusion, kill/rename/swap/switch dispatch, `[current]` replacement, `TMUX_FZF_WINDOW_FORMAT` rows carry the session prefix. |

## 5. Rust half

### `test/cases/rust.t.sh` (13 checks, all ok)

Compares the Rust board binary (`rust/tmfzf-board/target/release/tmfzf-board`)
against the awk/bash originals, stub-server only (no live tmux):

1. Status segment parity: `scripts/.pane-render status` vs `$bin segment`,
   default **and** under re-skin overrides (`TMUX_FZF_GLYPH_READY`,
   `TMUX_FZF_COLOR_ASK`) — byte-identical (retried until both sides see one
   snapshot).
2. A published sidecar detail rides the segment in both halves, cut to the
   display width alike.
3. `TMUX_FZF_NO_RUST=1` falls back to awk and renders the same segment.
4. `quota.sh --report`: rust parsers vs awk parsers on two response shapes
   (`limits[]` with per-model entries; fixed-field `five_hour`/`seven_day`),
   plus the real-lines content check.
5. Status summary counts match the contract (pinned via
   `TMUX_FZF_AGENTS_SNAPSHOT`).
6. Full snapshot parity: `.pane-render snapdump` rust vs awk, byte-for-byte
   (frozen-spinner pane pinned so the two snapshots compare equal).
7. Preview folding: `$bin preview` wraps to `TMUX_FZF_PREVIEW_WIDTH` without
   clipping (first and last tokens survive).
8. The crate's own unit tests pass (`cargo test -q`, when cargo exists).

### Unit tests (`cargo test -q`: 19 passed)

`rust/tmfzf-board/src/main.rs` (3383 lines) contains 19 `#[test]` functions.
Descriptions below are derived from the assertion-style test names (bodies
skimed, not exhaustively read — marked as inference):

| Test | Covers (inferred from name) |
|---|---|
| `json_scanners_find_values_and_misses` | JSON value scanners find keys and miss gracefully |
| `json_obj_and_arr_extract_bodies` | JSON object/array body extraction |
| `chunk_split_matches_the_awk_separator` | chunk splitting matches the awk separator |
| `cpu_time_parses_mm_ss_and_day_prefixes` | `ps` cpu-time parsing (mm:ss, day prefixes) |
| `cpu_idle_long_needs_two_samples_and_a_still_tree` | cpu-idle-long inference needs two samples + still tree |
| `env_style_prefers_override_and_parses_hex` | style overrides win; hex color parsing |
| `busy_marks_cover_the_common_spinner_sets` | busy spinner marks cover common frame sets |
| `ready_state_has_its_own_glyph_and_the_old_idle_name_is_gone` | ready glyph; old `idle` name removed |
| `finished_state_ages_from_done_to_ready` | done → ready aging |
| `mru_top_orders_by_count_then_recency` | MRU top ordering |
| `mru_roundtrip_through_the_files` | MRU file round-trip |
| `omp_replay_semantics_match_the_awk` | omp replay semantics vs awk |
| `omp_derive_reads_the_published_signal` | omp derive reads the published sidecar signal |
| `the_progress_bar_counts_the_plan_across_phases` | plan progress bar counting |
| `the_detail_cut_never_passes_for_a_whole_one` | detail cut/ellipsis behaviour |
| `cycle_wraps_and_starts_from_the_ends` | state-filter cycle wrap |
| `ago_buckets_round_like_the_bash_formatting` | "ago" bucket rounding vs bash formatting |
| `contract_tasks_left_trims_and_drops_empties` | contract tasks-left trimming |
| `ask_blink_alternates_on_the_four_tick_phase` | ask blink on the animation tick phase |

## 6. Gaps (prioritized)

G1. **`main.tmux` wiring has no behavioural test** — highest value. It is the
plugin's entry point: launch-key binding, M-k/M-j bindings, the
`after-select-pane`/`after-select-window` MRU hooks, the `pane-exited`
revive hook, and `set-environment -g TMUX_FZF_DIR`
(main.tmux:33-77: `set-environment` :33, launch bind :40, MRU hooks :56-59,
pane-exited hook :66-69, M-k/M-j :76-77). No case executes it;
agent-nav.t.sh:2 only mentions it in
a comment. A broken binding or hook guard would ship unnoticed. A stub-`tmux`
case asserting the emitted `bind-key`/`set-hook`/`set-environment` lines
(including the re-source idempotence guards) would close this.

**Fixed 2026-12-29:** `test/cases/main-tmux.t.sh` executes the real
`main.tmux` against a dedicated knob-driven `tmux` stub (21 checks, all ok)
and asserts: the plugin-dir resolution order (global env overrides the shell
env var, shell env fallback, `$HOME/.tmux/plugins/tmux-fzf` default); the
unconditional `set-environment -g TMUX_FZF_DIR`; the default `F` launch bind
carrying `TMUX_FZF_CLIENT{,_WIDTH,_HEIGHT}` and `main.sh`;
`TMUX_FZF_LAUNCH_KEY` from global or shell env replacing the key; the `M-k` /
`M-j` agent-nav binds; the per-event MRU hook guards (set when absent, not
re-set when the hook survives, nothing set when both survive); the
`pane-exited` revive guard; and exit 0 with no output when the pane-exited
set-hook fails (old tmux).

G2. **Three cases never call `finish`, so internal FAILs don't fail them** —
`prompts.t.sh`, `preview.t.sh`, `review.t.sh` end without a `finish` call;
their exit status is that of the last command. Observed on this run:
`preview.t.sh` printed `FAIL the watcher never launched in a tmux popup`
(reproduced 3/3 standalone + once in the full suite) yet the runner reported
`cases: 30 passed, 0 failed`. This mask is what let G3 go unnoticed. Adding
`finish` to all three makes the suite honest; it currently exposes one real
failure (G3).

**Fixed 2026-12-29:** `finish "prompts.sh"` / `finish "preview.sh"` /
`finish "review.sh"` appended as the last statement of
`test/cases/prompts.t.sh`, `test/cases/preview.t.sh` and
`test/cases/review.t.sh`. Verified: prompts (15 checks) and review (13 checks)
exit 0; preview exits 1 on the single G3 failure, as expected.
`test/run.sh review` now reports `cases: 1 passed, 1 failed ( preview)`.

G3. **`.preview-full` popup launch fails on macOS: `setsid` dependency** —
scripts/.preview-full:50 launches the watcher via
`setsid tmux display-popup … &` with the job's stderr sent to
`/dev/null 2>&1`. On this machine no `setsid` binary exists
(`/usr/bin`, `/usr/local/bin`, `/opt/homebrew` checked; only the test harness's
own bash carries it as a builtin), so under the shebang bash the job dies
silently — verified: `#!/usr/bin/env bash` script → `setsid: command not
found` (exit 127), while the same script under the harness bash logs the
popup. Deterministic FAIL of preview.t.sh:35-39. A fallback (plain `tmux
display-popup … &`, or `( setsid … ) 2>&1 | log` so the error is visible) plus
a portability note would close this.

**Fixed 2026-12-29:** scripts/.preview-full now probes `command -v setsid` and
detaches with `setsid` only where the binary exists; where it does not (macOS)
the popup launches as a plain backgrounded `tmux display-popup … &` job. The
launch keeps `TMUX_FZF_PREVIEW_WIDTH`, `</dev/null` and the backgrounding, and
the lock/retarget logic is untouched. Launch stderr now lands in
`${TMPDIR:-/tmp}/tmux-fzf-preview.<user>.log` instead of `/dev/null`, so a dead
job leaves a trace (a successful launch leaves the log empty). The
preview.t.sh comment no longer claims setsid is required. Verified:
`bash test/cases/preview.t.sh` exits 0 (12 checks); `bash test/run.sh preview`
reports `cases: 1 passed, 0 failed`; `bash -n scripts/.preview-full` clean;
the setsid branch additionally re-checked with a stub `setsid` (env prefix
survives, `TMUX_FZF_PREVIEW_WIDTH=113` on a 120-column client).

G4. **`scripts/.preview-session` is untested** — built at scripts/.envs:47
into `TMUX_FZF_PREVIEW_SESSION_OPTIONS`, consumed at scripts/session.sh:50,
but no case asserts the array (envs.t.sh contains no session assertion) or
the script's output. The session picker's preview path is the only preview
shape with zero coverage.

**Fixed 2026-12-29:** new `test/cases/session-preview.t.sh` (18 checks):
`.preview-session` delegates to `.preview` with the argument verbatim (session
header line, bare name, tree line resolved to the target before the unit
separator, `[cancel]`/`[current]` exit 0 with no capture); `.envs` builds
`TMUX_FZF_PREVIEW_SESSION_OPTIONS` (default preview command + alt-v bind;
`TMUX_FZF_PREVIEW=0` and compact clients drop `--preview`, keep the bind);
the `session.sh` switch and link pickers pass the array to fzf. Verified:
`bash test/cases/session-preview.t.sh` exits 0; `test/run.sh session-preview`
reports `cases: 1 passed, 0 failed`.

G5. **`pane.sh` actions `break`, `swap`, `layout`, `resize` untested** —
pane.t.sh (+ state-filter/state-lifecycle) invoke only `switch` (37×),
`kill` (1×) and `join` (2×); pane.sh:64 offers all eight actions. Their
dispatch branches have no behavioural coverage (the "cleanup" dispatch at
pane.sh:94-96 is likewise untested, though cleanup.sh itself is covered
directly).

**Fixed 2026-12-30:** new `test/cases/pane-actions.t.sh` (43 checks) runs the
real `scripts/pane.sh` against a stub tmux and an env-driven stub fzf that
pops one pick per invocation from an answer queue: `layout` emits
`select-layout tiled` and its list is exactly the five layouts + `[cancel]`
(cancel emits nothing, exit 0); `resize` direction list `left/right/up/down/
[cancel]`, horizontal sizes `1 2 3 5 10 20 30 [cancel]`, vertical
`1 2 3 5 10 15 20 30 [cancel]`, with `-L 10`, `-R 5`, `-U 3`, `-D 20` emitted
and cancel at either picker exiting 0 silently; `swap`'s second picker drops
the first target's line and keeps the other panes + `[cancel]`, `dev:2.2` →
`dev:2.3` emits `swap-pane -s dev:2.2 -t dev:2.3`, cancel emits nothing;
`break` (stub `display-message` answering `[dev] 2:w2*`, windows 0/2/3) emits
`break-pane -s dev:2.2 -t dev:4` (highest index + 1); the `cleanup` dispatch
runs `scripts/cleanup.sh` end to end (dead pane killed + counted report; idle
"nothing to clean"). Every run exits 0 with silent stdout. The stub's new
answers are knob-gated (`STUB_DM_DEFAULT`, `STUB_LIST_WINDOWS`,
`STUB_DEAD_PANES`, `STUB_ALIVE_SESSIONS`) so existing cases keep their
behaviour. Verified: `bash test/cases/pane-actions.t.sh` exits 0;
`test/run.sh pane-actions` reports `cases: 1 passed, 0 failed`;
`test/run.sh pane` still reports pane.t.sh passing.

G6. **`agent-hub.sh send/wait/focus/close` untested** — documented at
README:514 ("`send`, `wait`, `focus` and `close` operate on a named peer, and
`wait` blocks until the peer stops running or dies"); agent-hub.t.sh covers
`orchestrator`, `list`, `list --json`, `spawn`, `state` only (grep finds no
send/wait/focus/close references). `wait`'s blocking semantics are the
trickiest untested path.

G7. **`no-eval.t.sh` static scope is narrower than the codebase** —
no-eval.t.sh:7 greps `main.sh scripts/*.sh`: the glob misses every dotfile
helper (`.envs`, `.pane-render`, `.menu-gen`, `.status`, `.preview*`,
`.revive-record`), which is where fzf options are actually constructed. The
invariant happens to hold there too (only mention of `eval` in the helpers is
the comment at .envs:34), but nothing enforces it. Likewise the "all pickers
source .envs" loop (no-eval.t.sh:16-17) checks 10 files while all 20
`scripts/*.sh` do source `.envs` (verified by grep) — the remaining 10 are
unenforced.

## 7. Verification notes

- **Run and observed:** full `test/run.sh` (2026-12-29, ~240 s, 30/30 exit-0,
  533 checks / 1 FAIL), `cargo test -q` (19/19), `test/cases/preview.t.sh`
  standalone ×3 (FAIL deterministic), individual runs of prompts/preview/review
  for their check counts, `setsid` availability probes, bash version probes,
  and every grep cited above (call sites, `.envs` sourcing, action
  invocations, test headers).
- **Derived, not run:** the "how" column of the matrix combines direct
  invocation evidence (case files calling the script) with indirect paths read
  at their call sites (e.g. agent-nav.sh:26 → `.pane-render agents`); cells
  marked partial cite the untested actions. Unit-test descriptions are
  inferred from assertion-style names. Per-case one-liners come from each
  file's header comment plus a skim of its assertions.
- **Known quirks:** `no-eval.t.sh` groups 10 assertions into one printed
  line; `rust.t.sh` skips when the release binary is absent (it was present
  here). The former `test/run.sh review`-also-matches-`preview.t.sh`
  substring collision was fixed 2026-12-29: the filter now matches on word
  boundaries (name prefix or hyphen-delimited segment), so `review` runs only
  `review.t.sh`, and a pattern matching no case prints a message and exits
  non-zero.
- Nothing in this report required modifying tests or production scripts; no
  bugs were fixed, only recorded (G2, G3 in particular). G2 and G3 were fixed
  on 2026-12-29 (see §6).