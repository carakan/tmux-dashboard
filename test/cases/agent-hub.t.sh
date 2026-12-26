#!/usr/bin/env bash
# agent-hub peers — the agents contract carries the parent link and the
# orchestrator role from plain tmux user options: spawn writes the link,
# `agent-hub.sh orchestrator set|clear` writes the role, and the contract
# validates the role against the agent process on the pane it names. The
# case stubs tmux with two omp agents (%9 spawned by %7) and an option store.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

stub_tmux
export STUB_TMUX_LOG="$SANDBOX/tmux.log"
export HOME="$SANDBOX"

sep=$'\x1f'
cat > "$STUB_BIN/ps" <<'PSTUB'
#!/usr/bin/env bash
printf '%s\n' '9001 1 Sl+ omp --continue' '9002 1 Sl+ omp --continue'
PSTUB
chmod +x "$STUB_BIN/ps"

opts="$SANDBOX/tmux-opts"
: > "$opts"
cat > "$STUB_BIN/tmux" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "\$STUB_TMUX_LOG"
case "\$1" in
    list-panes)
        if [ "\$4" = '#{pane_id}' ]; then
            printf '%%9\n%%7\n'
        else
            orch="\$(sed -n 's/^@tmfzf-orchestrator //p' "$opts" | head -1)"
            printf '%%9\037main:0.1\037main\0370\037w1\037omp\0370\037omp · w1\037%s/w1\0379001\037%%7\037%s\n' "$HOME" "\$orch"
            printf '%%7\037main:0.2\037main\0370\037w2\037omp\0370\037omp · w2\037%s/w2\0379002\037\037%s\n' "$HOME" "\$orch"
        fi
        ;;
    set-option)
        while [ \$# -gt 0 ]; do
            case "\$1" in
                -p|-q) shift ;;
                -t) shift 2 ;;
                @tmfzf-orchestrator) printf '%s\n' "@tmfzf-orchestrator \$2" > "$opts.tmp"; mv "$opts.tmp" "$opts"; shift; [ \$# -gt 0 ] && shift ;;
                *) shift ;;
            esac
        done
        ;;
    show-option | show-options)
        sed -n 's/^@tmfzf-orchestrator //p' "$opts" 2>/dev/null | head -1
        ;;
    display-message)
        case "\$*" in
            *'#{pane_id}'*) echo "\${STUB_PANE_ID:-%7}" ;;
            *'#{session_name}'*) echo dev ;;
            *) echo done ;;
        esac
        ;;
    new-window) echo %9 ;;
    capture-pane) printf 'idle prompt\n' ;;
esac
STUB
chmod +x "$STUB_BIN/tmux"

contract() { "$REPO_ROOT/scripts/.pane-render" agents; }
field() { printf '%s\n' "$1" | awk -F "$sep" -v p="$2" -v f="$3" '$1 == p { print $f }'; }

# the parent link spawn-style fixtures carry reaches the contract; the role
# does not exist yet, and an unrecorded agent pid is empty, not a crash
c="$(contract)"
assert_eq "the parent link reaches the contract" "%7" "$(field "$c" '%9' 6)"
assert_eq "an absent role stays empty" "" "$(field "$c" '%9' 7)"
assert_eq "the contract carries the agent pid" "9001" "$(field "$c" '%9' 8)"

# the role: recorded on the session, bound to the agent process, counted only
# on the pane it names while that process runs
: > "$STUB_TMUX_LOG"
STUB_PANE_ID=%9 "$REPO_ROOT/scripts/agent-hub.sh" orchestrator set >/dev/null 2>&1
assert_contains "the role is recorded on the session" "@tmfzf-orchestrator %9 9001" "$(cat "$STUB_TMUX_LOG")"
c="$(contract)"
assert_eq "the role shows on its own pane" "1" "$(field "$c" '%9' 7)"
assert_eq "the role stays off the other pane" "" "$(field "$c" '%7' 7)"

l="$("$REPO_ROOT/scripts/agent-hub.sh" list)"
assert_contains "the role badge shows in the list" "♛" "$l"
j="$("$REPO_ROOT/scripts/agent-hub.sh" list --json)"
assert_contains "the json list carries the peers" '"pane":"%9"' "$j"
assert_contains "the json list carries the link" '"parent":"%7"' "$j"
printf '%s' "$j" | python3 -c 'import json,sys; rows=json.load(sys.stdin); assert len(rows) == 2' \
    && assert_eq "the json list parses" "1" "1" \
    || assert_eq "the json list parses" "1" "0"

# clearing by a pane that does not hold the role changes nothing; clearing
# the holder does
: > "$STUB_TMUX_LOG"
"$REPO_ROOT/scripts/agent-hub.sh" orchestrator clear %7 >/dev/null 2>&1
assert_contains "a stranger cannot clear the role" "does not hold the role" "$(cat "$STUB_TMUX_LOG")"
assert_eq "the role survives the stranger" "1" "$(field "$(contract)" '%9' 7)"
"$REPO_ROOT/scripts/agent-hub.sh" orchestrator clear %9 >/dev/null 2>&1
assert_eq "the holder clears the role" "" "$(field "$(contract)" '%9' 7)"

# spawn writes the live parent link onto the new pane, not only the lineage
: > "$STUB_TMUX_LOG"
pane="$(STUB_PANE_ID=%7 "$REPO_ROOT/scripts/agent-hub.sh" spawn omp "$HOME" 2>/dev/null)"
assert_eq "spawn prints the new pane" "%9" "$pane"
assert_contains "spawn writes the parent option" "set-option -p -q -t %9 @tmfzf-parent %7" "$(cat "$STUB_TMUX_LOG")"

finish "agent-hub.t.sh"