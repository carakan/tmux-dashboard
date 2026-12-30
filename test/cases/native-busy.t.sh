#!/usr/bin/env bash
# Native process states and the ssh label: a pane with no agent whose
# foreground command is not a shell reads running with the static native
# process glyph (the spinner belongs to agent turns) and counts in the
# session header next to the agent counts, while a shell at its prompt stays
# stateless; a pane mid-ssh shows "ssh <host>" — the destination parsed from
# the ssh process under the pane's root — and the agents contract stays
# agent-only, so the native panes never appear in it.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

sep=$'\x1f'
RUN="$(printf '\033[1;33m⣽\033[0m')"
NAT="$(printf '\033[34m\033[0m')"
stub_tmux
export HOME="$SANDBOX"   # no real sidecar leaks in

# --- the native glyph on a non-agent, non-shell pane -------------------------
# the default fixture runs vim (%1) and htop (%2) on non-agent panes: both
# read running with the static native glyph, the zsh pane (%0) at its prompt
# reads nothing, the agent pane (claude %3) keeps the spinner, and the dev
# session header counts them apart: ⣽ 1 (agent) and  2 (native processes)
out=$("$REPO_ROOT/scripts/.pane-render" refresh 2>/dev/null)
line=$(printf '%s\n' "$out" | grep 'htop' | head -1)
assert_contains "a non-shell pane renders the native glyph" "htop $NAT" "$line"
case "$line" in
    *"$RUN"*)
        TESTS_FAIL=$((TESTS_FAIL + 1)); echo "  FAIL a native pane spun like an agent" ;;
    *)
        TESTS_PASS=$((TESTS_PASS + 1)); echo "  ok   a native pane does not spin like an agent" ;;
esac
line=$(printf '%s\n' "$out" | grep 'vim' | head -1)
assert_contains "another non-shell pane renders the native glyph" "vim $NAT" "$line"
line=$(printf '%s\n' "$out" | grep 'claude' | head -1)
assert_contains "an agent pane keeps the spinning glyph" "claude $RUN" "$line"
line=$(printf '%s\n' "$out" | grep 'dev:2.0' | head -1)
case "$line" in
    *"$RUN"* | *"$NAT"* | *"✓"* | *"󰺃"*)
        TESTS_FAIL=$((TESTS_FAIL + 1)); echo "  FAIL the shell at its prompt got a glyph" ;;
    *)
        TESTS_PASS=$((TESTS_PASS + 1)); echo "  ok   the shell at its prompt stays stateless" ;;
esac
line=$(printf '%s\n' "$out" | grep '▸ dev' | head -1)
assert_contains "the session header counts agents and native processes apart" \
    "$(printf '\033[1m▸ dev\033[0m \033[1;33m⣽ 1\033[0m \033[34m 2\033[0m')" "$line"

# the awk half resolves the same states: one byte-identical flat list
a="$(TMUX_FZF_NO_RUST=1 "$REPO_ROOT/scripts/.pane-render" flat 2>/dev/null)"
b="$("$REPO_ROOT/scripts/.pane-render" flat 2>/dev/null)"
assert_eq "flat list parity on native busy panes" "$a" "$b"
assert_contains "the flat list carries the native glyph" "dev:2.2: htop $NAT" "$a"

# the legend names the native glyph next to the agent spinner
LC="$SANDBOX/lcache"
mkdir -p "$LC"
TMUX_FZF_PANE_CACHE="$LC" "$REPO_ROOT/scripts/.pane-render" refresh >/dev/null 2>&1
hdr="$(TMUX_FZF_PANE_CACHE="$LC" "$REPO_ROOT/scripts/.pane-render" header switch 2>/dev/null)"
assert_contains "legend explains the native glyph" "$(printf '\033[34m\033[0m native')" "$hdr"
assert_contains "legend explains the agent spinner" "$(printf '\033[1;33m⣽\033[0m busy')" "$hdr"
rm -rf "$LC"

# the native glyph is re-skinnable on its own, without touching the spinner
out=$(TMUX_FZF_GLYPH_NATIVE='P' "$REPO_ROOT/scripts/.pane-render" refresh 2>/dev/null)
line=$(printf '%s\n' "$out" | grep 'htop' | head -1)
assert_contains "TMUX_FZF_GLYPH_NATIVE re-skins the native pane" "htop $(printf '\033[34mP\033[0m')" "$line"
line=$(printf '%s\n' "$out" | grep 'claude' | head -1)
assert_contains "re-skinning the native glyph leaves the agent spinner alone" "claude $RUN" "$line"

# and its color is re-skinnable without touching the agent running color
out=$(TMUX_FZF_COLOR_NATIVE='35' "$REPO_ROOT/scripts/.pane-render" refresh 2>/dev/null)
line=$(printf '%s\n' "$out" | grep 'htop' | head -1)
assert_contains "TMUX_FZF_COLOR_NATIVE re-skins the native pane color" "htop $(printf '\033[35m\033[0m')" "$line"
line=$(printf '%s\n' "$out" | grep 'claude' | head -1)
assert_contains "re-skinning the native color leaves the agent spinner color alone" "claude $RUN" "$line"

# --- the ssh destination label ------------------------------------------------
# STUB_SSH_PANE adds a pane whose root runs "ssh macbook" under its shell:
# the row shows "ssh macbook" with the native glyph, and the bare "ssh · "
# prefix is gone (the label replaced it, not duplicated it)
export STUB_SSH_PANE=1
out=$("$REPO_ROOT/scripts/.pane-render" refresh 2>/dev/null)
line=$(printf '%s\n' "$out" | grep 'dev:2.6' | head -1)
assert_contains "the ssh pane shows its destination" "ssh macbook $NAT" "$line"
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
assert_contains "options skip to the destination" "ssh user@host $NAT" "$line"

# an ssh with no destination in its argv keeps the plain label
export STUB_SSH_CMD="ssh"
out=$("$REPO_ROOT/scripts/.pane-render" refresh 2>/dev/null)
line=$(printf '%s\n' "$out" | grep 'dev:2.6' | head -1)
assert_contains "a destination-less ssh keeps the plain label" "ssh $NAT" "$line"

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
# ssh) carry the native glyph on the board but must not inflate the agent
# counts nor borrow the spinner
seg=$("$REPO_ROOT/scripts/.pane-render" status 2>/dev/null)
assert_contains "the status segment stays agent-only" \
    "$(printf '\033[1;33m⣽ 1\033[0m')" "$seg"
case "$seg" in
    *""*)
        TESTS_FAIL=$((TESTS_FAIL + 1)); echo "  FAIL the status segment counted a native process" ;;
    *)
        TESTS_PASS=$((TESTS_PASS + 1)); echo "  ok   the status segment shows no native glyph" ;;
esac
seg_b="$("$REPO_ROOT/scripts/.pane-render" status 2>/dev/null)" # rust path
seg_a="$(TMUX_FZF_NO_RUST=1 "$REPO_ROOT/scripts/.pane-render" status 2>/dev/null)"
assert_eq "status segment parity rust vs awk with native panes" "$seg_a" "$seg_b"

finish "native-busy.t.sh"
