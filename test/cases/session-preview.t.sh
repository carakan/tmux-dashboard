#!/usr/bin/env bash
# Tests for scripts/.preview-session — the session picker's preview path (G4):
# .preview-session delegates verbatim to .preview, so the target extraction is
# shared (session header line, bare name, tree line before the unit separator,
# [cancel]/[current]); .envs builds TMUX_FZF_PREVIEW_SESSION_OPTIONS (default
# preview command + the alt-v fullscreen bind; TMUX_FZF_PREVIEW=0 and compact
# clients drop the --preview split but keep the bind); and the session.sh
# pickers actually pass that array to fzf.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

stub_tmux
stub_fzf_pick "$SANDBOX/dump"
export STUB_TMUX_LOG="$SANDBOX/tmux.log"
: > "$STUB_TMUX_LOG"
export HOME="$SANDBOX"
export TMUX_FZF_NO_RUST=1   # raw stub capture: .preview must reach tmux itself

# 1. .preview-session delegates to .preview with the same argument verbatim —
# the target extraction is shared, so a session header line captures the
# session exactly as .preview does, and the stub log names the capture target
line='dev: 2 windows (created Sun Oct 11 18:58:14 2026)'
out_ps=$(TMUX_FZF_NO_RUST=1 "$REPO_ROOT/scripts/.preview-session" "$line")
out_pv=$(TMUX_FZF_NO_RUST=1 "$REPO_ROOT/scripts/.preview" "$line")
assert_eq "the header line captures the same session as .preview" "$out_pv" "$out_ps"
assert_contains "the session header captures its session" "capture-pane -ep -t dev" \
    "$(cat "$STUB_TMUX_LOG")"

# a bare session name captures that session
: > "$STUB_TMUX_LOG"
"$REPO_ROOT/scripts/.preview-session" 'ops' >/dev/null 2>&1
assert_eq "a bare session name captures the session" "capture-pane -ep -t ops" \
    "$(cat "$STUB_TMUX_LOG")"

# a tree-style line resolves to the target BEFORE the unit separator — the
# separator branch of .preview is delegated too, not bypassed
: > "$STUB_TMUX_LOG"
"$REPO_ROOT/scripts/.preview-session" $'ops\x1fops:0.0' >/dev/null 2>&1
assert_eq "a tree line resolves to the target before the separator" \
    "capture-pane -ep -t ops" "$(cat "$STUB_TMUX_LOG")"

# [cancel] and [current] exit 0 with no capture at all
: > "$STUB_TMUX_LOG"
"$REPO_ROOT/scripts/.preview-session" '[cancel]' >/dev/null 2>&1
rc=$?
assert_eq "[cancel] through .preview-session exits 0" "0" "$rc"
assert_eq "[cancel] captures nothing" "" "$(grep 'capture-pane' "$STUB_TMUX_LOG")"
: > "$STUB_TMUX_LOG"
"$REPO_ROOT/scripts/.preview-session" '[current]' >/dev/null 2>&1
rc=$?
assert_eq "[current] through .preview-session exits 0" "0" "$rc"
assert_eq "[current] captures nothing" "" "$(grep 'capture-pane' "$STUB_TMUX_LOG")"

# 2. .envs builds TMUX_FZF_PREVIEW_SESSION_OPTIONS: the session preview
# command first, then the alt-v fullscreen bind
opts=$(TMUX_FZF_CLIENT_WIDTH=200 TMUX_FZF_CLIENT_HEIGHT=50 \
    bash -c '. "'"$REPO_ROOT"'/scripts/.envs"; printf "%s\n" "${TMUX_FZF_PREVIEW_SESSION_OPTIONS[@]}"')
assert_eq "the default session array starts with the preview command" \
"--preview
$REPO_ROOT/scripts/.preview-session {}" "$(printf '%s\n' "$opts" | head -2)"
assert_contains "the default session array keeps the alt-v bind" \
    "alt-v:execute-silent($REPO_ROOT/scripts/.preview-full {})" "$opts"

# TMUX_FZF_PREVIEW=0: only the alt-v bind stays — the bind is the compact
# client's only preview, so it survives the split going away
opts=$(TMUX_FZF_PREVIEW=0 \
    bash -c '. "'"$REPO_ROOT"'/scripts/.envs"; printf "%s\n" "${TMUX_FZF_PREVIEW_SESSION_OPTIONS[@]}"')
assert_eq "PREVIEW=0 leaves only the alt-v bind in the session array" \
"--bind
alt-v:execute-silent($REPO_ROOT/scripts/.preview-full {})" "$opts"
case "$opts" in
    *--preview*) TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL PREVIEW=0 kept --preview in the session array" ;;
    *) TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   PREVIEW=0 drops --preview from the session array" ;;
esac

# a compact client (100x25: too narrow AND too short) forces the preview off
# even though TMUX_FZF_PREVIEW was never set
opts=$(TMUX_FZF_CLIENT_WIDTH=100 TMUX_FZF_CLIENT_HEIGHT=25 \
    bash -c '. "'"$REPO_ROOT"'/scripts/.envs"; printf "%s\n" "${TMUX_FZF_PREVIEW_SESSION_OPTIONS[@]}"')
case "$opts" in
    *--preview*) TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL a compact client kept --preview in the session array" ;;
    *) TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   a compact client drops --preview from the session array" ;;
esac

# 3. the session.sh pickers pass the array to fzf: the recorded ARGV carries
# the session preview command (the fzf stub answers [cancel], so the pickers
# stop right after the pick and the dump holds that one fzf invocation)
argv_of() { sed -n '/^== ARGV$/,/^== ENV$/p' "$1" | sed '1d;$d'; }
export STUB_FZF_PICK_GREP='^\[cancel\]$'

"$REPO_ROOT/scripts/session.sh" switch >/dev/null 2>&1
argv=$(argv_of "$SANDBOX/dump")
assert_contains "the switch picker passes --preview" "<--preview>" "$argv"
assert_contains "the switch picker passes the session preview command" \
    "<$REPO_ROOT/scripts/.preview-session {}>" "$argv"

# the non-switch picker (link) passes the same array
"$REPO_ROOT/scripts/session.sh" link >/dev/null 2>&1
argv=$(argv_of "$SANDBOX/dump")
assert_contains "the link picker passes the session preview command" \
    "<$REPO_ROOT/scripts/.preview-session {}>" "$argv"

# TMUX_FZF_PREVIEW=0: no --preview in the picker argv, but the alt-v bind
# survives into it
TMUX_FZF_PREVIEW=0 "$REPO_ROOT/scripts/session.sh" switch >/dev/null 2>&1
argv=$(argv_of "$SANDBOX/dump")
case "$argv" in
    *--preview*) TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL PREVIEW=0 kept --preview in the picker argv" ;;
    *) TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   PREVIEW=0 drops --preview from the picker argv" ;;
esac
assert_contains "PREVIEW=0 keeps the alt-v bind in the picker argv" \
    "alt-v:execute-silent(" "$argv"

finish "preview-session.sh"