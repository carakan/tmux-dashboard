#!/usr/bin/env bash
# revive — agent pane exits are recorded (the pane-exited hook runs
# .revive-record); the picker lists the newest and relaunches: claude with
# --continue so the conversation resumes, codex with its resume picker,
# anything else freshly; the original session is reused when it still exists.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

stub_tmux
export STUB_TMUX_LOG="$SANDBOX/tmux.log"
export HOME="$SANDBOX"

file="$XDG_CACHE_HOME/tmux-fzf-revive"

# nothing recorded yet: say so, launch nothing
"$REPO_ROOT/scripts/revive.sh" >/dev/null 2>&1
assert_contains "an empty history says so" "nothing recorded yet" "$(cat "$STUB_TMUX_LOG")"

# the recorder: agent commands are recorded, shell exits are not
: > "$STUB_TMUX_LOG"
"$REPO_ROOT/scripts/.revive-record" "%7" "dev" "2" "$HOME/proj" "claude"
"$REPO_ROOT/scripts/.revive-record" "%8" "dev" "3" "$HOME/other" "zsh"
assert_eq "agent exits are recorded, shell exits are not" "1" "$(grep -c '' "$file")"
assert_contains "the record carries the kind and path" "claude" "$(cat "$file")"

# the sidecar proves an agent pane whose command no longer looks like one
mkdir -p "$HOME/.cache/tmux-agent-status/panes"
echo done > "$HOME/.cache/tmux-agent-status/panes/dev_%9.status"
"$REPO_ROOT/scripts/.revive-record" "%9" "dev" "4" "$HOME/side" ""
assert_contains "the sidecar marks an unrecognised command" "side"$'\t'"agent" "$(tail -1 "$file")"

stub_fzf_pick "$SANDBOX/fzf-dump" 1

# the newest entry is offered first; an unknown kind opens a shell there
: > "$STUB_TMUX_LOG"
"$REPO_ROOT/scripts/revive.sh" >/dev/null 2>&1
log=$(cat "$STUB_TMUX_LOG")
assert_contains "the newest entry is relaunchable" "new-window -d -t =dev" "$log"
case "$log" in *"claude --continue"*) assert_eq "an unknown kind launches no command" "no" "yes" ;; *) : ;; esac

# picking the claude entry resumes its conversation
: > "$STUB_TMUX_LOG"
STUB_FZF_PICK_GREP=claude "$REPO_ROOT/scripts/revive.sh" >/dev/null 2>&1
log=$(cat "$STUB_TMUX_LOG")
assert_contains "claude resumes with --continue" "claude --continue" "$log"
assert_contains "the window is named after the agent" "-n claude" "$log"

# parity: the rust row shaping and the bash loop must agree. The ages are
# frozen an hour old first so the "s ago" column cannot race the clock
# between the two runs.
now=$(date +%s)
awk -v n=$((now - 3600)) 'BEGIN { FS = OFS = "\t" } { $1 = n } 1' "$file" > "$file.t"
mv "$file.t" "$file"

stub_fzf_pick "$SANDBOX/fzf-par-r" 1
"$REPO_ROOT/scripts/revive.sh" >/dev/null 2>&1
r="$(sed -n '/== STDIN/,$p' "$SANDBOX/fzf-par-r" | sed 1d)"
stub_fzf_pick "$SANDBOX/fzf-par-n" 1
TMUX_FZF_NO_RUST=1 "$REPO_ROOT/scripts/revive.sh" >/dev/null 2>&1
n="$(sed -n '/== STDIN/,$p' "$SANDBOX/fzf-par-n" | sed 1d)"
assert_eq "revive entries parity rust vs bash" "$n" "$r"

finish "revive.t.sh"