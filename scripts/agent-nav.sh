#!/usr/bin/env bash
# Focus the previous (prev) or next (next) agent pane across sessions, wrapping
# at either end. main.tmux binds M-k / M-j to it; also callable directly:
#
#   scripts/agent-nav.sh next
#
# The order is the server's own pane order (tmux list-panes -a). Dead agent
# panes are skipped. When the current pane is not an agent, "next" starts at
# the first agent and "prev" at the last. The destination follows the client
# that pressed the key.
CURRENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$CURRENT_DIR/.envs"

direction="${1:-next}"

agents="$("$CURRENT_DIR/.pane-render" agents)"
[[ -z "$agents" ]] && exit 0

cur=$(tmux display-message -p $TMUX_FZF_CLIENT_ARG '#{pane_id}')

sep=$'\x1f'
ids=()
pos=0
i=0
while IFS= read -r line; do
    [[ -z "$line" ]] && continue
    # agents lines carry id, target, path, kind, state — cycle on the id
    id="${line%%"$sep"*}"
    ids[$i]="$id"
    [[ "$id" == "$cur" ]] && pos=$((i + 1))
    i=$((i + 1))
done <<< "$agents"
n=$i
(( n == 0 )) && exit 0

if (( pos == 0 )); then
    # not an agent pane: next starts at the first agent, prev at the last
    if [[ "$direction" == "prev" ]]; then target="${ids[$((n - 1))]}"; else target="${ids[0]}"; fi
elif [[ "$direction" == "prev" ]]; then
    target="${ids[$(( (pos + n - 2) % n ))]}"
else
    target="${ids[$(( pos % n ))]}"
fi
[[ "$target" == "$cur" ]] && exit 0

sw=$(tmux display-message -p $TMUX_FZF_CLIENT_ARG -t "$target" '#{session_name}:#{window_index}')
tmux select-window -t "$sw"
tmux select-pane -t "$target"