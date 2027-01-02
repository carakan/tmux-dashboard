#!/usr/bin/env bash
# The pane.sh structural actions — layout, resize, swap, break — and the
# cleanup dispatch. pane.t.sh drives switch/kill/join; this case drives the
# remaining five with the real scripts/pane.sh against a stub tmux and an
# env-driven stub fzf that pops one pick per invocation from an answer queue
# (so a layout-then-size or swap-then-second-pane sequence can vary picks),
# logging every list it was offered. The assertions are the tmux commands the
# actions must emit — and the lists the user must have seen.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

export STUB_TMUX_LOG="$SANDBOX/tmux.log"
export HOME="$SANDBOX"
export STUB_FZF_ANSWERS="$SANDBOX/fzf-answers"

stub_tmux

# fzf that logs each invocation (argv + the list on stdin, one file per call)
# and answers with the next line of $STUB_FZF_ANSWERS; with the queue empty it
# falls back to the first line of the list, like stub_fzf_pick's default.
write_fzf() {
    cat > "$STUB_BIN/fzf" <<STUB
#!/usr/bin/env bash
case "\$1" in
  --version) echo "\${STUB_FZF_VERSION:-0.76.0} (stub)"; exit 0 ;;
esac
n=0
[ -f "$SANDBOX/fzf-count" ] && n=\$(<"$SANDBOX/fzf-count")
n=\$((n + 1))
printf '%s\n' "\$n" > "$SANDBOX/fzf-count"
cat > "$SANDBOX/fzf-stdin.\$n"
{
    echo "=== invocation \$n"
    for a in "\$@"; do echo "  <\$a>"; done
    cat "$SANDBOX/fzf-stdin.\$n"
} >> "$SANDBOX/fzf-log"
if [ -s "\${STUB_FZF_ANSWERS:-/dev/null}" ]; then
    # STUB_FZF_ANSWER_LINES pops that many lines per invocation: a multi
    # target pick answers with every selected line at once, like an fzf -m
    # pick does. The default pops one line, as before.
    n_ans=\${STUB_FZF_ANSWER_LINES:-1}
    ans=\$(head -"\$n_ans" "\$STUB_FZF_ANSWERS")
    tail -n +"\$((n_ans + 1))" "\$STUB_FZF_ANSWERS" > "\$STUB_FZF_ANSWERS.tmp" &&
        mv "\$STUB_FZF_ANSWERS.tmp" "\$STUB_FZF_ANSWERS"
    printf '%s\n' "\$ans"
else
    head -1 "$SANDBOX/fzf-stdin.\$n"
fi
STUB
    chmod +x "$STUB_BIN/fzf"
}
write_fzf

# The frozen-spinner fixture (%4) reads done in every run: seed its cap
# sample so the rotation check judges it instead of reading running
# provisionally on the first run and done on later ones — the swap list is
# rebuilt between the two picker runs and must not flip underneath it
cap_seed %4 ⣾ 5 $'⣾ thinking\nesc to interrupt'

# Clear the per-run state: the fzf counters, the captured lists and the answer
# queue. run_action truncates the tmux log.
reset() {
    rm -f "$SANDBOX"/fzf-stdin.* "$SANDBOX/fzf-count" "$SANDBOX/fzf-log" \
        "$STUB_FZF_ANSWERS" "$STUB_FZF_ANSWERS.tmp"
}

# run_action <name> <action> [env assignments...] — run the real picker with
# TMUX_FZF_MRU=0, record its exit status and stdout, and check the run exited
# 0 silently (every action under test must).
run_action() {
    local name="$1" action="$2"; shift 2
    : > "$STUB_TMUX_LOG"
    RC_OUT=$(env "$@" TMUX_FZF_MRU=0 "$PWD/scripts/pane.sh" "$action" 2>/dev/null)
    RC=$?
    if [ "$RC" = 0 ] && [ -z "$RC_OUT" ]; then
        TESTS_PASS=$((TESTS_PASS + 1)); echo "  ok   $name exits 0, stdout silent"
    else
        TESTS_FAIL=$((TESTS_FAIL + 1))
        echo "  FAIL $name (rc=$RC stdout=$(printf '%q' "$RC_OUT"))"
    fi
}

assert_absent() { # assert_absent <name> <grep pattern> <file> — fails if found
    if grep -q -- "$2" "$3"; then
        TESTS_FAIL=$((TESTS_FAIL + 1)); echo "  FAIL $1 (found: $2)"
    else
        TESTS_PASS=$((TESTS_PASS + 1)); echo "  ok   $1"
    fi
}

cd "$REPO_ROOT"

# --- layout: the picker offers the five layouts; Enter selects one ---------
reset
printf 'tiled\n' > "$STUB_FZF_ANSWERS"
run_action "layout" layout
assert_contains "layout emits select-layout with the pick" \
    "select-layout tiled" "$(cat "$STUB_TMUX_LOG")"
assert_eq "the layout list is exactly the five layouts + cancel" \
"even-horizontal
even-vertical
main-horizontal
main-vertical
tiled
[cancel]" "$(cat "$SANDBOX/fzf-stdin.1")"

reset
printf '[cancel]\n' > "$STUB_FZF_ANSWERS"
run_action "layout cancel" layout
assert_absent "cancel at the layout picker selects no layout" \
    "select-layout" "$STUB_TMUX_LOG"

# --- resize: direction first, then the size -------------------------------
reset
printf 'left\n10\n' > "$STUB_FZF_ANSWERS"
run_action "resize left" resize
assert_contains "resize left emits -L 10" "resize-pane -L 10" "$(cat "$STUB_TMUX_LOG")"
assert_eq "the direction list is exactly left/right/up/down + cancel" \
"left
right
up
down
[cancel]" "$(cat "$SANDBOX/fzf-stdin.1")"
assert_eq "the horizontal size list" \
"1
2
3
5
10
20
30
[cancel]" "$(cat "$SANDBOX/fzf-stdin.2")"

reset
printf 'right\n5\n' > "$STUB_FZF_ANSWERS"
run_action "resize right" resize
assert_contains "resize right emits -R 5" "resize-pane -R 5" "$(cat "$STUB_TMUX_LOG")"

reset
printf 'up\n3\n' > "$STUB_FZF_ANSWERS"
run_action "resize up" resize
assert_contains "resize up emits -U 3" "resize-pane -U 3" "$(cat "$STUB_TMUX_LOG")"
assert_eq "the vertical size list" \
"1
2
3
5
10
15
20
30
[cancel]" "$(cat "$SANDBOX/fzf-stdin.2")"

reset
printf 'down\n20\n' > "$STUB_FZF_ANSWERS"
run_action "resize down" resize
assert_contains "resize down emits -D 20" "resize-pane -D 20" "$(cat "$STUB_TMUX_LOG")"

reset
printf '[cancel]\n' > "$STUB_FZF_ANSWERS"
run_action "resize cancel at direction" resize
assert_absent "cancel at the direction picker resizes nothing" \
    "resize-pane" "$STUB_TMUX_LOG"

reset
printf 'left\n[cancel]\n' > "$STUB_FZF_ANSWERS"
run_action "resize cancel at size" resize
assert_absent "cancel at the size picker resizes nothing" \
    "resize-pane" "$STUB_TMUX_LOG"

# --- swap: first pick moves, second pick is the target --------------------
# First run both pickers fall back to their first line, so the case can
# capture the flat list the user sees and lift real rows from it.
reset
run_action "swap flat capture" swap
FLAT=$(cat "$SANDBOX/fzf-stdin.1")
HTOP_LINE=$(printf '%s\n' "$FLAT" | grep -m1 '^dev:2\.2')
CLAUDE_LINE=$(printf '%s\n' "$FLAT" | grep -m1 '^dev:2\.3')
if [ -n "$HTOP_LINE" ] && [ -n "$CLAUDE_LINE" ]; then
    TESTS_PASS=$((TESTS_PASS + 1)); echo "  ok   the flat list is captured for the swap picks"
else
    TESTS_FAIL=$((TESTS_FAIL + 1))
    echo "  FAIL the flat list capture (htop: $(printf '%q' "$HTOP_LINE") claude: $(printf '%q' "$CLAUDE_LINE"))"
fi

# Pick dev:2.2, then dev:2.3: the second picker must not offer the first
# target's own line, and the swap must name both.
reset
printf '%s\n%s\n' "$HTOP_LINE" "$CLAUDE_LINE" > "$STUB_FZF_ANSWERS"
run_action "swap" swap
assert_contains "swap emits swap-pane from the first pick to the second" \
    "swap-pane -s dev:2.2 -t dev:2.3" "$(cat "$STUB_TMUX_LOG")"
SECOND="$SANDBOX/fzf-stdin.2"
assert_absent "the second picker drops the first target's line" '^dev:2\.2' "$SECOND"
assert_contains "the second picker keeps the other dev panes" "dev:2.1" "$(cat "$SECOND")"
assert_contains "the second picker keeps dev:2.0" "dev:2.0" "$(cat "$SECOND")"
assert_contains "the second picker keeps dev:2.3" "dev:2.3" "$(cat "$SECOND")"
assert_contains "the second picker keeps the ops panes" "ops:0.1" "$(cat "$SECOND")"
assert_contains "the second picker keeps ops:0.0" "ops:0.0" "$(cat "$SECOND")"
assert_contains "the second picker keeps the cancel row" "[cancel]" "$(cat "$SECOND")"
assert_eq "the second swap list is exactly the other panes + cancel" \
"$(printf '%s\n' "$FLAT" | grep -v '^\[current\]$' | grep -v '^dev:2\.2' | grep -v '^\[cancel\]$'; printf '[cancel]')" \
"$(cat "$SECOND")"

# Cancel at the second picker: no swap.
reset
printf '%s\n[cancel]\n' "$HTOP_LINE" > "$STUB_FZF_ANSWERS"
run_action "swap cancel" swap
assert_absent "cancel at the second picker swaps nothing" "swap-pane" "$STUB_TMUX_LOG"

# --- kill: a target that is not provably idle confirms first ---------------
# The first run lets both pickers fall back to their first line so the case
# can capture the flat list and lift real rows from it. The pick falls on
# [current] — the vim pane, a running native process — so the capture run
# itself exercises the confirm and answers kill at it.
reset
run_action "kill flat capture" kill
FLAT=$(cat "$SANDBOX/fzf-stdin.1")
CLAUDE_LINE=$(printf '%s\n' "$FLAT" | grep -m1 '^dev:2\.3')
ZSH_LINE=$(printf '%s\n' "$FLAT" | grep -m1 '^dev:2\.0')
DONE_LINE=$(printf '%s\n' "$FLAT" | grep -m1 '^ops:0\.0')
if [ -n "$CLAUDE_LINE" ] && [ -n "$ZSH_LINE" ] && [ -n "$DONE_LINE" ]; then
    TESTS_PASS=$((TESTS_PASS + 1)); echo "  ok   the kill capture lifted real rows"
else
    TESTS_FAIL=$((TESTS_FAIL + 1)); echo "  FAIL the kill capture lifted no rows"
fi

# A running agent (dev:2.3) confirms; cancel at the confirm kills nothing.
reset
printf '%s\n[cancel]\n' "$CLAUDE_LINE" > "$STUB_FZF_ANSWERS"
run_action "kill running cancel" kill
assert_eq "the running kill opens a second picker" "2" "$(cat "$SANDBOX/fzf-count")"
assert_contains "the confirm header counts the panes" "Kill 1 pane(s)?" "$(cat "$SANDBOX/fzf-log")"
assert_absent "cancel at the confirm kills nothing" "kill-pane" "$STUB_TMUX_LOG"

# The same target with kill at the confirm reaps it.
reset
printf '%s\nkill\n' "$CLAUDE_LINE" > "$STUB_FZF_ANSWERS"
run_action "kill running confirm" kill
assert_contains "the confirmed kill reaps the pane" "kill-pane -t dev:2.3" "$(cat "$STUB_TMUX_LOG")"

# A finished agent (ops:0.0, done) kills without a word: one picker only.
reset
printf '%s\n' "$DONE_LINE" > "$STUB_FZF_ANSWERS"
run_action "kill done" kill
assert_eq "the done kill opens one picker" "1" "$(cat "$SANDBOX/fzf-count")"
assert_contains "the done kill reaps the pane" "kill-pane -t ops:0.0" "$(cat "$STUB_TMUX_LOG")"

# A shell at its prompt (dev:2.0) is idle too: one picker, no confirm.
reset
printf '%s\n' "$ZSH_LINE" > "$STUB_FZF_ANSWERS"
run_action "kill shell" kill
assert_eq "the shell kill opens one picker" "1" "$(cat "$SANDBOX/fzf-count")"
assert_contains "the shell kill reaps the pane" "kill-pane -t dev:2.0" "$(cat "$STUB_TMUX_LOG")"

# A mixed selection confirms once for the group: the header counts every
# target, and one busy pane holds the whole kill. STUB_FZF_ANSWER_LINES
# answers the first picker with both lines at once, like an fzf -m pick.
reset
export STUB_FZF_ANSWER_LINES=2
printf '%s\n%s\n[cancel]\n' "$DONE_LINE" "$CLAUDE_LINE" > "$STUB_FZF_ANSWERS"
run_action "kill mixed cancel" kill
unset STUB_FZF_ANSWER_LINES
assert_contains "the mixed confirm counts both panes" "Kill 2 pane(s)?" "$(cat "$SANDBOX/fzf-log")"
assert_absent "the mixed cancel kills nothing" "kill-pane" "$STUB_TMUX_LOG"

# --- break: the pane moves to the highest window index + 1 -----------------
# The default display format answers "[dev] 2:w2*" and the window list 0/2/3,
# so the new window must be 4.
reset
printf '%s\n' "$HTOP_LINE" > "$STUB_FZF_ANSWERS"
export STUB_DM_DEFAULT='[dev] 2:w2*'
export STUB_LIST_WINDOWS=$'0: w0\n2: w2\n3: w3'
run_action "break" break
unset STUB_DM_DEFAULT STUB_LIST_WINDOWS
assert_contains "break moves the pane to session:4 (highest window + 1)" \
    "break-pane -s dev:2.2 -t dev:4" "$(cat "$STUB_TMUX_LOG")"

# --- cleanup dispatch: pane.sh cleanup runs scripts/cleanup.sh -------------
reset
export STUB_DEAD_PANES=$'%3 1'
export STUB_ALIVE_SESSIONS=$'dev\nops'
run_action "cleanup dispatch" cleanup
unset STUB_DEAD_PANES STUB_ALIVE_SESSIONS
assert_contains "the dispatch kills the dead pane" "kill-pane -t %3" "$(cat "$STUB_TMUX_LOG")"
assert_contains "the dispatch reports the sweep" \
    "tmux-fzf cleanup: 1 pane(s), 0 session(s)" "$(cat "$STUB_TMUX_LOG")"
assert_absent "no session dies while both still hold a pane" "kill-session" "$STUB_TMUX_LOG"

reset
export STUB_ALIVE_SESSIONS=$'dev\nops'
run_action "cleanup dispatch, idle" cleanup
unset STUB_ALIVE_SESSIONS
assert_contains "the idle report says nothing to clean" \
    "tmux-fzf cleanup: nothing to clean" "$(cat "$STUB_TMUX_LOG")"
assert_absent "nothing is killed when nothing is dead" "kill-" "$STUB_TMUX_LOG"

finish "pane-actions.sh"