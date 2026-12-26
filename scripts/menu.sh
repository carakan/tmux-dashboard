#!/usr/bin/env bash

CURRENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$CURRENT_DIR/.envs"

# get front end list — TMUX_FZF_MENU is a list of item/command pairs
# separated by \n: odd lines are the choices, the line after each is the
# command it runs. One awk pass reads the choices; the old head/tail/wc loop
# forked four processes per pair.
tmux_fzf_menu_origin=$TMUX_FZF_MENU
# Quicksilver lines: the choice, a unit separator, then the command it runs
# in dim ANSI. The command rides on the line, so the query matches it too —
# typing "nano" expands every feature that opens nano — while the bright
# part stays the choice and the preview peeks the exact command before the
# jump. A trailing choice without a command line stays bare and runs nothing.
menu_sep=$'\x1f'
front_end_list=$(echo -e "$tmux_fzf_menu_origin" | awk -v sep="$menu_sep" -v esc="$(printf '\033')" '
    NR % 2 == 1 { if (NR > 1 && !has) print buf; buf = $0; has = 0; next }
    { printf "%s%s%s[2m%s%s[0m\n", buf, sep, esc, $0, esc; has = 1 }
    END { if (!has && buf != "") print buf }')
# The peek: the paired command without its color codes.
menu_peek="sed -e \"s/^[^$menu_sep]*$menu_sep//\" -e \"s/$(printf '\033')\\[[0-9;]*m//g\""

target=$(printf "%s\n[cancel]" "$front_end_list" | fzf --ansi --preview="$menu_peek")

[[ "$target" == "[cancel]" || -z "$target" ]] && exit
# The command is the field after the separator, in dim color: strip the
# separator and the color codes. A bare choice (no separator) runs nothing.
[[ "$target" == *"$menu_sep"* ]] || exit
menu_cmd=${target#*"$menu_sep"}
menu_cmd=${menu_cmd//$'\e[2m'/}
menu_cmd=${menu_cmd//$'\e[0m'/}

# The command is a single line; call it directly (the old xargs -I{} form
# passed it as one argument by accident of quoting)
if [[ -n "$menu_cmd" ]]; then
    if [[ -z "$TMUX_FZF_MENU_POPUP" ]]; then
        tmux -c "$menu_cmd"
    else
        tmux popup \
            -xC \
            -yC \
            -w"${TMUX_FZF_MENU_POPUP_WIDTH:-50%}" \
            -h"${TMUX_FZF_MENU_POPUP_HEIGHT:-50%}" \
            "$menu_cmd" || true
    fi
fi
