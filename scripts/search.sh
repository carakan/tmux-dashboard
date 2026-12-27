#!/usr/bin/env bash
# Cross-pane scrollback search: capture every pane's scrollback once, grep
# it with fzf while you type, and on the pick switch the client to the pane
# and search forward in copy mode — the paneboard "f" pattern. The capture
# is a snapshot: the list never shifts under the cursor, and every keystroke
# re-greps one temp file instead of asking tmux again. The same generator
# serves the first frame and every reload (fzf exports FZF_QUERY to reload
# children — the contract scripts/.menu-gen rides on).

CURRENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$CURRENT_DIR/.envs"

sep=$'\x1f'

# Generator mode: print one frame of the capture and exit. The parent
# exported its path in TMUX_FZF_SEARCH_FILE; FZF_QUERY decides the shape.
if [ "${1:-}" = "--gen" ]; then
    capfile="${TMUX_FZF_SEARCH_FILE:-}"; [ -f "$capfile" ] || exit 0
    if [ -z "${FZF_QUERY:-}" ]; then
        # Tail frame: the last 30 lines of every pane, in pane order. The
        # ring buffer keeps at most 30 slots per pane — one pass over the file.
        awk -F "$sep" '
            { k = $1; if (k != pk) { pk = k; c = 0; order[++no] = k }
              c++; buf[k SUBSEP ((c - 1) % 30)] = $0; tot[k] = c }
            END {
                for (i = 1; i <= no; i++) {
                    k = order[i]; t = tot[k]
                    start = (t > 30) ? (t % 30) : 0
                    n = (t < 30) ? t : 30
                    for (j = 0; j < n; j++) print buf[k SUBSEP ((start + j) % 30)]
                }
            }
        ' "$capfile"
    else
        # A query is a plain substring search: the frame is exactly what the
        # query greps; clearing the query returns to the tail frame.
        grep -F -- "$FZF_QUERY" "$capfile"
    fi
    exit 0
fi

capfile="$(mktemp "${TMPDIR:-/tmp}/tmux-fzf-search.XXXXXX")"
trap 'rm -f "$capfile"' EXIT
export TMUX_FZF_SEARCH_FILE="$capfile"

panes="$(tmux list-panes -a -F '#{pane_id}' 2>/dev/null)"
[ -n "$panes" ] || { tmux display-message 'tmux-fzf: no panes to search'; exit 1; }

# One metadata call per pane — the jump target and the command, US separated
# — so a row reads "pane_id<US>target<US>command<US>line": the picker shows
# where a match came from while the raw id stays hidden. Blank lines carry
# no searchable text, so they are dropped; a pane gone mid-loop is skipped.
meta_fmt='#{session_name}:#{window_index}.#{pane_index}'"$sep"'#{pane_current_command}'
while IFS= read -r pid; do
    [ -n "$pid" ] || continue
    meta="$(tmux display-message -p -t "$pid" "$meta_fmt" 2>/dev/null)"
    meta_target="${meta%%"$sep"*}"
    meta_cmd="${meta#*"$sep"}"
    [ "$meta_cmd" = "$meta" ] && meta_cmd=''
    capture="$(tmux capture-pane -p -t "$pid" -S -2000 2>/dev/null)"
    while IFS= read -r line; do
        case "$line" in *[![:space:]]*) ;; *) continue ;; esac
        printf '%s%s%s%s%s%s%s\n' "$pid" "$sep" "$meta_target" "$sep" "$meta_cmd" "$sep" "$line" >> "$capfile"
    done <<< "$capture"
done <<< "$panes"
[ -s "$capfile" ] || { tmux display-message 'tmux-fzf: no scrollback to search'; exit 1; }

# The id and the command are hidden from the display (with-nth shows the
# target and the line); the query searches the line text only (nth).
pick="$("$CURRENT_DIR/search.sh" --gen |
    fzf --print-query --delimiter="$sep" --with-nth=2,4 --nth=4 \
        --header 'Grep the scrollback of every pane; Enter jumps to the match.' \
        --bind "change:reload:'$CURRENT_DIR/search.sh' --gen")"
[ -n "$pick" ] || exit 0

# --print-query: the first line is the query itself, the line after it the
# picked row. An empty query (Enter on the tail frame) just switches.
IFS= read -r query <<< "$pick"
row="${pick#*$'\n'}"
pane_id="${row%%"$sep"*}"
[ -n "$pane_id" ] || exit 0
# switch-client -t accepts a pane and changes session, window and pane with
# it, pinned to the client that opened the menu like every other picker.
tmux switch-client $TMUX_FZF_CLIENT_ARG -t "$pane_id"
if [ -n "$query" ]; then
    tmux send-keys -t "$pane_id" -X copy-mode -X search-forward -- "$query"
fi
