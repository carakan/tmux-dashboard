#!/usr/bin/env bash
# State lifecycle: the old idle state is ready with its own icon (󰺃), and the
# done glyph (✓) is shown only for TMUX_FZF_DONE_SECS (default 60s) after the
# agent finished work, then the pane turns ready. Covers inferred finishes
# (tmux's pane_last_output_time), the sidecar done mtime, the marker fallback
# when a tmux does not report pane_last_output_time (tmux < 3.8), and the
# done/ready split in the tree, legend, filter and agent-hub contract.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

sep=$'\x1f'
READY=$'\033[32m󰺃\033[0m'
DONE=$'\033[1;32m✓\033[0m'
stub_tmux
export HOME="$SANDBOX"
TAS="$HOME/.cache/tmux-agent-status"
export TMUX_FZF_PANE_CACHE="$SANDBOX/pc"
export STUB_TMUX_LOG="$SANDBOX/tmux.log"
render() { "$REPO_ROOT/scripts/.pane-render" refresh 2>/dev/null; }
portable_ago() { # portable_ago <seconds> [timestamp-format] — date `n` seconds ago
    if date -v-1S +%Y >/dev/null 2>&1; then
        date -v-"$1"S +"${2:-%Y%m%d%H%M.%S}"
    else
        date -d "$1 seconds ago" +"${2:-%Y%m%d%H%M.%S}"
    fi
}
backdate() { touch -t "$(portable_ago "$2")" "$1"; }
# render with extra environment: the stub tmux reads STUB_LAST_OUT_* /
# STUB_LAST_OUT, the renderer reads TMUX_FZF_DONE_SECS / TMUX_FZF_PANE_STATE
render_env() { # render_env VAR=val ...
    local a
    for a in "$@"; do export "${a?}"; done
    render
    for a in "$@"; do unset "${a%%=*}"; done
}

# --- the default fixture: a fresh finish is done, an old one is ready --------
# %4 is the frozen-spinner fixture (the turn just ended: last output now);
# %5 is the idle wrapper agent (last output long ago). done is ✓, ready is 󰺃.
# The frozen remnant is judged by the cap sample, not by a re-sample sleep:
# seed %4's sample so the first render already resolves it (a cold sample
# would read running provisionally first and clear on the next refresh).
rm -rf "$TMUX_FZF_PANE_CACHE"; mkdir -p "$TMUX_FZF_PANE_CACHE"
cap_seed %4 ⣾ 5 $'⣾ thinking\nesc to interrupt'
out=$(render)
assert_contains "the snapshot asks tmux for pane_last_output_time" "pane_last_output_time" "$(cat "$STUB_TMUX_LOG")"
assert_contains "a fresh finished pane renders the done icon" "claude $DONE" "$out"
assert_contains "an aged finished pane renders the ready icon" "claude $READY" "$out"
line=$(printf '%s\n' "$out" | grep 'ops-wt')
assert_contains "the ready pane carries 󰺃" "claude $READY" "$line"
case "$out" in
    *"claude $(printf '\033[32m○\033[0m')"*)
        TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the old idle circle survived the rename" ;;
    *)  TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the old idle circle is gone" ;;
esac

# the session line counts done and ready separately
line=$(printf '%s\n' "$out" | grep '▸ ops' | head -1)
assert_contains "session counts done" "$(printf '\033[1;32m✓ 1\033[0m')" "$line"
assert_contains "session counts ready" "$(printf '\033[32m󰺃 1\033[0m')" "$line"

# the legend names ready, not idle
stub_fzf_pick "$SANDBOX/dump-legend"
# PERF-1: the picker seeds from the persistent cache — render it first.
seed_picker_cache
HOME="$SANDBOX" "$REPO_ROOT/scripts/pane.sh" switch >/dev/null 2>&1
ARGV_L=$(sed -n '/== ARGV/,/== ENV/p' "$SANDBOX/dump-legend")
assert_contains "legend explains done" "$(printf '\033[1;32m✓\033[0m done')" "$ARGV_L"
assert_contains "legend explains ready" "$(printf '\033[32m󰺃\033[0m ready')" "$ARGV_L"
printf '%s\n' "$ARGV_L" | grep -q ' idle' \
    && { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL legend still says idle"; } \
    || { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   legend no longer says idle"; }

# --- the done window on inferred finishes ------------------------------------
now=$(date +%s)
# %4 (frozen spinner) last produced output 59s ago: still inside 60s -> done
out=$(render_env "STUB_LAST_OUT_4=$(( now - 59 ))")
line=$(printf '%s\n' "$out" | grep 'ops:0.0' | head -1)
assert_contains "59s after the finish the pane is still done" "claude $DONE" "$line"
# 61s ago: the window closed -> ready
out=$(render_env "STUB_LAST_OUT_4=$(( now - 61 ))")
line=$(printf '%s\n' "$out" | grep 'ops:0.0' | head -1)
assert_contains "61s after the finish the pane is ready" "claude $READY" "$line"
[[ "$line" != *"$(printf '\033[1;32m✓')"* ]] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   an aged pane drops the done glyph"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL an aged pane still shows done"; }
# the window is configurable
out=$(render_env TMUX_FZF_DONE_SECS=10 "STUB_LAST_OUT_4=$(( now - 20 ))")
line=$(printf '%s\n' "$out" | grep 'ops:0.0' | head -1)
assert_contains "TMUX_FZF_DONE_SECS=10 ages a 20s-old finish to ready" "claude $READY" "$line"
out=$(render_env TMUX_FZF_DONE_SECS=10 "STUB_LAST_OUT_4=$(( now - 5 ))")
line=$(printf '%s\n' "$out" | grep 'ops:0.0' | head -1)
assert_contains "TMUX_FZF_DONE_SECS=10 keeps a 5s-old finish done" "claude $DONE" "$line"
# an idle pane (no busy capture) whose output just stopped is done too
out=$(render_env "STUB_LAST_OUT_5=$(( now - 5 ))")
line=$(printf '%s\n' "$out" | grep 'ops-wt' | head -1)
assert_contains "recent output on an idle pane reads done" "claude $DONE" "$line"
out=$(render_env "STUB_LAST_OUT_5=$(( now - 90 ))")
line=$(printf '%s\n' "$out" | grep 'ops-wt' | head -1)
assert_contains "stale output on an idle pane reads ready" "claude $READY" "$line"

# --- the done window on the sidecar's exact done -----------------------------
mkdir -p "$TAS/panes"
printf 'done\n' > "$TAS/panes/ops_%5.status"
out=$(render)
line=$(printf '%s\n' "$out" | grep 'ops-wt' | head -1)
assert_contains "a fresh sidecar done renders done" "claude $DONE" "$line"
# even with recent output, an old done file (its Stop instant) has aged out
backdate "$TAS/panes/ops_%5.status" 61
out=$(render_env "STUB_LAST_OUT_5=$(( now - 2 ))")
line=$(printf '%s\n' "$out" | grep 'ops-wt' | head -1)
assert_contains "a sidecar done older than 60s renders ready" "claude $READY" "$line"
[[ "$line" != *"$(printf '\033[1;32m✓')"* ]] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   an old sidecar done drops the done glyph"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL an old sidecar done kept the done glyph"; }
# the window is configurable on the sidecar too
backdate "$TAS/panes/ops_%5.status" 20
out=$(render_env TMUX_FZF_DONE_SECS=10)
line=$(printf '%s\n' "$out" | grep 'ops-wt' | head -1)
assert_contains "TMUX_FZF_DONE_SECS=10 ages a 20s-old sidecar done to ready" "claude $READY" "$line"
out=$(render)
line=$(printf '%s\n' "$out" | grep 'ops-wt' | head -1)
assert_contains "a 20s-old sidecar done stays done under the default window" "claude $DONE" "$line"
rm -f "$TAS/panes/ops_%5.status"

# --- marker fallback when pane_last_output_time is unavailable (tmux < 3.8) --
# with field 13 empty the renderer cannot know when the turn finished, so it
# records the first observation and ages the icon out from there.
rm -rf "$TMUX_FZF_PANE_CACHE"; mkdir -p "$TMUX_FZF_PANE_CACHE"
out=$(render_env "STUB_LAST_OUT=")
line=$(printf '%s\n' "$out" | grep 'ops:0.0' | head -1)
assert_contains "no last output time: first observation reads done" "claude $DONE" "$line"
marker="$TMUX_FZF_PANE_CACHE/finished/%4"
[ -f "$marker" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the first observation plants the finish marker"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL no finish marker was planted"; }
# 10s old marker: still done
backdate "$marker" 10
out=$(render_env "STUB_LAST_OUT=")
line=$(printf '%s\n' "$out" | grep 'ops:0.0' | head -1)
assert_contains "a 10s-old marker keeps done" "claude $DONE" "$line"
# 61s old marker: ready
backdate "$marker" 61
out=$(render_env "STUB_LAST_OUT=")
line=$(printf '%s\n' "$out" | grep 'ops:0.0' | head -1)
assert_contains "a 61s-old marker turns ready" "claude $READY" "$line"
# a running pane clears a stale marker so the next finish starts a new window
: > "$TMUX_FZF_PANE_CACHE/finished/%3"
out=$(render_env "STUB_LAST_OUT=")
[ -f "$TMUX_FZF_PANE_CACHE/finished/%3" ] \
    && { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL a running pane kept its finish marker"; } \
    || { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   a running pane clears its finish marker"; }

# --- the done and ready states reach the filter, the contract and agent-hub --
rm -rf "$TMUX_FZF_PANE_CACHE"; mkdir -p "$TMUX_FZF_PANE_CACHE"
out=$(render_env TMUX_FZF_PANE_STATE=ready)
assert_contains "the ready filter keeps the ready pane" "ops:0.1" "$out"
printf '%s\n' "$out" | grep -q 'dev:' \
    && { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the ready filter leaked a non-ready pane"; } \
    || { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the ready filter drops non-ready panes"; }
rm -rf "$TMUX_FZF_PANE_CACHE"; mkdir -p "$TMUX_FZF_PANE_CACHE"
out=$(render_env TMUX_FZF_PANE_STATE=done)
assert_contains "the done filter keeps the done pane" "ops:0.0" "$out"
printf '%s\n' "$out" | grep -q 'ops:0.1' \
    && { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the done filter leaked the ready pane"; } \
    || { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the done filter drops the ready pane"; }
rm -rf "$TMUX_FZF_PANE_CACHE"; mkdir -p "$TMUX_FZF_PANE_CACHE"

# the agents contract carries the renamed state
agents=$("$REPO_ROOT/scripts/.pane-render" agents 2>/dev/null)
st5=$(printf '%s\n' "$agents" | awk -F"$sep" '$1 == "%5" { print $5 }')
assert_eq "agents contract names the ready state" "ready" "$st5"
st4=$(printf '%s\n' "$agents" | awk -F"$sep" '$1 == "%4" { print $5 }')
assert_eq "agents contract names the done state" "done" "$st4"

# the status segment counts ready with its icon
seg=$("$REPO_ROOT/scripts/.pane-render" status 2>/dev/null)
assert_contains "status segment counts ready" "$(printf '\033[32m󰺃 1\033[0m')" "$seg"
assert_contains "status segment counts done" "$(printf '\033[1;32m✓ 1\033[0m')" "$seg"

# agent-hub's single-pane state: idle capture -> ready, sidecar done ages out
st=$("$REPO_ROOT/scripts/agent-hub.sh" state %5 2>/dev/null)
assert_eq "agent-hub state reports ready for an idle capture" "ready" "$st"
mkdir -p "$TAS/panes"
printf 'done\n' > "$TAS/panes/dev_%5.status"
st=$("$REPO_ROOT/scripts/agent-hub.sh" state %5 2>/dev/null)
assert_eq "agent-hub state reports done for a fresh sidecar done" "done" "$st"
backdate "$TAS/panes/dev_%5.status" 61
st=$("$REPO_ROOT/scripts/agent-hub.sh" state %5 2>/dev/null)
assert_eq "agent-hub state ages an old sidecar done to ready" "ready" "$st"
rm -f "$TAS/panes/dev_%5.status"

finish "state-lifecycle.t.sh"
