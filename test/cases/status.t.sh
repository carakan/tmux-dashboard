#!/usr/bin/env bash
# scripts/.status — the per-state agent counts for a tmux status segment:
# colored glyphs and totals from the same snapshot the pane tree uses
# (process-tree detection + the tmux-agent-status sidecar), only the states
# that are present, in a fixed order.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

stub_tmux   # %3 running (spinner capture), %5 ready (empty capture, old output)
export HOME="$SANDBOX"   # no real sidecar leaks in

# the frozen-spinner fixture (%4) must read done from the first segment: seed
# its cap sample so the rotation check judges it instead of reading running
# provisionally (a frozen remnant clears on the next refresh, not this one)
cap_seed %4 ⣾ 5 $'⣾ thinking\nesc to interrupt'

out=$("$REPO_ROOT/scripts/.status")
assert_contains "running count shown" "$(printf '\033[1;33m⣽ 1\033[0m')" "$out"
assert_contains "ready count shown with the ready icon" "$(printf '\033[32m󰺃 1\033[0m')" "$out"
# regression: a frozen spinner is a remnant of a finished turn, not a working
# one — the finished icon appears even without a sidecar
assert_contains "a frozen spinner reads as done" "$(printf '\033[1;32m✓ 1\033[0m')" "$out"

# the sidecar's exact done is a finished turn and adds its own count even on a
# pane whose last output lines still hold spinner remnants from that turn —
# a finished turn must not read as working
TAS="$SANDBOX/.cache/tmux-agent-status"
mkdir -p "$TAS/panes"
printf 'done\n' > "$TAS/panes/dev_%3.status"
out2=$("$REPO_ROOT/scripts/.status")
assert_contains "a done sidecar counts bold" "$(printf '\033[1;32m✓ 2\033[0m')" "$out2"
case "$out2" in
    *'⣽'*) TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL spinner remnants masked a finished turn" ;;
    *)     TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   spinner remnants do not mask a done sidecar" ;;
esac
printf 'done\n' > "$TAS/panes/ops_%5.status"
out3=$("$REPO_ROOT/scripts/.status")
assert_contains "sidecar done counts every tracked pane" "$(printf '\033[1;32m✓ 3\033[0m')" "$out3"
case "$out3" in
    *'󰺃'*) TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the ready inference leaked past the sidecar" ;;
    *)     TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   exact state replaces inference on a ready pane" ;;
esac

# the sidecar hint expires: a stale ask must not pin the red glyph forever,
# while a fresh one still counts
if date -v-1H +%Y >/dev/null 2>&1; then
    old=$(date -v-1H +%Y%m%d%H%M)
else
    old=$(date -d '1 hour ago' +%Y%m%d%H%M)
fi
printf 'ask\n' > "$TAS/panes/ops_%5.status"
touch -t "$old" "$TAS/panes/ops_%5.status"
out4=$("$REPO_ROOT/scripts/.status")
case "$out4" in
    *'󱠢'*) TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL a stale ask pinned the pane" ;;
    *'󰺃'*) TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   a stale ask falls back to inference" ;;
    *)     TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL stale ask neither pinned nor fell back" ;;
esac
# regression: the original bug — a stale ask on a pane that is working now
# must not pin the bell; the spinner on screen wins once the hint expires
printf 'ask\n' > "$TAS/panes/dev_%3.status"
touch -t "$old" "$TAS/panes/dev_%3.status"
rm -f "$TAS/panes/ops_%5.status"
out4b=$("$REPO_ROOT/scripts/.status")
case "$out4b" in
    *'󱠢'*) TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL a stale ask pinned a working pane" ;;
    *'⣽ 1'*) TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   a stale ask yields the spinner on a working pane" ;;
    *)      TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL a stale ask lost the spinner too" ;;
esac
rm -f "$TAS/panes/dev_%3.status"
printf 'ask\n' > "$TAS/panes/ops_%5.status"
# the needs-you glyph pulses: two consecutive refreshes alternate bold and
# dim, so the status bar never sits there lit forever; the count is the same
out5=$("$REPO_ROOT/scripts/.status")
out6=$("$REPO_ROOT/scripts/.status")
assert_contains "a fresh ask still counts" "󱠢 1" "$out5$out6"
bold=; dim=
case "$out5$out6" in *$'\033[1;31m󱠢'*) bold=1 ;; esac
case "$out5$out6" in *$'\033[2;31m󱠢'*) dim=1 ;; esac
if [ -n "$bold" ] && [ -n "$dim" ]; then
    TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the needs-you glyph pulses bold and dim"
else
    TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the needs-you glyph does not pulse"
fi

# --- stuck: idle CPU over a rotating spinner leads the segment; moving CPU
# clears it. Two renders: the first plants the CPU sample, the second judges.
# The sidecars above must go: a fresh sidecar outranks the capture, and the
# stuck check only judges what the capture sees.
rm -rf "$TAS"
rm -f "$XDG_CACHE_HOME/tmux-fzf/stuck/"* 2>/dev/null
"$REPO_ROOT/scripts/.status" >/dev/null 2>&1
out=$(STUB_PS_CPU="0:00.00" TMUX_FZF_STUCK_SECS=0 "$REPO_ROOT/scripts/.status")
plain=$(printf '%s' "$out" | sed 's/\x1b\[[0-9;]*m//g')
assert_contains "stuck counts on the segment" "⚠ 1" "$plain"
[[ "${plain%%✓*}" == *"⚠"* ]] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   stuck leads the segment"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL stuck must lead the segment"; }
rm -f "$XDG_CACHE_HOME/tmux-fzf/stuck/"* 2>/dev/null
STUB_PS_CPU="0:05.00" TMUX_FZF_STUCK_SECS=0 "$REPO_ROOT/scripts/.status" >/dev/null 2>&1
out=$(STUB_PS_CPU="0:09.00" TMUX_FZF_STUCK_SECS=0 "$REPO_ROOT/scripts/.status")
plain=$(printf '%s' "$out" | sed 's/\x1b\[[0-9;]*m//g')
[[ "$plain" != *⚠* ]] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   moving CPU clears stuck"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL moving CPU must clear stuck"; }

finish "status.t.sh"