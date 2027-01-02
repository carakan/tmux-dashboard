#!/usr/bin/env bash
# Ack on view (P0-7): looking at an agent clears its needs-you / done
# attention until new evidence arrives. The ack cache is one file per pane
# under ${XDG_CACHE_HOME:-~/.cache}/tmux-fzf/ack/<pane id> holding the epoch
# of the look — written by the after-select-pane / after-select-window hooks
# (scripts/.ack-record) and by agent-hub.sh ack. The snapshot state pass
# (both halves) downgrades an ask or done whose evidence — the sidecar's or
# the transcript's mtime, else the pane's last output — predates the ack to
# ready with the published detail dropped; evidence newer than the ack keeps
# the state and an unavailable timestamp fails open. The CLI, the state
# reader, the notification check point and the snooze precedence all get a
# case.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

stub_tmux
export HOME="$SANDBOX"   # sidecars live under $HOME/.cache/tmux-agent-status
TAS="$HOME/.cache/tmux-agent-status"
PR="$REPO_ROOT/scripts/.pane-render"
HUB="$REPO_ROOT/scripts/agent-hub.sh"
BIN="$REPO_ROOT/rust/tmfzf-board/target/release/tmfzf-board"
ACKDIR="$XDG_CACHE_HOME/tmux-fzf/ack"
export TMUX_FZF_PANE_CACHE="$SANDBOX/pc"
US=$(printf '\037')
READY=$'\033[32m󰺃\033[0m'

portable_ago() { # portable_ago <seconds> — date n seconds ago
    if date -v-1S +%Y >/dev/null 2>&1; then
        date -v-"$1"S +%Y%m%d%H%M.%S
    else
        date -d "$1 seconds ago" +%Y%m%d%H%M.%S
    fi
}
portable_ahead() { # portable_ahead <seconds> — date n seconds from now
    if date -v+1S +%Y >/dev/null 2>&1; then
        date -v+"$1"S +%Y%m%d%H%M.%S
    else
        date -d "$1 seconds from now" +%Y%m%d%H%M.%S
    fi
}
backdate() { touch -t "$(portable_ago "$2")" "$1"; }

agent_state() { # <pane> — the state the agents contract carries
    "$PR" agents 2>/dev/null | awk -F "$US" -v p="$1" '$1 == p { print $5; exit }'
}
agent_detail() {
    "$PR" agents 2>/dev/null | awk -F "$US" -v p="$1" '$1 == p { print $9; exit }'
}
ack_write() { # <pane> <epoch>
    mkdir -p "$ACKDIR"
    printf '%s\n' "$2" > "$ACKDIR/$1"
}
ack_clean() { rm -rf "$ACKDIR" "$TAS/panes" "$TMUX_FZF_PANE_CACHE"; mkdir -p "$TMUX_FZF_PANE_CACHE" "$TAS/panes"; }

# the frozen-spinner fixture (%4) reads done from the first segment on: seed
# its cap sample so the rotation check judges it instead of reading running
# provisionally (ack_clean keeps the cap directory, so this survives every
# section's clean slate)
cap_seed %4 ⣾ 5 $'⣾ thinking\nesc to interrupt'

# --- 1. a sidecar ask acknowledged reads ready, in both halves ---------------
mkdir -p "$TAS/panes"
printf "ask${US}do you want to proceed?\n" > "$TAS/panes/dev_%3.status"

# the baseline: the question is lit, with its detail published
[ "$(agent_state %3)" = "ask" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   a fresh sidecar ask reads ask"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the ask baseline is not ask"; }
[ "$(agent_detail %3)" = "do you want to proceed?" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the question publishes as the detail"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the detail is not the question"; }

run_ack_checks() { # run_ack_checks <label> — the acked read, one path
    local label="$1" out line
    [ "$(agent_state %3)" = "ready" ] \
        && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   $label the acknowledged ask reads ready"; } \
        || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL $label agents state is '$(agent_state %3)'"; }
    [ -z "$(agent_detail %3)" ] \
        && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   $label the ack drops the published detail"; } \
        || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL $label the detail survived: '$(agent_detail %3)'"; }
    out=$("$PR" refresh 2>/dev/null)
    line=$(printf '%s\n' "$out" | grep '^dev:2\.3')
    case "$line" in
        *"claude $READY"*)
            TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   $label the tree shows the ready glyph" ;;
        *) TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL $label tree line: $line" ;;
    esac
    printf '%s\n' "$out" | grep '^dev:2\.3' | grep -q 'do you want' \
        && { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL $label the tree kept the question"; } \
        || { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   $label the tree dropped the question"; }
    out=$("$PR" flat 2>/dev/null)
    line=$(printf '%s\n' "$out" | grep '^dev:2\.3')
    case "$line" in
        *"claude $READY"*)
            TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   $label the flat list shows the ready glyph" ;;
        *) TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL $label flat line: $line" ;;
    esac
    [ "$("$HUB" state %3)" = "ready" ] \
        && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   $label agent-hub state reads ready"; } \
        || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL agent-hub state is not ready"; }
}

now=$(date +%s)
ack_write %3 "$now"   # the sidecar's mtime is at or before the look
export TMUX_FZF_NO_RUST=1
run_ack_checks bash
unset TMUX_FZF_NO_RUST
if [ -x "$BIN" ]; then
    run_ack_checks rust
    a="$(TMUX_FZF_NO_RUST=1 "$PR" agents)"; b="$("$PR" agents)"
    [ "$a" = "$b" ] \
        && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the agents contract matches in both halves"; } \
        || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL agents differ between the halves"; }
fi

# --- 2. an ack older than the evidence keeps the state -----------------------
ack_write %3 "$(( now - 30 ))"
[ "$(agent_state %3)" = "ask" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   an ack older than the sidecar keeps ask"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL an old ack cleared the ask"; }
[ "$(agent_detail %3)" = "do you want to proceed?" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the detail survives an old ack"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL an old ack dropped the detail"; }

# --- 3. the sidecar rewritten after the ack re-lights ask --------------------
ack_write %3 "$now"
touch -t "$(portable_ahead 5)" "$TAS/panes/dev_%3.status"
[ "$(agent_state %3)" = "ask" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   a sidecar rewritten after the ack reads ask again"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the rewritten sidecar stayed acknowledged"; }

# --- 4. a done sidecar acknowledged reads ready; unacked stays done ----------
printf 'done\n' > "$TAS/panes/dev_%3.status"
rm -f "$ACKDIR/%3"
[ "$(agent_state %3)" = "done" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   a fresh done sidecar reads done"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the done baseline is not done"; }
ack_write %3 "$(date +%s)"
[ "$(agent_state %3)" = "ready" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the acknowledged done sidecar reads ready"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the acked done did not clear"; }

# --- 5. running and stuck are never suppressed -------------------------------
printf "working${US}compiling\n" > "$TAS/panes/dev_%3.status"
ack_write %3 "$(date +%s)"
[ "$(agent_state %3)" = "running" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   an acknowledged running pane stays running"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the ack changed running"; }
[ "$(agent_detail %3)" = "compiling" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the running detail survives the ack"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the ack dropped the running detail"; }

# stuck: idle CPU over the rotating spinner, two renders (plant + judge)
rm -f "$TAS/panes/dev_%3.status"
rm -f "$XDG_CACHE_HOME/tmux-fzf/stuck/"* 2>/dev/null
STUB_PS_CPU="0:00.00" TMUX_FZF_STUCK_SECS=0 "$PR" agents >/dev/null 2>&1
out=$(STUB_PS_CPU="0:00.00" TMUX_FZF_STUCK_SECS=0 "$PR" agents 2>/dev/null)
st=$(printf '%s\n' "$out" | awk -F "$US" '$1 == "%3" { print $5; exit }')
[ "$st" = "stuck" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the idle-CPU pane reads stuck"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the stuck baseline is '$st'"; }
ack_write %3 "$(date +%s)"
out=$(STUB_PS_CPU="0:00.00" TMUX_FZF_STUCK_SECS=0 "$PR" agents 2>/dev/null)
st=$(printf '%s\n' "$out" | awk -F "$US" '$1 == "%3" { print $5; exit }')
[ "$st" = "stuck" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the acknowledged stuck pane stays stuck"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the ack changed stuck ($st)"; }
rm -f "$XDG_CACHE_HOME/tmux-fzf/stuck/"* 2>/dev/null

# --- 6. a capture-inferred ask: the last output is the evidence --------------
ack_clean
mkdir -p "$SANDBOX/caps"
printf 'Do you want to proceed? [y/N]\n' > "$SANDBOX/caps/%3.txt"
export STUB_PANES_DIR="$SANDBOX/caps"
now3=$(date +%s)
export STUB_LAST_OUT_3=$(( now3 - 120 ))
[ "$(agent_state %3)" = "ask" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   a question on screen reads ask"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the capture baseline is not ask"; }
ack_write %3 "$now3"   # the last output (120s old) predates the look
[ "$(agent_state %3)" = "ready" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   a capture ask older than the ack reads ready"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the capture ask was not acknowledged"; }
ack_write %3 "$(( now3 - 200 ))"   # the look predates the last output
[ "$(agent_state %3)" = "ask" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   newer output than the look re-lights ask"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL new output did not re-light ask"; }
unset STUB_PANES_DIR STUB_LAST_OUT_3

# --- 7. the segment, the notification check point and the snooze -------------
ack_clean
printf "ask${US}proceed?\n" > "$TAS/panes/dev_%3.status"
printf 'done\n' > "$TAS/panes/ops_%5.status"
ack_write %3 "$(date +%s)"   # %3 reads ready; %4's frozen spinner reads done
seg_plain() { printf '%s' "$1" | sed 's/\x1b\[[0-9;]*m//g'; }
out=$(TMUX_FZF_NO_RUST=1 "$PR" status)
plain=$(seg_plain "$out")
case "$plain" in
    *"✓ 2"*) TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the segment counts the two done panes" ;;
    *)       TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL segment: $plain" ;;
esac
case "$plain" in
    *"󰺃 1"*) TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the acknowledged pane counts as ready" ;;
    *)        TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL segment lost the ready count: $plain" ;;
esac
if [ -x "$BIN" ]; then
    a="$(TMUX_FZF_NO_RUST=1 "$PR" status)"
    b="$("$BIN" segment)"
    [ "$a" = "$b" ] \
        && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the segment matches in both halves under an ack"; } \
        || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL segment parity: '$a' vs '$b'"; }
fi

# notifications: the acknowledged pane reads ready and fires nothing
CACHE="$XDG_CACHE_HOME/tmux-fzf/notify-state"
export STUB_NOTIFY_LOG="$SANDBOX/notify.log"
for tool in osascript notify-send curl; do
    cat > "$STUB_BIN/$tool" <<STUB
#!/usr/bin/env bash
printf '%s\t%s\n' "$tool" "\$*" >> "\$STUB_NOTIFY_LOG"
STUB
    chmod +x "$STUB_BIN/$tool"
done
quiet_for() { sleep 0.3; }

rm -f "$CACHE" "$STUB_NOTIFY_LOG" "$ACKDIR/%3"
printf 'working\n' > "$TAS/panes/dev_%3.status"
TMUX_FZF_NOTIFY=1 TMUX_FZF_NO_RUST=1 "$PR" status >/dev/null 2>&1   # seed: silent
printf "ask${US}proceed?\n" > "$TAS/panes/dev_%3.status"
TMUX_FZF_NOTIFY=1 TMUX_FZF_NO_RUST=1 "$PR" status >/dev/null 2>&1
quiet_for
[ -s "$STUB_NOTIFY_LOG" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the ask transition fires"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the ask transition fired nothing"; }
n1=$(wc -l < "$STUB_NOTIFY_LOG" | tr -d ' ')
ack_write %3 "$(date +%s)"
TMUX_FZF_NOTIFY=1 TMUX_FZF_NO_RUST=1 "$PR" status >/dev/null 2>&1
quiet_for
n2=$(wc -l < "$STUB_NOTIFY_LOG" | tr -d ' ')
[ "$n1" = "$n2" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the acknowledged pane fires nothing"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the acknowledged pane fired ($n1 → $n2)"; }
grep -q "$(printf '%%3\tready')" "$CACHE" \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the notify cache records the acknowledged ready"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the notify cache missed it: $(cat "$CACHE")"; }

# the snooze outranks the ack: a snoozed session's pane reads parked
"$PR" snooze dev
[ "$(agent_state %3)" = "parked" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the snooze outranks the ack"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the snoozed pane is not parked"; }
"$PR" snooze dev wake

# --- 8. the writers: .ack-record and agent-hub ack ---------------------------
ack_clean
out=$("$REPO_ROOT/scripts/.ack-record" %3)
[ -z "$out" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   .ack-record prints nothing"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL .ack-record printed: $out"; }
if [ -f "$ACKDIR/%3" ] && grep -qE '^[0-9]+$' "$ACKDIR/%3"; then
    a=$(< "$ACKDIR/%3"); d=$(( $(date +%s) - a ))
    [ $d -ge -3 ] && [ $d -le 5 ] \
        && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   .ack-record writes the current epoch"; } \
        || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the epoch is off: $a"; }
else
    TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL .ack-record %3 wrote no file"
fi
out=$(STUB_PANE_ID=%2 "$REPO_ROOT/scripts/.ack-record")
[ -z "$out" ] && [ -f "$ACKDIR/%2" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   .ack-record defaults to the current pane"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the default pane was not recorded"; }

out=$("$HUB" ack)
[ -z "$out" ] && [ -f "$ACKDIR/%1" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   agent-hub ack defaults to the current pane"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL agent-hub ack (no arg) failed"; }
out=$("$HUB" ack %3)
[ -z "$out" ] && [ -f "$ACKDIR/%3" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   agent-hub ack <pane> writes that pane"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL agent-hub ack <pane> failed"; }

# all: every pane the contract carries in ask or done, and nothing else
printf "ask${US}proceed?\n" > "$TAS/panes/dev_%3.status"
printf 'done\n' > "$TAS/panes/ops_%5.status"
rm -f "$ACKDIR/%1" "$ACKDIR/%2" "$ACKDIR/%3" "$ACKDIR/%5"
out=$("$HUB" ack all)
[ -z "$out" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   agent-hub ack all prints nothing"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL ack all printed: $out"; }
[ -f "$ACKDIR/%3" ] && [ -f "$ACKDIR/%5" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   ack all writes every ask/done pane"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL ack all missed a pane"; }
[ ! -f "$ACKDIR/%0" ] && [ ! -f "$ACKDIR/%1" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   ack all skips the non-attention panes"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL ack all wrote a non-attention pane"; }
[ "$(agent_state %3)" = "ready" ] && [ "$(agent_state %5)" = "ready" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   ack all clears both panes to ready"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL ack all left: %3=$(agent_state %3) %5=$(agent_state %5)"; }

# --- 9. the transcript adapter: the transcript's mtime is the evidence -------
# %4's root (pid 5016) runs omp: the transcript adapter fires on it
cat > "$STUB_BIN/ps" <<'PSTUB'
#!/usr/bin/env bash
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
printf '  5031  5012 S vim -O notes.md\n'
printf '    1     0 S /sbin/launchd\n'
PSTUB
chmod +x "$STUB_BIN/ps"
OMPDIR="$HOME/.omp/agent/sessions/~-ops"
T="$OMPDIR/t.jsonl"
mkdir -p "$OMPDIR"
cat > "$T" <<'JSONL'
{"type":"session","version":3,"id":"t1","timestamp":"2026-12-28T10:00:00.000Z","cwd":"/home/u/ops","title":"t"}
{"type":"message","id":"m1","timestamp":"2026-12-28T10:00:01.000Z","message":{"role":"user","content":[{"type":"text","text":"push it"}]}}
{"type":"message","id":"m2","timestamp":"2026-12-28T10:00:02.000Z","message":{"role":"assistant","stopReason":"toolUse","content":[{"type":"text","text":"Looking."},{"type":"toolCall","id":"call_q1","name":"ask","arguments":{"i":"Should I push?"},"intent":"Should I push?"}]}}
JSONL
rm -f "$ACKDIR/%4" "$XDG_CACHE_HOME/tmux-fzf/omp/%4"
[ "$(agent_state %4)" = "ask" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the transcript question reads ask"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the transcript baseline is not ask"; }
ack_write %4 "$(date +%s)"   # the transcript's mtime predates the look
[ "$(agent_state %4)" = "ready" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the acknowledged transcript question reads ready"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the acked transcript question did not clear"; }
[ -z "$(agent_detail %4)" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the ack drops the transcript detail"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the transcript detail survived"; }
# an older look keeps the question: the transcript was written seconds ago,
# so a look from 30s ago predates the evidence and must not clear it
ack_write %4 "$(( $(date +%s) - 30 ))"
[ "$(agent_state %4)" = "ask" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   a look older than the transcript re-lights ask"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the older look cleared the question"; }

finish "ack on view"
