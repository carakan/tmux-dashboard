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

task_running() { # <pane_id> — 0 when the pane still exists
    [ -n "$1" ] || return 1
    tmux list-panes -a -F '#{pane_id}' 2>/dev/null | grep -qxF "$1"
}

task_port() { # <pane_id> — the first TCP port its process tree listens on
    local pid pids
    pid=$(tmux display-message -p -t "$1" '#{pane_pid}' 2>/dev/null) || return 0
    [ -n "$pid" ] || return 0
    # one level of children: a dev server is usually started by a wrapper
    pids="$pid $(ps -axo pid=,ppid= 2>/dev/null | awk -v p="$pid" '$2 == p {print $1}' | tr '\n' ' ')"
    command -v lsof >/dev/null 2>&1 || return 0
    lsof -nP -iTCP -sTCP:LISTEN -a -p "$(printf '%s' "$pids" | tr ' ' ',' | sed 's/,$//')" 2>/dev/null \
        | awk 'NR > 1 { sub(/.*:/, "", $9); print $9; exit }'
}

tasks_lines() {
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

if [ ! -s "$file" ]; then
    tmux display-message $TMUX_FZF_CLIENT_ARG \
        'tasks: none recorded (tasks.sh add <command> [directory])'
    exit 0
fi

lines=$(tasks_lines)
if [ -z "$lines" ]; then
    tmux display-message $TMUX_FZF_CLIENT_ARG 'tasks: none recorded'
    exit 0
fi

ftr="$("$mru" footer tasks)"
pick=$(printf '%s\n' "$lines" |
    "$mru" suggest tasks |
    fzf --delimiter=$'\t' --with-nth=2.. \
    --header 'Background tasks — Enter to focus, restart or remove' ${ftr:+--footer="$ftr"})
[ -n "$pick" ] || exit 0
"$mru" record tasks "$pick"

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