#!/usr/bin/env bash
#
# The decider (P0-10B): a read-only, goal-aware consult for an open
# structured decision (the per-pane `.decision` JSON sidecar from P0-10A).
# It builds a prompt from the session's goal text (if any), the question,
# the numbered options and the risk class, asks a model CLI for a validated
# answer (`OPTION: <n>`), and prints the choice with its reason. It never
# sends anything unless `--send` is given, and `--send` on a high-risk
# decision is refused unless `--force` (or TMUX_FZF_DECIDER_FORCE=1).
#
#   decider.sh <pane> [--send] [--force]
#
# The consult command: TMUX_FZF_DECIDER_CMD (prompt on stdin, answer on
# stdout) when set, else `claude -p <prompt>` when claude is on PATH.
# TMUX_FZF_DECIDER_TIMEOUT bounds it (seconds, default 20).
CURRENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/.envs
source "$CURRENT_DIR/.envs"

sep=$'\x1f'
hub="$CURRENT_DIR/agent-hub.sh"
cache="${XDG_CACHE_HOME:-$HOME/.cache}"

pane=""
do_send=0
force=0
for a in "$@"; do
    case "$a" in
        --send) do_send=1 ;;
        --force) force=1 ;;
        -*) echo "decider: unknown option: $a" >&2; exit 2 ;;
        *)
            if [ -z "$pane" ]; then pane="$a"
            else echo "decider: unexpected argument: $a" >&2; exit 2
            fi ;;
    esac
done
[ -n "$pane" ] || pane="$(tmux display-message -p '#{pane_id}' 2>/dev/null)"
[ -n "$pane" ] || { echo "decider: no pane" >&2; exit 1; }
ses=$(tmux display-message -p -t "$pane" '#{session_name}' 2>/dev/null) || ses=""
[ -n "$ses" ] || { echo "decider: no such pane: $pane" >&2; exit 1; }

dfile="$HOME/.cache/tmux-agent-status/panes/${ses}_${pane}.decision"
[ -f "$dfile" ] || { echo "decider: no open decision for $pane" >&2; exit 1; }
mtime="$(date -r "$dfile" +%s 2>/dev/null || stat -f %m "$dfile" 2>/dev/null || stat -c %Y "$dfile" 2>/dev/null)"
if [[ "$mtime" =~ ^[0-9]+$ ]] && (( $(date +%s) - mtime > ${TMUX_FZF_STATUS_TTL:-900} )); then
    echo "decider: the decision for $pane is stale" >&2
    exit 1
fi
scan="$("$CURRENT_DIR/.decision-scan" "$dfile" 2>/dev/null)" \
    || { echo "decider: invalid decision file for $pane" >&2; exit 1; }

did="${scan%%"$sep"*}"; rest="${scan#*"$sep"}"
q="${rest%%"$sep"*}"; rest="${rest#*"$sep"}"
risk="${rest%%"$sep"*}"; rest="${rest#*"$sep"}"
nopt="$(printf '%s' "$rest" | awk -v us="$sep" 'BEGIN { FS = us } { print int(NF / 2) }')"
[ "${nopt:-0}" -ge 1 ] || { echo "decider: invalid decision file for $pane" >&2; exit 1; }

if [ "$do_send" = 1 ] && [ "$risk" = "high" ] && [ "$force" != 1 ] \
    && [ "${TMUX_FZF_DECIDER_FORCE:-0}" != "1" ]; then
    echo "decider: high-risk decision needs --force to send" >&2
    exit 1
fi

gfile="$cache/tmux-fzf/goals/$(printf '%s' "$ses" | tr -c 'A-Za-z0-9_.-' '_')"
goal=""
[ -f "$gfile" ] && goal="$(cat "$gfile" 2>/dev/null)"

ptmp="$(mktemp "${TMPDIR:-/tmp}/tmux-fzf-dec.XXXXXX")" || exit 1
otmp="$(mktemp "${TMPDIR:-/tmp}/tmux-fzf-dec-out.XXXXXX")" || exit 1
etmp="$(mktemp "${TMPDIR:-/tmp}/tmux-fzf-dec-err.XXXXXX")" || exit 1
trap 'rm -f "$ptmp" "$otmp" "$etmp"' EXIT

{
    echo "You are advising on a decision for a coding agent working in tmux."
    echo "Do not use tools and do not touch anything; answer only from the text below."
    echo
    if [ -n "$goal" ]; then
        printf 'Goal:\n%s\n\n' "$goal"
    fi
    printf 'Question: %s\n' "$q"
    printf 'Risk: %s\n\nOptions:\n' "$risk"
    printf '%s' "$rest" | awk -v us="$sep" '
        BEGIN { FS = us }
        {
            k = 1; n = 0
            while (k <= NF) {
                n++
                l = $k; s = $(k + 1)
                if (s != "" && s != l) printf "%d) %s (send: %s)\n", n, l, s
                else printf "%d) %s\n", n, l
                k += 2
            }
        }'
    echo
    echo "Reply with exactly one line 'OPTION: <number>' choosing one option above, then one short line of reasoning."
} > "$ptmp"

timeout="${TMUX_FZF_DECIDER_TIMEOUT:-20}"
[[ "$timeout" =~ ^[0-9]+$ ]] && [ "$timeout" -gt 0 ] || timeout=20

if [ -n "${TMUX_FZF_DECIDER_CMD:-}" ]; then
    bash -c "$TMUX_FZF_DECIDER_CMD" <"$ptmp" >"$otmp" 2>"$etmp" &
elif command -v claude >/dev/null 2>&1; then
    claude -p "$(cat "$ptmp")" >"$otmp" 2>"$etmp" &
else
    echo "decider: no decider command (set TMUX_FZF_DECIDER_CMD or install claude)" >&2
    exit 1
fi
pid=$!
ticks=$((timeout * 5))
waited=0
while kill -0 "$pid" 2>/dev/null; do
    if [ "$waited" -ge "$ticks" ]; then
        kill "$pid" 2>/dev/null
        wait "$pid" 2>/dev/null
        echo "decider: timed out after ${timeout}s" >&2
        exit 1
    fi
    sleep 0.2
    waited=$((waited + 1))
done
wait "$pid" 2>/dev/null
rc=$?

reply="$(cat "$otmp" 2>/dev/null)"
if [ -z "$reply" ]; then
    echo "decider: the decider returned nothing (exit $rc)" >&2
    exit 1
fi

n="$(printf '%s\n' "$reply" | awk '
    tolower($0) ~ /^[ \t]*option:[ \t]*[0-9]+/ {
        s = $0
        sub(/^[^0-9]*/, "", s)
        sub(/[^0-9].*/, "", s)
        print s + 0
        exit
    }')"
if [ -z "$n" ]; then
    t="$(printf '%s' "$reply" | tr -d '[:space:]')"
    if [[ "$t" =~ ^[0-9]+$ ]]; then
        n=$((t))
    fi
fi
if [ -z "$n" ] || [ "$n" -lt 1 ] || [ "$n" -gt "$nopt" ]; then
    echo "decider: no valid option in the response" >&2
    printf '%s' "$reply" | head -c 300 >&2
    echo >&2
    exit 1
fi

pick="$(printf '%s' "$rest" | awk -v us="$sep" -v n="$n" '
    BEGIN { FS = us }
    {
        li = 2 * n - 1
        print $li
        print $(li + 1)
    }')"
label="${pick%%$'\n'*}"
send="${pick#*$'\n'}"
reason="$(printf '%s\n' "$reply" | grep -viE '^[[:space:]]*option:[[:space:]]*[0-9]+' | awk 'NF { $1 = $1; print; exit }')"
reason="$(printf '%s' "$reason" | cut -c1-200)"

printf 'question: %s\n' "$q"
printf 'risk: %s\n' "$risk"
if [ -n "$send" ] && [ "$send" != "$label" ]; then
    printf 'option: %d) %s (send: %s)\n' "$n" "$label" "$send"
else
    printf 'option: %d) %s\n' "$n" "$label"
fi
[ -n "$reason" ] && printf 'reason: %s\n' "$reason"

if [ "$do_send" = 1 ]; then
    out="$("$hub" decision answer "$pane" "$n" 2>&1)" \
        || { echo "decider: $out" >&2; exit 1; }
    printf 'sent: %s\n' "$out"
else
    printf 'not sent — pass --send to answer\n'
fi
