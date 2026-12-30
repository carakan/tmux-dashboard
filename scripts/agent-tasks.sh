#!/usr/bin/env bash
#
# What the agents are doing: one task list per agent pane, with progress.
#
#   agent-tasks.sh          grouped blocks, tasks.sh renders them
#
# Two sources, sidecar first:
#
#   1. ${XDG_CACHE_HOME:-~/.cache}/tmux-agent-status/panes/<session>_<pane>.tasks
#      — the contract any agent or hook can write: one task per line,
#      "state<US>text" (unit separator) with state in todo|doing|done.
#   2. the agent's own store when it keeps one on disk — today that is omp:
#      its session transcripts under ~/.omp/agent/sessions/<path-with-dashes>/
#      carry the todo tool calls; the newest transcript for the pane's
#      directory is replayed (init/list replaces the list, append adds, done
#      marks the listed items) so the picker shows exactly what that omp
#      session believes it is working on.
#
# Output, one block per agent that has tasks:
#
#   @<pane_id><US><label><US><done>/<total>
#   #<pane_id><US><state><US><text>        (one per task, in order)
#
# Agents without tasks emit nothing, so the caller degrades silently.

CURRENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/.envs
source "$CURRENT_DIR/.envs"

sep=$'\x1f'
tas_dir="${XDG_CACHE_HOME:-$HOME/.cache}/tmux-agent-status"
omp_sessions="${OMP_SESSION_DIR:-$HOME/.omp/agent/sessions}"

# The discovery and the transcript replay live in the rust half; the body
# below is the TMUX_FZF_NO_RUST=1 fallback the parity checks pin against.
bin="$CURRENT_DIR/../rust/tmfzf-board/target/release/tmfzf-board"
if [ "${TMUX_FZF_NO_RUST:-0}" != "1" ] && [ -x "$bin" ]; then
    exec "$bin" agent-tasks
fi

# Replay one omp transcript: the todo tool calls in order become the task
# list. init/list replaces, append adds, done marks; later calls win.
omp_replay() { # omp_replay <jsonl>
    awk -v OFS='\t' '
        index($0, "\"name\":\"todo\"") == 0 { next }
        {
            op = ""
            if (match($0, /"op":"[a-z]+"/)) {
                op = substr($0, RSTART + 6, RLENGTH - 7)
            }
            items = ""
            if (match($0, /"items":\[[^]]*\]/)) {
                items = substr($0, RSTART + 9, RLENGTH - 10)
            }
            # JSON array elements are separated by a bare quote-comma-quote
            n = split(items, arr, "\",\"")
            m = 0
            for (i = 1; i <= n; i++) {
                gsub(/^"|"$/, "", arr[i])
                if (arr[i] != "") vals[++m] = arr[i]
            }
            # the reset belongs to the whole call, not to each item: deleting
            # inside the item loop wipes the items added a step earlier
            if (op == "init" || op == "list") {
                delete order; delete state; cnt = 0
            } else if (op == "done") {
                for (i = 1; i <= m; i++)
                    if (text[vals[i]] != "") state[text[vals[i]]] = "done"
                next
            }
            # init/list reset above and then fall through: the fresh call
            # carries the new list; append and unknown ops add to it
            for (i = 1; i <= m; i++) {
                if (vals[i] in state) continue
                if (!(vals[i] in order)) order[++cnt] = vals[i]
                text[vals[i]] = vals[i]
                state[vals[i]] = "todo"
            }
        }
        END {
            # the contract separates state and text with the unit separator,
            # the same as the .tasks sidecar files
            for (i = 1; i <= cnt; i++)
                printf "%s\037%s\n", state[order[i]], order[i]
        }
    ' "$1"
}

# omp_has_jsonl <dir> — the directory holds a session transcript
omp_has_jsonl() { # omp_has_jsonl <dir>
    local f
    for f in "$1"/*.jsonl; do [[ -e "$f" ]] && return 0; done
    return 1
}

# omp_transcript <pane-path> — the newest session transcript of the pane's
# directory, or nothing. The session directory is the first candidate that
# exists and holds a *.jsonl, in the order omp names them: the legacy direct
# form (the path with every slash turned into a dash), the home form (a dash
# plus the path relative to $HOME with slashes turned into dashes), and the
# absolute form (double dashes around the absolute path with its leading
# slash removed and every slash turned into a dash) — tried as given and
# symlink-resolved alike, so a pane in /tmp finds --private-tmp--. The
# newest *.jsonl of that directory is the live session — the same discovery
# .pane-render's adapter uses.
omp_transcript() { # omp_transcript <path>
    local path="$1" dir cand rel newest
    [[ -d "$omp_sessions" ]] || return 1
    dir=""
    # the legacy direct form: the path with every slash turned into a dash
    cand="${omp_sessions}/${path//\//-}"
    if [[ -d "$cand" ]] && omp_has_jsonl "$cand"; then
        dir="$cand"
    fi
    # the home form: a dash plus the home-relative path
    if [[ -z "$dir" && "$path" == "$HOME"/* ]]; then
        rel="${path#"$HOME"/}"
        cand="${omp_sessions}/-${rel//\//-}"
        if [[ -d "$cand" ]] && omp_has_jsonl "$cand"; then
            dir="$cand"
        fi
    fi
    # the absolute form: double dashes around the path without its leading
    # slash — as given, then with the symlinks resolved (/tmp is
    # /private/tmp on macOS)
    if [[ -z "$dir" && "$path" == /* ]]; then
        rel="${path#/}"
        cand="${omp_sessions}/--${rel//\//-}--"
        if [[ -d "$cand" ]] && omp_has_jsonl "$cand"; then
            dir="$cand"
        else
            rel="$(cd -P -- "$path" 2>/dev/null && pwd)"
            if [[ -n "$rel" && "$rel" != "$path" ]]; then
                rel="${rel#/}"
                cand="${omp_sessions}/--${rel//\//-}--"
                if [[ -d "$cand" ]] && omp_has_jsonl "$cand"; then
                    dir="$cand"
                fi
            fi
        fi
    fi
    [[ -n "$dir" ]] || return 1
    newest="$(ls -t "$dir"/*.jsonl 2>/dev/null | head -1)"
    [[ -n "$newest" ]] || return 1
    printf '%s\n' "$newest"
}

agent_lines() {
    local agents pid target path kind state sess label done total line
    agents="$("$CURRENT_DIR/.pane-render" agents 2>/dev/null)" || return 0
    [ -n "$agents" ] || return 0
    while IFS="$sep" read -r pid target path kind state parent orch apid detail; do
        [ -n "$pid" ] || continue
        local file="" replay=""
        # the sidecar keys by session and pane id, like the status files:
        # the agent pane in session main with id %6 is main_%6.tasks
        if [ -n "$tas_dir" ]; then
            local key="${target%%:*}"
            if [ -f "$tas_dir/panes/${key}_${pid}.tasks" ]; then
                file="$tas_dir/panes/${key}_${pid}.tasks"
            fi
        fi
        if [ -z "$file" ] && [ "$kind" = "omp" ]; then
            local tr
            tr="$(omp_transcript "$path")" || tr=""
            [ -n "$tr" ] && file="$tr" && local replay=1
        fi
        [ -n "$file" ] || continue
        local tasks=""
        if [ -n "$replay" ]; then
            tasks="$(omp_replay "$file")"
        else
            tasks="$(cat "$file")"
        fi
        [ -n "$tasks" ] || continue
        done=0; total=0
        while IFS="$sep" read -r st tx; do
            tx="${tx#"${tx%%[![:space:]]*}"}"
            [ -n "$tx" ] || continue
            case "$st" in done) done=$((done + 1)) ;; esac
            total=$((total + 1))
        done <<< "$tasks"
        [ "$total" -gt 0 ] || continue
        label="$kind $(basename "$path")"
        printf '@%s%s%s%s%s/%s\n' "$pid" "$sep" "$label" "$sep" "$done" "$total"
        while IFS="$sep" read -r st tx; do
            tx="${tx#"${tx%%[![:space:]]*}"}"
            [ -n "$tx" ] || continue
            case "$st" in
                done) g='✔' ;;
                doing) g='▶' ;;
                *) g='○' ;;
            esac
            printf '#%s%s%s%s%s\n' "$pid" "$sep" "$st" "$sep" "$g $tx"
        done <<< "$tasks"
    done <<< "$agents"
}

agent_lines