#!/usr/bin/env bash
# TMUX_FZF_PANE_STATE filters the tree and the pickable rows to the listed
# agent states; ctrl-x cycles that filter inside the switch picker, and the
# cycle file (picker cache dir) wins over the environment for the rest of the
# run. The flat list and the status counts stay unfiltered by design.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

sep=$'\x1f'
stub_tmux   # %3 running (dev), %5 idle (ops); no sidecar
export HOME="$SANDBOX"

# a running-only filter: the dev tree survives with its running pane, ops —
# which has none — disappears entirely
stub_fzf_pick "$SANDBOX/dump-running"
TMUX_FZF_PANE_STATE=running TMUX_FZF_MRU=0 "$PWD/scripts/pane.sh" switch >/dev/null 2>&1
STDIN_R=$(sed -n '/== STDIN/,$p' "$SANDBOX/dump-running" | sed 1d)
assert_contains "running filter keeps the running pane" "dev:2.3" "$STDIN_R"
printf '%s\n' "$STDIN_R" | cut -d"$sep" -f1 | grep -q '^ops' \
    && { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL filtered-out session leaked"; } \
    || { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   filtered-out session disappears"; }

# an idle-only filter flips it: ops survives, dev disappears
stub_fzf_pick "$SANDBOX/dump-idle"
TMUX_FZF_PANE_STATE=idle TMUX_FZF_MRU=0 "$PWD/scripts/pane.sh" switch >/dev/null 2>&1
STDIN_I=$(sed -n '/== STDIN/,$p' "$SANDBOX/dump-idle" | sed 1d)
assert_contains "idle filter keeps the idle pane" "ops:0.1" "$STDIN_I"
printf '%s\n' "$STDIN_I" | cut -d"$sep" -f1 | grep -q '^dev' \
    && { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL filtered-out session leaked"; } \
    || { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the other filter direction holds"; }

# the switch picker carries the ctrl-x cycle bind and says so in its header
stub_fzf_pick "$SANDBOX/dump-cycle"
TMUX_FZF_MRU=0 "$PWD/scripts/pane.sh" switch >/dev/null 2>&1
ARGV_C=$(sed -n '/== ARGV/,/== ENV/p' "$SANDBOX/dump-cycle")
assert_contains "ctrl-x cycles the state filter" "ctrl-x:reload" "$ARGV_C"
assert_contains "the header teaches the cycle key" "ctrl-x: filter by agent state" "$ARGV_C"

# the cycle mode advances the filter one stop per press and re-renders with it
pc="$SANDBOX/pc"; mkdir -p "$pc"
export TMUX_FZF_PANE_CACHE="$pc"
"$REPO_ROOT/scripts/.pane-render" refresh >/dev/null 2>&1   # baseline: everything
assert_contains "unfiltered tree has both sessions" "ops" "$(cat "$pc/tree")"
"$REPO_ROOT/scripts/.pane-render" cycle >/dev/null 2>&1
assert_eq "first cycle selects ask" "ask" "$(cat "$pc/state_filter")"
out=$(TMUX_FZF_PANE_CACHE="$pc" "$REPO_ROOT/scripts/.pane-render" refresh)
rows=$(printf '%s\n' "$out" | grep -v '^$' | cut -d"$sep" -f1)
assert_eq "the ask filter leaves only the cancel row" "[cancel]" "$rows"
"$REPO_ROOT/scripts/.pane-render" cycle >/dev/null 2>&1
assert_eq "second cycle selects running" "running" "$(cat "$pc/state_filter")"
out=$("$REPO_ROOT/scripts/.pane-render" refresh)
assert_contains "the running filter keeps the running pane" "dev:2.3" "$out"
printf '%s\n' "$out" | grep -q 'ops' \
    && { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL filtered-out session leaked"; } \
    || { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the cycle re-renders filtered"; }
# walk the rest of the cycle: done → idle → dead → all, then it wraps
i=0
while [ $i -lt 4 ]; do "$REPO_ROOT/scripts/.pane-render" cycle >/dev/null 2>&1; i=$((i+1)); done
assert_eq "the cycle wraps back to all" "" "$(cat "$pc/state_filter")"
"$REPO_ROOT/scripts/.pane-render" cycle >/dev/null 2>&1
assert_eq "and past all starts again at ask" "ask" "$(cat "$pc/state_filter")"
unset TMUX_FZF_PANE_CACHE

finish "state-filter.t.sh"