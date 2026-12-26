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
# Usage log, same convention as the MRU file: one outcome per line at
# ${XDG_CACHE_HOME:-~/.cache}/tmux-fzf-menu-usage, capped at the last 500.
usage_file="${XDG_CACHE_HOME:-$HOME/.cache}/tmux-fzf-menu-usage"
mkdir -p "${XDG_CACHE_HOME:-$HOME/.cache}" 2>/dev/null

# Bottom of the menu: the three most-used entries (by use count, most recent
# first on ties) plus a cancelled counter, in fzf's own footer strip so no
# list entry moves. Silent while nothing was ever picked.
foot=""
if [ -s "$usage_file" ]; then
    top3="$(awk '$0 != "cancel" { c[$0]++; last[$0] = NR }
        END { for (k in c) printf "%d %d %s\n", c[k], last[k], k }' "$usage_file" |
        sort -k1,1nr -k2,2nr | head -3 |
        awk 'BEGIN { ORS = "" } NR > 1 { printf "  ·  " } { printf "%s ×%s", $3, $1 }')"
    n_cancel="$(grep -c '^cancel$' "$usage_file" 2>/dev/null || true)"
    foot=""
    [ -n "$top3" ] && foot="★ $top3"
    case "$n_cancel" in
        '' | 0) ;;
        *) foot="${foot:+$foot  ·  }cancelled ×$n_cancel" ;;
    esac
fi

# fzf reads the plugin defaults plus the user's own options from
# FZF_DEFAULT_OPTS (scripts/.envs) — no eval, so options are data, never code.
# Our own flags go last: last-occurrence-wins is the plugin's contract with
# FZF_DEFAULT_OPTS everywhere else too.
fzf_args=()
[ -n "$hdr" ] && fzf_args+=(--header="$hdr")
[ -n "$foot" ] && fzf_args+=(--footer="$foot")
item=$(echo "${items_origin}" | fzf "${fzf_args[@]}")
if [[ "$item" == "[cancel]" || -z "$item" ]]; then
    # A cancellation is an outcome like any other: the footer counts it, and
    # the status line says so instead of closing in silence.
    printf 'cancel\n' >>"$usage_file" 2>/dev/null
    tmux display-message $TMUX_FZF_CLIENT_ARG 'tmux-fzf: menu cancelled' 2>/dev/null
    exit
fi
printf '%s\n' "$item" >>"$usage_file" 2>/dev/null
if [ -s "$usage_file" ] && [ "$(wc -l <"$usage_file")" -gt 500 ]; then
    tail -500 "$usage_file" >"$usage_file.tmp" && mv "$usage_file.tmp" "$usage_file"
fi
# Hand the client geometry on to the sub-picker: scripts/.envs keys the whole
# compact layout off these two, so a picker launched without them would fall
# back to the desktop popup on a phone — the menu above is only the first hop.
tmux run-shell -b "TMUX_FZF_CLIENT='$TMUX_FZF_CLIENT' TMUX_FZF_CLIENT_WIDTH='$TMUX_FZF_CLIENT_WIDTH' TMUX_FZF_CLIENT_HEIGHT='$TMUX_FZF_CLIENT_HEIGHT' $CURRENT_DIR/scripts/${item}.sh"
