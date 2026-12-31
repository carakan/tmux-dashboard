#!/usr/bin/env bash
#
# The unread-completion inbox (P0-8): a finished turn ages out of the
# status segment after TMUX_FZF_DONE_SECS, but the completion stays in the
# inbox until you see it — the status tick records every transition into
# done, and looking at the pane (the ack hook) or clearing the entry is
# what retires it. This picker lists the unread entries; Enter jumps to
# the pane — switch-client and select-pane, the way search.sh jumps — and
# clears that entry. [cancel] or Esc does nothing.
CURRENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/.envs
source "$CURRENT_DIR/.envs"

hub="$CURRENT_DIR/agent-hub.sh"

# The list is the CLI's own — one line per unread entry, the pane id
# first — with [cancel] last as the explicit no-op row. An empty inbox
# says so on the status line instead of opening an empty picker.
list="$("$hub" inbox 2>/dev/null)"
case "$list" in
    "" | inbox:*)
        tmux display-message $TMUX_FZF_CLIENT_ARG \
            'inbox: no unread completions'
        exit 0
        ;;
esac

pick="$(printf '%s\n%s\n' "$list" '[cancel]' |
    fzf --header 'Unread completions — Enter jumps to the pane and clears it.')"
[ -n "$pick" ] || exit 0
if [ "$pick" = "[cancel]" ]; then
    exit 0
fi

pane="${pick%% *}"
case "$pane" in
    %*) ;;
    *) exit 0 ;;
esac

# switch-client -t accepts a pane and changes session, window and pane
# with it, pinned to the client that opened the menu like every other
# picker; select-pane keeps the selection on it. The entry is cleared
# through the CLI, whose reader applies the same ack and liveness rules.
tmux switch-client $TMUX_FZF_CLIENT_ARG -t "$pane"
tmux select-pane -t "$pane"
"$hub" inbox clear "$pane"