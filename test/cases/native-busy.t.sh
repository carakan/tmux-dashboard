#!/usr/bin/env bash
# Native process states and the ssh label: a pane with no agent whose
# foreground command is not a shell reads the busy spinner and counts in the
# session header, while a shell at its prompt stays stateless; a pane
# mid-ssh shows "ssh <host>" — the destination parsed from the ssh process
# under the pane's root — and the agents contract stays agent-only, so the
# native panes never appear in it.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

sep=$'\x1f'
RUN="$(printf '\033[1;33m⣽\033[0m')"
stub_tmux
export HOME="$SANDBOX"   # no real sidecar leaks in

# --- the busy spinner on a non-agent, non-shell pane --------------------------
# the default fixture runs vim (%1) and htop (%2) on non-agent panes: both
# read running, the zsh pane (%0) at its prompt reads nothing, and the dev
# session header counts the three busy panes (vim, htop and the agent)
out=$("$REPO_ROOT/scripts/.pane-render" refresh 2>/dev/null)
line=$(printf '%s\n' "$out" | grep 'htop' | head -1)
assert_contains "a non-shell pane renders the busy glyph" "htop $RUN" "$line"
line=$(printf '%s\n' "$out" | grep 'vim' | head -1)
assert_contains "another non-shell pane renders the busy glyph" "vim $RUN" "$line"
line=$(printf '%s\n' "$out" | grep 'dev:2.0' | head -1)
case "$line" in
    *"$RUN"* | *"✓"* | *"󰐊"*)
        TESTS_FAIL=$((TESTS_FAIL + 1)); echo "  FAIL the shell at its prompt got a glyph" ;;
    *)
        TESTS_PASS=$((TESTS_PASS + 1)); echo "  ok   the shell at its prompt stays stateless" ;;
esac
line=$(printf '%s\n' "$out" | grep '▸ dev' | head -1)
assert_contains "the session header counts native busy panes" \
    "$(printf '\033[1m▸ dev\033[0m \033[1;33m⣽ 3\033[0m')" "$line"

# the awk half resolves the same states: one byte-identical flat list
a="$(TMUX_FZF_NO_RUST=1 "$REPO_ROOT/scripts/.pane-render" flat 2>/dev/null)"
b="$("$REPO_ROOT/scripts/.pane-render" flat 2>/dev/null)"
assert_eq "flat list parity on native busy panes" "$a" "$b"

# --- the ssh destination label ------------------------------------------------
# STUB_SSH_PANE adds a pane whose root runs "ssh macbook" under its shell:
# the row shows "ssh macbook" with the busy glyph, and the bare "ssh · "
# prefix is gone (the label replaced it, not duplicated it)
export STUB_SSH_PANE=1
out=$("$REPO_ROOT/scripts/.pane-render" refresh 2>/dev/null)
line=$(printf '%s\n' "$out" | grep 'dev:2.6' | head -1)
assert_contains "the ssh pane shows its destination" "ssh macbook $RUN" "$line"
case "$line" in
    *"ssh · "*)
        TESTS_FAIL=$((TESTS_FAIL + 1)); echo "  FAIL the ssh pane kept the bare label" ;;
    *)
        TESTS_PASS=$((TESTS_PASS + 1)); echo "  ok   the destination replaces the bare ssh label" ;;
esac

# an ssh with options: the value-taking option skips its value and the
# destination is the first non-option argument
export STUB_SSH_CMD="ssh -p 2222 user@host"
out=$("$REPO_ROOT/scripts/.pane-render" refresh 2>/dev/null)
line=$(printf '%s\n' "$out" | grep 'dev:2.6' | head -1)
assert_contains "options skip to the destination" "ssh user@host $RUN" "$line"

# an ssh with no destination in its argv keeps the plain label
export STUB_SSH_CMD="ssh"
out=$("$REPO_ROOT/scripts/.pane-render" refresh 2>/dev/null)
line=$(printf '%s\n' "$out" | grep 'dev:2.6' | head -1)
assert_contains "a destination-less ssh keeps the plain label" "ssh $RUN" "$line"

# both halves label the pane the same way
unset STUB_SSH_CMD
a="$(TMUX_FZF_NO_RUST=1 "$REPO_ROOT/scripts/.pane-render" flat 2>/dev/null)"
b="$("$REPO_ROOT/scripts/.pane-render" flat 2>/dev/null)"
assert_eq "flat list parity on the ssh pane" "$a" "$b"

# --- the agents contract stays agent-only -------------------------------------
# the native panes (vim, htop, ssh) carry a running state but no agent: the
# contract lists the agent panes only, in pane order
agents=$("$REPO_ROOT/scripts/.pane-render" agents 2>/dev/null)
assert_eq "the agents contract excludes native panes" "%3 %5 %4" \
    "$(printf '%s\n' "$agents" | cut -d"$sep" -f1 | paste -sd' ' -)"
# the status segment stays agent-only: the native busy panes (vim, htop,
# ssh) carry a spinner on the board but must not inflate the agent counts
seg=$("$REPO_ROOT/scripts/.pane-render" status 2>/dev/null)
assert_contains "the status segment stays agent-only" \
    "$(printf '\033[1;33m⣽ 1\033[0m')" "$seg"
seg_b="$("$REPO_ROOT/scripts/.pane-render" status 2>/dev/null)" # rust path
seg_a="$(TMUX_FZF_NO_RUST=1 "$REPO_ROOT/scripts/.pane-render" status 2>/dev/null)"
assert_eq "status segment parity rust vs awk with native panes" "$seg_a" "$seg_b"

finish "native-busy.t.sh"