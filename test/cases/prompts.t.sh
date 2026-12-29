#!/usr/bin/env bash
# scripts/prompts.sh — saved prompts and the send history: one file per
# name, an append-only log of every send, recency ordering from the MRU log,
# and a picker whose history lines re-send verbatim.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

stub_tmux
export STUB_TMUX_LOG="$SANDBOX/tmux.log"
: > "$STUB_TMUX_LOG"
export XDG_CACHE_HOME="$SANDBOX/cache"
export HOME="$SANDBOX"
P="$REPO_ROOT/scripts/prompts.sh"
sep=$'\x1f'

# 1. save and list
printf 'review the diff\nfocus on the login bug\n' | "$P" save review
printf 'tighten the loop\n' | "$P" save loop
out=$("$P" list)
assert_contains "list shows the saved name and preview" "review${sep}review the diff" "$out"

# 2. send types the body, presses Enter and records the send
"$P" send review %3
log="$(cat "$STUB_TMUX_LOG")"
assert_contains "send types the body" "send-keys -t %3 -l -- review the diff" "$log"
assert_contains "send presses Enter" "send-keys -t %3 Enter" "$log"
hist="${XDG_CACHE_HOME}/tmux-fzf-prompts/history"
assert_contains "the send lands in the history log" "review${sep}%3" "$(cat "$hist")"

# 3. the most recently sent prompt leads the picker list
first=$("$P" --lines | head -1)
assert_contains "recency puts the sent prompt first" "s${sep}review" "$first"

# 4. the picker sends the picked prompt to the current pane
stub_fzf_pick "$SANDBOX/fzf-dump" 1
"$P" >/dev/null 2>&1 || true
log="$(cat "$STUB_TMUX_LOG")"
assert_contains "the picker sends to the current pane" "send-keys -t %1 -l -- review the diff" "$log"
# the dump is the picker's own list: saved prompts lead, history follows
stdin_row() { # stdin_row <dump> <n> — the nth line of the picker's list
    sed -n '/== STDIN/,$p' "$1" | tail -n +2 | sed -n "${2}p"
}
case "$(stdin_row "$SANDBOX/fzf-dump" 3)" in
    h*) TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the picker lists history after the saved prompts" ;;
    *)  TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL history rows do not follow the saved prompts" ;;
esac

# 5. a history line re-sends verbatim
stub_fzf_pick "$SANDBOX/fzf-dump2" 3
"$P" >/dev/null 2>&1 || true
log="$(cat "$STUB_TMUX_LOG")"
assert_contains "a history line re-sends verbatim" "send-keys -t %1 -l -- review the diff" "$log"

# 6. ad-hoc sends land in history with their own body file
"$P" quick %5 "check the build"
assert_contains "an ad-hoc send records its target" "(ad-hoc)${sep}%5" "$(cat "$hist")"
stub_fzf_pick "$SANDBOX/fzf-dump3" 3
"$P" >/dev/null 2>&1 || true
log="$(cat "$STUB_TMUX_LOG")"
assert_contains "the ad-hoc history line re-sends" "send-keys -t %1 -l -- check the build" "$log"

# 7. forget removes a saved prompt
"$P" forget loop
case "$("$P" list)" in
    *loop*) TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL forget kept the prompt" ;;
    *)      TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   forget removes the prompt" ;;
esac

# 8. the history log caps and the bodies only dropped rows used go with them
i=0
while [ "$i" -lt 60 ]; do
    "$P" quick %5 "m$i" >/dev/null 2>&1
    i=$((i + 1))
done
lines=$(wc -l < "$hist" | tr -d ' ')
assert_eq "the history log caps at fifty" "50" "$lines"
orphans=0
bodies="${XDG_CACHE_HOME}/tmux-fzf-prompts/bodies"
for f in "$bodies"/*; do
    [ -e "$f" ] || continue
    grep -qF "$f" "$hist" || orphans=$((orphans + 1))
done
assert_eq "dropped bodies are pruned" "0" "$orphans"
# 9. a long body is cut with an ellipsis, never pretending to be whole
{ printf 'x%.0s' $(seq 1 80); echo; } | "$P" save longbody
out=$("$P" list)
assert_contains "long previews carry an ellipsis" "$(printf 'x%.0s' $(seq 1 60))…" "$out"
case "$out" in
    *"$(printf 'x%.0s' $(seq 1 61))"*) TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the ellipsis cut past the width" ;;
    *) TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the ellipsis cut past the width" ;;
esac

finish "prompts.sh"
