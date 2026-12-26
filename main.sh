#!/usr/bin/env bash

CURRENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ -z "$TMUX_FZF_ORDER" ]] && TMUX_FZF_ORDER="copy-mode|session|window|pane|command|keybinding|clipboard|process|quota|tasks|revive"
source "$CURRENT_DIR/scripts/.envs"

items_origin="$(echo $TMUX_FZF_ORDER | tr '|' '\n')"

# remove copy-mode from options if we aren't in copy-mode
if [ "$(tmux display-message -p $TMUX_FZF_CLIENT_ARG '#{pane_in_mode}')" -eq 0 ]; then
    items_origin="$(echo "${items_origin}" | sed '/copy-mode/d')"
fi

if [[ ! -z "$TMUX_FZF_MENU" ]]; then
    items_origin+=$'\nmenu'
fi
items_origin+=$'\n[cancel]'
# Menu header: the plan-quota line when a provider actually reports limits —
# the AgentsTmux usage panel, compacted to one line. Providers that are not
# logged in or not installed say so in the report; the header drops those
# lines, so a machine with no agents gets a clean menu and no header at all.
# TMUX_FZF_MENU_USAGE=0 turns the probe off entirely.
hdr=""
if [ "${TMUX_FZF_MENU_USAGE:-1}" != "0" ] && [ -f "$CURRENT_DIR/scripts/quota.sh" ]; then
    hdr="$(TMUX_FZF_QUOTA_TIMEOUT="${TMUX_FZF_QUOTA_TIMEOUT:-6}" "$CURRENT_DIR/scripts/quota.sh" --report 2>/dev/null |
        grep -v -e 'not logged in' -e 'not installed' -e 'did not answer' -e 'mktemp failed' |
        awk 'BEGIN { ORS = "" } NR > 1 { printf "  ·  " } { printf "%s", $0 }')"
fi
# fzf reads the plugin defaults plus the user's own options from
# FZF_DEFAULT_OPTS (scripts/.envs) — no eval, so options are data, never code.
if [ -n "$hdr" ]; then
    item=$(echo "${items_origin}" | fzf --header="$hdr")
else
    item=$(echo "${items_origin}" | fzf)
fi
[[ "$item" == "[cancel]" || -z "$item" ]] && exit
# Hand the client geometry on to the sub-picker: scripts/.envs keys the whole
# compact layout off these two, so a picker launched without them would fall
# back to the desktop popup on a phone — the menu above is only the first hop.
tmux run-shell -b "TMUX_FZF_CLIENT='$TMUX_FZF_CLIENT' TMUX_FZF_CLIENT_WIDTH='$TMUX_FZF_CLIENT_WIDTH' TMUX_FZF_CLIENT_HEIGHT='$TMUX_FZF_CLIENT_HEIGHT' $CURRENT_DIR/scripts/${item}.sh"
