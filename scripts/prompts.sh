#!/usr/bin/env bash
#
# Saved prompts and the send history. Named instructions live as one file per
# name under the cache; every send appends to a history log, so the picker can
# show what went where recently and re-send it without re-saving. Recency
# ordering of the saved prompts is the MRU log's: mru.sh keeps per-namespace
# logs and "record" is a single atomic append, so concurrent senders cannot
# corrupt it.
#
#   prompts.sh                     picker: saved prompts, then send history
#   prompts.sh save <name>         read the body from stdin, overwrite
#   prompts.sh list                name<US>first body line, one per line
#   prompts.sh send <name> [pane]  type the saved body into a pane and Enter
#   prompts.sh quick <pane> <text…>  send ad-hoc text, recorded in history
#   prompts.sh forget <name>       remove a saved prompt
#
# The picker's keys: enter sends to the current pane, alt-s picks the target
# pane, alt-c copies the body to the tmux buffer, alt-e edits a saved prompt,
# alt-d forgets one. History lines re-send verbatim.
CURRENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/.envs
source "$CURRENT_DIR/.envs"
mru="$CURRENT_DIR/mru.sh"
sep=$'\x1f'

dir="${XDG_CACHE_HOME:-$HOME/.cache}/tmux-fzf-prompts"
bodies="$dir/bodies"
hist="$dir/history"
HIST_CAP=50

sanitize() { # <name> — a filename-safe form of a prompt name
    printf '%s' "$1" | tr -c 'A-Za-z0-9._-' '_'
}

saved_file() { # <name>
    printf '%s/%s\n' "$dir" "$(sanitize "$1")"
}

body_of() { # <line> — the file holding the body a picked line will send
    case "$line_kind" in
        s) saved_file "$line_name" ;;
        *) printf '%s\n' "$line_body" ;;
    esac
}

record_send() { # <name> <target> <bodyfile>
    [ -d "$dir" ] || mkdir -p "$dir"
    printf '%s%s%s%s%s%s%s\n' \
        "$(date +%s)" "$sep" "$1" "$sep" "$2" "$sep" "$3" >> "$hist"
    "$mru" record prompts "$1" >/dev/null 2>&1 || true
    cap_hist
}

cap_hist() { # keep the newest HIST_CAP sends; drop the bodies only they used
    local n keep drop bp
    [ -s "$hist" ] || return 0
    n=$(wc -l < "$hist" | tr -d ' ')
    [ "$n" -gt "$HIST_CAP" ] || return 0
    keep="$hist.keep"
    drop="$hist.drop"
    tail -n "$HIST_CAP" "$hist" > "$keep"
    awk -v n="$n" 'NR <= n - 50' "$hist" > "$drop"
    while IFS="$sep" read -r _ _ _ bp; do
        case "$bp" in
            "$bodies"/*)
                [ -f "$bp" ] && grep -qF "$bp" "$keep" || rm -f "$bp"
                ;;
        esac
    done < "$drop"
    mv "$keep" "$hist"
    rm -f "$drop"
}

do_send() { # <bodyfile> <target> <name>
    local target="$2" body
    [ -n "$target" ] || target=$(tmux display-message -p $TMUX_FZF_CLIENT_ARG '#{pane_id}' 2>/dev/null)
    [ -n "$target" ] || { printf 'prompts: no target pane\n' >&2; return 1; }
    body="$(cat "$1")"
    [ -n "$body" ] || { printf 'prompts: empty body\n' >&2; return 1; }
    tmux send-keys -t "$target" -l -- "$body" && tmux send-keys -t "$target" Enter
    record_send "$3" "$target" "$1"
}

saved_names() { # every saved prompt, alphabetical — not the history log
    [ -d "$dir" ] || return 0
    local f base
    for f in "$dir"/*; do
        [ -f "$f" ] || continue
        base="$(basename "$f")"
        [ "$base" = "history" ] && continue
        printf '%s\n' "$base"
    done | sort
}

ordered_saved() { # saved prompts, most recently sent first, then the rest
    local used name
    used=$("$mru" top prompts 2>/dev/null | awk -F "$sep" '{print $NF}' | awk '!seen[$0]++')
    local all
    all="$(saved_names)"
    for name in $used; do
        [ -f "$(saved_file "$name")" ] && printf '%s\n' "$name"
    done
    for name in $all; do
        case $'\n'"$used"$'\n' in
            *$'\n'"$name"$'\n'*) : ;;
            *) printf '%s\n' "$name" ;;
        esac
    done
}

picker_lines() {
    local name preview body
    for name in $(ordered_saved); do
        body="$(saved_file "$name")"
        preview="$(tmux_fzf_trunc 60 "$(head -1 "$body")")"
        printf '%s%s%s%s%s\n' s "$sep" "$name" "$sep" "$preview"
    done
    # the newest sends first: the log is newest-last, so read it backwards
    # (awk, not tac: the scripts stay portable to BSD and bash 3.2)
    if [ -s "$hist" ]; then
        local target bp
        awk '{ a[NR] = $0 } END { for (i = NR; i >= 1; i--) print a[i] }' "$hist" |
            head -n 10 | while IFS="$sep" read -r _ name target bp; do
                preview="$(tmux_fzf_trunc 44 "$(head -1 "$bp" 2>/dev/null)")"
                printf '%s%s%s%s%s%s%s%s%s\n' \
                    h "$sep" "$name" "$sep" "to $target: $preview" "$sep" "$target" "$sep" "$bp"
            done
    fi
}

parse_line() { # sets line_kind line_name line_target line_body
    line_kind="${1%%"$sep"*}"
    line_name=""
    line_target=""
    line_body=""
    if [ "$line_kind" = "s" ]; then
        line_name="${1#"s$sep"}"
        line_name="${line_name%%"$sep"*}"
        line_body="$(saved_file "$line_name")"
    else
        line_name="${1#"h$sep"}"
        line_name="${line_name%%"$sep"*}"
        line_target=$(printf '%s' "$1" | awk -F "$sep" '{print $4}')
        line_body=$(printf '%s' "$1" | awk -F "$sep" '{print $5}')
    fi
}

case "${1:-}" in
    save)
        name="${2:-}"
        [ -n "$name" ] || { printf 'usage: prompts.sh save <name> (body on stdin)\n' >&2; exit 2; }
        mkdir -p "$dir"
        cat > "$(saved_file "$name")"
        ;;
    list)
        for name in $(saved_names); do
            body="$(saved_file "$name")"
            printf '%s%s%s\n' "$name" "$sep" "$(tmux_fzf_trunc 60 "$(head -1 "$body")")"
        done
        ;;
    send)
        name="${2:-}"
        [ -n "$name" ] || { printf 'usage: prompts.sh send <name> [pane]\n' >&2; exit 2; }
        body="$(saved_file "$name")"
        [ -f "$body" ] || { printf 'prompts: no saved prompt named %s\n' "$name" >&2; exit 1; }
        do_send "$body" "${3:-}" "$name"
        ;;
    quick)
        pane="${2:-}"
        shift 2 2>/dev/null || shift $#
        text="$*"
        [ -n "$pane" ] || { printf 'usage: prompts.sh quick <pane> <text…>\n' >&2; exit 2; }
        mkdir -p "$bodies"
        bp="$(mktemp "$bodies/body.XXXXXX")"
        printf '%s\n' "$text" > "$bp"
        do_send "$bp" "$pane" "(ad-hoc)"
        ;;
    forget)
        name="${2:-}"
        rm -f "$(saved_file "$name")"
        ;;
    preview)
        parse_line "${2:-}"
        cat "$(body_of)" 2>/dev/null
        ;;
    send-pick)
        parse_line "${2:-}"
        target=$(tmux list-panes -a -F "#{pane_id}${sep}#{session_name}:#{window_index}.#{pane_index}${sep}#{pane_current_path}" 2>/dev/null |
            fzf --ansi --delimiter "$sep" --with-nth=2.. --no-sort \
                --header 'Send to which pane?' --height 40% --border)
        [ -n "$target" ] || exit 0
        target="${target%%"$sep"*}"
        do_send "$(body_of)" "$target" "$line_name"
        ;;
    edit)
        parse_line "${2:-}"
        editor="${EDITOR:-vi}"
        "$editor" "$(body_of)"
        ;;
    copy)
        parse_line "${2:-}"
        tmux load-buffer - < "$(body_of)" 2>/dev/null
        tmux display-message $TMUX_FZF_CLIENT_ARG 'tmux-fzf: prompt copied to the tmux buffer' 2>/dev/null
        ;;
    forget-line)
        parse_line "${2:-}"
        [ "$line_kind" = "s" ] && rm -f "$(body_of)"
        ;;
    "")
        lines="$(picker_lines)"
        [ -n "$lines" ] || {
            tmux display-message $TMUX_FZF_CLIENT_ARG \
                'tmux-fzf: no saved prompts yet — prompts.sh save <name> reads one from stdin' 2>/dev/null
            exit 0
        }
        me="$CURRENT_DIR/prompts.sh"
        pick=$(printf '%s\n' "$lines" | fzf \
            --ansi --delimiter "$sep" --with-nth=3.. \
            --header 'saved prompts, then recent sends — enter sends here, alt-s picks a pane, alt-c copies, alt-e edits, alt-d forgets' \
            --preview "$me preview {}" \
            --bind "alt-s:execute-silent(\"$me\" send-pick {})+abort" \
            --bind "alt-c:execute-silent(\"$me\" copy {})" \
            --bind "alt-e:execute-silent(\"$me\" edit {})+reload(\"$me\" --lines 2>/dev/null || true)" \
            --bind "alt-d:execute-silent(\"$me\" forget-line {})+reload(\"$me\" --lines 2>/dev/null || true)")
        [ -n "$pick" ] || exit 0
        parse_line "$pick"
        do_send "$(body_of)" "" "$line_name"
        ;;
    --lines)
        picker_lines
        ;;
    *)
        printf 'usage: prompts.sh [save <name> | list | send <name> [pane] | quick <pane> <text…> | forget <name>]\n' >&2
        exit 2
        ;;
esac