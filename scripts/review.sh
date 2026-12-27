#!/usr/bin/env bash
#
# Diff review with line comments, sent back as one review round. The picker
# lists the changed files of a repo with their +/- counts and previews the
# whole file in context with the changed lines tinted (git delta when it is
# on the path, plain git otherwise); entering a file picks a changed line and
# drafts a comment for it. Drafts live in a per-repo cache file, so they
# survive restarts, and alt-c assembles them into one numbered review prompt
# and sends it to the agent pane.
#
#   review.sh [repo]                picker (repo defaults to the current pane)
#   review.sh files [repo]          changed files with +/- counts
#   review.sh lines <file> [repo]   the changed lines of one file
#   review.sh comment <file> [repo] draft a comment for a changed line
#   review.sh send [repo] [pane]    send the drafts as one numbered round
#   review.sh drafts [repo]         the drafts, oldest first
#   review.sh handled <id> [repo]   mark a draft handled (for agents)
#   review.sh forget <id> [repo]    drop one draft
#   review.sh forget-all [repo]     drop every draft of the repo
#
# Draft ids are stable (C1, C2, …) so an agent can mark them handled with
# "review.sh handled <id>" once it is done with them.
CURRENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/.envs
source "$CURRENT_DIR/.envs"
sep=$'\x1f'

repo_dir() { # <arg-or-empty> — the repo to review
    local r="$1"
    if [ -n "$r" ] && [ -e "$r/.git" ]; then
        printf '%s\n' "$r"
        return 0
    fi
    r=$(tmux display-message -p $TMUX_FZF_CLIENT_ARG '#{pane_current_path}' 2>/dev/null)
    [ -n "$r" ] && [ -d "$r" ] || r="$PWD"
    printf '%s\n' "$r"
}

cache_dir="${XDG_CACHE_HOME:-$HOME/.cache}/tmux-fzf-review"

cache_file() { # <repo> — the draft cache of one repo
    printf '%s/%s\n' "$cache_dir" "$(printf '%s' "$1" | tr -c 'A-Za-z0-9._-' '_')"
}

changed_files() { # <repo> — "path<US>+adds<US>-dels", numstat order
    git -C "$repo" diff HEAD --numstat 2>/dev/null |
        awk -F '\t' -v s="$sep" '{ printf "%s%s+%s%s-%s\n", $3, s, $1, s, $2 }'
}

changed_lines() { # <repo> <file> — "newlineno<US>text" for added lines
    git -C "$repo" diff HEAD --unified=0 -- "$2" 2>/dev/null | awk -v s="$sep" '
        /^@@/ {
            match($0, /\+[0-9]+/); no = substr($0, RSTART + 1, RLENGTH - 1) + 0; next
        }
        /^\+\+\+/ { next }
        /^\+/ { printf "%d%s%s\n", no, s, substr($0, 2); no++; next }
    '
}

drafts() { # <repo> — the cache verbatim; one draft per line
    local f; f="$(cache_file "$1")"
    [ -s "$f" ] && cat "$f"
    return 0
}

next_id() { # <repo> — the next stable draft id
    local n=0 id
    while IFS="$sep" read -r id _ _ _ _; do
        case "$id" in
            C*) n=$(( n > ${id#C} ? n : ${id#C} )) ;;
        esac
    done < <(drafts "$1")
    printf 'C%d\n' $((n + 1))
}

add_draft() { # <repo> <file> <line> <text>
    mkdir -p "$cache_dir"
    local id; id="$(next_id "$1")"
    printf '%s%s%s%s%s%s%s%s%s\n' "$id" "$sep" "$2" "$sep" "$3" "$sep" "$4" "$sep" "draft" \
        >> "$(cache_file "$1")"
    printf '%s\n' "$id"
}

mark_draft() { # <repo> <id> <state>
    local f; f="$(cache_file "$1")"
    [ -s "$f" ] || return 0
    local tmp="$f.tmp" id file line text old
    while IFS="$sep" read -r id file line text old; do
        if [ "$id" = "$2" ]; then
            printf '%s%s%s%s%s%s%s%s%s\n' "$id" "$sep" "$file" "$sep" "$line" "$sep" "$text" "$sep" "$3" >> "$tmp"
        else
            printf '%s%s%s%s%s%s%s%s%s\n' "$id" "$sep" "$file" "$sep" "$line" "$sep" "$text" "$sep" "$old" >> "$tmp"
        fi
    done < "$f"
    mv "$tmp" "$f"
}

compose_round() { # <repo> — the numbered review prompt of the open drafts
    local repo="$1" n=0 id file line text out=""
    while IFS="$sep" read -r id file line text state; do
        case "$state" in
            draft)
                n=$((n + 1))
                out="${out}${n}. ${file}:${line}: ${text}
"
                ;;
        esac
    done < <(drafts "$repo")
    [ "$n" -gt 0 ] || return 1
    printf 'review round for %s:\n%s' "$(basename "$repo")" "$out"
}

send_round() { # <repo> <pane>
    local repo="$1" target="${2:-}" body id file line text
    body="$(compose_round "$repo")" || {
        tmux display-message $TMUX_FZF_CLIENT_ARG 'tmux-fzf: no review drafts yet' 2>/dev/null
        return 0
    }
    [ -n "$target" ] || target=$(tmux display-message -p $TMUX_FZF_CLIENT_ARG '#{pane_id}' 2>/dev/null)
    [ -n "$target" ] || { printf 'review: no target pane\n' >&2; return 1; }
    tmux send-keys -t "$target" -l -- "$body" && tmux send-keys -t "$target" Enter
    while IFS="$sep" read -r id file line text state; do
        [ "$state" = "draft" ] && mark_draft "$repo" "$id" sent
    done < <(drafts "$repo")
}

picker_lines() { # <repo> — the file picker's rows: path US display
    local repo="$1" path adds dels ndisp
    local drafts_n
    drafts_n=$(drafts "$repo" | grep -c "${sep}draft$" || true)
    while IFS="$sep" read -r path adds dels; do
        ndisp="$path ($adds/$dels)"
        [ "${drafts_n:-0}" -gt 0 ] && ndisp="$ndisp [$drafts_n drafts]"
        printf '%s%s%s\n' "$path" "$sep" "$ndisp"
    done < <(changed_files "$repo")
}

comment_flow() { # <repo> <file> — pick a changed line, draft its comment
    local repo="$1" file="$2" row no text draft_id
    row=$(changed_lines "$repo" "$file" |
        fzf --ansi --delimiter "$sep" --with-nth=2.. \
            --header "changed lines of $file — enter drafts a comment" \
            --preview "n=\"\$(echo \"{}\" | cut -d$sep -f1)\"; awk -v n=\"\$n\" 'NR>=n-4 && NR<=n+4 {printf \"%4d  %s\\n\", NR, \$0}' '$repo/$file'") || return 0
    [ -n "$row" ] || return 0
    no=${row%%$sep*}
    text=$(printf '' | fzf --print-query --header "draft comment for $file:$no") || return 0
    [ -n "$text" ] || return 0
    draft_id="$(add_draft "$repo" "$file" "$no" "$text")"
    tmux display-message $TMUX_FZF_CLIENT_ARG \
        "tmux-fzf: draft $draft_id saved — alt-c sends the review round" 2>/dev/null
}

run_picker() { # <repo-or-empty>
    repo="$(repo_dir "${1:-}")"
    git -C "$repo" rev-parse --is-inside-work-tree >/dev/null 2>&1 || {
        tmux display-message $TMUX_FZF_CLIENT_ARG "tmux-fzf: $repo is not a git repo" 2>/dev/null
        return 0
    }
    me="$CURRENT_DIR/review.sh"
    # the picker stays a loop: entering a file drafts its comment and
    # comes back here, so drafts accumulate until the user cancels out
    while :; do
        lines="$(picker_lines "$repo")"
        [ -n "$lines" ] || {
            tmux display-message $TMUX_FZF_CLIENT_ARG 'tmux-fzf: nothing to review — the work tree matches HEAD' 2>/dev/null
            return 0
        }
        pick=$(printf '%s\n' "$lines" | fzf \
            --ansi --delimiter "$sep" --with-nth=2.. \
            --header 'changed files — enter drafts a line comment, alt-c sends the round, alt-d drops all drafts' \
            --preview "p=\"\$(echo \"{}\" | cut -d$sep -f1)\"; if command -v delta >/dev/null 2>&1; then git -C '$repo' --no-pager diff HEAD --unified=99999 -- \"\$p\" | delta --paging=never; else git -C '$repo' --no-pager diff HEAD --unified=99999 -- \"\$p\"; fi" \
            --bind "alt-c:execute-silent(\"$me\" send '$repo')+abort" \
            --bind "alt-d:execute-silent(\"$me\" forget-all '$repo')+reload(\"$me\" --lines '$repo')") || return 0
        [ -n "$pick" ] || return 0
        comment_flow "$repo" "${pick%%$sep*}" || true
    done
}

case "${1:-}" in
    files)
        repo="$(repo_dir "${2:-}")"
        changed_files "$repo" | awk -F "$sep" '{ printf "%s %s %s\n", $1, $2, $3 }'
        ;;
    lines)
        repo="$(repo_dir "${3:-}")"
        changed_lines "$repo" "$2" | awk -F "$sep" '{ printf "%d  %s\n", $1, $2 }'
        ;;
    comment)
        repo="$(repo_dir "${3:-}")"
        file="$3"
        case "$file" in *"$sep"*) file="${file%%$sep*}" ;; esac
        comment_flow "$repo" "$file"
        ;;
    send)
        repo="$(repo_dir "$2")"
        shift 2 2>/dev/null || shift $#
        send_round "$repo" "${1:-}"
        ;;
    drafts)
        repo="$(repo_dir "${2:-}")"
        drafts "$repo" | awk -F "$sep" '{ printf "%s %s:%s [%s] %s\n", $1, $2, $3, $5, $4 }'
        ;;
    handled)
        repo="$(repo_dir "${3:-}")"
        mark_draft "$repo" "$2" handled
        ;;
    forget)
        repo="$(repo_dir "${3:-}")"
        f="$(cache_file "$repo")"
        grep -v "^$2$sep" "$f" > "$f.tmp" 2>/dev/null || true
        mv "$f.tmp" "$f"
        ;;
    forget-all)
        repo="$(repo_dir "${2:-}")"
        rm -f "$(cache_file "$repo")"
        ;;
    --lines)
        repo="$(repo_dir "${2:-}")"
        picker_lines "$repo"
        ;;
    "")
        run_picker ""
        ;;
    *)
        if [ -d "$1" ]; then
            run_picker "$1"
        else
            printf 'usage: review.sh [repo] | files | lines <file> | comment <file> | send [repo] [pane] | drafts | handled <id> | forget <id> | forget-all\n' >&2
            exit 2
        fi
        ;;
esac