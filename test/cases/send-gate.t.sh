#!/usr/bin/env bash
# agent-hub.sh send is gated by the agents contract: the pane must be a live
# agent (contract field 1), and a live agent sitting on ask, stuck or running
# refuses the send unless TMUX_FZF_SEND_FORCE=1 — the contract is the gate,
# and the target is re-validated right before the write, so a pane that dies
# in between takes the text with it. Every case stubs tmux; the pane under
# test is the claude pane %3 (dev:2.3), whose state the sidecar and the CPU
# sample fixtures drive.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

sep=$'\x1f'
stub_tmux
export STUB_TMUX_LOG="$SANDBOX/tmux.log"
# The revalidation probe answers display-message '#{pane_id}'; the stub
# answers STUB_PANE_ID for any target, so pin it to the pane under test.
export STUB_PANE_ID=%3

TAS="$HOME/.cache/tmux-agent-status"
mkdir -p "$TAS/panes"

# try_send <pane> <text> — run the send, record its exit code and stderr
try_send() {
    : > "$STUB_TMUX_LOG"
    ERR_OUT="$("$REPO_ROOT/scripts/agent-hub.sh" send "$1" "$2" 2>&1 >/dev/null)"
    RC_OUT=$?
}

assert_nonzero() { # assert_nonzero <name> <rc>
    [ "$2" -ne 0 ] && { TESTS_PASS=$((TESTS_PASS + 1)); echo "  ok   $1"; } || {
        TESTS_FAIL=$((TESTS_FAIL + 1)); echo "  FAIL $1 (rc=0)"; }
}

assert_no_send() { # assert_no_send <name> — no send-keys reached tmux
    if grep -q "send-keys" "$STUB_TMUX_LOG"; then
        TESTS_FAIL=$((TESTS_FAIL + 1)); echo "  FAIL $1 (send-keys reached tmux)"
    else
        TESTS_PASS=$((TESTS_PASS + 1)); echo "  ok   $1"
    fi
}

# --- ask refuses: a question on screen is not something to type over ------
printf 'ask%swhat should I do next?\n' "$sep" > "$TAS/panes/dev_%3.status"
try_send %3 "go ahead"
assert_nonzero "ask refuses the send" "$RC_OUT"
assert_contains "the refusal names the state" "agent-hub: refusing to send: %3 is ask" "$ERR_OUT"
assert_no_send "a refused send types nothing"

# --- stuck refuses: a hung turn over a rotating spinner -------------------
rm -f "$TAS/panes/dev_%3.status"
rm -f "$XDG_CACHE_HOME/tmux-fzf/stuck/"* "$XDG_CACHE_HOME/tmux-fzf/cap/%3" 2>/dev/null
# two renders: the first plants the CPU sample, the second judges it stuck
STUB_PS_CPU="0:00.00" TMUX_FZF_STUCK_SECS=0 \
    "$REPO_ROOT/scripts/.pane-render" agents >/dev/null 2>&1
export STUB_PS_CPU="0:00.00" TMUX_FZF_STUCK_SECS=0
try_send %3 "go ahead"
unset STUB_PS_CPU TMUX_FZF_STUCK_SECS
assert_nonzero "stuck refuses the send" "$RC_OUT"
assert_contains "the refusal names the stuck state" "agent-hub: refusing to send: %3 is stuck" "$ERR_OUT"
assert_no_send "a refused send types nothing (stuck)"

# --- running refuses: a turn in flight is not something to interrupt blind --
rm -f "$XDG_CACHE_HOME/tmux-fzf/stuck/"* "$XDG_CACHE_HOME/tmux-fzf/cap/%3" 2>/dev/null
try_send %3 "go ahead"
assert_nonzero "running refuses the send" "$RC_OUT"
assert_contains "the refusal names the running state" "agent-hub: refusing to send: %3 is running" "$ERR_OUT"
assert_no_send "a refused send types nothing (running)"

# --- TMUX_FZF_SEND_FORCE=1 types anyway ------------------------------------
printf 'ask%swhat should I do next?\n' "$sep" > "$TAS/panes/dev_%3.status"
export TMUX_FZF_SEND_FORCE=1
try_send %3 "go ahead"
unset TMUX_FZF_SEND_FORCE
assert_eq "force sends anyway" "0" "$RC_OUT"
assert_contains "the forced send types the text" "send-keys -t %3 -l -- go ahead" "$(cat "$STUB_TMUX_LOG")"
assert_contains "the forced send presses Enter" "send-keys -t %3 Enter" "$(cat "$STUB_TMUX_LOG")"

# --- done, wait and ready send without force -------------------------------
printf 'done\n' > "$TAS/panes/dev_%3.status"
try_send %3 "go ahead"
assert_eq "done sends" "0" "$RC_OUT"
assert_contains "done types the text" "send-keys -t %3 -l -- go ahead" "$(cat "$STUB_TMUX_LOG")"

printf 'wait\n' > "$TAS/panes/dev_%3.status"
try_send %3 "go ahead"
assert_eq "wait sends" "0" "$RC_OUT"
assert_contains "wait types the text" "send-keys -t %3 -l -- go ahead" "$(cat "$STUB_TMUX_LOG")"

# ready: a done sidecar past the done window ages to ready
printf 'done\n' > "$TAS/panes/dev_%3.status"
sleep 1
export TMUX_FZF_DONE_SECS=0
try_send %3 "go ahead"
unset TMUX_FZF_DONE_SECS
assert_eq "ready sends" "0" "$RC_OUT"
assert_contains "ready types the text" "send-keys -t %3 -l -- go ahead" "$(cat "$STUB_TMUX_LOG")"

# --- a non-agent pane and a stranger are refused ---------------------------
rm -f "$TAS/panes/dev_%3.status"
try_send %0 "go ahead"     # the zsh shell pane: not an agent
assert_nonzero "a shell pane refuses the send" "$RC_OUT"
assert_contains "the message names the pane" "agent-hub: pane %0 is not a live agent pane" "$ERR_OUT"
assert_no_send "a non-agent send types nothing"

try_send %9 "go ahead"     # a pane that does not exist at all
assert_nonzero "an unknown pane refuses the send" "$RC_OUT"
assert_contains "the unknown pane message" "agent-hub: pane %9 is not a live agent pane" "$ERR_OUT"
assert_no_send "an unknown pane send types nothing"

# --- a pane that dies between the gate and the write ------------------------
printf 'done\n' > "$TAS/panes/dev_%3.status"   # the gate passes ...
export STUB_PANE_VANISHED=1                    # ... the probe finds it gone
try_send %3 "go ahead"
unset STUB_PANE_VANISHED
assert_nonzero "a vanished pane refuses the send" "$RC_OUT"
assert_contains "the vanished message" "agent-hub: pane %3 vanished before send" "$ERR_OUT"
assert_no_send "a vanished pane send types nothing"

# --- the bash snapshot path gates the same ----------------------------------
# The gate reads whichever snapshot path the renderer uses; the bash path
# (TMUX_FZF_NO_RUST=1) must refuse ask exactly like the rust one.
printf 'ask%swhat should I do next?\n' "$sep" > "$TAS/panes/dev_%3.status"
export TMUX_FZF_NO_RUST=1
try_send %3 "go ahead"
unset TMUX_FZF_NO_RUST
assert_nonzero "the bash snapshot path also refuses ask" "$RC_OUT"
assert_contains "the bash path refusal names the state" "agent-hub: refusing to send: %3 is ask" "$ERR_OUT"
assert_no_send "the bash path refusal types nothing"

# --- the usage error survives the gate --------------------------------------
"$REPO_ROOT/scripts/agent-hub.sh" send %3 2>"$SANDBOX/usage.err"
RC_OUT=$?
assert_nonzero "missing text keeps the usage error" "$RC_OUT"
assert_contains "the usage error" "usage: agent-hub.sh send" "$(cat "$SANDBOX/usage.err")"

finish "send-gate.t.sh"
