#!/usr/bin/env bash
#
# agent-hub — the opt-in bundle: the pieces of tmux-agent-plane that a shell
# script can carry without a daemon. Nothing here is bound by main.tmux; run
# it yourself, bind it yourself, or point your agents at it (the README has
# the one-line hint).
#
#   agent-hub.sh list [--json]         every agent: kind, state, target, path
#                                     with parent link, role and agent pid
#   agent-hub.sh state <pane>           one pane's state (working/ask/ready/…)
#   agent-hub.sh why [pane]             one pane's state decision provenance:
#                                     the winning layer, the sidecar and
#                                     transcript ages, the capture and CPU
#                                     evidence (no argument: the current pane)
#   agent-hub.sh ack [pane|all]         acknowledge looking at a pane (no
#                                     argument: the current pane): its
#                                     needs-you/done attention clears until
#                                     new evidence arrives; all acks every
#                                     ask/done pane at once
#   agent-hub.sh inbox [list|count|     the unread-completion inbox: list
#                   clear [pane|all]]   the completions you have not seen
#                                     yet, count them, or clear one pane's
#                                     entry / all of them (no argument: the
#                                     current pane)
#   agent-hub.sh decision list          open structured decisions (the
#                   show <pane>         per-pane .decision JSON sidecars):
#                   answer <pane> <n>   list them, show one pane's question
#                   clear <pane>        and numbered options, answer option
#                                     n (sends its text, logs, acks, removes
#                                     the file), or drop the file unsent
#   agent-hub.sh goal [show|set|clear]  the session's goal text (show default;
#                   [pane]              set reads stdin; the decider's context)
#   agent-hub.sh decide <pane> [--send] read-only goal-aware decider for an
#                   [--force]           open decision: prints the validated
#                                     option; --send answers through
#                                     decision answer (high risk needs --force)
#   agent-hub.sh send <pane> <text>     type text into an agent and press Enter
#                                     (gated: ask/stuck/running refuse unless
#                                     TMUX_FZF_SEND_FORCE=1)
#   agent-hub.sh wait <pane> [secs]     until the pane stops running (or dies)
#   agent-hub.sh spawn <kind> [path]    launch an agent in a new window, print its pane id
#   agent-hub.sh focus <pane>           jump to a pane (its window follows)
#   agent-hub.sh close <pane>           kill a pane
#   agent-hub.sh graph [pane]           recorded spawn lineage: parents and children
#   agent-hub.sh orchestrator set|clear [pane]  the project's lead role
#   agent-hub.sh sidebar open|close     a persistent window with the live agent list
#   agent-hub.sh workspace <sub> ...    group sessions: list|create|switch|move|destroy
#   agent-hub.sh snapshot               write the current layout for restore
#   agent-hub.sh restore               bring sessions/windows/agents back
#   agent-hub.sh name [pane]            rename a window after its content
CURRENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/.envs
source "$CURRENT_DIR/.envs"

sep=$'\x1f'
cache="${XDG_CACHE_HOME:-$HOME/.cache}"
lineage_file="$cache/tmux-fzf-lineage"
sidebar_file="$cache/tmux-fzf-sidebar"
snapshot_file="$cache/tmux-fzf-snapshot"

hub_die() { printf 'agent-hub: %s\n' "$1" >&2; exit 2; }

hub_usage() {
    sed -n '/^#   agent-hub.sh/p' "${BASH_SOURCE[0]}" | sed 's/^#   //'
}

cmd_list() {
    local json="${1:-}" out
    out=$("$CURRENT_DIR/.pane-render" agents) || hub_die 'list: snapshot failed'
    if [ -z "$out" ]; then
        if [ "$json" = "--json" ]; then printf '[]\n'; else printf 'no agents running\n'; fi
        return 0
    fi
    if [ "$json" = "--json" ]; then
        printf '%s\n' "$out" | awk -F "$sep" '
            function esc(s) { gsub(/[\\"]/, "\\\\&", s); return s }
            BEGIN { printf "[" }
            NR > 1 { printf "," }
            { printf "{\"pane\":\"%s\",\"target\":\"%s\",\"path\":\"%s\",\"kind\":\"%s\",\"state\":\"%s\",\"parent\":\"%s\",\"orchestrator\":%s,\"agent_pid\":\"%s\"}", esc($1), esc($2), esc($3), esc($4), esc($5), esc($6), ($7 == "1" ? "true" : "false"), esc($8) }
            END { printf "]\n" }'
        return 0
    fi
    printf '%s\n' "$out" | while IFS="$sep" read -r id target path kind state parent orch apid detail; do
        [ "$orch" = "1" ] && badge=" ♛" || badge=""
        [ "$parent" != "-" ] && peer="  parent $parent" || peer=""
        printf '%-14s %-8s %-14s %s%s%s\n' "$kind" "$state" "$target" "$path" "$badge" "$peer"
    done
}

cmd_state() {
    local pane="$1"
    [ -n "$pane" ] || hub_die 'usage: agent-hub.sh state <pane>'
    local ses f st now
    ses=$(tmux display-message -p -t "$pane" '#{session_name}' 2>/dev/null) \
        || hub_die "no such pane: $pane"
    now=$(date +%s)
    # Per-session snooze (P0-6): a pane of a snoozed session reads parked —
    # the same pin the tree applies. The reader is .pane-render's, so the
    # snoozes.json format has one source.
    snooze_e=$("$CURRENT_DIR/.pane-render" snooze-expiry "$ses" 2>/dev/null) || snooze_e=""
    if [ -n "$snooze_e" ]; then
        printf 'parked\n'
        return 0
    fi
    # an unexpired parked file means parked, a wait file means wait
    f="$HOME/.cache/tmux-agent-status/parked/${ses}_${pane}.parked"
    if [ -f "$f" ] && [ "$(head -1 "$f" 2>/dev/null)" -gt "$now" ] 2>/dev/null; then
        printf 'parked\n'
        return 0
    fi
    f="$HOME/.cache/tmux-agent-status/wait/${ses}_${pane}.wait"
    if [ -f "$f" ] && [ "$(head -1 "$f" 2>/dev/null)" -gt "$now" ] 2>/dev/null; then
        printf 'wait\n'
        return 0
    fi
    # the sidecar word when tmux-agent-status tracks the pane; a v2 sidecar
    # carries state<US>detail (the transcript adapter's published signal),
    # and the word before the unit separator is the state
    f="$HOME/.cache/tmux-agent-status/panes/${ses}_${pane}.status"
    if [ -f "$f" ]; then
        st=$(head -1 "$f" 2>/dev/null | tr -d '[:space:]')
        st="${st%%$sep*}"
        # Ack on view (P0-7): an ack at least as recent as the sidecar's own
        # mtime clears an ask or a done — the same rule the snapshot applies
        ack_a=""
        lo=""
        case "$st" in
            ask|done)
                ack_f="$cache/tmux-fzf/ack/$pane"
                if [ -f "$ack_f" ]; then
                    ack_a=$(head -1 "$ack_f" 2>/dev/null)
                    case "$ack_a" in "" | *[!0-9]*) ack_a="" ;; esac
                fi
                lo=$(date -r "$f" +%s 2>/dev/null) || lo=""
                [ -n "$lo" ] || lo=$(stat -c %Y "$f" 2>/dev/null) || lo=""
                [ -n "$lo" ] || lo=$(stat -f %m "$f" 2>/dev/null) || lo=""
                ;;
        esac
        case "$st" in
            working) printf 'working\n'; return 0 ;;
            ask)
                if [ -n "$ack_a" ] && [ -n "$lo" ] && [ "$lo" -le "$ack_a" ]; then
                    printf 'ready\n'
                else
                    printf 'ask\n'
                fi
                return 0 ;;
            done)
                # finished only for TMUX_FZF_DONE_SECS after the turn ended
                # (the status file's mtime is the hook's Stop instant), then
                # ready — and an ack at least as recent as that instant
                # clears it immediately
                if [ -n "$lo" ] && [ $((now - lo)) -le "${TMUX_FZF_DONE_SECS:-60}" ] \
                    && { [ -z "$ack_a" ] || [ "$lo" -gt "$ack_a" ]; }; then
                    printf 'done\n'
                else
                    printf 'ready\n'
                fi
                return 0 ;;
            wait) printf 'wait\n'; return 0 ;;
        esac
    fi
    # inference, same idea as the tree: spinner or busy phrases mean running
    case "$(tmux capture-pane -p -t "$pane" -S -12 2>/dev/null)" in
        *"esc to interrupt"*|*Thinking*|*⠋*|*⣾*|*⣽*|*⣻*|*✳*|*✻*) printf 'running\n' ;;
        *) printf 'ready\n' ;;
    esac
}

cmd_why() {
    local pane="${1:-}"
    [ -n "$pane" ] || pane="$(tmux display-message -p '#{pane_id}' 2>/dev/null)"
    [ -n "$pane" ] || hub_die 'why: no pane to explain'
    "$CURRENT_DIR/.pane-render" why "$pane"
}

# The agents contract is the single source of truth for a pane's state: one
# line per agent pane — field 1 the pane id, field 5 the state. An empty
# result means the contract does not carry the pane: it is not a live agent.
hub_agent_state() { # <pane_id>
    "$CURRENT_DIR/.pane-render" agents |
        awk -F "$sep" -v p="$1" '$1 == p { print $5; exit }'
}

# The ack cache: one file per pane under the cache root holding the epoch of
# the moment the pane was looked at. Written atomically (temp + rename);
# .pane-render's state pass and the rust board clear an ask/done whose
# evidence predates it.
hub_ack_write() { # <pane_id> <epoch>
    local pane="$1" ts="$2" d="$cache/tmux-fzf/ack"
    mkdir -p "$d" 2>/dev/null || return 1
    printf '%s\n' "$ts" >"$d/$pane.tmp" 2>/dev/null \
        && mv -f "$d/$pane.tmp" "$d/$pane" 2>/dev/null
}

cmd_ack() {
    local target="${1:-}" pane ts
    ts=$(date +%s)
    if [ "$target" = "all" ]; then
        # every pane the agents contract currently carries in ask or done
        "$CURRENT_DIR/.pane-render" agents 2>/dev/null |
            while IFS="$sep" read -r id _t _p _k st _rest; do
                case "$st" in
                    ask|done) hub_ack_write "$id" "$ts" ;;
                esac
            done
        return 0
    fi
    pane="${target:-$(tmux display-message -p '#{pane_id}' 2>/dev/null)}"
    [ -n "$pane" ] || hub_die 'ack: no pane to acknowledge'
    hub_ack_write "$pane" "$ts"
}

# ---------------------------------------------------------------------------
# The unread-completion inbox (P0-8): the status tick records every
# transition into done under $cache/tmux-fzf/inbox — one
# "<pane id><US><epoch><US><session><US><kind><US><detail>" line per pane.
# An entry is read when the ack cache (P0-7) holds an epoch at or after the
# entry's — looking at the pane clears it — and entries for panes that no
# longer exist are pruned best-effort (one liveness query; a failing query
# prunes nothing). The recording lives in .pane-render's status tick and in
# the rust board's segment; everything below is the reading side.
# ---------------------------------------------------------------------------

# The live unread entries: the store filtered by liveness and the ack
# cache, newest first — one raw entry per line.
hub_inbox_live() {
    local f line rest epl eepoch ack_file ack_a alive=""
    f="$cache/tmux-fzf/inbox"
    [ -f "$f" ] || return 0
    # best-effort liveness: one query, and a failing query prunes nothing
    alive="$(tmux list-panes -a -F '#{pane_id}' 2>/dev/null)" || alive=""
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        epl="${line%%"$sep"*}"
        rest="${line#*$sep}"
        eepoch="${rest%%"$sep"*}"
        case "$eepoch" in "" | *[!0-9]*) continue ;; esac
        if [ -n "$alive" ] && ! printf '%s\n' "$alive" | grep -qxF "$epl"; then
            continue    # the pane is gone: the entry goes with it
        fi
        # the ack marks the entry read: a look at or after the completion
        ack_file="$cache/tmux-fzf/ack/$epl"
        ack_a=""
        if [ -f "$ack_file" ]; then
            ack_a="$(head -1 "$ack_file" 2>/dev/null)"
            case "$ack_a" in "" | *[!0-9]*) ack_a="" ;; esac
        fi
        if [ -n "$ack_a" ] && [ "$ack_a" -ge "$eepoch" ]; then
            continue
        fi
        printf '%s\n' "$line"
    done < "$f" | LC_ALL=C sort -t"$sep" -k2,2nr
}

# The age vocabulary of the notices: "2m"-style, never "N ago" — the line
# already says "finished".
hub_inbox_age() { # <epoch>
    local e=$(( $(date +%s) - ${1:-0} ))
    [ "$e" -ge 0 ] || e=0
    if [ "$e" -lt 60 ]; then printf '%ss' "$e"
    elif [ "$e" -lt 3600 ]; then printf '%sm' $(( e / 60 ))
    elif [ "$e" -lt 86400 ]; then printf '%sh' $(( e / 3600 ))
    else printf '%sd' $(( e / 86400 ))
    fi
}

# The pane's "session:window.pane" target for a list line; the entry's
# session alone when the pane's window no longer answers.
hub_inbox_target() { # <pane> <session>
    local t
    t="$(tmux display-message -p -t "$1" '#{session_name}:#{window_index}.#{pane_index}' 2>/dev/null)"
    if [ -n "$t" ]; then printf '%s' "$t"; else printf '%s' "$2"; fi
}

# The off-screen notice (P0-8): one line naming the newest unread
# completion — "✓ <kind> in <session> finished <age> — <detail clipped>" —
# and nothing when the inbox is empty. The sidebar's watch loop prints it
# under the header; the rust board renders the same line in its header.
hub_inbox_notice() {
    local line rest eepoch esess ekind edet age
    line="$(hub_inbox_live | head -1)"
    [ -n "$line" ] || return 0
    rest="${line#*$sep}"
    eepoch="${rest%%"$sep"*}"
    rest="${rest#*$sep}"
    esess="${rest%%"$sep"*}"
    rest="${rest#*$sep}"
    ekind="${rest%%"$sep"*}"
    edet="${rest#*$sep}"
    [ "${#edet}" -gt 60 ] && edet="${edet:0:60}…"
    age="$(hub_inbox_age "$eepoch")"
    printf '✓ %s in %s finished %s' "$ekind" "$esess" "$age"
    [ -n "$edet" ] && printf ' — %s' "$edet"
    printf '\n'
    return 0
}

cmd_inbox() {
    local sub="${1:-list}" pane target n line rest epl eepoch esess ekind edet
    local f tmp
    f="$cache/tmux-fzf/inbox"
    tmp="$cache/tmux-fzf/inbox.tmp"
    mkdir -p "$cache/tmux-fzf" 2>/dev/null
    case "$sub" in
        count)
            n="$(hub_inbox_live | grep -c . 2>/dev/null)"
            printf '%s\n' "${n:-0}"
            ;;
        clear)
            target="${2:-}"
            if [ "$target" = "all" ]; then
                : > "$tmp" 2>/dev/null && mv -f "$tmp" "$f" 2>/dev/null
                return 0
            fi
            pane="${target:-$(tmux display-message -p '#{pane_id}' 2>/dev/null)}"
            [ -n "$pane" ] || hub_die 'clear: no pane to clear'
            # rewrite the store without the pane's entry — and without the
            # pruned ones (dead panes, acknowledged entries): the live
            # entries minus the target, written atomically
            hub_inbox_live |
                while IFS= read -r line; do
                    [ "${line%%"$sep"*}" = "$pane" ] || printf '%s\n' "$line"
                done > "$tmp" 2>/dev/null
            mv -f "$tmp" "$f" 2>/dev/null
            ;;
        list | "")
            n=0
            while IFS= read -r line; do
                [ -n "$line" ] || continue
                epl="${line%%"$sep"*}"
                rest="${line#*$sep}"
                eepoch="${rest%%"$sep"*}"
                rest="${rest#*$sep}"
                esess="${rest%%"$sep"*}"
                rest="${rest#*$sep}"
                ekind="${rest%%"$sep"*}"
                edet="${rest#*$sep}"
                target="$(hub_inbox_target "$epl" "$esess")"
                printf '%-6s %-14s %-8s finished %-5s %s\n' \
                    "$epl" "$target" "$ekind" "$(hub_inbox_age "$eepoch")" "$edet"
                n=$((n + 1))
            done < <(hub_inbox_live)
            [ "$n" -gt 0 ] || printf 'inbox: no unread completions\n'
            ;;
        *)
            hub_die 'usage: agent-hub.sh inbox [list|count|clear [pane|all]]'
            ;;
    esac
}

cmd_send() {
    local pane="$1"
    shift
    local text="$*"
    [ -n "$pane" ] && [ -n "$text" ] || hub_die 'usage: agent-hub.sh send <pane> <text>'
    # The contract is the gate: a pane it does not carry is not a live
    # agent, and a live agent sitting on a question, a stuck turn or a
    # running one would be typed over — refuse unless the caller forces.
    local st
    st=$(hub_agent_state "$pane")
    [ -n "$st" ] || hub_die "pane $pane is not a live agent pane"
    case "$st" in
        ask|stuck|running)
            [ "${TMUX_FZF_SEND_FORCE:-0}" = "1" ] || hub_die "refusing to send: $pane is $st"
            ;;
    esac
    # Re-validate the target immediately before writing: the pane must
    # still answer with its own id — alive, same identity — and the
    # contract must still carry it. A pane that vanished in between takes
    # the text with it; nothing is typed.
    [ "$(tmux display-message -p -t "$pane" '#{pane_id}' 2>/dev/null)" = "$pane" ] \
        || hub_die "pane $pane vanished before send"
    st=$(hub_agent_state "$pane")
    case "$st" in
        "") hub_die "pane $pane vanished before send" ;;
        ask|stuck|running)
            [ "${TMUX_FZF_SEND_FORCE:-0}" = "1" ] || hub_die "refusing to send: $pane is $st"
            ;;
    esac
    tmux send-keys -t "$pane" -l -- "$text" && tmux send-keys -t "$pane" Enter
}

cmd_wait() {
    local pane="$1" timeout="${2:-900}"
    [ -n "$pane" ] || hub_die 'usage: agent-hub.sh wait <pane> [seconds]'
    local i=0 st
    while [ "$i" -lt "$timeout" ]; do
        st=$(cmd_state "$pane" 2>/dev/null) || { printf 'pane gone\n'; return 0; }
        case "$st" in
            running|working) ;;
            *) printf '%s\n' "$st"; return 0 ;;
        esac
        sleep 2
        i=$((i + 2))
    done
    printf 'wait: timed out (still running)\n' >&2
    return 1
}

cmd_spawn() {
    local kind="$1" path="${2:-$HOME}"
    [ -n "$kind" ] || hub_die 'usage: agent-hub.sh spawn <kind> [directory]'
    case "$kind" in
        claude|codex|gemini|aider|copilot|cursor-agent|opencode|crush|amp|qwen|droid|omp|pi) ;;
        *) hub_die "unknown agent kind: $kind" ;;
    esac
    [ -d "$path" ] || hub_die "no such directory: $path"
    # the pane that (probably) asked for this: the active pane right now
    local parent pane
    parent=$(tmux display-message -p '#{pane_id}' 2>/dev/null)
    pane=$(tmux new-window -d -P -F '#{pane_id}' -c "$path" "$kind") || hub_die 'spawn failed'
    if [ -n "$parent" ] && [ "$parent" != "$pane" ]; then
        # the live parent link the agents contract publishes; the lineage
        # file below keeps the history for graph
        tmux set-option -p -q -t "$pane" @tmfzf-parent "$parent"
        printf '%s\t%s\t%s\n' "$(date +%s)" "$pane" "$parent" >>"$lineage_file"
        tail -200 "$lineage_file" >"$lineage_file.$$" 2>/dev/null \
            && mv -f "$lineage_file.$$" "$lineage_file"
    fi
    printf '%s\n' "$pane"
}

cmd_focus() {
    local pane="$1"
    [ -n "$pane" ] || hub_die 'usage: agent-hub.sh focus <pane>'
    tmux select-pane -t "$pane"
}

cmd_close() {
    local pane="$1"
    [ -n "$pane" ] || hub_die 'usage: agent-hub.sh close <pane>'
    tmux kill-pane -t "$pane"
}

hub_live_info() { # <pane_id> — "target command" when the pane is alive
    if tmux list-panes -a -F '#{pane_id}' 2>/dev/null | grep -qxF "$1"; then
        tmux display-message -p -t "$1" \
            '#{session_name}:#{window_index}.#{pane_index} #{pane_current_command}' 2>/dev/null
    else
        printf 'gone\n'
    fi
}

cmd_graph() {
    local pane="$1"
    if [ ! -s "$lineage_file" ]; then
        printf 'agent-hub: no spawn lineage recorded (agent-hub.sh spawn records it)\n'
        return 0
    fi
    local target="${pane:-$(tmux display-message -p '#{pane_id}' 2>/dev/null)}"
    [ -n "$target" ] || hub_die "no such pane: $pane"
    printf 'spawn lineage for %s (recorded while agent-hub spawns are used):\n' "$target"
    awk -F'\t' -v t="$target" '$2 == t {print $3}' "$lineage_file" | while read -r p; do
        printf '  parent: %s (%s)\n' "$p" "$(hub_live_info "$p")"
    done
    awk -F'\t' -v t="$target" '$3 == t {print $2}' "$lineage_file" | while read -r c; do
        printf '  child:  %s (%s)\n' "$c" "$(hub_live_info "$c")"
    done
}

cmd_sidebar() {
    case "${1:-}" in
        open)
            [ -f "$sidebar_file" ] && cmd_sidebar_close
            local wid
            # The Rust board (rust/tmfzf-board) replaces the bash watch loop
            # once it has been built; without it the loop stays the fallback.
            local rbin="$CURRENT_DIR/../rust/tmfzf-board/target/release/tmfzf-board"
            [ "${TMUX_FZF_NO_RUST:-}" = "1" ] && rbin=""
            if [ -x "$rbin" ]; then
                wid=$(tmux new-window -d -P -F '#{window_id}' -n agents \
                    "TMUX_FZF_DIR='$CURRENT_DIR/..' '$rbin'") || hub_die 'sidebar: window failed'
            else
                wid=$(tmux new-window -d -P -F '#{window_id}' -n agents \
                    "$CURRENT_DIR/agent-hub.sh sidebar-watch") || hub_die 'sidebar: window failed'
            fi
            printf '%s\n' "$wid" >"$sidebar_file"
            ;;
        close)
            cmd_sidebar_close
            ;;
        sidebar-watch)
            # the loop behind "sidebar open": a live agent list, refreshed
            while :; do
                printf '\033[2J\033[Hagents — live · jump: M-k/M-j · quit: prefix d\n'
                # the off-screen notice (P0-8): the newest unread completion
                # when there is one — the completions you have not seen yet
                hub_inbox_notice
                printf '\n'
                    "$CURRENT_DIR/.pane-render" agents 2>/dev/null \
                    | while IFS="$sep" read -r id target path kind state parent orch apid detail; do
                    case "$state" in
                        running) g='⣽'; c='33' ;;
                        ask)     g='󱠢'; c='31' ;;
                        ready)   g='󰺃'; c='32' ;;
                        done)    g='✓'; c='1;32' ;;
                        wait)    g='⏳'; c='36' ;;
                        parked)  g='⏸'; c='90' ;;
                        *)       g='·'; c='0' ;;
                    esac
                    printf '\033[%sm %s \033[0m %-12s %-8s %s\n' \
                        "$c" "$g" "$kind" "$state" "$target"
                done
                sleep 2
            done
            ;;
        *)
            hub_die 'usage: agent-hub.sh sidebar open|close'
            ;;
    esac
}

cmd_sidebar_close() {
    [ -f "$sidebar_file" ] || return 0
    local wid
    wid=$(head -1 "$sidebar_file")
    rm -f "$sidebar_file"
    tmux kill-window -t "$wid" 2>/dev/null
    return 0
}

cmd_workspace() {
    local sub="${1:-}"
    shift 2>/dev/null || true
    local s name first
    local sessions=()
    case "$sub" in
        list)
            while read -r s; do sessions+=("$s"); done \
                < <(tmux list-sessions -F '#{session_name}' 2>/dev/null)
            if [ "${#sessions[@]}" -eq 0 ]; then
                printf 'no sessions\n'
                return 0
            fi
            for s in "${sessions[@]}"; do
                name=$(tmux show-option -qv -t "$s" '@tmux_fzf_ws' 2>/dev/null)
                printf '%-20s %s\n' "$s" "${name:-(none)}"
            done
            ;;
        create)
            name="${1:-}"
            shift 2>/dev/null || true
            [ -n "$name" ] || hub_die 'usage: workspace create <name> [sessions...]'
            if [ "$#" -eq 0 ]; then
                sessions=("$(tmux display-message -p '#{session_name}')")
            else
                while read -r s; do sessions+=("$s"); done < <(printf '%s\n' "$@")
            fi
            for s in "${sessions[@]}"; do
                tmux set-option -q -t "$s" '@tmux_fzf_ws' "$name"
            done
            tmux display-message $TMUX_FZF_CLIENT_ARG "workspace '$name': ${sessions[*]}"
            ;;
        switch)
            name="${1:-}"
            [ -n "$name" ] || hub_die 'usage: workspace switch <name>'
            first=""
            while read -r s; do
                if [ "$(tmux show-option -qv -t "$s" '@tmux_fzf_ws' 2>/dev/null)" = "$name" ]; then
                    first="$s"
                    break
                fi
            done < <(tmux list-sessions -F '#{session_name}' 2>/dev/null)
            if [ -z "$first" ]; then
                tmux display-message $TMUX_FZF_CLIENT_ARG "workspace '$name': no sessions in it"
                return 0
            fi
            tmux switch-client $TMUX_FZF_CLIENT_ARG -t "$first"
            ;;
        move)
            s="${1:-}"
            name="${2:-}"
            [ -n "$s" ] && [ -n "$name" ] || hub_die 'usage: workspace move <session> <name>'
            tmux set-option -q -t "$s" '@tmux_fzf_ws' "$name"
            tmux display-message $TMUX_FZF_CLIENT_ARG "session '$s' → workspace '$name'"
            ;;
        destroy)
            name="${1:-}"
            [ -n "$name" ] || hub_die 'usage: workspace destroy <name>'
            while read -r s; do
                [ "$(tmux show-option -qv -t "$s" '@tmux_fzf_ws' 2>/dev/null)" = "$name" ] \
                    && tmux set-option -qu -t "$s" '@tmux_fzf_ws'
            done < <(tmux list-sessions -F '#{session_name}' 2>/dev/null)
            tmux display-message $TMUX_FZF_CLIENT_ARG "workspace '$name' dissolved"
            ;;
        *)
            hub_die 'usage: workspace list|create <name> [sessions...]|switch <name>|move <session> <name>|destroy <name>'
            ;;
    esac
}

cmd_orchestrator() {
    local action="${1:-}" pane="${2:-}"
    local ses out agentpid cur
    ses=$(tmux display-message -p '#{session_name}') || hub_die 'orchestrator: no session'
    case "$action" in
        set)
            if [ -z "$pane" ]; then
                pane=$(tmux display-message -p '#{pane_id}') || hub_die 'orchestrator: no pane'
            fi
            out=$("$CURRENT_DIR/.pane-render" agents) || hub_die 'orchestrator: snapshot failed'
            agentpid=$(printf '%s\n' "$out" | awk -F "$sep" -v p="$pane" '$1 == p { print $8 }')
            [ -n "$agentpid" ] || hub_die "orchestrator: $pane is not an agent"
            # bound to the agent process: a replacement in the same pane does
            # not inherit the role, the agents contract re-checks the pid
            tmux set-option -q "$ses" @tmfzf-orchestrator "$pane $agentpid"
            tmux display-message $TMUX_FZF_CLIENT_ARG "orchestrator: $pane leads $ses"
            ;;
        clear)
            cur=$(tmux show-option -qv "$ses" @tmfzf-orchestrator 2>/dev/null)
            if [ -n "$pane" ]; then
                if [ "${cur%% *}" != "$pane" ]; then
                    tmux display-message $TMUX_FZF_CLIENT_ARG \
                        "orchestrator: $pane does not hold the role"
                    return 0
                fi
            fi
            [ -n "$cur" ] && tmux set-option -qu "$ses" @tmfzf-orchestrator
            tmux display-message $TMUX_FZF_CLIENT_ARG "orchestrator: role cleared"
            ;;
        *)
            hub_die 'usage: agent-hub.sh orchestrator set|clear [pane]'
            ;;
    esac
}

cmd_snapshot() {
    # one line per pane: session, window index, window name, layout, pane
    # index, command, path, pane id
    tmux list-panes -a -F \
        '#{session_name}'$'\t''#{window_index}'$'\t''#{window_name}'$'\t'\
'#{window_layout}'$'\t''#{pane_index}'$'\t''#{pane_current_command}'$'\t'\
'#{pane_current_path}'$'\t''#{pane_id}' >"$snapshot_file" \
        || hub_die "snapshot: cannot write $snapshot_file"
    local n
    n=$(grep -c '' "$snapshot_file" 2>/dev/null || echo 0)
    tmux display-message $TMUX_FZF_CLIENT_ARG "snapshot: $n panes saved"
}

cmd_restore() {
    [ -s "$snapshot_file" ] || {
        tmux display-message $TMUX_FZF_CLIENT_ARG \
            'restore: no snapshot (run agent-hub.sh snapshot first)'
        return 0
    }
    local ses widx wname layout pidx cmd path pid
    local cur_sessions wtarget total have i
    cur_sessions=$(tmux list-sessions -F '#{session_name}' 2>/dev/null)
    while IFS=$'\t' read -r ses widx wname layout pidx cmd path pid; do
        [ -n "$ses" ] || continue
        if ! printf '%s\n' "$cur_sessions" | grep -qxF "$ses"; then
            tmux new-session -d -s "$ses" 2>/dev/null \
                && cur_sessions="$cur_sessions"$'\n'"$ses"
        fi
        wtarget="$ses:$widx"
        if ! tmux list-windows -t "=$ses" -F '#{window_index}' 2>/dev/null | grep -qxF "$widx"; then
            tmux new-window -d -t "=$ses" -n "$wname" 2>/dev/null || continue
        fi
        # recreate the window to its recorded pane count, then its geometry
        total=$(awk -F'\t' -v s="$ses" -v w="$widx" '$1 == s && $2 == w' \
            "$snapshot_file" | grep -c '')
        have=$(tmux list-panes -t "$wtarget" 2>/dev/null | grep -c '')
        i=$have
        while [ "$i" -lt "$total" ]; do
            tmux split-window -d -t "$wtarget" 2>/dev/null || break
            i=$((i + 1))
        done
        [ -n "$layout" ] && tmux select-layout -t "$wtarget" "$layout" 2>/dev/null
    done < "$snapshot_file"
    # the recorded agents, for relaunch — claude resumes its conversation
    local agents pick
    agents=$(awk -F'\t' \
        '$6 ~ /^(claude|codex|gemini|aider|copilot|cursor-agent|opencode|crush|amp|qwen|droid|omp|pi)$/ {print $1"\t"$2"\t"$6"\t"$7}' \
        "$snapshot_file" | sort -u)
    if [ -n "$agents" ]; then
        ftr="$("$CURRENT_DIR/mru.sh" footer sidebar)"
        pick=$(printf '%s\n' "$agents" |
            "$CURRENT_DIR/mru.sh" suggest sidebar |
            fzf -m \
            --header 'Restore — TAB marks agents to relaunch, Enter confirms, Esc skips' ${ftr:+--footer="$ftr"}) || pick=""
        if [ -n "$pick" ]; then
            printf '%s\n' "$pick" | while IFS= read -r l; do
                "$CURRENT_DIR/mru.sh" record sidebar "$l"
            done
            printf '%s\n' "$pick" | while IFS=$'\t' read -r ses widx cmd path; do
                case "$cmd" in
                    claude) rc='claude --continue' ;;
                    codex)  rc='codex resume' ;;
                    *)      rc="$cmd" ;;
                esac
                tmux send-keys -t "$ses:$widx" -- "$rc"
                tmux send-keys -t "$ses:$widx" Enter
            done
        fi
    fi
    tmux display-message $TMUX_FZF_CLIENT_ARG 'restore: layout back — agents relaunched as marked'
}

cmd_name() {
    local pane="${1:-$(tmux display-message -p '#{pane_id}' 2>/dev/null)}"
    [ -n "$pane" ] || hub_die 'usage: agent-hub.sh name [pane]'
    local cap name
    cap=$(tmux capture-pane -p -t "$pane" -S -15 2>/dev/null)
    name=""
    if command -v claude >/dev/null 2>&1 && [ -n "$cap" ]; then
        name=$(printf '%s\n' "$cap" | claude -p \
            'Name what this terminal session is doing in one to three words. Reply with the name only, no quotes.' \
            2>/dev/null | head -1)
        name=$(printf '%s' "$name" | tr -d "\"'" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' | cut -c1-24)
    fi
    [ -n "$name" ] || name=$(basename "$(tmux display-message -p -t "$pane" '#{pane_current_path}' 2>/dev/null)")
    [ -n "$name" ] || hub_die 'name: cannot derive a name'
    tmux rename-window -t "$pane" -- "$name"
    tmux display-message $TMUX_FZF_CLIENT_ARG "named: $name"
}

# Structured decisions (P0-10A): the .decision sidecar beside a pane's
# tmux-agent-status files holds {"id","question","options":[{"label","send"}],
# "risk"}. The snapshot shows it as the needs-you state with the question as
# detail; these commands list, show, answer or drop the open decisions.
hub_decision_file() { # <pane> — the decision sidecar path for a pane
    local pane="$1" ses
    [ -n "$pane" ] || return 1
    ses=$(tmux display-message -p -t "$pane" '#{session_name}' 2>/dev/null) || return 1
    [ -n "$ses" ] || return 1
    printf '%s\n' "$HOME/.cache/tmux-agent-status/panes/${ses}_${pane}.decision"
}

hub_decision_fresh() { # <file> — fresh within the sidecar TTL
    local f="$1" m now
    m=$(date -r "$f" +%s 2>/dev/null) || m=$(stat -f %m "$f" 2>/dev/null) \
        || m=$(stat -c %Y "$f" 2>/dev/null) || return 1
    [[ "$m" =~ ^[0-9]+$ ]] || return 1
    now=$(date +%s)
    (( now - m <= ${TMUX_FZF_STATUS_TTL:-900} ))
}

hub_decision_scan() { # <pane> — the scanner line of a valid fresh decision
    local f
    f="$(hub_decision_file "$1")" || return 1
    [ -f "$f" ] || return 1
    hub_decision_fresh "$f" || return 1
    "$CURRENT_DIR/.decision-scan" "$f" 2>/dev/null
}

cmd_decision() {
    local sub="${1:-list}" pane="${2:-}" n="${3:-}" line f did dq dr rest label send
    case "$sub" in
        list)
            "$CURRENT_DIR/.pane-render" agents 2>/dev/null |
                while IFS="$sep" read -r id _t _s _k _st _rest; do
                    [ -n "$id" ] || continue
                    line="$(hub_decision_scan "$id")" || continue
                    did="${line%%"$sep"*}"; rest="${line#*"$sep"}"
                    dq="${rest%%"$sep"*}"; rest="${rest#*"$sep"}"
                    dr="${rest%%"$sep"*}"
                    printf '%s%s%s%s%s%s%s\n' "$id" "$sep" "$did" "$sep" "$dr" "$sep" "$dq"
                done
            ;;
        show)
            [ -n "$pane" ] || hub_die 'usage: agent-hub.sh decision show <pane>'
            line="$(hub_decision_scan "$pane")" || hub_die "decision: no open decision for $pane"
            did="${line%%"$sep"*}"; rest="${line#*"$sep"}"
            dq="${rest%%"$sep"*}"; rest="${rest#*"$sep"}"
            dr="${rest%%"$sep"*}"; rest="${rest#*"$sep"}"
            printf 'pane: %s\nid: %s\nrisk: %s\nquestion: %s\n' "$pane" "$did" "$dr" "$dq"
            printf '%s\n' "$rest" | awk -v us="$sep" '
                BEGIN { FS = us; n = 0 }
                {
                    k = 1
                    while (k <= NF) {
                        n++
                        label = $k; send = $(k + 1)
                        if (send != "" && send != label)
                            printf "%d) %s -> %s\n", n, label, send
                        else
                            printf "%d) %s\n", n, label
                        k += 2
                    }
                }'
            ;;
        answer)
            [ -n "$pane" ] && [ -n "$n" ] || hub_die 'usage: agent-hub.sh decision answer <pane> <option-number>'
            [[ "$n" =~ ^[0-9]+$ ]] && [ "$n" -ge 1 ] || hub_die "decision: invalid option number: $n"
            line="$(hub_decision_scan "$pane")" || hub_die "decision: no open decision for $pane"
            did="${line%%"$sep"*}"; rest="${line#*"$sep"}"
            dq="${rest%%"$sep"*}"; rest="${rest#*"$sep"}"
            dr="${rest%%"$sep"*}"; rest="${rest#*"$sep"}"
            pick="$(printf '%s' "$rest" | awk -v us="$sep" -v n="$n" '
                BEGIN { FS = us; cnt = (NF - 0) / 2 }
                {
                    cnt = NF / 2
                    if (n + 0 > cnt || n + 0 < 1) exit 1
                    li = 2 * (n + 0) - 1
                    print $li "\n" $(li + 1)
                }')" || hub_die "decision: option $n is out of range for $pane"
            label="${pick%%$'\n'*}"
            send="${pick#*$'\n'}"
            [ -n "$send" ] || send="$label"
            f="$(hub_decision_file "$pane")"
            tmux send-keys -t "$pane" -l -- "$send" \
                && tmux send-keys -t "$pane" Enter
            mkdir -p "$cache/tmux-fzf" 2>/dev/null
            printf '%s%s%s%s%s%s%s%s%s%s%s\n' \
                "$(date +%s)" "$sep" "$pane" "$sep" "$did" "$sep" "$dr" "$sep" "$label" \
                >> "$cache/tmux-fzf/decisions.log"
            hub_ack_write "$pane" "$(date +%s)"
            [ -n "$f" ] && rm -f "$f"
            printf '%s\n' "$label"
            ;;
        clear)
            [ -n "$pane" ] || hub_die 'usage: agent-hub.sh decision clear <pane>'
            f="$(hub_decision_file "$pane")" || exit 0
            [ -n "$f" ] && rm -f "$f"
            ;;
        *)
            hub_die 'usage: agent-hub.sh decision [list|show <pane>|answer <pane> <n>|clear <pane>]'
            ;;
    esac
}

# Goals and the decider (P0-10B): a goal text per session under the cache
# (goals/<session>) gives the read-only decider its context; scripts/decider.sh
# consults TMUX_FZF_DECIDER_CMD (or claude -p) for an open .decision and
# validates the answer against the option list.
hub_goal_file() { # [pane] — the goal file for a pane's session
    local pane ses
    pane="${1:-$(tmux display-message -p '#{pane_id}' 2>/dev/null)}"
    [ -n "$pane" ] || return 1
    ses=$(tmux display-message -p -t "$pane" '#{session_name}' 2>/dev/null) || return 1
    [ -n "$ses" ] || return 1
    printf '%s\n' "$cache/tmux-fzf/goals/$(printf '%s' "$ses" | tr -c 'A-Za-z0-9_.-' '_')"
}

cmd_goal() {
    local sub="${1:-show}" pane="${2:-}" f tmp
    case "$sub" in
        show)
            f="$(hub_goal_file "$pane")" || hub_die 'goal: no such pane'
            [ -f "$f" ] || hub_die "goal: no goal for this session"
            cat "$f"
            ;;
        set)
            f="$(hub_goal_file "$pane")" || hub_die 'goal: no such pane'
            mkdir -p "$(dirname "$f")" 2>/dev/null
            tmp="$f.tmp.$$"
            cat > "$tmp" 2>/dev/null && mv -f "$tmp" "$f" 2>/dev/null \
                || hub_die 'goal: write failed'
            printf '%s\n' "$f"
            ;;
        clear)
            f="$(hub_goal_file "$pane")" || hub_die 'goal: no such pane'
            rm -f "$f"
            ;;
        *)
            hub_die 'usage: agent-hub.sh goal [show|set|clear] [pane]'
            ;;
    esac
}

cmd_decide() {
    exec "$CURRENT_DIR/decider.sh" "$@"
}

case "${1:-}" in
    list)      shift; cmd_list "$@" ;;
    orchestrator) shift; cmd_orchestrator "$@" ;;
    state)     shift; cmd_state "$@" ;;
    why)       shift; cmd_why "$@" ;;
    ack)       shift; cmd_ack "$@" ;;
    inbox)     shift; cmd_inbox "$@" ;;
    decision)  shift; cmd_decision "$@" ;;
    goal)      shift; cmd_goal "$@" ;;
    decide)    shift; cmd_decide "$@" ;;
    send)      shift; cmd_send "$@" ;;
    wait)      shift; cmd_wait "$@" ;;
    spawn)     shift; cmd_spawn "$@" ;;
    focus)     shift; cmd_focus "$@" ;;
    close)     shift; cmd_close "$@" ;;
    graph)     shift; cmd_graph "$@" ;;
    sidebar)   shift; cmd_sidebar "$@" ;;
    workspace) shift; cmd_workspace "$@" ;;
    snapshot)  cmd_snapshot ;;
    restore)   cmd_restore ;;
    name)      shift; cmd_name "$@" ;;
    ""|help|-h|--help) hub_usage ;;
    *)         hub_die "unknown subcommand: $1 (agent-hub.sh help)" ;;
esac