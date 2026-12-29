#!/usr/bin/env bash
# The omp transcript adapter: the agent's own store publishes the state. An
# unanswered question reads ask, an open turn with a todo task in progress
# reads working, a finished turn reads done and ages to ready on its own —
# and the derived pair is published as a v2 sidecar (state<US>detail) for
# every other consumer. A v1 sidecar (a bare word) still drives its pane,
# the adapter fires only on the omp kind, and the capture heuristic stays
# the fallback wherever the adapter does not fire.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

sep=$'\x1f'
stub_tmux
# pane %4's root (pid 5016) runs omp instead of claude: %4 becomes the agent
# pane the transcript adapter fires on
cat > "$STUB_BIN/ps" <<'PSTUB'
#!/usr/bin/env bash
# -o time= serves cumulative CPU times from one env knob so the stuck-state
# checks can hold a process tree still or move it between renders
if [ "${1:-}" = "-o" ] && [ "${2:-}" = "time=" ]; then
    shift 2
    [ "${1:-}" = "-p" ] && shift
    for p in "$@"; do printf '%s\n' "${STUB_PS_CPU:-0:00.00}"; done
    exit 0
fi
printf '  5015  4800 S node /usr/local/bin/claude --resume\n'
printf '  5016  4802 S omp --resume\n'
printf '  5014  4801 S claude --resume\n'
printf '  5021  5014 S bash -c rg -n pattern src\n'
printf '  5022  5014 R node server.js\n'
printf '  5023  5014 Z (gzip)\n'
printf '  5024  5014 S tail -f /var/log/system.log\n'
printf '  5025  5014 S sleep 30\n'
printf '  5031  5012 S vim -O notes.md\n'
printf '  5041  5021 S rg -n pattern src\n'
printf '  5042  5022 R esbuild --watch\n'
printf '    1     0 S /sbin/launchd\n'
PSTUB
chmod +x "$STUB_BIN/ps"
export STUB_TMUX_LOG="$SANDBOX/tmux.log"
# pin the running glyph so the assertions do not ride the spin counter
export TMUX_FZF_GLYPH_RUNNING='⣽'
export TMUX_FZF_PANE_CACHE="$SANDBOX/pc"
rm -rf "$TMUX_FZF_PANE_CACHE"; mkdir -p "$TMUX_FZF_PANE_CACHE"

TAS="$HOME/.cache/tmux-agent-status"
# pane %4's directory is ~/ops (the stub's field 9), so its session dir is
# the path with the slashes turned into dashes
OMPDIR="$HOME/.omp/agent/sessions/~-ops"
T="$OMPDIR/t.jsonl"

# the glyphs as the tree renders them (state colors, blink parity 0)
ASK=$'\033[1;31m🔔\033[0m'
RUN=$'\033[1;33m⣽\033[0m'
DONE=$'\033[1;32m✓\033[0m'
READY=$'\033[32m󰐊\033[0m'

render() { "$REPO_ROOT/scripts/.pane-render" refresh 2>/dev/null; }
# the window header and the window line of a multi-pane window carry the
# same target field as the pane's own line, so a pane line is matched by
# its target plus an extra needle (the agent name it renders under)
line_of() { printf '%s\n' "$1" | grep -F "$2" | grep -F "${3:-}" | head -1; }
sidecar4() { cat "$TAS/panes/ops_%4.status" 2>/dev/null; }
portable_ago() { # portable_ago <seconds> — date `n` seconds ago
    if date -v-1S +%Y >/dev/null 2>&1; then
        date -v-"$1"S +%Y%m%d%H%M.%S
    else
        date -d "$1 seconds ago" +%Y%m%d%H%M.%S
    fi
}
backdate() { touch -t "$(portable_ago "$2")" "$1"; }

# --- an unanswered question reads ask, and the pair is published -----------
mkdir -p "$OMPDIR"
cat > "$T" <<'JSONL'
{"type":"session","version":3,"id":"t1","timestamp":"2026-12-28T10:00:00.000Z","cwd":"/home/u/ops","title":"t"}
{"type":"message","id":"m1","timestamp":"2026-12-28T10:00:01.000Z","message":{"role":"user","content":[{"type":"text","text":"push it"}]}}
{"type":"message","id":"m2","timestamp":"2026-12-28T10:00:02.000Z","message":{"role":"assistant","stopReason":"toolUse","content":[{"type":"text","text":"Looking."},{"type":"toolCall","id":"call_q1","name":"ask","arguments":{"i":"Should I push?"},"intent":"Should I push?"}]}}
JSONL
out=$(render)
line=$(line_of "$out" 'ops:0.0')
assert_contains "an unanswered question reads ask without scraping" "omp $ASK" "$line"
assert_contains "the question renders on the board row dimmed" \
    "$(printf '\033[2mShould I push?\033[0m')" "$line"
assert_eq "the adapter publishes the v2 sidecar with the question" \
    "ask${sep}Should I push?" "$(sidecar4)"
# the agents contract carries the same published signal, under the omp kind
agents="$("$REPO_ROOT/scripts/.pane-render" agents 2>/dev/null)"
l4="$(printf '%s\n' "$agents" | grep -F "%4" | head -1)"
assert_eq "the agents contract names the omp kind" \
    "omp" "$(printf '%s\n' "$l4" | cut -d"$sep" -f4)"
assert_eq "the agents contract reports the adapter's state" \
    "ask" "$(printf '%s\n' "$l4" | cut -d"$sep" -f5)"
assert_eq "the agents contract carries the published detail" \
    "Should I push?" "$(printf '%s\n' "$l4" | cut -d"$sep" -f9)"
# the flat list and the status segment carry the detail the same way
flat="$("$REPO_ROOT/scripts/.pane-render" flat 2>/dev/null)"
assert_contains "the flat list carries the published detail" \
    "Should I push?" "$(printf '%s\n' "$flat" | grep -F 'ops:0.0')"
seg="$("$REPO_ROOT/scripts/.pane-render" status 2>/dev/null)"
assert_contains "the status segment leads with the published detail" \
    "Should I push?" "$seg"

# --- the question answered: an open turn with a todo in progress -----------
cat >> "$T" <<'JSONL'
{"type":"message","id":"m3","timestamp":"2026-12-28T10:00:03.000Z","message":{"role":"toolResult","toolCallId":"call_q1","toolName":"ask","content":[{"type":"text","text":"yes"}]}}
{"type":"message","id":"m4","timestamp":"2026-12-28T10:00:04.000Z","message":{"role":"assistant","stopReason":"toolUse","content":[{"type":"toolCall","id":"call_t1","name":"todo","arguments":{"op":"init","list":[]},"intent":"Planning"},{"type":"toolCall","id":"call_r1","name":"bash","arguments":{"command":"cargo test"},"intent":"Running tests"}]}}
{"type":"message","id":"m5","timestamp":"2026-12-28T10:00:05.000Z","message":{"role":"toolResult","toolCallId":"call_t1","toolName":"todo","details":{"op":"init","phases":[{"name":"Verify","tasks":[{"content":"Wire the adapter","status":"in_progress"},{"content":"Write tests","status":"pending"}]}]},"content":[{"type":"text","text":"ok"}]}}
JSONL
out=$(render)
line=$(line_of "$out" 'ops:0.0')
assert_contains "an open turn with a todo in progress reads working" "omp $RUN" "$line"
assert_eq "the doing task names the work and the plan progress rides with it" \
    "working${sep}▱▱▱▱ 0/2 Wire the adapter" "$(sidecar4)"
assert_contains "the progress bar rides the working row" \
    "▱▱▱▱ 0/2 Wire the adapter" "$line"

# --- the turn ends: done, with the last reply as the detail ----------------
cat >> "$T" <<'JSONL'
{"type":"message","id":"m6","timestamp":"2026-12-28T10:00:06.000Z","message":{"role":"assistant","stopReason":"stop","content":[{"type":"text","text":"All tests pass. Ready to push."}]}}
JSONL
out=$(render)
line=$(line_of "$out" 'ops:0.0')
assert_contains "a finished turn reads done" "omp $DONE" "$line"
assert_eq "the last reply names the outcome in the detail" \
    "done${sep}All tests pass. Ready to push." "$(sidecar4)"
assert_contains "the last reply renders on the board row" \
    "All tests pass. Ready to push." "$line"
# the published sidecar is rewritten only when the signal changes: the
# mtime stays put across renders, so a consumer's done-aging clock is not
# pinned by the adapter's own re-publish
m1=$(stat -c %Y "$TAS/panes/ops_%4.status")
# backdate the transcript: the finish ages out of the done window to ready,
# and the unchanged signal must not rewrite the sidecar
backdate "$T" 61
out=$(render)
line=$(line_of "$out" 'ops:0.0')
assert_contains "an aged transcript finish reads ready" "omp $READY" "$line"
m2=$(stat -c %Y "$TAS/panes/ops_%4.status")
assert_eq "the published sidecar is rewritten only when the signal changes" \
    "$m1" "$m2"

# --- a new user message reopens the turn ------------------------------------
cat >> "$T" <<'JSONL'
{"type":"message","id":"m7","timestamp":"2026-12-28T10:00:07.000Z","message":{"role":"user","content":[{"type":"text","text":"now push"}]}}
JSONL
out=$(render)
line=$(line_of "$out" 'ops:0.0')
assert_contains "a new user message reopens the turn" "omp $RUN" "$line"
assert_eq "the reopened turn keeps the doing task and the plan progress" \
    "working${sep}▱▱▱▱ 0/2 Wire the adapter" "$(sidecar4)"

# --- the two halves agree on the adapter's state ----------------------------
bin="$REPO_ROOT/rust/tmfzf-board/target/release/tmfzf-board"
if [ -x "$bin" ]; then
    # run the awk side first: it populates the git cache and the adapter's
    # memo; two live calls can straddle a state flip, so retry the pair
    for attempt in 1 2 3 4 5; do
        a="$(TMUX_FZF_NO_RUST=1 "$REPO_ROOT/scripts/.pane-render" snapdump 2>/dev/null || true)"
        b="$("$REPO_ROOT/scripts/.pane-render" snapdump 2>/dev/null || true)"
        [ "$a" = "$b" ] && break
    done
    assert_eq "snapshot parity rust vs awk on the adapter" "$a" "$b"
fi

# --- a v1 sidecar still drives its pane, and agent-hub reads v2 -------------
# the renderer keys the sidecar by the pane row's session (ops); agent-hub
# asks the stub for the session name, which answers dev — both files carry
# the same word
mkdir -p "$TAS/panes"
printf 'working\n' > "$TAS/panes/ops_%5.status"
out=$(render)
line=$(line_of "$out" 'ops:0.1' 'claude')
assert_contains "a v1 sidecar word still drives the pane" "claude $RUN" "$line"
printf "ask${sep}Which branch?\n" > "$TAS/panes/ops_%5.status"
out=$(render)
line=$(line_of "$out" 'ops:0.1' 'claude')
assert_contains "a v2 sidecar with a detail still drives the pane" "claude $ASK" "$line"
printf "ask${sep}Which branch?\n" > "$TAS/panes/dev_%5.status"
st="$("$REPO_ROOT/scripts/agent-hub.sh" state %5 2>/dev/null)"
assert_eq "agent-hub reads the state out of a v2 sidecar" "ask" "$st"
rm -f "$TAS/panes/ops_%5.status" "$TAS/panes/dev_%5.status"

# --- the adapter fires only on the omp kind ---------------------------------
# a transcript in a claude pane's directory does not fire it: the kind gate
# holds and the capture heuristic keeps owning that pane
W3DIR="$HOME/.omp/agent/sessions/~-w3"
mkdir -p "$W3DIR"
cat > "$W3DIR/t.jsonl" <<'JSONL'
{"type":"message","id":"x1","timestamp":"2026-12-28T10:00:00.000Z","message":{"role":"assistant","stopReason":"stop","content":[{"type":"text","text":"done here"}]}}
JSONL
out=$(render)
line=$(line_of "$out" 'dev:2.3')
assert_contains "the adapter fires only on the omp kind" "claude $RUN" "$line"
rm -rf "$W3DIR"

# --- with no transcript, the capture heuristic still runs -------------------
rm -rf "$OMPDIR" "$TAS/panes/ops_%4.status" "$XDG_CACHE_HOME/tmux-fzf/omp/%4"
out=$(render)
line=$(line_of "$out" 'ops:0.0')
assert_contains "with no transcript the capture heuristic still runs" "omp $DONE" "$line"
out=$(render)
line=$(line_of "$out" 'dev:2.3')
assert_contains "a claude pane with no transcript keeps the spinner heuristic" "claude $RUN" "$line"

# --- the session dir is overridable -----------------------------------------
mkdir -p "$OMPDIR"
cat > "$T" <<'JSONL'
{"type":"message","id":"m1","timestamp":"2026-12-28T10:00:01.000Z","message":{"role":"assistant","stopReason":"toolUse","content":[{"type":"toolCall","id":"call_q1","name":"ask","arguments":{"i":"Should I push?"},"intent":"Should I push?"}]}}
JSONL
export OMP_SESSION_DIR="$SANDBOX/elsewhere"
out=$(render)
line=$(line_of "$out" 'ops:0.0')
assert_contains "OMP_SESSION_DIR moves the adapter's search" "omp $DONE" "$line"
unset OMP_SESSION_DIR

finish "omp-adapter.t.sh"