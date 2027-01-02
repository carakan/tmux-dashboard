#!/usr/bin/env bash
# TMUX_FZF_PANE_STATE filters the tree and the pickable rows to the listed
# agent states; ctrl-x cycles that filter inside the switch picker, and the
# cycle file (picker cache dir) wins over the environment for the rest of the
# run. The flat list and the status counts stay unfiltered by design.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

sep=$'\x1f'
stub_tmux   # %3 running (dev), %5 ready (ops); no sidecar
export HOME="$SANDBOX"
# PERF-2: %4's frozen spinner needs a trusted sample, or a first capture with
# a busy token reads running provisionally and ops leaks into the running
# filter
cap_seed %4 '⣾' 5 "⣾ thinking"$'\n'"esc to interrupt"

# a running-only filter: the dev tree survives with its running pane, ops —
# which has none — disappears entirely
stub_fzf_pick "$SANDBOX/dump-running"
# PERF-1: the picker seeds from the persistent cache — render it with the
# same filter the open would have used.
seed_picker_cache TMUX_FZF_PANE_STATE=running TMUX_FZF_MRU=0
TMUX_FZF_PANE_STATE=running TMUX_FZF_MRU=0 "$PWD/scripts/pane.sh" switch >/dev/null 2>&1
STDIN_R=$(sed -n '/== STDIN/,$p' "$SANDBOX/dump-running" | sed 1d)
assert_contains "running filter keeps the running pane" "dev:2.3" "$STDIN_R"
printf '%s\n' "$STDIN_R" | cut -d"$sep" -f1 | grep -q '^ops' \
    && { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL filtered-out session leaked"; } \
    || { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   filtered-out session disappears"; }

# a ready-only filter flips it: ops survives, dev disappears
stub_fzf_pick "$SANDBOX/dump-ready"
seed_picker_cache TMUX_FZF_PANE_STATE=ready TMUX_FZF_MRU=0
TMUX_FZF_PANE_STATE=ready TMUX_FZF_MRU=0 "$PWD/scripts/pane.sh" switch >/dev/null 2>&1
STDIN_I=$(sed -n '/== STDIN/,$p' "$SANDBOX/dump-ready" | sed 1d)
assert_contains "ready filter keeps the ready pane" "ops:0.1" "$STDIN_I"
printf '%s\n' "$STDIN_I" | cut -d"$sep" -f1 | grep -q '^dev' \
    && { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL filtered-out session leaked"; } \
    || { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the other filter direction holds"; }

# the switch picker carries the ctrl-x cycle bind and says so in its header
stub_fzf_pick "$SANDBOX/dump-cycle"
seed_picker_cache TMUX_FZF_MRU=0
TMUX_FZF_MRU=0 "$PWD/scripts/pane.sh" switch >/dev/null 2>&1
ARGV_C=$(sed -n '/== ARGV/,/== ENV/p' "$SANDBOX/dump-cycle")
assert_contains "ctrl-x cycles the state filter" "ctrl-x:execute-silent(" "$ARGV_C"
assert_contains "ctrl-x re-renders the list it just filtered" "+reload(" "$ARGV_C"
assert_contains "ctrl-x rebuilds the header from the new state" "+transform-header(" "$ARGV_C"
assert_contains "the header teaches the cycle key" "ctrl-x: filter by agent state (all)" "$ARGV_C"

# the cycle mode advances the filter one stop per press and re-renders with it
pc="$SANDBOX/pc"; mkdir -p "$pc"
export TMUX_FZF_PANE_CACHE="$pc"
"$REPO_ROOT/scripts/.pane-render" refresh >/dev/null 2>&1   # baseline: everything
assert_contains "unfiltered tree has both sessions" "ops" "$(cat "$pc/tree")"
# the cycle walks every state the renderer can draw — attention first, same
# order as the status segment: stuck → ask → running → done → ready → wait →
# parked → dead → all — and re-renders with each stop
"$REPO_ROOT/scripts/.pane-render" cycle >/dev/null 2>&1
assert_eq "first cycle selects stuck" "stuck" "$(cat "$pc/state_filter")"
out=$(TMUX_FZF_PANE_CACHE="$pc" "$REPO_ROOT/scripts/.pane-render" refresh)
rows=$(printf '%s\n' "$out" | grep -v '^$' | cut -d"$sep" -f1)
assert_eq "the stuck filter leaves only the cancel row" "[cancel]" "$rows"
"$REPO_ROOT/scripts/.pane-render" cycle >/dev/null 2>&1
assert_eq "second cycle selects ask" "ask" "$(cat "$pc/state_filter")"
out=$("$REPO_ROOT/scripts/.pane-render" refresh)
rows=$(printf '%s\n' "$out" | grep -v '^$' | cut -d"$sep" -f1)
assert_eq "the ask filter leaves only the cancel row" "[cancel]" "$rows"
"$REPO_ROOT/scripts/.pane-render" cycle >/dev/null 2>&1
assert_eq "third cycle selects running" "running" "$(cat "$pc/state_filter")"
out=$("$REPO_ROOT/scripts/.pane-render" refresh)
assert_contains "the running filter keeps the running pane" "dev:2.3" "$out"
printf '%s\n' "$out" | grep -q 'ops' \
    && { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL filtered-out session leaked"; } \
    || { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the cycle re-renders filtered"; }
for st in done ready wait parked dead; do
    "$REPO_ROOT/scripts/.pane-render" cycle >/dev/null 2>&1
    assert_eq "cycle reaches $st" "$st" "$(cat "$pc/state_filter")"
done
"$REPO_ROOT/scripts/.pane-render" cycle >/dev/null 2>&1
assert_eq "the cycle wraps back to all" "" "$(cat "$pc/state_filter")"
"$REPO_ROOT/scripts/.pane-render" cycle >/dev/null 2>&1
assert_eq "and past all starts again at stuck" "stuck" "$(cat "$pc/state_filter")"

# the header mode names the active filter, and the join header stays the
# multi-select title without a filter key (join does not reload on typing)
HDR=$("$REPO_ROOT/scripts/.pane-render" header switch)
assert_contains "header names the active filter" "ctrl-x: filter by agent state (stuck)" "$HDR"
HDR_J=$("$REPO_ROOT/scripts/.pane-render" header join)
assert_contains "join header keeps the multi-select title" "Select target pane(s). Press TAB to mark multiple items." "$HDR_J"
printf '%s\n' "$HDR_J" | grep -q 'ctrl-x:' \
    && { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL join header advertises a filter key it does not have"; } \
    || { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   join header has no filter key"; }
unset TMUX_FZF_PANE_CACHE

finish "state-filter.t.sh"