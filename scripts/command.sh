#!/usr/bin/env bash

CURRENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$CURRENT_DIR/.envs"

mru="$CURRENT_DIR/mru.sh"
target_origin=$(tmux list-commands)
ftr="$("$mru" footer command)"
pick=$(printf "[cancel]\n%s" "$target_origin" |
    "$mru" suggest command |
    fzf --header 'Select a command.' ${ftr:+--footer="$ftr"})
[ -n "$pick" ] && [ "$pick" != "[cancel]" ] && "$mru" record command "$pick"
target=$(printf '%s' "$pick" | cut -d ' ' -f 1)

[[ "$target" == "[cancel]" || -z "$target" ]] && exit
tmux command-prompt -I "$target"
