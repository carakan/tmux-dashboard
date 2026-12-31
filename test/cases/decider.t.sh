#!/usr/bin/env bash
# The decider (P0-10B): a read-only, goal-aware consult for an open
# structured decision. Builds a prompt from the session goal, the question,
# the numbered options and the risk class; runs TMUX_FZF_DECIDER_CMD (prompt
# on stdin) or `claude -p`; validates `OPTION: <n>` (or a bare number) against
# the option count; prints the choice and reason without sending unless
# --send is given; --send answers through `agent-hub.sh decision answer`, and
# high risk needs --force (or TMUX_FZF_DECIDER_FORCE=1). Also the per-session
# goal store (agent-hub.sh goal set|show|clear).
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

stub_tmux
export HOME="$SANDBOX"
export STUB_TMUX_LOG="$SANDBOX/tmux.log"
DEC="$REPO_ROOT/scripts/decider.sh"
HUB="$REPO_ROOT/scripts/agent-hub.sh"
TAS="$HOME/.cache/tmux-agent-status/panes"
CACHE="$XDG_CACHE_HOME/tmux-fzf"
US=$(printf '\037')
mkdir -p "$TAS" "$CACHE"

export STUB_DECIDER_ARGS="$SANDBOX/claude.args"
export STUB_DECIDER_REPLY=$'OPTION: 2\nOpen PR keeps main clean.'
cat > "$STUB_BIN/claude" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_DECIDER_ARGS"
[ -n "${STUB_DECIDER_SLEEP:-}" ] && sleep "$STUB_DECIDER_SLEEP"
printf '%s\n' "$STUB_DECIDER_REPLY"
STUB
chmod +x "$STUB_BIN/claude"

portable_ago() {
    if date -v-1S +%Y >/dev/null 2>&1; then date -v-"$1"S +%Y%m%d%H%M.%S
    else date -d "$1 seconds ago" +%Y%m%d%H%M.%S; fi
}

# the decision fixture: two options (2 has a distinct send text)
write_dec() { # write_dec <risk>
    printf '{"id":"d1","question":"Push to main?","risk":"%s","options":[{"label":"Yes, push","send":"y"},{"label":"Open PR","send":"n"}]}\n' "$1" \
        > "$TAS/dev_%3.decision"
}
dec_reset() {
    rm -f "$TAS"/*.decision "$CACHE/decisions.log" "$STUB_DECIDER_ARGS"
    rm -rf "$CACHE/ack" "$CACHE/goals"
    : > "$STUB_TMUX_LOG"
}

# --- 1. goal store: set (stdin), show, clear — per session -----------------
dec_reset
out="$("$HUB" goal set %3 <<< "Ship the structured-decisions backlog.")"
assert_contains "goal set prints the goal file" "goals/dev" "$out"
assert_eq "goal show returns the text" "Ship the structured-decisions backlog." "$("$HUB" goal show %3 2>/dev/null)"
STUB_SESSION_NAME=ops "$HUB" goal show %3 >/dev/null 2>&1
[ $? -ne 0 ] \
    && { TESTS_PASS=$((TESTS_PASS + 1)); echo "  ok   the goal is per session"; } \
    || { TESTS_FAIL=$((TESTS_FAIL + 1)); echo "  FAIL another session saw the goal"; }
"$HUB" goal clear %3 >/dev/null 2>&1
"$HUB" goal show %3 >/dev/null 2>&1
[ $? -ne 0 ] \
    && { TESTS_PASS=$((TESTS_PASS + 1)); echo "  ok   goal clear removes it"; } \
    || { TESTS_FAIL=$((TESTS_FAIL + 1)); echo "  FAIL goal clear left the goal"; }

# --- 2. read-only consult: prompt contents, validated answer, nothing sent --
dec_reset
write_dec low
"$HUB" goal set %3 <<< "Never push to main; open a PR." >/dev/null 2>&1
out="$("$DEC" %3 2>/dev/null)"; rc=$?
assert_eq "the decider exits 0" "0" "$rc"
prompt="$(cat "$STUB_DECIDER_ARGS" 2>/dev/null)"
assert_contains "the prompt carries the goal" "Never push to main; open a PR." "$prompt"
assert_contains "the prompt carries the question" "Push to main?" "$prompt"
assert_contains "the prompt lists option 1" "1) Yes, push" "$prompt"
assert_contains "the prompt lists option 2" "2) Open PR" "$prompt"
assert_contains "the prompt carries the risk class" "Risk: low" "$prompt"
assert_contains "the prompt asks for OPTION:" "OPTION: <number>" "$prompt"
case "$out" in *"option: 2) Open PR"*) TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the summary names the chosen option" ;;
    *) TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the summary missed the option: $out" ;; esac
case "$out" in *"question: Push to main?"*) TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the summary names the question" ;;
    *) TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the summary missed the question: $out" ;; esac
case "$out" in *"risk: low"*) TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the summary names the risk" ;;
    *) TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the summary missed the risk: $out" ;; esac
case "$out" in *"reason: Open PR keeps main clean."*) TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the summary carries the reason line" ;;
    *) TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the summary missed the reason: $out" ;; esac
case "$out" in *"not sent"*) TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the read-only run says not sent" ;;
    *) TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the read-only run did not say not sent: $out" ;; esac
grep -q "send-keys" "$STUB_TMUX_LOG" \
    && { TESTS_FAIL=$((TESTS_FAIL + 1)); echo "  FAIL the read-only decider sent keys"; } \
    || { TESTS_PASS=$((TESTS_PASS + 1)); echo "  ok   the read-only decider sends nothing"; }
[ -f "$TAS/dev_%3.decision" ] \
    && { TESTS_PASS=$((TESTS_PASS + 1)); echo "  ok   the read-only decider keeps the decision"; } \
    || { TESTS_FAIL=$((TESTS_FAIL + 1)); echo "  FAIL the read-only decider removed the decision"; }

# a bare integer reply is accepted too
export STUB_DECIDER_REPLY="1"
out="$("$DEC" %3 2>/dev/null)"
case "$out" in *"option: 1) Yes, push (send: y)"*) TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   a bare integer reply validates and shows the send text" ;;
    *) TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL a bare integer reply was not accepted: $out" ;; esac
export STUB_DECIDER_REPLY=$'OPTION: 2\nOpen PR keeps main clean.'

# --- 3. --send answers through decision answer (low/medium risk) -----------
dec_reset
write_dec medium
out="$("$DEC" %3 --send 2>/dev/null)"; rc=$?
assert_eq "--send exits 0" "0" "$rc"
assert_contains "--send types the option's send text" "send-keys -t %3 -l -- n" "$(cat "$STUB_TMUX_LOG")"
assert_contains "--send presses Enter" "send-keys -t %3 Enter" "$(cat "$STUB_TMUX_LOG")"
assert_contains "--send logs the answer" "Open PR" "$(cat "$CACHE/decisions.log" 2>/dev/null)"
[ -f "$CACHE/ack/%3" ] \
    && { TESTS_PASS=$((TESTS_PASS + 1)); echo "  ok   --send acks the pane"; } \
    || { TESTS_FAIL=$((TESTS_FAIL + 1)); echo "  FAIL --send wrote no ack"; }
[ ! -f "$TAS/dev_%3.decision" ] \
    && { TESTS_PASS=$((TESTS_PASS + 1)); echo "  ok   --send removes the decision"; } \
    || { TESTS_FAIL=$((TESTS_FAIL + 1)); echo "  FAIL --send left the decision"; }
case "$out" in *"sent: Open PR"*) TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   --send confirms the sent label" ;;
    *) TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL --send did not confirm: $out" ;; esac

# --- 4. high risk: --send refused without --force; --force (or env) sends --
dec_reset
write_dec high
out="$("$DEC" %3 --send 2>&1 >/dev/null)"; rc=$?
[ "$rc" -ne 0 ] \
    && { TESTS_PASS=$((TESTS_PASS + 1)); echo "  ok   high risk --send is refused without --force"; } \
    || { TESTS_FAIL=$((TESTS_FAIL + 1)); echo "  FAIL high risk --send went through"; }
assert_contains "the refusal explains the risk" "high-risk" "$out"
grep -q "send-keys" "$STUB_TMUX_LOG" \
    && { TESTS_FAIL=$((TESTS_FAIL + 1)); echo "  FAIL the refused high-risk send typed something"; } \
    || { TESTS_PASS=$((TESTS_PASS + 1)); echo "  ok   the refused high-risk send sends nothing"; }
[ -f "$TAS/dev_%3.decision" ] \
    && { TESTS_PASS=$((TESTS_PASS + 1)); echo "  ok   the refused high-risk send keeps the decision"; } \
    || { TESTS_FAIL=$((TESTS_FAIL + 1)); echo "  FAIL the refused high-risk send removed the decision"; }
"$DEC" %3 --send --force >/dev/null 2>&1; rc=$?
assert_eq "high risk --send --force sends" "0" "$rc"
assert_contains "the forced high-risk send types the text" "send-keys -t %3 -l -- n" "$(cat "$STUB_TMUX_LOG")"

dec_reset
write_dec high
TMUX_FZF_DECIDER_FORCE=1 "$DEC" %3 --send >/dev/null 2>&1; rc=$?
assert_eq "TMUX_FZF_DECIDER_FORCE=1 also allows the high-risk send" "0" "$rc"

# --- 5. invalid responses: no valid option, nothing sent --------------------
for reply in "I think yes." $'OPTION: 9\nOut of range.' $'OPTION: 0\nZero.'; do
    dec_reset
    write_dec low
    export STUB_DECIDER_REPLY="$reply"
    "$DEC" %3 --send >/dev/null 2>&1; rc=$?
    [ "$rc" -ne 0 ] \
        && { TESTS_PASS=$((TESTS_PASS + 1)); echo "  ok   an invalid reply ($(printf '%s' "$reply" | head -1)) is refused"; } \
        || { TESTS_FAIL=$((TESTS_FAIL + 1)); echo "  FAIL an invalid reply was accepted: $reply"; }
    grep -q "send-keys" "$STUB_TMUX_LOG" \
        && { TESTS_FAIL=$((TESTS_FAIL + 1)); echo "  FAIL an invalid reply sent keys"; } \
        || { TESTS_PASS=$((TESTS_PASS + 1)); echo "  ok   an invalid reply sends nothing"; }
done
dec_reset
write_dec low
STUB_DECIDER_REPLY="" "$DEC" %3 >/dev/null 2>&1; rc=$?
[ "$rc" -ne 0 ] \
    && { TESTS_PASS=$((TESTS_PASS + 1)); echo "  ok   an empty reply is refused"; } \
    || { TESTS_FAIL=$((TESTS_FAIL + 1)); echo "  FAIL an empty reply was accepted"; }
export STUB_DECIDER_REPLY=$'OPTION: 2\nOpen PR keeps main clean.'

# --- 6. timeout: a slow decider is killed and nothing is sent ---------------
dec_reset
write_dec low
t0=$(date +%s)
rc=0
STUB_DECIDER_SLEEP=3 TMUX_FZF_DECIDER_TIMEOUT=1 "$DEC" %3 --send >/dev/null 2>&1 || rc=$?
t1=$(date +%s)
[ "$rc" -ne 0 ] \
    && { TESTS_PASS=$((TESTS_PASS + 1)); echo "  ok   a slow decider times out"; } \
    || { TESTS_FAIL=$((TESTS_FAIL + 1)); echo "  FAIL a slow decider did not time out"; }
[ $((t1 - t0)) -le 3 ] \
    && { TESTS_PASS=$((TESTS_PASS + 1)); echo "  ok   the timeout returns promptly"; } \
    || { TESTS_FAIL=$((TESTS_FAIL + 1)); echo "  FAIL the timeout took $((t1 - t0))s"; }
grep -q "send-keys" "$STUB_TMUX_LOG" \
    && { TESTS_FAIL=$((TESTS_FAIL + 1)); echo "  FAIL a timed-out decider sent keys"; } \
    || { TESTS_PASS=$((TESTS_PASS + 1)); echo "  ok   a timed-out decider sends nothing"; }

# --- 7. no decision / override command contract / agent-hub decide wrapper --
dec_reset
"$DEC" %3 >/dev/null 2>&1; rc=$?
[ "$rc" -ne 0 ] \
    && { TESTS_PASS=$((TESTS_PASS + 1)); echo "  ok   no decision file is an error"; } \
    || { TESTS_FAIL=$((TESTS_FAIL + 1)); echo "  FAIL the decider ran without a decision"; }

dec_reset
write_dec low
cmd_prompt="$SANDBOX/cmd.prompt"
out="$(TMUX_FZF_DECIDER_CMD="cat > '$cmd_prompt'; printf 'OPTION: 1\\nFrom the override.\\n'" "$DEC" %3 2>/dev/null)"
assert_contains "TMUX_FZF_DECIDER_CMD receives the prompt on stdin" "Question: Push to main?" "$(cat "$cmd_prompt" 2>/dev/null)"
case "$out" in *"option: 1) Yes, push"*"From the override."*) TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the override reply is validated and printed" ;;
    *) TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the override reply was not used: $out" ;; esac

a="$("$HUB" decide %3 2>/dev/null)"
b="$("$DEC" %3 2>/dev/null)"
assert_eq "agent-hub decide equals the decider script" "$a" "$b"

finish "decider.t.sh"
