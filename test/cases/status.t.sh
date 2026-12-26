#!/usr/bin/env bash
# scripts/.status — the per-state agent counts for a tmux status segment:
# colored glyphs and totals from the same snapshot the pane tree uses
# (process-tree detection + the tmux-agent-status sidecar), only the states
# that are present, in a fixed order.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

stub_tmux   # %3 running (spinner capture), %5 idle (empty capture)
export HOME="$SANDBOX"   # no real sidecar leaks in

out=$("$REPO_ROOT/scripts/.status")
assert_contains "running count shown" "$(printf '\033[1;33m⣽ 1\033[0m')" "$out"
assert_contains "idle count shown as a circle" "$(printf '\033[32m○ 1\033[0m')" "$out"
case "$out" in
    *'✓'*) TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL a done count without a sidecar done" ;;
    *)     TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   no done count without a sidecar done" ;;
esac

# the sidecar's exact done adds its own count on a pane inference calls idle;
# on a busy pane the live spinner outranks it, because a spinner on screen is
# working now whatever a stale file said
TAS="$SANDBOX/.cache/tmux-agent-status"
mkdir -p "$TAS/panes"
printf 'done\n' > "$TAS/panes/dev_%3.status"
out2=$("$REPO_ROOT/scripts/.status")
assert_contains "busy pane outranks a done sidecar" "$(printf '\033[1;33m⣽ 1\033[0m')" "$out2"
case "$out2" in
    *'✓'*) TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL a done sidecar on a busy pane" ;;
    *)     TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the spinner outranks a done sidecar" ;;
esac
printf 'done\n' > "$TAS/panes/ops_%5.status"
out3=$("$REPO_ROOT/scripts/.status")
assert_contains "sidecar done count shown bold" "$(printf '\033[1;32m✓ 1\033[0m')" "$out3"
case "$out3" in
    *'○'*) TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the idle inference leaked past the sidecar" ;;
    *)     TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   exact state replaces inference on an idle pane" ;;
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
    *'🔔'*) TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL a stale ask pinned the pane" ;;
    *'○'*) TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   a stale ask falls back to inference" ;;
    *)     TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL stale ask neither pinned nor fell back" ;;
esac
printf 'ask\n' > "$TAS/panes/ops_%5.status"
# the bell pulses: two consecutive refreshes alternate bold and dim, so the
# status bar never sits there lit forever; the count is the same in both
out5=$("$REPO_ROOT/scripts/.status")
out6=$("$REPO_ROOT/scripts/.status")
assert_contains "a fresh ask still counts" "🔔 1" "$out5$out6"
bold=; dim=
case "$out5$out6" in *$'\033[1;31m🔔'*) bold=1 ;; esac
case "$out5$out6" in *$'\033[2;31m🔔'*) dim=1 ;; esac
if [ -n "$bold" ] && [ -n "$dim" ]; then
    TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the bell pulses bold and dim"
else
    TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the bell does not pulse"
fi

finish "status.t.sh"