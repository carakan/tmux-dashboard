#!/usr/bin/env bash
# scripts/.preview-full + scripts/.preview-watch — the fullscreen previewer:
# the alt-v bridge records the selection (target + picker pid) and launches the
# watcher in a tmux popup; the watcher renders the pane and closes on q/Esc, a
# missing selection file, a closed stdin or a dead picker. Also the .envs
# option arrays: the alt-v bind survives TMUX_FZF_PREVIEW=0 (compact clients
# get the popup preview instead of the split), and the split's fold width is
# the preview window's real width, not a wider guess.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

stub_tmux
export STUB_TMUX_LOG="$SANDBOX/tmux.log"
: > "$STUB_TMUX_LOG"
export HOME="$SANDBOX"
export TMUX_FZF_NO_RUST=1   # raw stub capture: the assertion below compares it

sel="${TMPDIR:-/tmp}/tmux-fzf-preview.${USER:-$(id -u)}"
rm -f "$sel" "$sel.lock"

# the bridge launches the popup from a backgrounded setsid: wait for the log
# line instead of racing it
wait_for_log() { # wait_for_log <needle> — the stub log gains <needle>
    i=0
    while [ "$i" -lt 40 ]; do
        grep -q "$1" "$STUB_TMUX_LOG" && return 0
        sleep 0.05
        i=$((i + 1))
    done
    return 1
}

# 1. the bridge records the jump target and launches the watcher in a popup
"$REPO_ROOT/scripts/.preview-full" $'%3\x1fsome display text'
assert_contains "the selection file carries the jump target" "$(printf '%%3\t')" "$(cat "$sel")"
if wait_for_log display-popup; then
    TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the watcher launches in a tmux popup"
else
    TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the watcher never launched in a tmux popup"
fi

# 2. a later press retargets the same selection instead of stacking popups:
# the stub popup never ran a watcher, so the lock is absent and the bridge
# launches again, overwriting the target
"$REPO_ROOT/scripts/.preview-full" '%5'
assert_contains "a later press retargets the selection" "$(printf '%%5\t')" "$(cat "$sel")"
wait_for_log display-popup
sleep 0.2

# 3. a live lock retargets without launching a second popup
printf '%s\n' "$$" > "$sel.lock"
before=$(grep -c display-popup "$STUB_TMUX_LOG")
"$REPO_ROOT/scripts/.preview-full" '%5'
after=$(grep -c display-popup "$STUB_TMUX_LOG")
assert_eq "a live watcher retargets without a second popup" "$before" "$after"
rm -f "$sel.lock"

# 4. the watcher renders the pane and exits when stdin is closed (a detached
# launch, a test): no stdin tty means no key can ever close the popup. %4 is
# the frozen-spinner fixture: a rotation fixture would hand the expectation and
# the watcher different frames
printf '%%4\t\n' > "$sel"
out=$("$REPO_ROOT/scripts/.preview-watch" "$sel")
exp="$(printf '\e[H\e[2J'; tmux capture-pane -ep -t %4)"
assert_eq "the watcher renders the pane once and exits" "$exp" "$out"
[ -f "$sel.lock" ] && { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the watcher leaves its lock"; } \
                  || { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the watcher removes its lock"; }

# 5. a dead picker pid closes the watcher before it renders
printf '%%3\t999999\n' > "$sel"
"$REPO_ROOT/scripts/.preview-watch" "$sel"
rc=$?
assert_eq "a dead picker pid closes the watcher" "0" "$rc"

# 6. q closes the watcher (an empty pid field, so it reaches the key read)
printf '%%4\t\n' > "$sel"
printf 'q' | "$REPO_ROOT/scripts/.preview-watch" "$sel"
rc=$?
assert_eq "q closes the watcher" "0" "$rc"

# 7. the option arrays: the bind survives a disabled split, and the split keeps
# the bind when it is on
opts0=$(TMUX_FZF_PREVIEW=0 TMUX_FZF_CLIENT_WIDTH=200 TMUX_FZF_CLIENT_HEIGHT=50 \
    bash -c '. "'"$REPO_ROOT"'/scripts/.envs"; printf "%s\n" "${TMUX_FZF_PREVIEW_OPTIONS[@]}"')
case "$opts0" in
    *"--bind"*"alt-v"*) TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the bind survives a disabled split" ;;
    *) TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL a disabled split dropped the alt-v bind" ;;
esac
case "$opts0" in
    *--preview*) TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL a disabled split kept --preview" ;;
    *) TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   a disabled split drops --preview" ;;
esac
opts1=$(TMUX_FZF_PREVIEW=1 TMUX_FZF_CLIENT_WIDTH=200 TMUX_FZF_CLIENT_HEIGHT=50 \
    bash -c '. "'"$REPO_ROOT"'/scripts/.envs"; printf "%s\n" "${TMUX_FZF_PREVIEW_OPTIONS[@]}" "${TMUX_FZF_PREVIEW_WIDTH}"')
case "${opts1##*$'\n'}" in
    62) TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the fold width is the preview window's width" ;;
    *)  TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL fold width on a 200-column client: ${opts1##*$'\n'}" ;;
esac
case "$opts1" in
    *"--preview"*"--bind"*"alt-v"*) TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the split keeps the bind" ;;
    *) TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the split dropped the alt-v bind" ;;
esac

finish "preview.sh"