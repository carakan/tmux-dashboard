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
# PERF-4 batch form: one ps answers every deferred stuck check — the snapshot
# asks "ps -o pid= -o time= -p <pids...>" and parses "pid time" pairs
if [ "${1:-}" = "-o" ] && [ "${2:-}" = "pid=" ] && [ "${3:-}" = "-o" ] && [ "${4:-}" = "time=" ]; then
    shift 4
    [ "${1:-}" = "-p" ] && shift
    for p in "$@"; do printf '%s %s\n' "$p" "${STUB_PS_CPU:-0:00.00}"; done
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
ASK=$'\033[1;31m󱠢\033[0m'
RUN=$'\033[1;33m⣽\033[0m'
DONE=$'\033[1;32m✓\033[0m'
READY=$'\033[32m󰺃\033[0m'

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

# --- the reopened turn closes: user first, toolUse, then an assistant stop --
# the user message above opened the turn; the assistant messages below answer
# it, and the stop that ends them closes it — the state derives from the last
# assistant message, not from the user message that preceded it
cat >> "$T" <<'JSONL'
{"type":"message","id":"m8","timestamp":"2026-12-28T10:00:08.000Z","message":{"role":"assistant","stopReason":"toolUse","content":[{"type":"toolCall","id":"call_p1","name":"bash","arguments":{},"intent":"pushing"}]}}
{"type":"message","id":"m9","timestamp":"2026-12-28T10:00:09.000Z","message":{"role":"toolResult","toolCallId":"call_p1","toolName":"bash","content":[{"type":"text","text":"ok"}]}}
{"type":"message","id":"m10","timestamp":"2026-12-28T10:00:10.000Z","message":{"role":"assistant","stopReason":"stop","content":[{"type":"text","text":"All done."}]}}
JSONL
out=$(render)
line=$(line_of "$out" 'ops:0.0')
assert_contains "an assistant stop closes the reopened turn" "omp $DONE" "$line"
assert_eq "the last assistant reply is the done detail" \
    "done${sep}All done." "$(sidecar4)"
assert_contains "the done detail renders on the board row" "All done." "$line"

# --- a user message after the stop reopens it; the next stop closes it ------
cat >> "$T" <<'JSONL'
{"type":"message","id":"m11","timestamp":"2026-12-28T10:00:11.000Z","message":{"role":"user","content":[{"type":"text","text":"again"}]}}
JSONL
out=$(render)
line=$(line_of "$out" 'ops:0.0')
assert_contains "a user message after a stop reopens the turn" "omp $RUN" "$line"
cat >> "$T" <<'JSONL'
{"type":"message","id":"m12","timestamp":"2026-12-28T10:00:12.000Z","message":{"role":"assistant","stopReason":"stop","content":[{"type":"text","text":"Done again."}]}}
JSONL
out=$(render)
line=$(line_of "$out" 'ops:0.0')
assert_contains "the next stop closes the reopened turn" "omp $DONE" "$line"
assert_eq "the close of the second turn republishes its detail" \
    "done${sep}Done again." "$(sidecar4)"

# --- the two halves agree on the adapter's state ----------------------------
bin="$REPO_ROOT/rust/tmfzf-board/target/release/tmfzf-board"
if [ -x "$bin" ]; then
    # %4's last_out defaults to "now" on every stub call: pin it, or the two
    # calls straddle a second and snapdump field 13 differs
    export STUB_LAST_OUT_4=$(( $(date +%s) - 30 ))
    # run the awk side first: it populates the git cache and the adapter's
    # memo; two live calls can straddle a state flip, so retry the pair
    for attempt in 1 2 3 4 5; do
        a="$(TMUX_FZF_NO_RUST=1 "$REPO_ROOT/scripts/.pane-render" snapdump 2>/dev/null || true)"
        b="$("$REPO_ROOT/scripts/.pane-render" snapdump 2>/dev/null || true)"
        [ "$a" = "$b" ] && break
    done
    unset STUB_LAST_OUT_4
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
# PERF-2: a capture with a busy token and no trusted sample reads running
# provisionally; seed %4's frozen-spinner sample so the capture heuristic
# judges it as the finished remnant it is (stub capture: "⣾ thinking")
cap_seed %4 '⣾' 5 "⣾ thinking"$'\n'"esc to interrupt"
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

# --- the session dir lookup: nested and absolute pane paths -----------------
# the pane path knob (STUB_PANE_PATH_4, lib.sh) moves pane %4 off ~/ops: the
# session dir is the first candidate that holds a transcript — the home form
# for a path under $HOME, the double-dashed absolute form otherwise
rm -f "$XDG_CACHE_HOME/tmux-fzf/omp/%4"
export STUB_PANE_PATH_4="$HOME/deep/nested/dir"
mkdir -p "$HOME/.omp/agent/sessions/-deep-nested-dir"
cat > "$HOME/.omp/agent/sessions/-deep-nested-dir/t.jsonl" <<'JSONL'
{"type":"message","id":"n1","timestamp":"2026-12-28T10:00:01.000Z","message":{"role":"assistant","stopReason":"stop","content":[{"type":"text","text":"nested done"}]}}
JSONL
out=$(render)
line=$(line_of "$out" 'ops:0.0')
assert_contains "a nested home path finds its session dir" "omp $DONE" "$line"
assert_eq "the nested session dir publishes its transcript" \
    "done${sep}nested done" "$(sidecar4)"
# the two halves resolve the same session dir: %4's last_out defaults to
# "now" on every stub call, so pin it or the two live calls straddle a
# second and the snapdump field differs
bin="$REPO_ROOT/rust/tmfzf-board/target/release/tmfzf-board"
if [ -x "$bin" ]; then
    export STUB_LAST_OUT_4=$(( $(date +%s) - 30 ))
    a="$(TMUX_FZF_NO_RUST=1 "$REPO_ROOT/scripts/.pane-render" snapdump 2>/dev/null || true)"
    b="$("$REPO_ROOT/scripts/.pane-render" snapdump 2>/dev/null || true)"
    unset STUB_LAST_OUT_4
    assert_eq "the nested path lookup agrees across the halves" "$a" "$b"
fi
unset STUB_PANE_PATH_4

# an absolute path outside $HOME takes the double-dashed form
rm -f "$XDG_CACHE_HOME/tmux-fzf/omp/%4"
export STUB_PANE_PATH_4='/Volumes/X/y/ComfyUI'
mkdir -p "$HOME/.omp/agent/sessions/--Volumes-X-y-ComfyUI--"
cat > "$HOME/.omp/agent/sessions/--Volumes-X-y-ComfyUI--/t.jsonl" <<'JSONL'
{"type":"message","id":"v1","timestamp":"2026-12-28T10:00:01.000Z","message":{"role":"assistant","stopReason":"stop","content":[{"type":"text","text":"abs done"}]}}
JSONL
out=$(render)
line=$(line_of "$out" 'ops:0.0')
assert_contains "an absolute path finds its session dir" "omp $DONE" "$line"
assert_eq "the absolute session dir publishes its transcript" \
    "done${sep}abs done" "$(sidecar4)"
unset STUB_PANE_PATH_4

# a symlinked absolute path resolves first: /tmp is /private/tmp on macOS,
# and the session dir is named after the resolved path
rt="$(cd -P /tmp 2>/dev/null && pwd)" || rt=""
case "$rt" in
    /private/tmp) symdir='--private-tmp--' ;;
    /tmp) symdir='--tmp--' ;;
    *) symdir='' ;;
esac
if [ -n "$symdir" ]; then
    rm -f "$XDG_CACHE_HOME/tmux-fzf/omp/%4"
    export STUB_PANE_PATH_4='/tmp'
    mkdir -p "$HOME/.omp/agent/sessions/$symdir"
    cat > "$HOME/.omp/agent/sessions/$symdir/t.jsonl" <<'JSONL'
{"type":"message","id":"s1","timestamp":"2026-12-28T10:00:01.000Z","message":{"role":"assistant","stopReason":"stop","content":[{"type":"text","text":"symlink done"}]}}
JSONL
    out=$(render)
    line=$(line_of "$out" 'ops:0.0')
    assert_contains "a symlinked absolute path finds its session dir" "omp $DONE" "$line"
    assert_eq "the resolved session dir publishes its transcript" \
        "done${sep}symlink done" "$(sidecar4)"
    unset STUB_PANE_PATH_4
fi

# --- PERF-3: the cold parse reads a bounded tail -----------------------------
# A large synthetic transcript: filler lines push the signal around, and a
# small TMUX_FZF_TRANSCRIPT_TAIL_BYTES still derives the same state and
# detail — on both halves. With the signal at the end, the tail window
# carries it; with the signal older than the window, the full-parse fallback
# keeps the derivation correct.
filler_lines() { # filler_lines <count> — signal-free session events
    local i
    for (( i = 0; i < "$1"; i++ )); do
        printf '{"type":"session","version":3,"id":"t1","seq":%s,"pad":"%s"}\n' \
            "$i" "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789"
    done
}
signal_line() { # signal_line <id> <text> — one finished assistant turn
    printf '{"type":"message","id":"%s","timestamp":"2026-12-28T10:00:01.000Z","message":{"role":"assistant","stopReason":"stop","content":[{"type":"text","text":"%s"}]}}\n' \
        "$1" "$2"
}
rm -f "$XDG_CACHE_HOME/tmux-fzf/omp/%4" "$TAS/panes/ops_%4.status"
mkdir -p "$OMPDIR"
export TMUX_FZF_TRANSCRIPT_TAIL_BYTES=2048
# the signal at the end, the filler before it: the tail window carries it
{ filler_lines 400; signal_line z1 "tail derived"; } > "$T"
out="$(TMUX_FZF_NO_RUST=1 "$REPO_ROOT/scripts/.pane-render" refresh 2>/dev/null || true)"
line=$(line_of "$out" 'ops:0.0')
assert_contains "a bounded tail still reads the signal at the end (bash half)" "omp $DONE" "$line"
assert_eq "the tail parse publishes the pair (bash half)" \
    "done${sep}tail derived" "$(sidecar4)"
rm -f "$XDG_CACHE_HOME/tmux-fzf/omp/%4" "$TAS/panes/ops_%4.status"
out="$("$REPO_ROOT/scripts/.pane-render" refresh 2>/dev/null || true)"
line=$(line_of "$out" 'ops:0.0')
assert_contains "a bounded tail still reads the signal at the end (rust half)" "omp $DONE" "$line"
assert_eq "the tail parse publishes the pair (rust half)" \
    "done${sep}tail derived" "$(sidecar4)"
# the signal older than the window: only the full-parse fallback finds it
{ signal_line z2 "fallback derived"; filler_lines 400; } > "$T"
rm -f "$XDG_CACHE_HOME/tmux-fzf/omp/%4" "$TAS/panes/ops_%4.status"
out="$("$REPO_ROOT/scripts/.pane-render" refresh 2>/dev/null || true)"
line=$(line_of "$out" 'ops:0.0')
assert_contains "the signal older than the window falls back to a full parse (rust half)" "omp $DONE" "$line"
assert_eq "the fallback publishes the older pair (rust half)" \
    "done${sep}fallback derived" "$(sidecar4)"
rm -f "$XDG_CACHE_HOME/tmux-fzf/omp/%4" "$TAS/panes/ops_%4.status"
out="$(TMUX_FZF_NO_RUST=1 "$REPO_ROOT/scripts/.pane-render" refresh 2>/dev/null || true)"
line=$(line_of "$out" 'ops:0.0')
assert_contains "the signal older than the window falls back to a full parse (bash half)" "omp $DONE" "$line"
assert_eq "the fallback publishes the older pair (bash half)" \
    "done${sep}fallback derived" "$(sidecar4)"
unset TMUX_FZF_TRANSCRIPT_TAIL_BYTES

# --- L2: a pending ask older than the window survives -----------------------
# A memo miss must not lose an unanswered question that sits before the tail
# window: the bounded marker scan finds the ask toolCall before the window,
# re-parses the region it sits in, and the ask publishes — on both halves. An
# answered question does not resurrect, and a marker deeper than the scan cap
# stays invisible (the cap bounds the scan).
ask_line() { # ask_line <id> <intent> — one pending ask toolCall
    printf '{"type":"message","id":"%s","timestamp":"2026-12-28T10:00:00.000Z","message":{"role":"assistant","stopReason":"toolUse","content":[{"type":"toolCall","id":"call_q_%s","name":"ask","arguments":{"i":"%s"},"intent":"%s"}]}}\n' \
        "$1" "$1" "$2" "$2"
}
ask_result_line() { # ask_result_line <id> <call-id> — the tool result answering that call
    printf '{"type":"message","id":"r_%s","timestamp":"2026-12-28T10:00:00.000Z","message":{"role":"toolResult","toolCallId":"%s","toolName":"ask","content":[{"type":"text","text":"yes"}]}}\n' \
        "$1" "$2"
}
tooluse_line() { # tooluse_line <id> <intent> — one open assistant tool call
    printf '{"type":"message","id":"%s","timestamp":"2026-12-28T10:00:00.000Z","message":{"role":"assistant","stopReason":"toolUse","content":[{"type":"toolCall","id":"call_b_%s","name":"bash","arguments":{},"intent":"%s"}]}}\n' \
        "$1" "$1" "$2"
}
todo_line() { # todo_line <id> <task> — one in_progress todo result
    printf '{"type":"message","id":"%s","timestamp":"2026-12-28T10:00:00.000Z","message":{"role":"toolResult","toolCallId":"call_t_%s","toolName":"todo","details":{"op":"init","phases":[{"name":"Verify","tasks":[{"content":"%s","status":"in_progress"},{"content":"Write tests","status":"pending"}]}]},"content":[{"type":"text","text":"ok"}]}}\n' \
        "$1" "$1" "$2"
}
filler_bytes() { # filler_bytes <bytes> — signal-free filler to a byte size
    awk -v target="$1" 'BEGIN {
        n = 0; bytes = 0
        while (bytes < target) {
            line = sprintf("{\"type\":\"session\",\"version\":3,\"id\":\"t1\",\"seq\":%d,\"pad\":\"%s\"}\n", \
                n++, "0123456789abcdef0123456789abcdef0123456789abcdef0123456789")
            printf "%s", line
            bytes += length(line)
        }
    }'
}
export TMUX_FZF_TRANSCRIPT_TAIL_BYTES=2048
OMPmemo="$XDG_CACHE_HOME/tmux-fzf/omp/%4"
# (a) the pending ask older than the window: the window carries a newer
# assistant message, the old tail parse read done and lost the question —
# the marker scan restores the ask on both halves
rm -f "$OMPmemo" "$TAS/panes/ops_%4.status"
{ ask_line q1 "Should I push?"; filler_lines 400; signal_line z1 "All tests pass."; } > "$T"
out="$(TMUX_FZF_NO_RUST=1 "$REPO_ROOT/scripts/.pane-render" refresh 2>/dev/null || true)"
line=$(line_of "$out" 'ops:0.0')
assert_contains "the pending ask older than the window reads ask (bash half)" "omp $ASK" "$line"
assert_eq "the marker scan restores the older ask (bash half)" \
    "ask${sep}Should I push?" "$(sidecar4)"
rm -f "$OMPmemo" "$TAS/panes/ops_%4.status"
out="$("$REPO_ROOT/scripts/.pane-render" refresh 2>/dev/null || true)"
line=$(line_of "$out" 'ops:0.0')
assert_contains "the pending ask older than the window reads ask (rust half)" "omp $ASK" "$line"
assert_eq "the marker scan restores the older ask (rust half)" \
    "ask${sep}Should I push?" "$(sidecar4)"
# (c) an answered ask older than the window does not resurrect: the window's
# done verdict stands on both halves
rm -f "$OMPmemo" "$TAS/panes/ops_%4.status"
{ ask_line q2 "Which branch?"; ask_result_line q2 call_q_q2; filler_lines 400; signal_line z2 "All tests pass."; } > "$T"
out="$(TMUX_FZF_NO_RUST=1 "$REPO_ROOT/scripts/.pane-render" refresh 2>/dev/null || true)"
line=$(line_of "$out" 'ops:0.0')
assert_contains "an answered older ask does not resurrect (bash half)" "omp $DONE" "$line"
assert_eq "the answered ask keeps the window verdict (bash half)" \
    "done${sep}All tests pass." "$(sidecar4)"
rm -f "$OMPmemo" "$TAS/panes/ops_%4.status"
out="$("$REPO_ROOT/scripts/.pane-render" refresh 2>/dev/null || true)"
line=$(line_of "$out" 'ops:0.0')
assert_contains "an answered older ask does not resurrect (rust half)" "omp $DONE" "$line"
assert_eq "the answered ask keeps the window verdict (rust half)" \
    "done${sep}All tests pass." "$(sidecar4)"
# (b) the todo progress older than the window: the window carries a newer
# open tool call, the old tail parse lost the progress bar — the marker scan
# restores working with the older task's bar on both halves
rm -f "$OMPmemo" "$TAS/panes/ops_%4.status"
{ todo_line t1 "Wire the adapter"; filler_lines 400; tooluse_line w1 "pushing"; } > "$T"
out="$(TMUX_FZF_NO_RUST=1 "$REPO_ROOT/scripts/.pane-render" refresh 2>/dev/null || true)"
line=$(line_of "$out" 'ops:0.0')
assert_contains "the older todo progress reads working (bash half)" "omp $RUN" "$line"
assert_eq "the marker scan restores the todo progress (bash half)" \
    "working${sep}▱▱▱▱ 0/2 Wire the adapter" "$(sidecar4)"
rm -f "$OMPmemo" "$TAS/panes/ops_%4.status"
out="$("$REPO_ROOT/scripts/.pane-render" refresh 2>/dev/null || true)"
line=$(line_of "$out" 'ops:0.0')
assert_contains "the older todo progress reads working (rust half)" "omp $RUN" "$line"
assert_eq "the marker scan restores the todo progress (rust half)" \
    "working${sep}▱▱▱▱ 0/2 Wire the adapter" "$(sidecar4)"
# (e) the scan is bounded: a marker deeper than the 16 MiB cap stays
# invisible — the window verdict stands, even though the full parse would
# have found the ask. The fixture must exceed cap + window for that.
rm -f "$OMPmemo" "$TAS/panes/ops_%4.status"
{ ask_line q3 "Deep question"; filler_bytes 17000000; signal_line z3 "window signal"; } > "$T"
out="$(TMUX_FZF_NO_RUST=1 "$REPO_ROOT/scripts/.pane-render" refresh 2>/dev/null || true)"
line=$(line_of "$out" 'ops:0.0')
assert_contains "a marker deeper than the cap stays invisible (bash half)" "omp $DONE" "$line"
assert_eq "the bounded scan keeps the window verdict (bash half)" \
    "done${sep}window signal" "$(sidecar4)"
rm -f "$OMPmemo" "$TAS/panes/ops_%4.status"
out="$("$REPO_ROOT/scripts/.pane-render" refresh 2>/dev/null || true)"
line=$(line_of "$out" 'ops:0.0')
assert_contains "a marker deeper than the cap stays invisible (rust half)" "omp $DONE" "$line"
assert_eq "the bounded scan keeps the window verdict (rust half)" \
    "done${sep}window signal" "$(sidecar4)"
# (d) the bash memo resumes an append at the stored offset (v4 parity): the
# pending ask seeded from the memo survives an append that answers nothing,
# and the real answer then resolves it — a window re-parse would have lost
# the ask at the first append and read done
rm -f "$OMPmemo" "$TAS/panes/ops_%4.status"
{ ask_line q4 "Pending?"; filler_lines 400; signal_line z4 "unrelated."; } > "$T"
out="$(TMUX_FZF_NO_RUST=1 "$REPO_ROOT/scripts/.pane-render" refresh 2>/dev/null || true)"
assert_eq "the cold parse publishes the older pending ask (bash half)" \
    "ask${sep}Pending?" "$(sidecar4)"
mkey="$(head -1 "$OMPmemo")"
assert_eq "the bash memo carries the v4 key shape" "v4" "${mkey%% *}"
assert_eq "the v4 memo offset is the absolute file size" "$(wc -c < "$T")" "${mkey##* }"
# the halves share one memo format: the rust half serves the bash-written
# v4 memo without reparsing
out="$("$REPO_ROOT/scripts/.pane-render" refresh 2>/dev/null || true)"
line=$(line_of "$out" 'ops:0.0')
assert_contains "the rust half reads the bash-written v4 memo" "omp $ASK" "$line"
assert_eq "the rust half serves the bash memo's pair" \
    "ask${sep}Pending?" "$(sidecar4)"
# an append that answers a different call: the seeded pending ask survives —
# a window re-parse would lose it and read done
sleep 1; ask_result_line o1 call_other >> "$T"
out="$(TMUX_FZF_NO_RUST=1 "$REPO_ROOT/scripts/.pane-render" refresh 2>/dev/null || true)"
assert_eq "the memoed ask survives an unrelated append" \
    "ask${sep}Pending?" "$(sidecar4)"
# the real answer: the append is fed and the ask resolves to done
sleep 1; ask_result_line q4 call_q_q4 >> "$T"
out="$(TMUX_FZF_NO_RUST=1 "$REPO_ROOT/scripts/.pane-render" refresh 2>/dev/null || true)"
line=$(line_of "$out" 'ops:0.0')
assert_contains "the answered memoed ask resolves to done" "omp $DONE" "$line"
assert_eq "the append answers the seeded ask" \
    "done${sep}unrelated." "$(sidecar4)"
mkey="$(head -1 "$OMPmemo")"
assert_eq "the resumed memo keeps the absolute offset" "$(wc -c < "$T")" "${mkey##* }"
unset TMUX_FZF_TRANSCRIPT_TAIL_BYTES

finish "omp-adapter.t.sh"