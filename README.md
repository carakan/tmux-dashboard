![demo](https://gitlab.com/sainnhe/img/-/raw/master/tmux-fzf.gif)

# Features

- Manage sessions (switch, new, rename, detach, kill).
- Manage windows (switch, link, move, swap, rename, kill).
- Manage panes (switch, break, join, swap, layout, kill, resize). Switch/join show a session ▸ window › pane tree with per-pane agent status. kill confirms unless every selected target is provably idle — a finished agent, or a shell at its prompt.
- Jump between agents without the prefix (M-k / M-j); filter the pane tree by agent state; sweep dead panes with one cleanup action.
- Optional status-bar segment counting every agent by state (⣽ running, ✓ done, 󰺃 ready, 󱠢 needs you).
- Plan quota (Claude and Codex usage limits), track background tasks, and revive recently-closed agents — all from the menu.
- Opt-in agent hub: an agent-to-agent CLI, a live agent sidebar, session workspaces, spawn lineage, snapshot/restore and AI window naming (`scripts/agent-hub.sh`, nothing bound by default).
- Search commands and append to command prompt.
- Search key bindings and execute.
- Search clipboard history and paste to current window.
- Process management (top, pstree, terminate, kill, interrupt, continue, stop, quit, hangup).
- User menu (run custom commands).
- Preview sessions, windows and panes.
- Multiple selection.
- Agents that know about each other: parent links and a per-project orchestrator role ride on tmux user options and reach the pane tree, the tasks picker and the agent CLI (`scripts/agent-hub.sh`).

## How it is implemented

Two halves share one contract, and the split is by what each half is good at:

- **The rust half** (`rust/tmfzf-board`, a ratatui binary) computes everything that is hot, stateful or parity-sensitive: the snapshot (the pane list, process-tree agent detection, state inference, git badges), the status-bar segment, the quota orchestration (curl and `codex app-server` with bounded waits), the preview folding, the MRU logs, and the agent-work / task-registry / revive-log / cycle computations. It also runs the live agent board and sidebar.
- **The bash half** owns the interactive pickers, the key bindings, the hooks and the sidecar contracts — the parts that must stay portable to any tmux install (bash 3.2, no GNU-only tools).
- **One contract, one source of truth**: `.pane-render` fills a snapshot (CUR/LAST/EXCL/MRU/PS plus PANES, AGENTS, STATUS and GIT blocks) and every renderer, script and the rust half reads those blocks back; the agents contract adds peer fields (parent link, orchestrator role, agent pid) on top. Nothing parses a second source.
- Every migrated computation keeps its bash/awk body as the `TMUX_FZF_NO_RUST=1` fallback, and `test/run.sh` pins the two halves byte-identical: 22 hermetic cases against stubbed tmux, fzf and ps, plus the crate's own unit tests.

# Installation

## Requirements

- [GNU bash](https://www.gnu.org/software/bash/)
- [sed](https://www.gnu.org/software/sed/)
- [junegunn/fzf](https://github.com/junegunn/fzf/) ≥ 0.53 (native `--tmux` popups) — the live pane board wants ≥ 0.73 (timer events) and ≥ 0.71 (item identity); older fzf still gets the static tree
- tmux ≥ 3.3 (popup requirement of current fzf; tmux < 3.2 has no popups at all)
- [CopyQ](https://github.com/hluk/CopyQ/) (optional): Access system clipboard, fallback to builtin tmux buffers if copyq is not executable.
- [pstree](https://gitlab.com/psmisc/psmisc/) (optional): Display process tree.

The pane picker uses more of fzf as it gets newer, and degrades instead of breaking: the **live board** and its animation need ≥ 0.73 (timer events), the marked rows of a multi-select survive a reload with ≥ 0.71 (item identity), and fzf's own animated loading indicator needs ≥ 0.76 (`--spinner`). On 0.76 the pickers also run in a **native floating pane** (fzf's `--tmux` is now an alias for `--popup`), which on tmux 3.7+ can be zoomed to the whole window with `alt-z` (`toggle-zoom`).

**Note:** Please use this command to check whether tmux is able to find fzf [#1](https://github.com/sainnhe/tmux-fzf/issues/1): `tmux run-shell -b 'command -v fzf'`

## Install via [TPM](https://github.com/tmux-plugins/tpm/)

Add this line to your `~/.tmux.conf`

```tmux
set -g @plugin 'sainnhe/tmux-fzf'
```

Reload configuration, then press `prefix` + `I` (Shift+I).

# Usage

To launch tmux-fzf, press `prefix` + `F` (Shift+F).

This plugin supports multiple selection for some actions, you can press `TAB` and `Shift-TAB` to mark multiple items.

Most of the features work out of the box, but there are some features that need to be explained here.

## Kill Window(s)

The `kill` action in tmux-fzf actually uses `tmux unlink-window -k` instead of `tmux kill-window`.

The main difference between `unlink-window -k` and `kill-window` is that `kill-window` will kill current window and all other windows linked to it, while `unlink-window -k` will only kill current window.

The logic of `unlink -k` is a bit like hard links. If the current window only exists in one session, then kill; if the current window exists in multiple sessions, then unlink.

Btw, if you want to bind a key to kill current window, I would recommend `unlink-window -k` instead of `kill`.

## User Menu

You can add a custom menu to quickly execute some commands.

This feature is not enabled by default. To enable it, add something like this to `~/.tmux.conf`

```tmux
TMUX_FZF_MENU=\
"foo\necho 'Hello!'\n"\
"bar\nls ~\n"\
"sh\nsh ~/test.sh\n"
```

When you launch tmux-fzf, an extra item named `menu` will appear. Selecting this item will produce [this](https://user-images.githubusercontent.com/37491630/66251156-71836000-e73c-11e9-809d-e865651f8d7d.png).

There will be 3 items to select from: `foo`, `bar` and `sh`.

When you select `foo`, tmux will execute `echo 'Hello!'`.

When you select `bar`, tmux will execute `ls ~`.

When you select `sh`, tmux will execute `sh ~/test.sh`.

The menu is a **quicksilver**: every choice is listed with the command it runs
as a dim subtitle, so typing `nano` expands `open readme` even though the word
never appears in the choice — the query searches choices and commands alike,
and every match stays on screen, expanded and sorted by score. There is no
preview panel: the dim subtitle already shows exactly what will run.

**Note:**

- `foo` and `echo 'hello'` are separated by `\n` in `TMUX_FZF_MENU`, and you need to add another `\n` after `echo 'hello'`.
- **DO NOT** add additional white spaces/tabs at the beginning of each line.
- Commands are executed using `tmux -c`, so please make sure `tmux -c "your command"` does work.

### Alternative format for TMUX_FZF_MENU

Here each menu item (`name + command`) consist of 3 lines:

1. name: Name of the item on the menu selection.
2. command: what will be execute when you select that item on the menu.
3. end of line (menu item): required end of line per menu item.

```tmux
TMUX_FZF_MENU="\
foo\n\              <- name
echo 'Hello!'\      <- command
\n""\               <- end of line
bar\n\
ls ~\
\n""\
sh\n\
sh ~/test.sh\
\n""\
nil--\n\n"          <- this is required
```

### Menu Popup

You can configure the menu output to appear on a popup window instead of the current pane you're on.

To enable this set the `TMUX_FZF_MENU_POPUP=1` variable.

You can also set the width and height for the popup window.

Default values:

```
TMUX_FZF_MENU_POPUP_WIDTH=50%
TMUX_FZF_MENU_POPUP_HEIGHT=50%
```

## Popup Window

Every picker opens as a tmux popup (`fzf --tmux`), which requires tmux ≥ 3.2; current fzf raises that to tmux ≥ 3.3. fzf ignores the popup flag entirely outside tmux, so the scripts also work from a bare shell.

The default geometry is `center,62%` — width only; the height is fzf's own default, which fills the client — and `center,96%,88%` on compact clients, see [Mobile and narrow clients](#mobile-and-narrow-clients). To change it, add your own `--tmux` flag to `FZF_DEFAULT_OPTS`, see [Fzf Behavior](#fzf-behavior).

# Customization

## Key Binding

The plugin binds `prefix` + `F` when it loads. For another key, set the launch key **before** the plugin manager line in `~/.tmux.conf` — `main.tmux` reads it from the tmux global environment and binds it on every reload, so there is no ordering race:

```tmux
set-environment -g TMUX_FZF_LAUNCH_KEY "C-f"
run '~/.tmux/plugins/tpm/tpm'
```

To bind the key by hand instead, do it **after** the plugin manager line, and pass both variables along — the scripts run detached and would otherwise fall back to the most recently active client and lose the screen geometry (see below):

```tmux
run '~/.tmux/plugins/tpm/tpm'
bind-key C-f run-shell -b "TMUX_FZF_CLIENT='#{client_tty}' TMUX_FZF_CLIENT_WIDTH='#{client_width}' '#{TMUX_FZF_DIR}/main.sh'"
```

If you keep plugins outside `~/.tmux/plugins` (a custom `TPM_PLUGIN_DIR`), point the plugin at them — the launch key would otherwise target a directory without a `main.sh`:

```tmux
set-environment -g TMUX_FZF_DIR /opt/tpm/tmux-fzf
```

## Mobile and narrow clients

`main.tmux` hands the picker the geometry of the client that pressed the key — `TMUX_FZF_CLIENT_WIDTH` and `TMUX_FZF_CLIENT_HEIGHT`. The picker switches to a compact layout when **either** dimension is below a fixed threshold — 140 columns or 30 rows:

```
-m … --tmux center,96%,88% --style=minimal --info=hidden --padding=0 --footer= --no-footer-border
```

with the preview pane turned off. The geometry and the chrome-strip are **appended after** your `FZF_DEFAULT_OPTS` (fzf's last-occurrence-wins), so a `--tmux`/`--popup` pin sized for a desktop window cannot shrink the popup on an 82-column phone, padding plus the footer key-hint line are removed, the finder info line is hidden, and the layout falls back to the `minimal` preset — the `full` style's boxed sections and sync rendering render poorly on phone terminals. This is the one place the plugin overrides your options, because the compact layout is about usability, not preference; colors, binds and every other flag still come from you. Both dimensions matter: a phone in portrait is wide and short (Termius in portrait reports `82x42`), while a landscape phone or a short split terminal is *narrow in rows and wide in columns* — the 60 % popup then leaves a dozen usable lines. A width-only check never caught that case.

The geometry is a native fzf flag now: `--tmux center,96%,88%` asks fzf to open the popup 96 % wide and 88 % tall, and tmux resolves and clamps the percentages itself — the popup chrome, positioning and clamping are tmux's job.

On desktop clients your options keep winning: `fzf` applies `FZF_DEFAULT_OPTS` with last-occurrence-wins, so a `--tmux` flag you add there replaces the plugin's geometry. Only the compact layout overrides you — that is its job.

## Agent status pane tree

`prefix` + pane **switch** (and **join**) shows every pane as a tree — session ▸ window › pane — instead of a flat list. Each line carries its jump target hidden from display, so picking a session or window line jumps to its most recently used pane and the preview still shows live pane content.

The tree is a **live board**: while it is open it re-reads the panes every couple of seconds, so a spinner that turns into a check mark shows up without reopening the picker. The first keystroke turns the board into a plain list of **pickable targets** — one line per pane, most recently used first, with the session and window it lives in as context. The session and window headers and the subprocess lines are decoration; while searching they only get in the way, so they go away.

The board also marks **the pane you came from** — the most recently used pane that is not the current one — with a yellow ``, and opens with the cursor on it. Press Enter and you are back where you were, the way tmux's `prefix` + `;` (last-pane) takes you back; open it again and Enter cycles between the two panes. With `TMUX_FZF_MRU=0` there is no recency history, so the marker falls back to tmux's own previously-active pane (`{last}` — the same pane `last-pane` selects).

The busy glyph **spins**: the frames of the braille spinner (`⣽⣾⣻⣟⣏⣷`) turn in the tree while the board is open, so a running agent is visibly running. The frames are cheap — a frame re-reads the cached list and moves the spinner on, without asking tmux anything — and fzf's own loading indicator borrows the same glyphs (fzf ≥ 0.76), so the tree and the spinner speak one language.

The indicators are **re-skinable**: `TMUX_FZF_GLYPH_<STATE>` and `TMUX_FZF_COLOR_<STATE>` (`running`, `stuck`, `done`, `ready`, `ask`, `wait`, `parked`, `dead`, plus `native` for native processes) replace a state's glyph and color — an ANSI/256 code or `#RRGGBB` — and the tree, the flat lists, the legend and the status segment all follow the same table. Push them into the tmux global environment (`set-environment -g`) and every picker inherits them. The `ask` state — an agent waiting on you for interaction or feedback — is labeled **needs you** and carries the hand glyph (**󱠢**, re-skinnable) that **pulses**: on the tree and on the board its color alternates bold and dim on every animation frame, and on the status bar a shared pulse counter flips the glyph between bold and dim on every refresh, so it keeps pulsing everywhere without stealing focus. A pane whose working directory is a git work tree carries a `⎇branch` badge, with `±` when it has tracked changes — one cached `git status` per directory per refresh, and a directory that is not a repo is cached negative for the same interval, so the probe never runs per keystroke.

States are inferred when the picker opens, from the pane itself — no daemon, no hooks. A pane counts as an agent pane when any process under it has an agent command (claude, codex, gemini, aider, copilot, cursor-agent, opencode, crush, amp, qwen, droid, omp, pi) as its executable basename — or as the first argument's basename under an interpreter (`node`, `nodejs`, `bun`, `deno`, `python*`), so a wrapper install like `node /path/to/bin/claude` is still named claude. Launcher prefixes are skipped first (`env NAME=value`, `command`, `exec`, `nohup`), so `env DEBUG=1 node /path/to/bin/claude` registers too (approach ported from [tmux-agent-status](https://github.com/samleeney/tmux-agent-status)'s agent-processes.sh). For every agent pane the tree also lists its live subprocesses — breadth-first from the **agent process** (not the pane's shell), so the agent is never repeated as its own first child, one two-space indent step per level below it, with a state mark each (`▸` on-cpu, `·` sleeping, `⏸` stopped, `✝` zombie), capped at three plus a count line; picking a subprocess line jumps to its pane. Only live processes exist here: a finished subprocess vanishes from `ps`, and no daemon remembers it. The same agent name and state glyph appear in the flat lists (`kill`, `swap`, `break`, `resize`), so a pane whose wrapper is `node` still reads `claude ⣽`. If the [tmux-agent-status](https://github.com/samleeney/tmux-agent-status) plugin is installed, its hook-written cache (`~/.cache/tmux-agent-status`) is read instead for the panes it tracks — exact lifecycle states (including `ask` and parked panes) replace the heuristic, with no configuration on either side.

The precedence runs on freshness: while a sidecar file is fresh — `TMUX_FZF_STATUS_TTL` seconds of silence, default 900 — its exact state wins, because a finished turn's last output lines can still hold spinner remnants and must not read as working. The pane **title** is read as a fast hint before the capture fallback (fleet's title rules): `Action Required` in the title means **needs you**, and a title that starts with a braille spinner frame followed by a space means **running** — the hint publishes no detail, and a frozen title still reads running, the rotation check being a capture test. Once a sidecar goes stale it says nothing and what the pane shows wins: a spinner that rotates between two samples means running, a frozen one means a finished turn, and a question on screen means ask. Detection matches structure as well as phrasing, so a prompt the phrase lists miss still reads: a `❯ N.` selection menu or `Esc to cancel` (any case) means ask, and a line starting with the activity glyph `⏺` or a leading `·` and carrying `…` means a working turn — the frozen-spinner rule still decides between running and done for it. A hook that stops firing can therefore never pin a stale glyph forever.

Refreshes cache to stay cheap, all under `${XDG_CACHE_HOME:-~/.cache}/tmux-fzf/`: the git branch badge — one `git status` per distinct pane directory, 30 s TTL, non-repos cached negative alike — lives in `git/` and is shared across picker opens, so a second open within the window pays no git calls, and every stale query runs concurrently instead of one after another. `cap/` keeps the last capture sample per pane: a spinner already proven to rotate skips the re-sample sleep, because a stored sample that differs from the current capture is the same proof the sleep gives. `omp/` memos the transcript parse — key, byte offset and the accumulated state — so an appended transcript resumes at the offset instead of reparsing a large session file on every refresh. The picker opens instantly off a **persistent cache**: every refresh persists the rendered tree, picks list, legend, marker index and stamp under `pane-picker/`, and the next open seeds fzf from that cache — the full board arrives behind the open through fzf's `start:reload` bind, while the quick mode (`.pane-render quick [query]`) covers a first-ever open or a missing cache with one `tmux list-panes` call and no states. A stale or missing cache never recomputes on the keystroke: the cached rows are served at once and one lock-guarded, detached refresh lands behind them.

Above the sidecar sits a stronger first entry for **omp** panes: the **transcript adapter**. omp records every turn in its session JSONL on disk, so the board reads the agent's own store instead of scraping the screen — an unanswered question (`ask` call) reads `ask` with the question as its detail, an open turn whose todo list has a task in progress reads `working` with the task as its detail, and a finished turn reads `done` with the agent's last reply as its detail. The agent's store knows what it is doing even while its spinner still animates. A pane's session directory is found the way omp names it — the pane's path with its slashes turned into dashes, the same path made relative to `$HOME`, or, for a path outside `$HOME`, the absolute path wrapped in double dashes with its symlinks resolved — and the newest transcript of the first directory that holds one is the live session. The derived pair is published as a **v2 sidecar** — `state<US>detail` in the same `panes/<session>_<pane>.status` file — so agent-hub, the status segment and any other consumer read one contract; a v1 sidecar (a bare word) still parses, and the published file is rewritten only when the signal changes, so a consumer's done-aging clock is not pinned by the adapter's own re-publishes. The board renders the published detail: on every agent row, right after the state glyph, dimmed and cut to 40 characters with an ellipsis — a fresh v2 sidecar's question or reply, or the adapter's derived detail. When the open turn's todo list carries tasks, the `working` detail states the plan's progress too: a small bar and the done/total counts ride in front of the current task (`▰▰▱▱ 2/5 Wire the adapter`), counted from the todo result's own phases — no transcript, no todo list, no bar. The flat list, the pickable rows and the status segment carry the same detail; a pane whose state came from the capture heuristic publishes nothing and shows nothing extra. Panes without a transcript, and agents other than omp, fall through to the sidecar and capture heuristics above; `OMP_SESSION_DIR` overrides where the transcripts are looked for.

A finished turn shows the **done** glyph (`✓`) only for `TMUX_FZF_DONE_SECS` seconds (default 60) after the agent finished work, then reads **ready** (`󰺃`): the finish instant is the sidecar status file's mtime for the exact `done` state, otherwise tmux's `pane_last_output_time` (tmux ≥ 3.8); on older tmux a marker in the renderer cache records the first observation, so the icon still ages out. `done` therefore means "a turn just ended", `ready` means "at the prompt, nothing running".

Looking at a pane **acknowledges** its attention: the `after-select-pane` / `after-select-window` hooks record the moment you switch to a pane (`scripts/.ack-record`), and `agent-hub.sh ack [pane|all]` records it on demand. The look lands in `${XDG_CACHE_HOME:-~/.cache}/tmux-fzf/ack/<pane id>` as a single epoch, and from then on a **needs you** or **done** whose evidence — the sidecar's or the transcript's mtime, else the pane's last output — predates that moment reads **ready** with its published detail dropped. New evidence after the look (the agent asks again, finishes again, or produces output) re-lights the state; a snooze still outranks an acknowledgement.

When a state says something you cannot explain, `agent-hub.sh why <pane>` (the same report as `.pane-render why <pane>`; no argument: the current pane) prints that pane's decision path — one `key: value` line per fact, in a fixed order: the header (pane, target, session, window, kind, path, final state and published detail), then the **sidecar** (its path, word, detail, age in seconds and whether it is fresh against `TMUX_FZF_STATUS_TTL` or stale), the **transcript** adapter (path, age, derived state), the **title hint** (the text and which rule matched), the **capture** heuristic (the busy token or ask phrase it matched, the re-sample outcome — `rotating`, `frozen`, or `skipped: cap sample N s old` — and the pane's `pane_last_output_time` with its age), the **CPU stuck check** (the agent pid, the cached CPU sample and its seen-ago, the `TMUX_FZF_STUCK_SECS` threshold and the verdict), the **snooze** window, the **ack** comparison (the ack epoch and its age, the evidence timestamp it was compared against, and whether the pane was acknowledged), and the **winner** — the layer that decided the final state (`sidecar`, `transcript`, `title`, `capture`, `ack`, `snooze`, `parked`, `wait`, `dead` or `none`) with one sentence. It is the debugging surface for every needs-you misclassification: which layer spoke, and how old its evidence was.

**Native processes** get their own busy glyph: a pane with no agent whose foreground command is not a shell (`zsh`, `bash`, `sh`, `dash`, `fish`, `ksh`, `mksh`, `csh`, `tcsh`, `nu`, `elvish`, `xonsh`) reads **running** with the static process glyph `` (not the animated agent spinner — there is no agent loop to watch) — a pane running `ruby` (e.g. a Homebrew install), `ssh`, `nvim`, `top` … while a shell at its prompt stays stateless. These panes are not agents: the `agents` contract and the `.status` segment stay agent-only. A pane whose command is `ssh` shows its destination — `ssh macbook` instead of a bare `ssh` — parsed from the ssh process's argv under the pane.

| glyph | meaning |
| --- | --- |
| `⣽` yellow | coding agent running (claude, codex, gemini, aider, copilot, cursor-agent, opencode, crush, amp, qwen, droid, omp): a spinner, `esc to interrupt` or activity glyph (`⏺`, leading `·`) carrying `…` in its last output lines that keeps rotating between samples, a fresh exact `working` state from tmux-agent-status, or an open turn in an omp transcript (the adapter) |
| `` blue | **native process** running in the pane (any non-shell foreground command) — static, the spinner belongs to agent turns; re-skin with `TMUX_FZF_GLYPH_NATIVE` / `TMUX_FZF_COLOR_NATIVE` |
| `⚠` bold red | agent **stuck**: the spinner keeps rotating but the agent's process tree has burned no CPU for `TMUX_FZF_STUCK_SECS` seconds (default 600) — a hung tool call, not a slow one. A fresh exact sidecar state still outranks it |
| `✓` bold green | agent **done** — a finished turn, shown only for `TMUX_FZF_DONE_SECS` seconds (default 60) after the agent finished work: a fresh exact `done` from tmux-agent-status (aged by its file mtime), a finished turn in an omp transcript (the adapter, aged by the transcript's last write), a frozen spinner remnant, or a pane whose output stopped inside the window (`#{pane_last_output_time}`; on tmux < 3.8 a first-observation marker ages it out). After the window it reads ready |
| `󰺃` green | agent **ready** — at the prompt, no turn running (formerly *idle*): a pane whose last output is older than the done window, or an inferred no-sign-of-a-turn state that already aged out |
| `󱠢` red, pulsing | agent **needs you** — interaction or feedback wanted: a question on screen (`do you want`, `yes/no`, `[y/N]`, `allow this`, …), a `❯ N.` selection menu or `Esc to cancel`, an exact `ask` from tmux-agent-status while it is still fresh, or an unanswered question in an omp transcript (the adapter); the glyph pulses bold/dim on every refresh |
| `⏳` cyan | agent on a timed wait that has not expired yet (exact `wait`) |
| `⏸` dim | agent parked by tmux-agent-status |
| `✝` red | dead pane (from tmux's `pane_dead`) |
| *(none)* | plain shell pane at its prompt — no state is invented for it |
| `` yellow | the pane you came from — the most recently used pane that is not the current one, or tmux's `{last}` pane when the MRU log is off or empty |

Sessions show aggregate counts (`⣽ 1  2 ✓ 2 󰺃 3 󱠢 1`, a space between each glyph and its count) — agent turns (`⣽`) and native processes (``) counted separately, as the glyphs below them show; single-pane windows collapse into one line; lines are styled with bold sessions and italic windows, searchable like any fzf list.

| variable | default | meaning |
| --- | --- | --- |
| `TMUX_FZF_PANE_REFRESH` | `2` | seconds between two live refreshes of the pane board; `0` freezes it |
| `TMUX_FZF_PANE_SPINNER` | `0.1` | the spinner's frame rate — seconds between two frames (fractional values allowed, `0.05` = 20 fps); `0` freezes the spinner |
| `TMUX_FZF_SPINNER_CHARS` | `⣽ ⣾ ⣻ ⣟ ⣏ ⣧ ⣦ ⣤` | the braille frames the spinner cycles through, space-separated; the same set feeds fzf's own loading indicator (fzf ≥ 0.76) |
| `TMUX_FZF_PANE_STATE` | *(unset)* | comma-separated agent states the tree and pickable rows show (`stuck`, `ask`, `running`, `done`, `ready`, `wait`, `parked`, `dead`); unset shows every state · `ctrl-x` in the switch picker cycles the filter live |
| `TMUX_FZF_PANE_SEED_MAX_AGE` | `120` | seconds the next open trusts its persistent seed cache: an older stamp, or a cache written by another tmux server, seeds the quick minimal list instead — the full board rides the first refresh either way |

### Filtering by agent state

`TMUX_FZF_PANE_STATE` limits the tree and the pickable rows to the agent states you list — `stuck`, `ask`, `running`, `done`, `ready`, `wait`, `parked`, `dead`, comma separated. Sessions and windows with no matching pane disappear, so "show me everything that needs me" is `TMUX_FZF_PANE_STATE=ask,wait`. The flat kill/swap lists and the status counts are never filtered — they are structural and global by nature. The tree header legend follows the filtered list: it names only the states actually on screen.

Inside the switch picker, **`ctrl-x`** cycles the filter live through every state — all → stuck → ask → running → done → ready → wait → parked → dead → all — and the header shows the active stop next to the key (`ctrl-x: filter by agent state (ask)`), rebuilding the legend from the rows the filter leaves. The cycle lives in the picker's cache directory and wins over `TMUX_FZF_PANE_STATE`; it now survives across opens — the filter is persisted alongside the cached tree, so a filtered board seeds filtered, and an unfiltered render clears it.

The current pane is never a pick target — you cannot re-pick yourself — but its window still shows it **read-only** next to the window name: a green `●` with the pane's command and state (`2 dotfiles ● omp ⣽`), so you always see where you are and whether your agent is busy or done. When the current pane is the only pane in its window, the window line carries it inline instead (`1 SD-blog ─ claude ⣽ · ~/d/p/tmux-fzf`). With `TMUX_FZF_SWITCH_CURRENT=1` the pane becomes a normal row and the annotation disappears.

### Per-session snooze

Pressing **`z`** in the switch picker mutes the session of the row under the
cursor (the header shows `z: snooze session`): every pane of that session that
carries a state (an agent or a running native process) reads `⏸ parked`, the
session drops out of the status-segment counts entirely, and its transitions
fire no notification (see [Transition notifications](#transition-notifications-opt-in)).
Pressing `z` again wakes it. The session picker has a `snooze` action too; an
empty duration takes the default.

Snoozes live in `${XDG_CACHE_HOME:-~/.cache}/tmux-fzf/snoozes.json` as
`{ "<session>": <expiry-epoch-seconds> }`; expired entries are ignored and
pruned on the next write. The shell side:

```
.pane-render snooze <session-or-target> [duration]   # bare = toggle; wake / 0 clears
.pane-render snooze-expiry <session>                 # active expiry epoch, or empty
.pane-render snoozes                                 # active session<US>expiry lines
```

`<session-or-target>` accepts a session name or any tmux pane target
(`dev:2.2`, `%3`). Durations: `30s`, `45m`, `2h`, `1d`, compound `1h30m`, or a
bare number of minutes; the default (toggle without a duration) is
`TMUX_FZF_SNOOZE_SECS` (1800 = 30 minutes). Snoozed panes still show in the
`parked` state filter like any parked pane; the status segment and
notifications stay silent until the deadline passes.

### Unread-completion inbox

A finished turn no longer vanishes when its `✓` ages out: every transition
into `done` that the status tick observes is recorded in
`${XDG_CACHE_HOME:-~/.cache}/tmux-fzf/inbox` (one line per pane:
`<pane><US><epoch><US><session><US><kind><US><detail>`, replaced on the next
completion). The entry stays unread until you look at the pane or clear it —
an `agent-hub.sh ack` (or the focus hooks) clears the matching entry, and
`agent-hub.sh inbox clear [pane|all]` drops it explicitly. Recording runs
independently of `TMUX_FZF_NOTIFY` (the notify cache is untouched when notify
is off) and snoozed sessions record nothing, since they read `parked`.

The **`inbox`** menu entry (default `TMUX_FZF_ORDER`, between `revive` and
`search`) opens `scripts/inbox.sh`: a picker of unread completions; Enter
switches to the pane and clears the entry, `[cancel]` does nothing. The shell
side:

```
agent-hub.sh inbox            # list unread completions
agent-hub.sh inbox count      # just the number
agent-hub.sh inbox clear [%3|all]
```

The bash sidebar watch loop prints the newest unread completion under its
header (`✓ <kind> in <session> finished <age> — <detail>`), so a completion
off screen is still visible while the sidebar is open.

### Structured decisions

An agent that can ask with options writes a `.decision` JSON sidecar next to
its status file — `${HOME}/.cache/tmux-agent-status/panes/<session>_<pane>.decision`:

```json
{"id":"call_q1","question":"Push to main?","risk":"high",
 "options":[{"label":"Yes, push","send":"y"},{"label":"Open a PR","send":"n"}]}
```

While the file is fresh (within `TMUX_FZF_STATUS_TTL`), the pane reads as the
needs-you state (`󱠢`) with the question as its published detail, outranking the
status sidecar, the omp transcript adapter, the title hint and the capture
heuristic (snooze still pins the session to parked, and an ack clears the
attention while leaving the decision open). `send` defaults to the label;
`risk` is `low`, `medium` (default) or `high`.

The **`decisions`** menu entry (default `TMUX_FZF_ORDER`, after `inbox`) lists
the open decisions, then the chosen one's numbered options; picking one
answers it. The shell side:

```
agent-hub.sh decision list             # pane<US>id<US>risk<US>question
agent-hub.sh decision show <pane>      # question, risk, numbered options
agent-hub.sh decision answer <pane> <n>  # type option n's text + Enter, log, ack, remove
agent-hub.sh decision clear <pane>     # drop the decision unsent
```

Answering sends the option's `send` text and Enter to the pane, appends a
`<epoch><US><pane><US><id><US><risk><US><label>` line to
`${XDG_CACHE_HOME:-~/.cache}/tmux-fzf/decisions.log`, writes an ack (attention
clears) and removes the decision file.

### The decider

`scripts/decider.sh <pane> [--send] [--force]` (or `agent-hub.sh decide
<pane>`) is a **read-only, goal-aware consult** for an open `.decision`: it
builds a prompt from the session's goal text (if any), the question, the
numbered options and the risk class, asks a model CLI for a single line
`OPTION: <number>` plus one short reason, validates the number against the
option list, and prints the choice with its reason — **nothing is sent**
unless `--send` is given (then it answers through `agent-hub.sh decision
answer`, which sends the option's text, logs, acks and removes the file).
`--send` on a `high`-risk decision is refused unless `--force` (or
`TMUX_FZF_DECIDER_FORCE=1`).

The consult command is `TMUX_FZF_DECIDER_CMD` when set (the prompt arrives
on its stdin, the reply on its stdout), else `claude -p <prompt>` when
`claude` is on `PATH`; `TMUX_FZF_DECIDER_TIMEOUT` (default 20 s) bounds it.

A session's goal text lives in `${XDG_CACHE_HOME:-~/.cache}/tmux-fzf/goals/
<session>`:

```
agent-hub.sh goal show [pane]   # print it (non-zero when absent)
agent-hub.sh goal set [pane]    # read the goal from stdin
agent-hub.sh goal clear [pane]  # remove it
```

## MRU pane ordering

The tree is ordered by **hierarchical MRU**: the most recently used pane pulls its window to the top of its session and its session to the top of the list; inside a group, index order rules. The list reads like Alt-Tab at every level.

Recording happens in `after-select-pane` and `after-select-window` hooks installed by `main.tmux`, which means every switch counts — picker picks, vim keys, clicks, window jumps — not only picks made in the picker. A record is a single append (atomic, no locking), keyed by `pane_id` (`%N`): `session:window.pane` indices shift when windows close, so an index-keyed entry would eventually point at a different pane. Entries for dead panes are pruned when the picker opens.

The same store backs **every picker**: one append-only log per namespace under `${XDG_CACHE_HOME:-~/.cache}/tmux-fzf-mru/<ns>` (`session`, `window`, `command`, `copymode`, `keybinding`, `process`, `tasks`, `revive`, `clipboard`, `sidebar`, `menu`, `pane`, and the `-action` variants of the menus). Every pick is recorded, and every picker then **suggests the last-used entry**: the candidate list is reordered so the last key you picked sits on top (Enter reproduces it), and fzf's footer carries a `★ last: …` strip. The menus' old separate usage log migrated into the `menu` namespace on first use, and the single-argument `mru.sh record <pane_id>` form the hooks use still works.

| variable | default | meaning |
| --- | --- | --- |
| `TMUX_FZF_MRU` | `1` | `0` restores plain list order, stops recording and empties the suggestions |

Inspect or reset the order with the helper:

```sh
scripts/mru.sh list <ns>     # newest first, deduplicated
scripts/mru.sh top <ns> [n]  # "count<US>key" lines, most used first
scripts/mru.sh last <ns>     # the most recent key
scripts/mru.sh footer <ns>   # the "★ last: …" fzf footer strip
scripts/mru.sh suggest <ns>  # reorder stdin: the last key first
scripts/mru.sh prune [<ns>]  # drop dead panes, dedupe, cap the log
scripts/mru.sh file [<ns>]   # print the log path
```

## Status-bar agent counter

`scripts/.status` prints the per-state totals of every agent pane in the server as a colored segment — `⚠ 1 󱠢 1 ⣽ 2 ✓ 1 󰺃 3`, only the states that are present — from the same snapshot the tree uses. Native busy panes (non-agent foreground commands) are excluded: the segment counts agents only. Counts lead with the states that need you (stuck, then ask), then the rest. When an agent carries a published detail, the segment leads with the most attention-worthy one's — dimmed after the counts, cut the same way as on the board — so the status bar says what the agent you should look at first actually needs. Reference it from your status line and tmux refreshes it on its own cadence (`status-interval`):

```tmux
set -g status-right '#($TMUX_FZF_DIR/scripts/.status) %H:%M'
```

A theme that builds the status line from a widget list instead of a raw
`status-right` — tmux-onedark-theme's `@onedark_widgets`, for one — takes the
call in that list:

```tmux
set -g @onedark_widgets "#(prefix_highlight) #($TMUX_FZF_DIR/scripts/.status)"
```

The counts follow the same precedence as the tree: what the pane shows now outranks the sidecar hint, and the sidecar's exact state replaces inference only while it is fresh. It is read-only, and no variable changes what it prints.

### Transition notifications (opt-in)

`TMUX_FZF_NOTIFY=1` turns the status tick into an event source: the same
snapshot the segment prints is diffed against
`${XDG_CACHE_HOME:-~/.cache}/tmux-fzf/notify-state` — one `<pane id><TAB><state>`
row per pane, rewritten atomically on every tick — and every transition
**into** `ask` or `stuck` pushes one notification. The segment's printout
itself never changes, and with the switch unset nothing runs at all.

The message is one line, `<kind> in <session>: <label>` — `needs you in
dev: needs you — approve the rm -rf`, or `stuck in ops: stuck` when the pane
publishes no detail — the label being the state word plus the pane's
published detail, clipped to 80 characters.

The first tick only seeds the cache; an unchanged state stays silent; a pane
you are looking at stays silent — the pane shown to any client is resolved
through `list-clients` and never notifies; and a pane that leaves and
re-enters `ask` notifies again. A stuck pane that turns `ask` notifies once,
as `needs you`: ask keeps its precedence.

Each channel is optional and silently skipped when its tool or variable is
missing, and the sends run in the background with their own timeouts, so a
dead network never freezes the status line:

- **desktop**: macOS `osascript` notifications, else `notify-send`;
- **phone (ntfy)**: `TMUX_FZF_NTFY_TOPIC` posts to `https://ntfy.sh/<topic>`;
- **phone (Telegram)**: `TMUX_FZF_TELEGRAM_TOKEN` + `TMUX_FZF_TELEGRAM_CHAT`
  post through the bot's `sendMessage`.

The diff, the cache and the message are implemented twice — once in
`scripts/.pane-render` and once in the Rust board's `segment` — on the same
file, and the test suite pins the two halves byte-identical. Per-session
snooze silences snoozed panes through the same check point.

## Fzf Behavior

The plugin configures `fzf` through the very variable `fzf` already reads: every picker **prepends** its defaults to `FZF_DEFAULT_OPTS` —

```
--tmux center,62% -m --preview-window :follow
```

(`--tmux center,96%,88% -m --info=inline --padding 1,0,0,0` on compact clients) — and then your own `FZF_DEFAULT_OPTS` follows, where later occurrences win. To change the popup geometry or the preview window, add your own `--tmux` / `--preview-window` flag; to change anything else, add the flag. To list all available options, execute `fzf --help` in your shell.

The popup height is fzf's own: the plugin pins only the width (`62%`), so
the popup opens at fzf's default height and tmux clamps it to the client. A
`--tmux` or `--popup` flag of your own — or the compact (phone) layout —
owns the geometry either way. The tree header carries a key for only the
state glyphs actually on screen (plus `● current` and `󰩨 zoomed` when
relevant). The `[cancel]` row is dim italic, so it reads as an action
instead of a target.

`NO_COLOR` and `TERM=dumb` append `--no-color` after every other option, so
the plain rendering wins on terminals and themes that ask for it; states
still read through the glyph and bold vocabulary, never colour alone.
Preview fields cut long text at a width and mark the cut with an ellipsis,
so a truncated row never passes for a whole one.

### Sharing one set of options with your shell

The cleanest setup is to configure `fzf` once and let the pickers inherit it.
`FZF_DEFAULT_OPTS` is the only variable that matters: the palette rides inside
it, because `fzf` does **not** read `FZF_COLORS` (that name is a dotfiles
convention — the shell expands it into the options at `export` time; `fzf`
never expands `$` in `FZF_DEFAULT_OPTS` itself, and a literal `--color=$FZF_COLORS`
there makes `fzf` exit 2):

```sh
# ~/.zshrc (or wherever your fzf setup lives)
export FZF_COLORS='fg:#FEF9E1,bg:#282828,pointer:#d4be98'
export FZF_DEFAULT_OPTS="--tmux center,60%,60% -m --layout=reverse --color='$FZF_COLORS' --border=rounded ${FZF_DEFAULT_OPTS:-}"
```

The popup is created by the tmux **server**, so the pickers see the server's
environment, not your shell's. Push the variable there from the file that
defines it — to the global environment **and every session** (run-shell jobs
read the session environment, where an absent entry masks the global one):

```sh
# fzf.zsh (or wherever FZF_DEFAULT_OPTS is defined), after the export:
if [ -n "$TMUX" ]; then
  tmux set-environment -g FZF_DEFAULT_OPTS "$FZF_DEFAULT_OPTS"
  tmux list-sessions -F '#S' 2>/dev/null | while IFS= read -r s; do
    tmux set-environment -t "$s" FZF_DEFAULT_OPTS "$FZF_DEFAULT_OPTS"
  done
fi
```

Do **not** put `FZF_DEFAULT_OPTS` in `update-environment`: on attach, tmux
copies listed variables *from the client process* and **removes** them from the
session when the client lacks them — and clients routinely lack it (plugin
managers that auto-start tmux do so before the rc file exports it; so do
second devices like phones or other SSH hosts). The session-level removal then
shadows the global value for every run-shell job until a new shell pushes it
back.

Either way, verify with `tmux show-environment -g FZF_DEFAULT_OPTS` (global) and `tmux show-environment -t <session> FZF_DEFAULT_OPTS` (per session).

`FZF_DEFAULT_OPTS` is data to the pickers, not code: nothing is `eval`'d — `fzf` parses it with its own shell-word rules. Flags with spaces or `=`-forms are fine; `$(…)`, backticks and `;` are passed to `fzf` literally.

### Migrating from `TMUX_FZF_OPTIONS`

The old variable is gone. Move its flags into your `FZF_DEFAULT_OPTS` export, with two rewrites:

- popup flags: `-p -w 60% -h 60%` → `--tmux center,60%,60%` (`--tmux` is a real `fzf` flag now; `--popup` is its 0.74 alias);
- `--color=$FZF_COLORS` stays an expansion, but in the **shell**, not in tmux config — `tmux` does not expand `$` in `set-environment` values, and `fzf` does not expand it either; only your shell does:

```sh
# before (tmux.conf): set-environment -g TMUX_FZF_OPTIONS "-p -w 60% -h 60% -m --color=\$FZF_COLORS --border=rounded"
# after (~/.zshrc):
export FZF_DEFAULT_OPTS="--tmux center,60%,60% -m --color='$FZF_COLORS' --border=rounded ${FZF_DEFAULT_OPTS:-}"
```

Options the plugin puts on the command line win over the inherited ones, so the
popup keeps its `-p` positioning and geometry while still using your colors and
your key bindings. Two caveats come with sharing the variable: a `--preview` in
`FZF_DEFAULT_OPTS` reaches every picker that passes no preview options of its
own, and `--bind` entries *merge* with the plugin's rather than replacing them,
so the plugin cannot turn a binding off once it is inherited.

## Preview

The preview **content** is plugin functionality: `scripts/.preview` renders a pane, `scripts/.preview-session` renders a session. When the board binary is built, the capture is folded by it to the preview window width (`TMUX_FZF_PREVIEW_WIDTH`, derived by `scripts/.envs` from the client geometry): long lines fold at word boundaries, overlong words hard-split, and SGR colors carry across the break, so nothing clips at the window edge. `TMUX_FZF_PREVIEW=0` removes the preview command from every picker; `TMUX_FZF_NO_RUST=1` puts the preview back on the raw capture.

A **fullscreen previewer** sits next to the split: `alt-v` in the pane or
session pickers opens `scripts/.preview-watch` in its own tmux popup (96% of
the client, centered) and renders the selected pane's capture in it, live.
The popup follows later `alt-v` presses — the watcher re-reads the selection,
so a second press retargets the same popup instead of stacking another — and
closes on `q`/`Esc` or when the picker exits. This is the preview for compact
clients, where the split is off for lack of room: the `alt-v` binding stays in
the picker's options even with `TMUX_FZF_PREVIEW=0`, and the popup's own
geometry needs the list's width back, which a split never gives.

The preview **window** is plain `fzf` styling and follows the same rule as everything fzf-native: the plugin only provides a default, prepended to `FZF_DEFAULT_OPTS` —

```
--preview-window :follow
```

("follow" the content as it changes, see [the fzf docs](https://github.com/junegunn/fzf/blob/master/ADVANCED.md#log-tailing)) — and your own `--preview-window` replaces it wholesale:

```tmux
set-environment -g FZF_DEFAULT_OPTS "--preview-window right:60%:wrap-word"
```

With `TMUX_FZF_PREVIEW=0` the preview command is gone too, so a `--preview` of your own in `FZF_DEFAULT_OPTS` (if you have one) applies untouched.

## Order

To customize the order of the actions, add something like this to your `~/.tmux.conf`:

```tmux
TMUX_FZF_ORDER="session|window|pane|command|keybinding|clipboard|process"
```

You can also use this variable to disable unwanted features. For example, to disable `clipboard` and `process`, simply delete them in `$TMUX_FZF_ORDER`:

```tmux
TMUX_FZF_ORDER="session|window|pane|command|keybinding"
```

The menu itself is a **quicksilver**: each feature is listed with a dim
subtitle naming the sub-options it opens (`session` shows
`switch, new, rename, detach, kill`), and the query searches features and
subtitles alike — typing `detach` expands the session entry even though
`detach` is not a feature name. The sub-options stay folded until you type:
the menu reloads on every keystroke and the moment the query is non-empty
the matching sub-items expand as dim child lines (`session › detach`), so
one pick dispatches that action directly instead of hopping through the
sub-picker; clearing the query folds them again. The feature name stays the
bright part, and there is no preview panel — the subtitle and the expanded
children carry everything.

The bottom of the menu is a **usage footer**: fzf's footer strip names the
three most-used entries — by pick count, most recent first on ties — like
`★ window ×2 · session ×2 · quota ×1`, plus a counter of cancelled opens.
The log is the `menu` namespace of the shared MRU store, one outcome per line
at `${XDG_CACHE_HOME:-~/.cache}/tmux-fzf-mru/menu`, capped at the last 500;
a fresh install keeps the footer silent until the first pick. Cancellations are no longer silent: closing the menu with Esc or
`[cancel]` records a `cancel` line and announces `tmux-fzf: menu cancelled`
on the status line.

## Format

For some reasons, you may want to customize format of panes, windows, sessions listed in fzf. There are three variables to complete this work:

`TMUX_FZF_PANE_FORMAT`   `TMUX_FZF_WINDOW_FORMAT`   `TMUX_FZF_SESSION_FORMAT`

For example, the pane tree's detail line comes from `TMUX_FZF_PANE_FORMAT`; the default shows command, the working directory shrunk fish-style, and the state flags (`claude · ~/d/p/authservice ●󰩨`) — the tree prepends the status glyph and uses the command as the pane's name. To customize it:

```tmux
TMUX_FZF_PANE_FORMAT="#{pane_current_command} · #{pane_current_path} [#{pane_width}x#{pane_height}] [history #{history_size}/#{history_limit}] #{?pane_active,●,}#{?window_zoomed_flag,󰩨,}"
```

The tree strips the leading `command · ` prefix for its name slot, so keep the command first if you want clean tree lines. Wherever the raw `#{pane_current_path}` appears in that detail, it is shrunk according to `TMUX_FZF_PANE_PATH_STYLE`:

| value | example for `~/dev/personal/tmux-fzf` |
| --- | --- |
| `fish` (default) | `~/d/p/tmux-fzf` — every directory but the last shortened to one character (`.` keeps its first letter: `.config` → `.c`); `$HOME` renders as `~` |
| `basename` | `tmux-fzf` — the last component only |
| `full` | `~/dev/personal/tmux-fzf` — verbatim, with `~` for `$HOME` |

The state flags render in their own colors inside the dim detail: `●` bold green when the pane is active, `󰩨` bold magenta when its window is zoomed.

Similarly, `TMUX_FZF_WINDOW_FORMAT` and `TMUX_FZF_SESSION_FORMAT` can also be handled in this way.

For more information, check "FORMATS" section in tmux manual.


## Filter

By default, the current session, window, and pane, are not listed among the switch possibilities (the current pane is still shown read-only on its window line). To include it, set:

```tmux
TMUX_FZF_SWITCH_CURRENT=1
```

That global switch applies to all three pickers. To control each one separately, set the per-entity variable instead — `1` includes that entity's current, `0` excludes it, and leaving it unset falls back to the global:

```tmux
TMUX_FZF_SWITCH_CURRENT_PANE=1     # re-include the current pane in the pane tree
TMUX_FZF_SWITCH_CURRENT_WINDOW=1   # re-include the current window in the window list
TMUX_FZF_SWITCH_CURRENT_SESSION=1  # re-include the current session in the session list
```

A per-entity `0` overrides the global even when `TMUX_FZF_SWITCH_CURRENT=1`, so you can include some and exclude others — e.g. `TMUX_FZF_SWITCH_CURRENT=1` with `TMUX_FZF_SWITCH_CURRENT_SESSION=0` re-includes the current pane and window while keeping the session list free of the current session.

When using the window listing script, it is possible to filter its output. This relies on the tmux filtering feature with a specific syntax for filters. For more information about this feature, check "FORMATS" section in the tmux manual.

To use this filtering feature, set the variable `TMUX_FZF_WINDOW_FILTER` to the filter you want to apply before calling the `window.sh` script. 

## Multiple Attached Clients

When several tmux clients are attached to the same server (e.g. two terminals), tmux commands that need a client context have to know *which* client opened the menu. Since the scripts are executed detached via `run-shell -b`, tmux would otherwise fall back to the most recently active client - which may be the other terminal. This can make `switch` act on the wrong screen and may cause intermittent `'... returned 1'` errors.

To pin all client-dependent commands to the client that opened the menu, the default launch key binding passes `#{client_tty}` via `$TMUX_FZF_CLIENT` automatically. If you call the scripts from your own key bindings, pass it yourself:

```tmux
bind-key a run-shell -b "TMUX_FZF_CLIENT='#{client_tty}' ~/.tmux/plugins/tmux-fzf/scripts/session.sh switch"
```

If `$TMUX_FZF_CLIENT` is unset, the behavior is unchanged (most recently active client).

## Jumping between agents

**M-k** and **M-j** (no prefix) focus the previous and next agent pane across all sessions, wrapping at either end — `main.tmux` binds them in tmux's root table, so they work while you are typing. From a non-agent pane, M-j starts at the first agent and M-k at the last; dead agent panes are skipped. The keys follow the client that pressed them.

To reclaim M-k / M-j for yourself, unbind after the plugin loads:

```tmux
unbind -T root M-k
unbind -T root M-j
```

or call the script from any binding of your own:

```tmux
bind-key C-Space run-shell -b '#{TMUX_FZF_DIR}/scripts/agent-nav.sh next'
```

## Agents that know each other

Every agent pane is one row of the agents contract — id, target, path, kind, state, **parent link**, **orchestrator role** and **agent pid** — in the server's own pane order. The last three ride on plain tmux user options, so they outlive every cache file and need no daemon:

- **Parent link.** `agent-hub.sh spawn <kind> [directory]` writes `@tmfzf-parent` onto the new pane and records the lineage; `agent-hub.sh graph [pane]` prints who spawned whom. The contract publishes the link, so any picker or script can tell who started an agent.
- **Orchestrator role.** `agent-hub.sh orchestrator set|clear [pane]` stores `<pane> <agent pid>` in the session option `@tmfzf-orchestrator` — at most one lead per project. The contract validates it against the agent process that still runs on the named pane, so a replacement agent in the same pane never inherits the role, and clearing by a pane that does not hold it changes nothing. `agent-hub.sh list` marks the holder ♛.
- **Speaking to peers.** `agent-hub.sh list --json` is the machine-readable view of the server (pane, target, path, kind, state, parent, orchestrator, agent pid) for agents and coordination scripts; `send`, `wait`, `focus` and `close` operate on a named peer, and `wait` blocks until the peer stops running or dies. `send` is gated on the peer's state: it refuses to type over a question, a stuck turn or a running one unless `TMUX_FZF_SEND_FORCE=1`, and it re-validates the target right before the write, so a peer that died in between takes the text with it.

The contract is also the agent-side convention: name your peers in task text, delegate with `agent-hub.sh spawn`, and report a role change with `orchestrator set` before continuing the work.

## Cleanup

`scripts/cleanup.sh` is one sweep: it kills every dead pane (the remain-on-exit leftovers of agents that exited) and any session left without a pane, then reports the count. The pane picker offers it as the **cleanup** action; bind it wherever you like:

```tmux
bind-key z run-shell -b '#{TMUX_FZF_DIR}/scripts/cleanup.sh'
```

Plain shell sessions are never touched — only dead panes and sessions tmux left behind.

## Plan quota

The **quota** menu entry shows the usage limits of your Claude and Codex subscriptions, read-only and side by side:

- **Claude** — reads the OAuth token from `~/.claude/.credentials.json` and asks `https://api.anthropic.com/api/oauth/usage`, the same endpoint Claude Code itself uses. It shows the session (5-hour) and weekly limits with their reset times; a Max subscription also shows the per-model limits. An expired token says so and tells you to log in again.
- **Codex** — starts `codex app-server` in the background and reads its rate limits over JSON-RPC (`account/rateLimits/read`): the 5-hour and weekly windows with used percentages and reset times. A missing binary or a signed-out account says so on its own line.

No API keys to configure and no `jq` required — the responses are parsed by the Rust board when it is built (the whole orchestration, including the curl timeout and the app-server spawn with its bounded wait, runs inside `tmfzf-board quota`), with the `awk` path kept as the fallback for unbuilt installs; a missing or logged-out CLI degrades to one explanatory line instead of an error. The entry is part of the default `TMUX_FZF_ORDER`; drop `quota` to hide it.

## Background tasks

The **tasks** entry shows two things: first **what the agents are doing** — one group per agent pane with its task list and progress (`✔2/2`, per-task `✔ done / ▶ doing / ○ todo`), read from the `${XDG_CACHE_HOME:-~/.cache}/tmux-agent-status/panes/<session>_<pane>.tasks` contract (one `state<US>text` line per task, any agent or hook can write it) or, when the agent keeps its own store on disk, replayed from it — today that is omp, whose session transcripts carry the todo tool calls; then the **custom registry** of long-running commands you started from tmux:

```sh
scripts/tasks.sh add 'make watch' ~/project   # launches in a new window, records it
```

The picker shows every registry task with its state — `running` while its pane lives, the ports it listens on (best effort, via `lsof`), or `stopped` after its command exits or you kill the window — and offers **focus** (jump to the pane), **restart** (launch a fresh one and forget the old) and **remove**; picking an agent task focuses the agent it belongs to. The registry is a plain file, `${XDG_CACHE_HOME:-~/.cache}/tmux-fzf-tasks`; nothing else reads or writes it. Drop `tasks` from `TMUX_FZF_ORDER` to hide the menu entry.

## Diff review

`review` opens the changed files of a repo — the current pane's by default, or
any repo you pass — with their +/- counts, and previews the whole file in
context with the changed lines tinted through [delta](https://github.com/dandavison/delta)
when it is on the path. Entering a file picks one of its changed lines and
drafts a comment for it; drafts live in a per-repo cache file and survive
restarts. `alt-c` assembles every open draft into one numbered review prompt
and sends it to the agent pane; `alt-d` drops all drafts. Draft ids are stable
(`C1`, `C2`, …), so an agent that finishes a point can mark it handled with
`review.sh handled <id>` and the next round skips it. The shell side of the
same store: `files`, `lines <file>`, `comment <file>`, `send [repo] [pane]`,
`drafts`, `forget <id>`, `forget-all`.

## Saved prompts

`prompts` keeps named instructions as one file per name under the cache
(`~/.cache/tmux-fzf-prompts/`) and lists them in a picker with the send
history. `enter` types the saved body into the current pane and presses
Enter; `alt-s` picks the target pane instead; `alt-c` copies the body to the
tmux buffer; `alt-e` edits a saved prompt in `$EDITOR`; `alt-d` forgets one.
The history section below the saved prompts re-sends verbatim: every send is
appended to a log (capped at fifty, the bodies only dropped rows used go with
them), so a prompt you sent yesterday is one selection away without re-saving,
and the saved prompts order by the MRU log — most recently sent first. Ad-hoc
text goes into the same history with `prompts.sh quick <pane> <text…>`. The
shell side of the same store: `prompts.sh save <name>` reads a body from
stdin, `list`, `send <name> [pane]` and `forget <name>` script it.

## Reviving closed agents

When an agent pane exits, a `pane-exited` hook installed by `main.tmux` (the same guarded pattern as the MRU hooks) appends one line to `${XDG_CACHE_HOME:-~/.cache}/tmux-fzf-revive`: pane, session, window, directory and agent kind. Shell exits are not recorded; a pane whose tmux-agent-status sidecar exists is recorded as `agent` even when its command no longer looks like one. The log is capped at 50 entries.

The **revive** entry lists the newest 20 and relaunches them the way you would: claude with `--continue` (the conversation resumes), codex with its `resume` picker, anything else as a plain shell in the same directory. The original session is reused when it still exists, and the window is named after the agent. Drop `revive` from `TMUX_FZF_ORDER` to hide it, or stop recording entirely:

```tmux
set-hook -gu pane-exited
```

## Scrollback search

`scripts/search.sh` greps the scrollback of every pane at once — "which pane said that error" without opening each one. It captures each pane's scrollback once, lists the recent output of every pane (the tail of each), and filters as you type: the list shows where a match came from — its `session:window.pane` target and the pane's command — while the query searches the printed text only. Enter switches the client to the pane and searches forward in copy mode, so the match lands on screen highlighted; an empty query just switches. The **search** menu entry is part of the default `TMUX_FZF_ORDER`; drop `search` to hide it, or bind the script from your own key.

## Agent hub (opt-in)

`scripts/agent-hub.sh` is one CLI over the agent plane, for your bindings and for the agents themselves. Nothing is bound by default — call it from your own bindings:

```tmux
bind-key C-a run-shell -b '#{TMUX_FZF_DIR}/scripts/agent-hub.sh list'
```

| subcommand | what it does |
| --- | --- |
| `list` | one line per live agent pane: id, target, path, kind, state |
| `state <pane>` | the pane's state — sidecar first, inference otherwise |
| `why [pane]` | one pane's state decision provenance — the winning layer, the sidecar and transcript ages, the capture and CPU evidence, one `key: value` line per fact (no argument: the current pane) |
| `ack [pane\|all]` | record that you looked at the pane (no argument: the current one) — its needs-you/done attention clears until new evidence arrives; `all` acknowledges every ask/done pane at once |
| `inbox [clear [pane\|all]\|count]` | unread completions: list them, clear one or all, or print the count — the persistent done inbox (see [Unread-completion inbox](#unread-completion-inbox)) |
| `decision list\|show <pane>\|answer <pane> <n>\|clear <pane>` | structured decisions: list open `.decision` questions, show one pane's question/risk/options, answer option n (send its text + Enter, log, ack, remove), or drop the file (see [Structured decisions](#structured-decisions)) |
| `goal [show\|set\|clear] [pane]` | the session's goal text (`set` reads stdin) — the decider's context (see [The decider](#the-decider)) |
| `decide <pane> [--send] [--force]` | read-only goal-aware decider for an open decision; prints the validated option and reason, `--send` answers (high risk needs `--force`) |
| `send <pane> <text>` | type `text` into the pane and press Enter — gated on the agents contract: `ask`, `stuck` and `running` refuse unless `TMUX_FZF_SEND_FORCE=1`, and the target is re-validated right before the write |
| `wait <pane> [secs]` | block until the pane is no longer running (default 900 s) |
| `spawn <kind> [path]` | start an agent in a new window and record the lineage |
| `focus` / `close` | focus the agent picker / close the current agent pane |
| `graph [pane]` | the spawn tree — which agent started which |
| `sidebar open` / `close` | a persistent window named `agents` that redraws the live agent list every 2 s — the Rust board (`rust/tmfzf-board`) when built, the bash loop otherwise |
| `workspace list\|create\|switch\|move\|destroy` | group sessions into workspaces and switch between them (membership is the tmux session option `@tmux_fzf_ws`) |
| `snapshot` / `restore` | save the whole server (sessions, windows, pane counts, layouts) and rebuild it; recorded agents are then offered for relaunch (`claude --continue`, `codex resume`, or the recorded command) |
| `name [pane]` | rename the window after the agent in it — an AI suggestion via `claude -p` when available, otherwise the directory name |

**Optional Rust board.** `rust/tmfzf-board` is a small ratatui binary that renders the same agent data as a live board: animated spinner and blinking attention indicators, a selection cursor, `Enter` switches the client to the agent under the cursor. It reads the bash contract (`scripts/.pane-render agents`), so agent detection and state inference stay in bash and the two halves cannot disagree; the published detail renders on its rows too, dimmed after the state glyph. Build it with `cargo build --release` inside `rust/tmfzf-board`; `agent-hub.sh sidebar open` then uses it, and falls back to the bash watch loop when the binary is not there. `tmfzf-board status` prints a one-shot summary for scripts; `snapshot`, `preview`, `mru` and `quota` are its other subcommands (the snapshot port, the folded preview capture, the picker recency store and the quota orchestration), each with a bash fallback behind `TMUX_FZF_NO_RUST=1`. Tagged releases build per-platform binaries in CI (`.github/workflows/ci.yml`: Linux x86_64/aarch64, macOS x86_64/arm64) and every push runs `cargo test` plus the whole plugin suite. The board also carries the clipboard moves: `y` yanks the selected agent's visible pane content and `c` opens a tmux-buffer history where `Enter` copies a buffer — both into the `tmfzf-yank` tmux buffer and, when a sink is reachable (your `clipcopy`, or `pbcopy`/`wl-copy`/`xclip`/`xsel` with a display in the server environment), into the system clipboard; with no sink reachable the board says so and names the buffer to paste from. The fzf pickers are untouched — the board is an extra always-on view, not a replacement. The binary also takes over two one-shot computations when built: the colored status segment (`scripts/.status` execs `tmfzf-board segment`, byte-identical to the awk renderer including the re-skinable color table) and the quota JSON parsing (`quota.sh` pipes each provider's response to `tmfzf-board parse-claude` / `parse-codex`); both keep their awk path as the fallback for unbuilt installs, and `TMUX_FZF_NO_RUST=1` forces the fallback even when the binary exists. The board is graphical: a bottom strip of **plan-quota gauges** (one threshold-colored bar per limit window, refreshed on a 30 s cadence) beside **sparklines of the running and asking agent counts** over the last 60 refreshes, so load and quota pressure are visible at a glance.

Agents can drive it too — a one-liner for your agent instructions:

```
You can manage your tmux environment with ~/.tmux/plugins/tmux-fzf/scripts/agent-hub.sh:
`list` shows live agents, `send <pane> <text>` types into one (refusing ask/stuck/running
unless `TMUX_FZF_SEND_FORCE=1`), `wait <pane>` blocks until it is done,
`spawn <kind> <path>` starts a new one, `graph` shows who spawned whom.
```

# Environment variables

Every knob is a plain environment variable read when the picker runs. Set them
in tmux's **global** environment so the detached `run-shell` children inherit
them:

```tmux
set-environment -g TMUX_FZF_MRU 0
```

or `export` them in the shell before calling a script directly. tmux *options*
are deliberately not used — reading those is slow (see the [FAQ](#faq)).

## Variables you set

| variable | default | meaning |
| --- | --- | --- |
| `TMUX_FZF_DIR` | `~/.tmux/plugins/tmux-fzf` | Where the plugin lives. `main.tmux` re-exports it into the tmux global environment, so `#{TMUX_FZF_DIR}` also resolves inside your own `bind-key`/`run-shell` lines. Set it *before* the plugin is sourced if you keep it elsewhere. |
| `TMUX_FZF_LAUNCH_KEY` | `F` | The key that opens the picker. Read once when the plugin is sourced — set it **before** the line that loads tmux-fzf, not after. |
| `TMUX_FZF_ORDER` | `copy-mode\|session\|window\|pane\|command\|keybinding\|clipboard\|process\|quota\|tasks\|revive` | Pipe-separated menu entries and their order. Delete an entry to disable that feature entirely (e.g. drop `clipboard` and `process`). `copy-mode` only appears while you are in copy mode. |
| `TMUX_FZF_MENU` | *(unset)* | Your own menu. When non-empty, a `menu` entry is added to the picker; its contents are a `label` / `command` list (see [User Menu](#user-menu) and [Alternative format](#alternative-format-for-tmux_fzf_menu)). |
| `TMUX_FZF_MENU_POPUP` | *(unset)* | `1` shows the custom menu in a centered popup instead of a picker list (see [Menu Popup](#menu-popup)). |
| `TMUX_FZF_MENU_POPUP_WIDTH` | `50%` | Popup width when `TMUX_FZF_MENU_POPUP=1`. |
| `TMUX_FZF_MENU_POPUP_HEIGHT` | `50%` | Popup height when `TMUX_FZF_MENU_POPUP=1`. |
| `TMUX_FZF_MRU` | `1` | Hierarchical most-recently-used ordering and recording. `0` restores plain list order, stops recording, and the previous-panel marker falls back to tmux's `{last}` pane (see [MRU pane ordering](#mru-pane-ordering)). |
| `TMUX_FZF_PREVIEW` | `1` | `1` adds the plugin's `--preview` command to every picker; `0` removes it so a `--preview` of your own in `FZF_DEFAULT_OPTS` applies untouched (see [Preview](#preview)). |
| `TMUX_FZF_PANE_FORMAT` | *(tmux native)* | tmux format string for each pane's detail line. Keep the command first — the tree strips a leading `command · ` prefix for the name slot (see [Format](#format)). |
| `TMUX_FZF_WINDOW_FORMAT` | *(tmux native)* | tmux format string for window lines (see [Format](#format)). |
| `TMUX_FZF_SESSION_FORMAT` | *(tmux native)* | tmux format string for session lines (see [Format](#format)). |
| `TMUX_FZF_PANE_PATH_STYLE` | `fish` | How `#{pane_current_path}` is rendered in pane lines: `fish` (middle-shrunk), `full` (whole path), or `basename` (last component only). Any other value falls back to `fish`. |
| `TMUX_FZF_PANE_REFRESH` | `2` | Seconds between live refreshes of the pane board; `0` freezes it. |
| `TMUX_FZF_PANE_SPINNER` | `0.1` | Seconds between spinner frames (fractional allowed, `0.05` = 20 fps); `0` freezes the spinner. |
| `TMUX_FZF_SPINNER_CHARS` | `⣽ ⣾ ⣻ ⣟ ⣏ ⣧ ⣦ ⣤` | The braille frames the spinner cycles through, space-separated. The same set feeds fzf's own loading indicator (fzf ≥ 0.76), so the tree and the spinner speak one language. |
| `TMUX_FZF_GLYPH_<STATE>` | built-in | Replaces a state's glyph (`running`, `stuck`, `done`, `ready`, `ask`, `wait`, `parked`, `dead`) everywhere the indicators render. `running` defaults to the live spinner frame; set it to pin the glyph. `native` (`TMUX_FZF_GLYPH_NATIVE`, default ``) is the glyph of a running native process pane. |
| `TMUX_FZF_DONE_SECS` | `60` | Seconds a finished turn keeps the done glyph (`✓`) before it turns ready (`󰺃`). The finish instant is the sidecar file's mtime, or tmux's `pane_last_output_time` for inferred finishes. |
| `TMUX_FZF_TRANSCRIPT_TAIL_BYTES` | `3145728` | Bytes of an omp transcript's tail a cold parse reads when its memo is missing or the transcript was rewritten (default 3 MiB): the last signals — stop reason, pending question, todo progress — are derived from this window instead of the whole 50–200 MB file. A cold parse whose window carries no pending question also scans the 16 MiB before it for an `ask` or `todo` marker and re-parses the region a marker sits in, so an unanswered question older than the window is not masked by a newer assistant message (a marker deeper than the 16 MiB scan stays invisible until a newer event arrives). A window that carries no assistant message at all falls back to a full parse, so odd transcripts stay correct. Appends never re-parse: the memo stores the parse's absolute byte offset and state, and an append resumes at the file end. |
| `TMUX_FZF_COLOR_<STATE>` | bold color per state | A state's color: an ANSI/256 code (`33`) or `#RRGGBB`. The `ask` blink variant is derived by swapping bold for dim, so a re-skinned state keeps pulsing. `native` (`TMUX_FZF_COLOR_NATIVE`, default `34` blue) colors the native process glyph and its session counts. |
| `TMUX_FZF_STUCK_SECS` | `600` | Seconds the agent's process tree may burn no CPU while its spinner keeps rotating, before the pane reads `⚠` stuck. `0` demotes on the second render; the two samples live in a cache, not a daemon. |
| `TMUX_FZF_SEND_FORCE` | *(unset)* | `1` lets `agent-hub.sh send` type into a pane whose contract state is `ask`, `stuck` or `running` — without it those states refuse the send. The gate re-runs immediately before the write, so a pane that died in between still refuses. |
| `TMUX_FZF_SNOOZE_SECS` | `1800` | Default snooze duration in seconds for a bare `z` / `.pane-render snooze` (30 minutes). A non-numeric or non-positive value falls back to `1800`. Explicit durations (`45m`, `2h`, …) override it. |
| `TMUX_FZF_DECIDER_CMD` | *(unset)* | Overrides the decider's consult command: the prompt is written to its stdin and the reply is read from its stdout. Unset → `claude -p <prompt>` when `claude` is on `PATH`. |
| `TMUX_FZF_DECIDER_TIMEOUT` | `20` | Seconds the decider consult may run before it is killed (non-positive/non-numeric falls back to 20); a timed-out consult sends nothing. `TMUX_FZF_DECIDER_FORCE=1` lets `--send` answer a `high`-risk decision without `--force`. |
| `TMUX_FZF_NOTIFY` | *(unset)* | `1` turns on transition notifications: the status tick diffs the snapshot it already computes against the notify-state cache and pushes every transition into `needs you` (ask) or `stuck` to the desktop and phone channels (see [Transition notifications](#transition-notifications-opt-in)). Any other value is off. |
| `TMUX_FZF_NTFY_TOPIC` | *(unset)* | ntfy topic for phone push: with `TMUX_FZF_NOTIFY=1`, transitions post to `https://ntfy.sh/<topic>` through `curl` (see [Transition notifications](#transition-notifications-opt-in)). |
| `TMUX_FZF_TELEGRAM_TOKEN` | *(unset)* | Telegram bot token for phone push; together with `TMUX_FZF_TELEGRAM_CHAT` it posts transitions through the bot's `sendMessage` (see [Transition notifications](#transition-notifications-opt-in)). |
| `TMUX_FZF_TELEGRAM_CHAT` | *(unset)* | Telegram chat id for the bot push above; both variables must be set for the channel to fire. |
| `TMUX_FZF_MENU_USAGE` | `1` | `1` puts the plan-quota line in the menu header when a provider reports limits; the header is omitted entirely when nobody is logged in. `0` skips the probe. |
| `TMUX_FZF_QUOTA_TIMEOUT` | `15` | Seconds a quota probe may take; the menu header caps it at `6` so opening the menu never waits on a dead network. |
| `TMUX_FZF_PANE_STATE` | *(unset)* | Comma-separated agent states the pane tree and pickable rows show (`stuck`, `ask`, `running`, `done`, `ready`, `wait`, `parked`, `dead`); unset shows every state. `ctrl-x` in the switch picker cycles the filter live — see [Filtering by agent state](#filtering-by-agent-state) |
| `TMUX_FZF_PANE_SEED_MAX_AGE` | `120` | Seconds the next open trusts its persistent seed cache: an older stamp, or a cache written by another tmux server, seeds the quick minimal list instead — the full board rides the first refresh either way. |
| `TMUX_FZF_WINDOW_FILTER` | *(none)* | A tmux format filter applied to the window list before it is shown (see [Filter](#filter)). |
| `TMUX_FZF_SWITCH_CURRENT` | *(unset)* | Non-empty re-admits the current pane, window **and** session to their pickers (see [Filter](#filter)). |
| `TMUX_FZF_SWITCH_CURRENT_PANE` | *(→ global)* | Per-entity override: `1` re-includes the current pane, `0` excludes it, unset falls back to `TMUX_FZF_SWITCH_CURRENT`. A `0` here overrides a global `1`. |
| `TMUX_FZF_SWITCH_CURRENT_WINDOW` | *(→ global)* | Per-entity override for the window list. Same `1` / `0` / unset semantics. |
| `TMUX_FZF_SWITCH_CURRENT_SESSION` | *(→ global)* | Per-entity override for the session list. Same `1` / `0` / unset semantics. |

## Variables the plugin sets for you

`main.tmux` and `main.sh` hand client context to the pickers and `.envs`
derives the rest — you should not need to set these:

| variable | source | meaning |
| --- | --- | --- |
| `TMUX_FZF_CLIENT` | `#{client_tty}` | The client that pressed the key; pins client-dependent commands so `switch` acts on the right screen (see [Multiple Attached Clients](#multiple-attached-clients)). |
| `TMUX_FZF_CLIENT_WIDTH` / `TMUX_FZF_CLIENT_HEIGHT` | `#{client_width}` / `#{client_height}` | Client geometry. When **either** is below 140 columns or 30 rows the picker switches to the compact (phone) layout (see [Mobile and narrow clients](#mobile-and-narrow-clients)). |
| `TMUX_FZF_CLIENT_ARG` | derived | `-c $TMUX_FZF_CLIENT`, or empty when no client is pinned. |
| `TMUX_FZF_PREVIEW_OPTIONS` / `TMUX_FZF_PREVIEW_SESSION_OPTIONS` | derived | Arrays carrying the preview command; empty when `TMUX_FZF_PREVIEW=0`. |
| `TMUX_FZF_COMPACT` | derived | `1` when the compact layout is active. |
| `TMUX_FZF_POPUP_WIDTH` | fixed `62` | Desktop popup width in percent; the height is left to fzf. |
| `TMUX_FZF_PANE_CACHE` | `mktemp -d` | Per-invocation cache directory for the pane tree. |

## Deprecated and removed

No longer read by any script — listed so old configs don't confuse you:

| variable | status |
| --- | --- |
| `TMUX_FZF_OPTIONS` | The old fzf-options knob. Replaced by your own `FZF_DEFAULT_OPTS` — see [Migrating from `TMUX_FZF_OPTIONS`](#migrating-from-tmux_fzf_options). |
| `TMUX_FZF_BIN` | The old fzf-binary path. fzf is resolved from `PATH`; nothing reads this. |
| `TMUX_FZF_PREVIEW_FOLLOW` | Preview following is now hardcoded via `FZF_DEFAULT_OPTS --preview-window :follow`; nothing reads this. |
| `TMUX_FZF_POPUP_PINNED` | Removed — nothing ever read it. |

# FAQ

**Q: Why use environment variables instead of tmux options to customize this plugin?**

**A:** Because the performance of tmux options is very bad. I pushed a branch named `tmux-options` to demonstrate how bad the performance will be if we use tmux options to customize this plugin, you can checkout this branch and get it a try.

**Q: How to launch tmux-fzf with preselected action?**

**A:** See [#6](https://github.com/sainnhe/tmux-fzf/issues/6).

**Q: What's your status line configuration?**

**A:** See this [post](https://www.sainnhe.dev/post/status-line-config/).

**Q: What's the color scheme used in the screenshot?**

**A:** [Gruvbox Material](https://github.com/sainnhe/gruvbox-material)

# More plugins

- [sainnhe/tmux-translator](https://github.com/sainnhe/tmux-translator): A translation plugin powered by popup window.

# Tests

`test/run.sh` runs the suite — no live tmux server and no real `fzf` needed, both are stubbed (`test/lib.sh` builds the stubs, every case runs in its own sandbox with a scrubbed environment):

```sh
test/run.sh          # everything
test/run.sh mru      # cases matching a substring
```

Covered: `mru.sh` (append atomicity under concurrency, prune dedupe/dead/cap, ordering), `.envs` (geometry + `FZF_DEFAULT_OPTS` construction, compact detection, preview arrays), `pane.sh switch` end-to-end (picker order, recorded pick, exact argv/env shape, agent detection and subprocess rooting, flat-list state glyphs, tree
popup sizing, the last-pane marker and the cursor that opens on it, the
pickable-rows list a query asks for, and the old-fzf fallback), the quota
parsers (Claude `limits[]` and fixed-field shapes, Codex rate-limit RPC,
expired-token and missing-CLI lines), the revive recorder and picker (agent
vs shell exits, sidecar detection, relaunch commands), the task registry
(add, live/stopped state, focus/restart/remove), agent navigation, the UI
enhancements (re-skinned glyphs and colors reaching every rendered list, the
attention blink alternating on ticks, the git branch/dirty badge including
the clean-tree and non-repo cases, and the quota menu header appearing only
when a provider reports limits), and the
no-eval invariant (user-facing options must stay data, never shell input).

# License

[MIT](./LICENSE). Copyright (c) 2019 Sainnhepark; upstream attribution is kept in the license file.
