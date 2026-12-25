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

# the sidecar's exact done adds its own count and takes over from inference
TAS="$SANDBOX/.cache/tmux-agent-status"
mkdir -p "$TAS/panes"
printf 'done\n' > "$TAS/panes/dev_%3.status"
out2=$("$REPO_ROOT/scripts/.status")
assert_contains "sidecar done count shown bold" "$(printf '\033[1;32m✓ 1\033[0m')" "$out2"
case "$out2" in
    *'⣽'*) TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL inference leaked past the sidecar" ;;
    *)     TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   exact state replaces inference" ;;
esac

finish "status.t.sh"