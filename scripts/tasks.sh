#!/usr/bin/env bash
#
# Background tasks: the dev servers, watchers and tunnels you keep running
# while your agents work. A registry file remembers each task's command and
# directory — and the pane it was launched in, for live status — so a task
# outlives the agent that started it and can be restarted from the picker.
#
#   tasks.sh                  picker: live state, focus, restart, remove
#   tasks.sh add <cmd> [dir]  record and launch a task; prints its pane id
CURRENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/.envs
source "$CURRENT_DIR/.envs"
mru="$CURRENT_DIR/mru.sh"

file="${XDG_CACHE_HOME:-$HOME/.cache}/tmux-fzf-tasks"
sep=$'\x1f'

task_running() { # <pane_id> — 0 when the pane still exists
    [ -n "$1" ] || return 1
    tmux list-panes -a -F '#{pane_id}' 2>/dev/null | grep -qxF "$1"
}

task_port() { # <pane_id> — the first TCP port its process tree listens on
    local pid pids
    pid=$(tmux display-message -p -t "$1" '#{pane_pid}' 2>/dev/null) || return 0
    [ -n "$pid" ] || return 0
    # one level of children: a dev server is usually started by a wrapper
    # command ps: a ps builtin shadows PATH in some shells and would hide
    # the stubs and the real process table alike
    pids="$pid $(command ps -axo pid=,ppid= 2>/dev/null | awk -v p="$pid" '$2 == p {print $1}' | tr '\n' ' ')"
    command -v lsof >/dev/null 2>&1 || return 0
    lsof -nP -iTCP -sTCP:LISTEN -a -p "$(printf '%s' "$pids" | tr ' ' ',' | sed 's/,$//')" 2>/dev/null \
        | awk 'NR > 1 { sub(/.*:/, "", $9); print $9; exit }'
}

tasks_lines() {
    # the registry rows and their live state live in the rust half; the body
    # below is the TMUX_FZF_NO_RUST=1 fallback the parity checks pin against
    local bin="$CURRENT_DIR/../rust/tmfzf-board/target/release/tmfzf-board"
    if [ "${TMUX_FZF_NO_RUST:-0}" != "1" ] && [ -x "$bin" ]; then
        "$bin" tasks
        return 0
    fi
    [ -s "$file" ] || return 0
    local id cmd path pane state port
    while IFS=$'\t' read -r id cmd path pane; do
        [ -n "$id" ] || continue
        if task_running "$pane"; then
            state="running"
            port=$(task_port "$pane")
            [ -n "$port" ] && state="$state :$port"
        else
            state="stopped"
        fi
        printf '%s\t%s\t%s\t%s\n' "$id" "$state" "$cmd" "$path"
    done < "$file"
}

if [ "${1:-}" = "add" ]; then
    shift
    cmd="${1:-}"
    path="${2:-$PWD}"
    if [ -z "$cmd" ]; then
        printf 'usage: tasks.sh add <command> [directory]\n' >&2
        exit 2
    fi
    pane=$(tmux new-window -d -P -F '#{pane_id}' -c "$path" "$cmd" 2>/dev/null)
    id=$(( $(wc -l < "$file" 2>/dev/null || echo 0) + 1 ))
    printf '%s\t%s\t%s\t%s\n' "$id" "$cmd" "$path" "$pane" >>"$file"
    printf '%s\n' "$pane"
    tmux display-message $TMUX_FZF_CLIENT_ARG "task $id recorded: $cmd"
    exit 0
fi

# Agent work first: what each agent pane is doing right now, with progress,
# from the .tasks sidecar contract or the agent's own store (omp transcripts);
# the custom registry below stays for the dev servers and watchers.
agent_lines="$("$CURRENT_DIR/agent-tasks.sh" 2>/dev/null)"
registry_lines="$(tasks_lines)"

if [ -z "$agent_lines" ] && [ -z "$registry_lines" ]; then
    tmux display-message $TMUX_FZF_CLIENT_ARG \
        'tasks: none recorded (tasks.sh add <command> [directory])'
    exit 0
fi

lines=""
if [ -n "$agent_lines" ]; then
    while IFS="$sep" read -r tag a b c; do
        [ -n "$tag" ] || continue
        case "$tag" in
            '@'*)
                lines+="${tag#@}	${a} (✔${b})"$'\n'
                ;;
            '#'*)
                # the pane id rides in the tag: #<pane_id>
                lines+="task:${tag#'#'}	${b}"$'\n'
                ;;
        esac
    done <<< "$agent_lines"
fi
if [ -n "$registry_lines" ]; then
    [ -n "$lines" ] && lines+=$'\n'
    lines+="$registry_lines"
fi

if [ -z "$lines" ]; then
    tmux display-message $TMUX_FZF_CLIENT_ARG \
        'tmux-fzf: no agent work and no background tasks yet' 2>/dev/null
    exit 0
fi

ftr="$("$mru" footer tasks)"
pick=$(printf '%s\n' "$lines" |
    "$mru" suggest tasks |
    fzf --delimiter=$'\t' --with-nth=2.. \
    --header 'Agent work and background tasks — Enter to focus, restart or remove' ${ftr:+--footer="$ftr"})
[ -n "$pick" ] || exit 0
"$mru" record tasks "$pick"

# an agent task line focuses the agent it belongs to; a registry line keeps
# the focus/restart/remove menu
case "$pick" in
    task:*)
        pane="${pick#task:}"
        pane="${pane%%	*}"
        task_running "$pane" && tmux select-pane -t "$pane"
        exit 0
        ;;
esac

id=$(printf '%s' "$pick" | cut -f1)
cmd=$(printf '%s' "$pick" | cut -f3)

ftr="$("$mru" footer tasks-action)"
action=$(printf 'focus\nrestart\nremove\n[cancel]' |
    "$mru" suggest tasks-action |
    fzf --header "Task $id: $cmd" ${ftr:+--footer="$ftr"})
[ -n "$action" ] && [ "$action" != "[cancel]" ] && "$mru" record tasks-action "$action"
case "$action" in
    focus)
        pane=$(awk -F'\t' -v id="$id" '$1 == id {print $4}' "$file")
        task_running "$pane" && tmux select-pane -t "$pane"
        ;;
    restart)
        newpane=$(tmux new-window -d -P -F '#{pane_id}' -c "$path" "$cmd" 2>/dev/null)
        awk -F'\t' -v OFS='\t' -v id="$id" -v np="$newpane" \
            '$1 == id { $4 = np } 1' "$file" >"$file.$$" && mv -f "$file.$$" "$file"
        tmux display-message $TMUX_FZF_CLIENT_ARG "task $id restarted"
        ;;
    remove)
        awk -F'\t' -v id="$id" '$1 != id' "$file" >"$file.$$" && mv -f "$file.$$" "$file"
        tmux display-message $TMUX_FZF_CLIENT_ARG "task $id removed"
        ;;
esac