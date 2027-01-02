#!/usr/bin/env bash
# Provenance (P0-9): why <pane> reports how one pane's state was decided —
# one "key: value" line per fact, in a fixed order: the header (pane, target,
# session, window, kind, path, final state, published detail), then sidecar,
# transcript, title hint, capture, CPU stuck check, snooze, ack, and the
# winning layer. It is the debugging surface for every needs-you
# misclassification: it names the layer that won, the ages of the evidence
# it weighed, and the cached CPU samples the stuck check keeps.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

stub_tmux
export HOME="$SANDBOX"   # sidecars live under $HOME/.cache
TAS="$HOME/.cache/tmux-agent-status"
PR="$REPO_ROOT/scripts/.pane-render"
HUB="$REPO_ROOT/scripts/agent-hub.sh"
US=$(printf '\037')
export TMUX_FZF_PANE_CACHE="$SANDBOX/pc"

clean() { # clean — wipe every cache the state resolution leaves behind
    rm -rf "$TAS" "$XDG_CACHE_HOME/tmux-fzf" "$TMUX_FZF_PANE_CACHE" "$HOME/.omp"
    mkdir -p "$TAS/panes" "$TMUX_FZF_PANE_CACHE"
    rm -f "$SANDBOX/.cap3"
}

portable_ago() { # portable_ago <seconds> — date n seconds ago
    if date -v-1S +%Y >/dev/null 2>&1; then
        date -v-"$1"S +%Y%m%d%H%M.%S
    else
        date -d "$1 seconds ago" +%Y%m%d%H%M.%S
    fi
}
backdate() { touch -t "$(portable_ago "$2")" "$1"; }

# the ps stub with %4's root (5016) running omp: the transcript adapter's
# pane (the same fixture omp-adapter.t.sh uses)
ps_omp() {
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
}

ok()   { TESTS_PASS=$((TESTS_PASS+1));   echo "  ok   $1"; }
bad()  { TESTS_FAIL=$((TESTS_FAIL+1));   echo "  FAIL $1"; }

# --- 1. a fresh v2 sidecar wins, and the report says so ---------------------
clean
printf "ask${US}what now?\n" > "$TAS/panes/dev_%3.status"
out=$("$PR" why %3 2>/dev/null)
assert_contains "the report carries the pane id" "pane: %3" "$out"
assert_contains "the report carries the target" "target: dev:2.3" "$out"
assert_contains "the report carries the session" "session: dev" "$out"
assert_contains "the report carries the window" "window: 2" "$out"
assert_contains "the report carries the agent kind" "kind: claude" "$out"
assert_contains "the header carries the final state" "state: ask" "$out"
assert_contains "the header carries the published detail" "detail: what now?" "$out"
assert_contains "the sidecar line names its path" "sidecar: path=" "$out"
assert_contains "the sidecar line carries its word" "state=ask" "$out"
assert_contains "the sidecar line carries its detail" "detail=what now?" "$out"
assert_contains "the sidecar line carries its age" "age=" "$out"
assert_contains "a fresh sidecar reads fresh" "fresh=yes" "$out"
assert_contains "the winner is the sidecar" "winner: sidecar" "$out"
assert_contains "the capture section is absent when the sidecar decided" "capture: absent" "$out"
assert_contains "a non-omp pane has no transcript section" "transcript: n/a" "$out"
assert_contains "no snooze reads none" "snooze: none" "$out"
assert_contains "no ack reads none" "ack: none" "$out"
assert_contains "no CPU check reads none" "stuck: none" "$out"
# every section key is pinned: the report is greppable by key
for key in pane target session window kind path state detail sidecar \
           transcript title capture stuck snooze ack winner; do
    if printf '%s\n' "$out" | grep -q "^$key:"; then
        ok "the report pins the $key key"
    else
        bad "the report lost the $key key"
    fi
done

# --- 2. a stale sidecar says nothing, and the next layer wins ---------------
clean
printf "ask${US}old question\n" > "$TAS/panes/dev_%3.status"
backdate "$TAS/panes/dev_%3.status" 5
out=$(TMUX_FZF_STATUS_TTL=0 "$PR" why %3 2>/dev/null)
assert_contains "a sidecar older than the TTL reads stale" "fresh=no" "$out"
assert_contains "the stale sidecar does not win" "winner: capture" "$out"
assert_contains "the capture layer takes the pane back" "capture: consulted=yes" "$out"
assert_contains "the rotating stub's first frame is the busy token" "busy=⣾" "$out"
assert_contains "the pane reads running after the stale sidecar" "state: running" "$out"

# --- 3. the omp transcript adapter wins on an omp pane -----------------------
clean
ps_omp
mkdir -p "$HOME/.omp/agent/sessions/~-ops"
cat > "$HOME/.omp/agent/sessions/~-ops/t.jsonl" <<'JSONL'
{"type":"session","version":3,"id":"t1","timestamp":"2026-12-28T10:00:00.000Z","cwd":"/home/u/ops","title":"t"}
{"type":"message","id":"m1","timestamp":"2026-12-28T10:00:01.000Z","message":{"role":"user","content":[{"type":"text","text":"push it"}]}}
{"type":"message","id":"m2","timestamp":"2026-12-28T10:00:02.000Z","message":{"role":"assistant","stopReason":"toolUse","content":[{"type":"text","text":"Looking."},{"type":"toolCall","id":"call_q1","name":"ask","arguments":{"i":"Should I push?"},"intent":"Should I push?"}]}}
JSONL
out=$("$PR" why %4 2>/dev/null)
tr_line=$(printf '%s\n' "$out" | grep '^transcript:')
assert_contains "the transcript line names its path" "transcript: path=" "$out"
assert_contains "the transcript line carries the derived state" "state=ask" "$tr_line"
assert_contains "the transcript line carries the derived detail" "detail=Should I push?" "$tr_line"
assert_contains "the transcript line carries its age" "age=" "$tr_line"
assert_contains "the header carries the adapter's state" "state: ask" "$out"
assert_contains "the winner is the transcript" "winner: transcript" "$out"
assert_contains "the adapter's published sidecar rides the sidecar line" "sidecar: path=" "$out"

# --- 4. the capture heuristic: a proven rotation runs, a proven freeze is done
clean
ps_omp    # %4 stays an omp pane with no transcript: the adapter stays silent
# a fresh sample carrying a differing token proves the spinner rotated
cap_seed %3 ⣽ 5 'stale-frame-fixture'
out=$("$PR" why %3 2>/dev/null)
assert_contains "the rotating capture is consulted" "capture: consulted=yes" "$out"
assert_contains "the capture line carries the busy token" "busy=⣾" "$out"
assert_contains "the sample proves rotation" "resample=rotated" "$out"
assert_contains "the winner is the capture layer" "winner: capture" "$out"
assert_contains "the pane reads running" "state: running" "$out"
assert_contains "the CPU check ran and judged alive" "stuck: pid=5014 threshold=600s verdict=alive" "$out"

# the frozen frame: an identical sample (same token, same screen fingerprint)
# proves the remnant of a finished turn, which reads done
rm -rf "$HOME/.omp"
cap_seed %4 ⣾ 5 $'⣾ thinking\nesc to interrupt'
out=$("$PR" why %4 2>/dev/null)
assert_contains "the frozen capture is consulted" "capture: consulted=yes" "$out"
assert_contains "the sample proves the frozen frame" "resample=frozen" "$out"
assert_contains "the frozen spinner reads done" "state: done" "$out"
assert_contains "the frozen winner is the capture layer" "winner: capture" "$out"
assert_contains "an omp pane without a transcript reports it absent" "transcript: absent" "$out"

# --- 5. the CPU-judged stuck: a still process tree under a spinner ---------
clean
ps_omp
"$PR" why %3 >/dev/null 2>&1   # seed the persistent CPU sample
out=$(STUB_PS_CPU=0:00.00 TMUX_FZF_STUCK_SECS=0 "$PR" why %3 2>/dev/null)
assert_contains "the stuck line carries the agent pid" "stuck: pid=5014" "$out"
assert_contains "the stuck line carries the threshold" "threshold=0s" "$out"
assert_contains "the CPU check judged the pane stuck" "verdict=stuck" "$out"
assert_contains "the cached CPU sample is reported" "sample=0s" "$out"
assert_contains "the header carries the stuck state" "state: stuck" "$out"
assert_contains "the winner stays the capture layer" "winner: capture" "$out"

# --- 6. the snooze pin outranks everything ----------------------------------
clean
"$PR" snooze dev
out=$("$PR" why %3 2>/dev/null)
assert_contains "the snooze line carries the expiry" "snooze: expiry=" "$out"
assert_contains "the snooze line carries the remaining seconds" "remaining=" "$out"
assert_contains "the snoozed pane reads parked" "state: parked" "$out"
assert_contains "the winner is the snooze" "winner: snooze" "$out"
assert_contains "the snooze sentence names the pin" "pins the pane parked" "$out"
"$PR" snooze dev wake

# --- 7. ack on view downgrades an older ask ---------------------------------
clean
printf "ask${US}do you want to proceed?\n" > "$TAS/panes/dev_%3.status"
backdate "$TAS/panes/dev_%3.status" 100
mkdir -p "$XDG_CACHE_HOME/tmux-fzf/ack"
printf '%s\n' "$(date +%s)" > "$XDG_CACHE_HOME/tmux-fzf/ack/%3"
out=$("$PR" why %3 2>/dev/null)
assert_contains "the ack line carries the epoch" "ack: epoch=" "$out"
assert_contains "the ack line names the evidence source" "(sidecar mtime)" "$out"
assert_contains "the ack line carries the evidence timestamp" "evidence=" "$out"
assert_contains "the ack verdict is the downgrade" "verdict=ack -> ready" "$out"
assert_contains "the acknowledged pane reads ready" "state: ready" "$out"
assert_contains "the winner is the ack" "winner: ack" "$out"

# --- 8. the unknown pane, and the hub wraps the report ----------------------
clean
err=$("$PR" why %99 2>&1)
rc=$?
if [ "$rc" -ne 0 ]; then ok "an unknown pane exits non-zero"; else bad "an unknown pane exited 0"; fi
assert_contains "the unknown pane is named" "no such pane: %99" "$err"
err=$("$HUB" why %99 2>&1)
rc=$?
if [ "$rc" -ne 0 ]; then ok "the hub exits non-zero on an unknown pane"; else bad "the hub exited 0 on an unknown pane"; fi
assert_contains "the hub propagates the unknown pane error" "no such pane: %99" "$err"
# the hub wraps .pane-render: a time-invariant pane reports identically
a=$("$HUB" why %0)
b=$("$PR" why %0)
assert_eq "agent-hub why wraps .pane-render why" "$b" "$a"

# --- 9. normal modes pay nothing for the trace ------------------------------
rm -f "$TMUX_FZF_PANE_CACHE/why.trace"
out=$("$PR" agents 2>/dev/null)
if [ -n "$out" ]; then ok "the agents contract still works"; else bad "the agents contract came back empty"; fi
if ! printf '%s\n' "$out" | grep -q '^winner:'; then
    ok "no trace keys leak into the agents contract"
else
    bad "a trace key leaked into the agents contract"
fi
if "$PR" status >/dev/null 2>&1; then ok "the status segment still works"; else bad "the status segment failed"; fi
if [ ! -e "$TMUX_FZF_PANE_CACHE/why.trace" ]; then
    ok "normal modes write no trace file"
else
    bad "a normal mode wrote the trace file"
fi

finish "why.t.sh"