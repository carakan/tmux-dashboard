#!/usr/bin/env bash
# cleanup — one sweep kills every dead pane and any session left without a
# pane, then reports the count. Reachable as a key binding or the pane
# picker's "cleanup" action. Plain sessions are never touched.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

export STUB_TMUX_LOG="$SANDBOX/tmux.log"
export HOME="$SANDBOX"

write_stub() { # dead panes %3 (dev) and %4 (ops); with STUB_HAVE_DEAD=0
               # nothing is dead and every session still holds a pane
    cat > "$STUB_BIN/tmux" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${STUB_TMUX_LOG:-/dev/null}"
case "$1" in
  list-panes)
      case "$4" in
        *pane_dead*)
            if [ "${STUB_HAVE_DEAD:-1}" = 1 ]; then printf '%%3 1\n%%4 1\n%%0 0\n'
            else printf '%%3 0\n%%4 0\n%%0 0\n'; fi ;;
        *session_name*)
            if [ "${STUB_HAVE_DEAD:-1}" = 1 ]; then echo dev; else echo dev; echo ops; fi ;;
      esac ;;
  list-sessions) printf 'dev\nops\n' ;;
esac
exit 0
STUB
    chmod +x "$STUB_BIN/tmux"
}

# dead panes go, the session they emptied goes with them, and the report
# counts both; the live pane and its session are left alone
write_stub
: > "$STUB_TMUX_LOG"
"$REPO_ROOT/scripts/cleanup.sh" >/dev/null 2>&1
LOG=$(cat "$STUB_TMUX_LOG")
assert_contains "dead pane killed" "kill-pane -t %3" "$LOG"
assert_contains "second dead pane killed" "kill-pane -t %4" "$LOG"
assert_contains "the emptied session is killed" "kill-session -t ops" "$LOG"
assert_contains "the report counts the sweep" "cleanup: 2 pane(s), 1 session(s)" "$LOG"
printf '%s\n' "$LOG" | grep -q 'kill-pane -t %0' \
    && { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL a live pane was killed"; } \
    || { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the live pane is left alone"; }
printf '%s\n' "$LOG" | grep -q 'kill-session -t dev' \
    && { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL a held session was killed"; } \
    || { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the held session is left alone"; }

# nothing dead, nothing to do: the report says so and kills nothing
: > "$STUB_TMUX_LOG"
STUB_HAVE_DEAD=0 "$REPO_ROOT/scripts/cleanup.sh" >/dev/null 2>&1
LOG=$(cat "$STUB_TMUX_LOG")
assert_contains "the idle report says nothing to clean" "cleanup: nothing to clean" "$LOG"
printf '%s\n' "$LOG" | grep -q 'kill-' \
    && { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL something was killed with nothing dead"; } \
    || { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   nothing is killed when nothing is dead"; }

finish "cleanup.t.sh"