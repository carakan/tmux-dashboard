#!/usr/bin/env bash
#
# Plan quota for the coding agents you pay for — Claude and Codex. Read-only:
# one line per limit window (provider, window, percent used, reset time).
#
# Claude: the OAuth usage endpoint (api.anthropic.com/api/oauth/usage) with
# the token Claude Code stores in ~/.claude/.credentials.json (or
# $CLAUDE_CONFIG_DIR). Codex: its own app-server (codex app-server, JSON-RPC
# over stdio) — account/read plus account/rateLimits/read. The response shapes
# follow tmux-agent-plane's quota fixtures. Needs curl; no jq required.
CURRENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/.envs
source "$CURRENT_DIR/.envs"
# The Rust quota parser (rust/tmfzf-board) replaces the awk shape-sniffer when
# it has been built; the awk path stays as the fallback for unbuilt installs.
rbin="$CURRENT_DIR/../rust/tmfzf-board/target/release/tmfzf-board"
[ -x "$rbin" ] || rbin=""
# TMUX_FZF_NO_RUST=1 forces the awk path even when the binary is built —
# the escape hatch the migration tests use to pin the fallback.
[ "${TMUX_FZF_NO_RUST:-}" = "1" ] && rbin=""

# date(1) differs: GNU takes -d "@epoch" and full RFC 3339; BSD takes -r
# epoch and -j -f. Detect once, then format a reset time as local HH:MM;
# empty when this date(1) cannot parse the value (the line just loses the
# reset part).
date_gnu=0
date -d @0 +%s >/dev/null 2>&1 && date_gnu=1
fmt_reset() { # fmt_reset <rfc3339|epoch> — prints " resets HH:MM" or nothing
    local ts="$1" out=""
    [ -n "$ts" ] || return 0
    case "$ts" in
        *[!0-9]*)
            if [ "$date_gnu" = 1 ]; then
                out=$(date -d "$ts" +%H:%M 2>/dev/null)
            else
                out=$(date -j -f '%Y-%m-%dT%H:%M:%S' "${ts%%[.+]*}" +%H:%M 2>/dev/null)
            fi ;;
        *)
            if [ "$date_gnu" = 1 ]; then
                out=$(date -d "@$ts" +%H:%M 2>/dev/null)
            else
                out=$(date -r "$ts" +%H:%M 2>/dev/null)
            fi ;;
    esac
    [ -n "$out" ] && printf ' resets %s' "$out"
    return 0
}

claude_lines() {
    local creds="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/.credentials.json"
    local token plan resp code body psuffix
    if [ ! -f "$creds" ]; then
        printf 'claude — not logged in (no %s)\n' "$creds"
        return 0
    fi
    token=$(sed -n 's/.*"accessToken"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$creds" | head -1)
    plan=$(sed -n 's/.*"subscriptionType"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$creds" | head -1)
    if [ -z "$token" ]; then
        printf 'claude — login unreadable in %s\n' "$creds"
        return 0
    fi
    psuffix=""
    [ -n "$plan" ] && psuffix=" — $plan"
    resp=$(curl -s -m "${TMUX_FZF_QUOTA_TIMEOUT:-15}" -w $'\n%{http_code}' \
        -H "authorization: Bearer $token" \
        -H 'anthropic-beta: oauth-2025-04-20' \
        -H 'user-agent: claude-code/2.1.202' \
        -H 'accept: application/json' \
        'https://api.anthropic.com/api/oauth/usage' 2>/dev/null)
    code="${resp##*$'\n'}"
    body="${resp%$'\n'*}"
    case "$code" in
        2??) ;;
        401) printf 'claude — login expired (open Claude Code to renew)\n'; return 0 ;;
        '')  printf 'claude — no response (network?)\n'; return 0 ;;
        *)   printf 'claude — unexpected HTTP %s\n' "$code"; return 0 ;;
    esac
    # limits[] when present lists every window the account has, model ones
    # included; otherwise the fixed five_hour / seven_day / seven_day_opus
    # fields. TSV out, reset times formatted here (awk has no portable date).
    if [ -n "$rbin" ]; then
        printf '%s' "$body" | "$rbin" parse-claude
    else
        printf '%s' "$body" | awk -v psuffix="$psuffix" '
        BEGIN { body = "" }
        { body = body $0 }
        function jstr(s, k,   m) {
            if (match(s, "\"" k "\"[ ]*:[ ]*\"[^\"]*\"")) {
                m = substr(s, RSTART, RLENGTH)
                sub(/^"[^"]*"[ ]*:[ ]*"/, "", m); sub(/"$/, "", m)
                return m
            }
            return ""
        }
        function jnum(s, k,   m) {
            if (match(s, "\"" k "\"[ ]*:[ ]*-?[0-9.]+")) {
                m = substr(s, RSTART, RLENGTH); sub(/^[^:]*:[ ]*/, "", m)
                return m
            }
            return ""
        }
        END {
            if (match(body, /"limits"[ ]*:[ ]*\[[^]]*\]/)) {
                arr = substr(body, RSTART, RLENGTH)
                sub(/^"limits"[ ]*:[ ]*\[/, "", arr); sub(/\]$/, "", arr)
                n = split(arr, chunks, /\},[ ]*\{/)
                for (i = 1; i <= n; i++) {
                    c = chunks[i]
                    pct = jnum(c, "percent"); res = jstr(c, "resets_at")
                    if (pct == "") continue
                    label = jstr(c, "kind")
                    mdl = jstr(c, "display_name")
                    if (mdl != "") label = label " · " mdl
                    printf "%s\t%s\t%s\n", label, pct, res
                }
                exit 0
            }
            split("five_hour:5h seven_day:week seven_day_opus:week-opus", fw, " ")
            for (i = 1; i <= 3; i++) {
                split(fw[i], kv, ":")
                if (match(body, "\"" kv[1] "\"[ ]*:[ ]*\\{[^}]*\\}")) {
                    v = substr(body, RSTART, RLENGTH)
                    u = jnum(v, "utilization"); r = jstr(v, "resets_at")
                    if (u != "") printf "%s\t%s\t%s\n", kv[2], u, r
                }
            }
        }'
    fi | while IFS=$'\t' read -r label pct res; do
        printf 'claude%s %s %s%%%s\n' "$psuffix" "$label" "$pct" "$(fmt_reset "$res")"
    done
}

codex_lines() {
    command -v codex >/dev/null 2>&1 || { printf 'codex — not installed\n'; return 0; }
    local tmp cpid i=0
    tmp=$(mktemp "${TMPDIR:-/tmp}/tmux-fzf-quota.XXXXXX") || { printf 'codex — mktemp failed\n'; return 0; }
    {
        printf '%s\n' '{"id":1,"method":"initialize","params":{"clientInfo":{"name":"tmux-fzf","version":"1.0"}}}'
        printf '%s\n' '{"id":2,"method":"account/read","params":{}}'
        printf '%s\n' '{"id":3,"method":"account/rateLimits/read","params":{}}'
    } | codex -s read-only -a never app-server >"$tmp" 2>/dev/null &
    cpid=$!
    # the app-server answers and exits on stdin EOF; never wait forever on it
    while kill -0 "$cpid" 2>/dev/null && [ "$i" -lt 150 ]; do sleep 0.1; i=$((i + 1)); done
    kill "$cpid" 2>/dev/null
    wait "$cpid" 2>/dev/null
    if grep -Eq '"account"[ ]*:[ ]*(null|\{[ ]*"account"[ ]*:[ ]*null)' "$tmp"; then
        printf 'codex — not logged in (run codex login)\n'
        rm -f "$tmp"
        return 0
    fi
    if ! grep -q '"id"[ ]*:[ ]*3' "$tmp"; then
        printf 'codex — app-server did not answer (is codex logged in?)\n'
        rm -f "$tmp"
        return 0
    fi
    if [ -n "$rbin" ]; then
        grep '"id"[ ]*:[ ]*3' "$tmp" | "$rbin" parse-codex
    else
        grep '"id"[ ]*:[ ]*3' "$tmp" | awk '
        function jnum(s, k,   m) {
            if (match(s, "\"" k "\"[ ]*:[ ]*-?[0-9.]+")) {
                m = substr(s, RSTART, RLENGTH); sub(/^[^:]*:[ ]*/, "", m)
                return m
            }
            return ""
        }
        function jstr(s, k,   m) {
            if (match(s, "\"" k "\"[ ]*:[ ]*\"[^\"]*\"")) {
                m = substr(s, RSTART, RLENGTH)
                sub(/^"[^"]*"[ ]*:[ ]*"/, "", m); sub(/"$/, "", m)
                return m
            }
            return ""
        }
        {
            plan = jstr($0, "planType")
            split("primary secondary", slots, " ")
            for (i = 1; i <= 2; i++) {
                if (!match($0, "\"" slots[i] "\"[ ]*:[ ]*\\{[^}]*\\}")) continue
                v = substr($0, RSTART, RLENGTH)
                up = jnum(v, "usedPercent"); wm = jnum(v, "windowDurationMins"); ra = jnum(v, "resetsAt")
                if (up == "") continue
                label = "?"
                if (wm == "300") label = "5h"
                else if (wm == "10080") label = "week"
                else if (wm != "") label = int(wm / 60) "h"
                printf "%s\t%s\t%s\t%s\n", label, up, ra, plan
            }
        }'
    fi | while IFS=$'\t' read -r label pct reset plan; do
        psuffix=""
        [ -n "$plan" ] && psuffix=" — $plan"
        printf 'codex%s %s %s%%%s\n' "$psuffix" "$label" "$pct" "$(fmt_reset "$reset")"
    done
    rm -f "$tmp"
}

# The whole orchestration — credentials probe, curl with its timeout, the
# codex app-server spawn with its bounded wait, the reset formatting — lives
# in the binary when it is built; the awk/curl/kill-loop path below stays as
# the fallback for unbuilt installs and for TMUX_FZF_NO_RUST=1.
if [ -n "$rbin" ]; then
    out="$("$rbin" quota 2>/dev/null)" || out=""
else
    out="$(claude_lines)"
    out="$out"$'\n'"$(codex_lines)"
fi
out=$(printf '%s\n' "$out" | sed '/^[[:space:]]*$/d')
# --report prints the lines and exits: the menu header reads the same report
# without a pager (main.sh), and the caller gets the empty case to filter.
if [ "${1:-}" = "--report" ]; then
    printf '%s\n' "$out"
    exit 0
fi
if [ -z "$out" ]; then
    tmux display-message $TMUX_FZF_CLIENT_ARG 'quota: nothing to show'
    exit 0
fi
printf '%s\n' "$out" | fzf --no-sort --header 'Plan quota (read-only) — Esc to close'