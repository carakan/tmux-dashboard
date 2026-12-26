#!/usr/bin/env bash

CURRENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$CURRENT_DIR/.envs"

# [cancel] on top without a sed fork: the list goes through a variable
keys=$(tmux list-keys)
mru="$CURRENT_DIR/mru.sh"
ftr="$("$mru" footer keybinding)"
target=$(printf '[cancel]\n%s\n' "$keys" |
    "$mru" suggest keybinding |
    fzf --header 'Select a key binding.' ${ftr:+--footer="$ftr"})
[ -n "$target" ] && [ "$target" != "[cancel]" ] && "$mru" record keybinding "$target"

[[ "$target" == "[cancel]" || -z "$target" ]] && exit
if [[ "$target" == *"copy-mode"* && "$target" != *"prefix"* ]]; then
    tmux copy-mode
fi
# one awk, not awk+sed: drop the first four list-keys fields ("bind-key -T
# prefix KEY") and the leading spaces; xargs runs the remainder as a command
printf '%s\n' "$target" | awk '{ $1=$2=$3=$4=""; sub(/^ +/, ""); print }' | xargs tmux
