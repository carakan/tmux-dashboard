#!/usr/bin/env bash
#
# Structured decisions picker (P0-10A): every pane whose agent wrote a fresh
# `.decision` sidecar ({"id","question","options":[{"label","send"}],"risk"})
# is an open question waiting for an answer. This picker lists the open
# decisions, asks which option to pick for the chosen one, and answers it
# through `agent-hub.sh decision answer` (send the option's text + Enter,
# log it, ack the pane, remove the file). [cancel] or Esc does nothing.
CURRENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/.envs
source "$CURRENT_DIR/.envs"

sep=$'\x1f'
hub="$CURRENT_DIR/agent-hub.sh"

list="$("$hub" decision list 2>/dev/null)"
if [ -z "$list" ]; then
    printf 'no open decisions\n'
    exit 0
fi

disp="$(printf '%s\n' "$list" | awk -v us="$sep" 'BEGIN { FS = us } { printf "%-6s %-6s %s\n", $1, $3, $4 }')"
pick="$(printf '%s\n%s\n' "$disp" '[cancel]' |
    fzf --header 'Open decisions — pick one to answer.')"
[ -n "$pick" ] || exit 0
[ "$pick" = "[cancel]" ] && exit 0
pane="${pick%% *}"

row="$(printf '%s\n' "$list" | awk -v us="$sep" -v p="$pane" 'BEGIN { FS = us } $1 == p { print $3 us $4; exit }')"
risk="${row%%"$sep"*}"
question="${row#*"$sep"}"
opts="$("$hub" decision show "$pane" 2>/dev/null | grep -E '^[0-9]+\)')"
[ -n "$opts" ] || exit 0

opick="$(printf '%s\n%s\n' "$opts" '[cancel]' |
    fzf --header "$question — risk: $risk")"
[ -n "$opick" ] || exit 0
[ "$opick" = "[cancel]" ] && exit 0
n="${opick%%)*}"
[[ "$n" =~ ^[0-9]+$ ]] || exit 0
"$hub" decision answer "$pane" "$n"
