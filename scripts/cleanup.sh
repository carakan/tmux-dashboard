#!/usr/bin/env bash
# One sweep of dead weight: kill every dead pane (the remain-on-exit leftovers
# of agents that exited), then any session left without a pane, and report the
# count on the client that asked. Plain shell sessions are never touched —
# only dead panes and sessions tmux left behind.
#
# The pane picker offers it as the "cleanup" action; bind it wherever you like:
#
#   bind-key z run-shell -b '#{TMUX_FZF_DIR}/scripts/cleanup.sh'
CURRENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$CURRENT_DIR/.envs"

dead_panes=$(tmux list-panes -a -F '#{pane_id} #{pane_dead}' | awk '$2 == 1 { print $1 }')
killed_panes=0
if [[ -n "$dead_panes" ]]; then
    while IFS= read -r id; do
        [[ -z "$id" ]] && continue
        tmux kill-pane -t "$id" && killed_panes=$((killed_panes + 1))
    done <<< "$dead_panes"
fi

# Sessions tmux did not destroy with their last pane (it normally does): a
# session is alive when any pane still lists under its name. Exact line match,
# so "dev" never matches "dev2".
alive_sessions=$(tmux list-panes -a -F '#{session_name}' 2>/dev/null | sort -u)
killed_sessions=0
while IFS= read -r ses; do
    [[ -z "$ses" ]] && continue
    printf '%s\n' "$alive_sessions" | grep -qxF "$ses" || {
        tmux kill-session -t "$ses" && killed_sessions=$((killed_sessions + 1))
    }
done <<< "$(tmux list-sessions -F '#{session_name}' 2>/dev/null)"

if (( killed_panes == 0 && killed_sessions == 0 )); then
    tmux display-message $TMUX_FZF_CLIENT_ARG "tmux-fzf cleanup: nothing to clean"
else
    tmux display-message $TMUX_FZF_CLIENT_ARG "tmux-fzf cleanup: $killed_panes pane(s), $killed_sessions session(s)"
fi