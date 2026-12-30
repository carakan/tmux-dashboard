#!/usr/bin/env bash
# Title hints (fleet's title rules, the fast path): the renderers read
# #{pane_title} — the new field 14 — before the capture heuristic. A title
# containing "Action Required" reads ask; a title starting with a braille
# spinner frame followed by a space reads running. The hint publishes no
# detail; a fresh sidecar and the transcript adapter still outrank it, and
# an ordinary title falls through to the capture heuristic unchanged. A
# frozen title still reads running: the rotation check is a capture test
# and the title hint is not one (the stuck check still applies to a
# title-derived running). Every scenario runs through both halves:
# TMUX_FZF_NO_RUST=1 (bash) and, when the binary is built, the rust
# snapshot.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

sep=$'\x1f'
stub_tmux
export HOME="$SANDBOX"
export TMUX_FZF_DIR="$REPO_ROOT"
export TMUX_FZF_PANE_CACHE="$SANDBOX/pc"
export TMUX_FZF_MRU=0
export STUB_TMUX_LOG="$SANDBOX/tmux.log"
mkdir -p "$TMUX_FZF_PANE_CACHE"
TAS="$HOME/.cache/tmux-agent-status"

state_of() { # state_of <pane-id> — the pane's state from the agents contract
    "$REPO_ROOT/scripts/.pane-render" agents 2>/dev/null |
        awk -F"$sep" -v p="$1" '$1 == p { print $5 }'
}

# check_state <name> <pane> <expected> — every scenario asserts through the
# bash half and, when the binary is built, the rust half.
RUST_BIN="$REPO_ROOT/rust/tmfzf-board/target/release/tmfzf-board"
check_state() {
    local name="$1" pane="$2" want="$3" got
    got="$(TMUX_FZF_NO_RUST=1 state_of "$pane")"
    assert_eq "$name [bash]" "$want" "$got"
    if [ -x "$RUST_BIN" ]; then
        got="$(state_of "$pane")"
        assert_eq "$name [rust]" "$want" "$got"
    fi
}

# reset_fix — a clean slate per scenario: the sidecar, the persistent
# capture/CPU samples that could prove (or fake) rotation or idleness, and
# the first-observation markers.
reset_fix() {
    rm -f "$TAS/panes"/*.status "$TAS/parked"/* "$TAS/wait"/* 2>/dev/null
    rm -rf "$XDG_CACHE_HOME/tmux-fzf/cap" "$XDG_CACHE_HOME/tmux-fzf/stuck" \
        "$TMUX_FZF_PANE_CACHE/finished"
}

# 1. "Action Required" in the title reads ask — and the hint beats the
#    capture: %3's stock capture is a rotating spinner, which alone would
#    read running.
reset_fix
STUB_PANE_TITLE_3='Action Required - codex' \
    check_state "an Action Required title reads ask" %3 ask

# 2. a braille spinner frame at the start of the title reads running —
#    %5's capture is empty, so the hint alone carries the state.
reset_fix
STUB_PANE_TITLE_5='⠋ something' \
    check_state "a braille-prefixed title reads running" %5 running

# A frozen title still reads running on a second render: the title hint is
# not a capture rotation test, so nothing demotes it — the tradeoff is that
# a title frozen over a finished turn keeps reading running until the agent
# renames the pane. The stuck check still applies to a title-derived
# running, exactly as it does to a capture-derived one.
got="$(STUB_PANE_TITLE_5='⠋ something' TMUX_FZF_NO_RUST=1 state_of %5)"
assert_eq "a frozen title still reads running [bash]" running "$got"
if [ -x "$RUST_BIN" ]; then
    got="$(STUB_PANE_TITLE_5='⠋ something' state_of %5)"
    assert_eq "a frozen title still reads running [rust]" running "$got"
fi

# 3. an ordinary title is no hint: the pane falls through to the capture
#    heuristic — %5 (agent, empty capture, old output) reads ready, and a
#    plain shell pane stays stateless.
reset_fix
STUB_PANE_TITLE_5='node' \
    check_state "an ordinary title falls through to ready" %5 ready
STUB_PANE_TITLE_0='zsh' \
    check_state "an ordinary title leaves a shell pane stateless" %0 ""

# 4. a fresh sidecar still outranks the title: a sidecar done on an
#    Action Required title reads done, not ask.
reset_fix
mkdir -p "$TAS/panes"
printf 'done\n' > "$TAS/panes/dev_%3.status"
STUB_PANE_TITLE_3='Action Required - codex' \
    check_state "a fresh sidecar done outranks the title" %3 done

# 5. the list-panes format now asks tmux for #{pane_title} (both halves
#    logged their call above).
assert_contains "the snapshot asks tmux for pane_title" "pane_title" \
    "$(cat "$STUB_TMUX_LOG")"

# 6. both halves agree on the titled rows: the snapshot parity dump with
#    the hints live (STUB_LAST_OUT pinned so the done window cannot straddle
#    the two runs — the same trick rust.t.sh uses).
reset_fix
export STUB_PANE_TITLE_3='Action Required - codex'
export STUB_PANE_TITLE_5='⠋ idle'
export STUB_LAST_OUT=$(( $(date +%s) - 30 ))
for attempt in 1 2 3 4 5; do
    a="$(TMUX_FZF_NO_RUST=1 "$REPO_ROOT/scripts/.pane-render" snapdump 2>/dev/null || true)"
    b="$("$REPO_ROOT/scripts/.pane-render" snapdump 2>/dev/null || true)"
    [ "$a" = "$b" ] && break
done
assert_eq "snapshot parity with title hints" "$a" "$b"
unset STUB_PANE_TITLE_3 STUB_PANE_TITLE_5 STUB_LAST_OUT

finish "title-hints.t.sh"
