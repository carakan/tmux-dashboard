#!/usr/bin/env bash

CURRENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ -z "$TMUX_FZF_ORDER" ]] && TMUX_FZF_ORDER="copy-mode|session|window|pane|command|keybinding|clipboard|process|quota|tasks|prompts|review|revive|inbox|decisions|search"
source "$CURRENT_DIR/scripts/.envs"

items_origin="$(echo $TMUX_FZF_ORDER | tr '|' '\n')"

# remove copy-mode from options if we aren't in copy-mode
if [ "$(tmux display-message -p $TMUX_FZF_CLIENT_ARG '#{pane_in_mode}')" -eq 0 ]; then
    items_origin="$(echo "${items_origin}" | sed '/copy-mode/d')"
fi

if [[ ! -z "$TMUX_FZF_MENU" ]]; then
    items_origin+=$'\nmenu'
fi
# The cancel row is the generator's own: .menu-gen appends it last on every
# frame, so the catalog must not carry a second one.
# Quicksilver lines: the feature, a unit separator, then a dim one-line
# description of the sub-options the entry opens. The description rides on
# the line, so the query matches it too — typing "detach" expands the
# session entry — while the bright part stays the feature name and the
# preview peeks the description before the jump.
menu_sep=$'\x1f'
menu_desc() {
    case "$1" in
        session) echo 'switch, new, rename, detach, kill' ;;
        window) echo 'switch, link, move, swap, rename, kill' ;;
        pane) echo 'switch, break, join, swap, layout, kill, resize, cleanup' ;;
        process) echo 'display, terminate, kill, interrupt, continue, stop, quit, hangup' ;;
        command) echo 'run any tmux command by name' ;;
        keybinding) echo 'look up and execute a key binding' ;;
        clipboard) echo 'search clipboard history, paste or copy' ;;
        quota) echo 'claude and codex usage limits' ;;
        tasks) echo 'agent task lists and the command registry' ;;
        prompts) echo 'saved prompts and the send history' ;;
        review) echo 'diff review with line comments' ;;
        revive) echo 'revive recently closed agent panes' ;;
        inbox) echo 'unread agent completions — jump to one and clear it' ;;
        decisions) echo 'open structured decisions — pick an option to answer' ;;
        copy-mode) echo 'copy-mode commands for the current selection' ;;
        search) echo 'grep the scrollback of every pane and jump to the match' ;;
        menu) echo 'your own commands from TMUX_FZF_MENU' ;;
        *) echo '' ;;
    esac
}
# The sub-options an entry opens, space separated: picking one from the
# expanded list dispatches the script with the action already chosen, so
# the hop through the sub-picker disappears.
menu_subs() {
    case "$1" in
        session) echo 'switch new rename detach kill' ;;
        window) echo 'switch link move swap rename kill' ;;
        pane) echo 'switch break join swap layout kill resize cleanup' ;;
        process) echo 'display terminate kill interrupt continue stop quit hangup' ;;
        *) echo '' ;;
    esac
}
menu_esc=$(printf '\033')
# The catalog the generator reads: one "item<US>description<US>sub-options"
# line per entry. The generator emits the flat feature list while the query
# is empty and expands the child lines the moment typing starts.
menu_catalog=""
while IFS= read -r menu_item; do
    [ -n "$menu_item" ] || continue
    menu_catalog+="$menu_item$menu_sep$(menu_desc "$menu_item")$menu_sep$(menu_subs "$menu_item")"$'\n'
done <<< "$items_origin"
export TMUX_FZF_MENU_CATALOG="$menu_catalog"
menu_gen="$CURRENT_DIR/scripts/.menu-gen"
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
# Every menu outcome lands in the shared per-namespace MRU log ("menu"), the
# same append-only store the pickers' suggestions and recency sort use.
mru="$CURRENT_DIR/scripts/mru.sh"
mfile="$("$mru" file menu)"

# Bottom of the menu: the three most-used entries (by use count, most recent
# first on ties) plus a cancelled counter, in fzf's own footer strip so no
# list entry moves. Silent while nothing was ever picked.
foot=""
top3="$("$mru" top menu 0 | grep -v 'cancel$' | head -3 |
    awk -F $'\x1f' 'BEGIN { ORS = "" } NR > 1 { printf "  ·  " } { printf "%s ×%s", $2, $1 }')"
[ -n "$top3" ] && foot="★ $top3"
n_cancel=0
[ -f "$mfile" ] && n_cancel="$(grep -c '^cancel$' "$mfile" 2>/dev/null || true)"
case "$n_cancel" in
    '' | 0) ;;
    *) foot="${foot:+$foot  ·  }cancelled ×$n_cancel" ;;
esac

# fzf reads the plugin defaults plus the user's own options from
# FZF_DEFAULT_OPTS (scripts/.envs) — no eval, so options are data, never code.
# Our own flags go last: last-occurrence-wins is the plugin's contract with
# FZF_DEFAULT_OPTS everywhere else too.
fzf_args=()
[ -n "$hdr" ] && fzf_args+=(--header="$hdr")
[ -n "$foot" ] && fzf_args+=(--footer="$foot")
fzf_args+=(--ansi)
# The same generator feeds the first frame and every keystroke: change
# reload re-runs it with FZF_QUERY set, so sub-items expand on typing and
# fold back when the query is cleared.
item=$("$menu_gen" | fzf "${fzf_args[@]}" --bind "change:reload:$menu_gen")
# Strip the dim codes, then split the pick: an expanded child line reads
# "feature › sub" and dispatches the script with the action already
# chosen; a feature line is "feature" plus its dim description.
item="${item//$menu_esc[2m/}"
item="${item//$menu_esc[0m/}"
if [[ "$item" == *' › '* ]]; then
    menu_feature="${item%% › *}"
    menu_action="${item#* › }"
else
    menu_feature="${item%%$menu_sep*}"
    menu_action=""
fi
if [[ "$menu_feature" == "[cancel]" || -z "$menu_feature" ]]; then
    # A cancellation is an outcome like any other: the footer counts it, and
    # the status line says so instead of closing in silence.
    "$mru" record menu cancel
    tmux display-message $TMUX_FZF_CLIENT_ARG 'tmux-fzf: menu cancelled' 2>/dev/null
    exit
fi
"$mru" record menu "$menu_feature"
"$mru" prune menu >/dev/null 2>&1 || true
# Hand the client geometry on to the sub-picker: scripts/.envs keys the whole
# compact layout off these two, so a picker launched without them would fall
# back to the desktop popup on a phone — the menu above is only the first hop.
tmux run-shell -b "TMUX_FZF_CLIENT='$TMUX_FZF_CLIENT' TMUX_FZF_CLIENT_WIDTH='$TMUX_FZF_CLIENT_WIDTH' TMUX_FZF_CLIENT_HEIGHT='$TMUX_FZF_CLIENT_HEIGHT' $CURRENT_DIR/scripts/${menu_feature}.sh${menu_action:+ $menu_action}"
