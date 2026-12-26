#!/usr/bin/env bash
#
# Recently closed agents, and one key to bring one back. The pane-exited hook
# records agent pane exits (kind, directory) in a cache file; this picker
# lists the newest and relaunches the agent where it lived — claude with
# --continue so the conversation resumes, codex with its resume picker,
# anything else freshly. The original session is reused when it still exists.
CURRENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/.envs
source "$CURRENT_DIR/.envs"
mru="$CURRENT_DIR/mru.sh"

file="${XDG_CACHE_HOME:-$HOME/.cache}/tmux-fzf-revive"
if [ ! -s "$file" ]; then
    tmux display-message $TMUX_FZF_CLIENT_ARG \
        'revive: nothing recorded yet (agent panes are recorded when they exit)'
    exit 0
fi

# newest-first, pure bash: tail -r is GNU/BSD but uutils/coreutils tail
# (0.8) does not have it, and the file is capped at 50 lines anyway
rev_lines() { # rev_lines <file> [max] — the last <max> lines, newest first
    local line n=0 max="${2:-20}"
    local lines=()
    while IFS= read -r line; do lines+=("$line"); done < "$1"
    local i="${#lines[@]}"
    while [ "$i" -gt 0 ] && [ "$n" -lt "$max" ]; do
        i=$((i - 1))
        printf '%s\n' "${lines[$i]}"
        n=$((n + 1))
    done
}

bin="$CURRENT_DIR/../rust/tmfzf-board/target/release/tmfzf-board"
if [ "${TMUX_FZF_NO_RUST:-0}" != "1" ] && [ -x "$bin" ]; then
    # the row shaping and the age buckets live in the rust half; the loop
    # below is the TMUX_FZF_NO_RUST=1 fallback the parity checks pin against
    entries="$("$bin" revive)"
else
    now=$(date +%s)
    idx=0
    entries=""
    while IFS=$'\t' read -r ts pid ses widx path kind; do
        [ -n "$pid" ] && [ -n "$kind" ] || continue
        idx=$((idx + 1))
        age=$((now - ts))
        [ "$age" -lt 0 ] && age=0
        if [ "$age" -lt 60 ]; then ago="${age}s ago"
        elif [ "$age" -lt 3600 ]; then ago="$((age / 60))m ago"
        elif [ "$age" -lt 86400 ]; then ago="$((age / 3600))h ago"
        else ago="$((age / 86400))d ago"; fi
        entries="${entries}${idx}"$'\t'"${ago}"$'\t'"${ses}:${widx}"$'\t'"${kind}"$'\t'"${path}"$'\n'
    done <<< "$(rev_lines "$file" 20)"
fi

if [ -z "$entries" ]; then
    tmux display-message $TMUX_FZF_CLIENT_ARG 'revive: nothing recorded yet'
    exit 0
fi

# The index column is hidden from view (--with-nth=2..) but comes back with
# the pick, so the entry can be recovered without parsing the display.
ftr="$("$mru" footer revive)"
pick=$(printf '%s' "$entries" |
    "$mru" suggest revive |
    fzf --delimiter=$'\t' --with-nth=2.. \
    --header 'Revive a recent agent — Enter to relaunch, Esc to cancel' ${ftr:+--footer="$ftr"})
[ -n "$pick" ] || exit 0
"$mru" record revive "$pick"

kind=$(printf '%s' "$pick" | cut -f4)
ses_win=$(printf '%s' "$pick" | cut -f3)
path=$(printf '%s' "$pick" | cut -f5-)
ses="${ses_win%%:*}"

case "$kind" in
    claude) cmd='claude --continue' ;;
    codex)  cmd='codex resume' ;;
    agent)  cmd='' ;;   # kind unknown: open a shell there
    *)      cmd="$kind" ;;
esac

if tmux has-session -t "=$ses" 2>/dev/null; then
    if [ -n "$cmd" ]; then
        tmux new-window -d -t "=$ses" -c "$path" -n "$kind" "$cmd"
    else
        tmux new-window -d -t "=$ses" -c "$path" -n "$kind"
    fi
else
    if [ -n "$cmd" ]; then
        tmux new-window -d -c "$path" -n "$kind" "$cmd"
    else
        tmux new-window -d -c "$path" -n "$kind"
    fi
fi
tmux display-message $TMUX_FZF_CLIENT_ARG "revive: launched $kind in $path"