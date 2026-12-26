#!/usr/bin/env bash
# Direct agent navigation: M-k / M-j (main.tmux) focus the previous / next
# agent pane across sessions, wrapping; scripts/agent-nav.sh does the work and
# is callable directly. The order is the server's own pane order; dead agent
# panes are skipped; from a non-agent pane, next starts at the first agent and
# prev at the last.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

stub_tmux
export STUB_TMUX_LOG="$SANDBOX/tmux.log"
export HOME="$SANDBOX"

# make the zsh pane (%0, root 5012) an agent too: three agents in pane order
cat > "$STUB_BIN/ps" <<'PSTUB'
#!/usr/bin/env bash
printf '  5012  4800 S claude --resume\n'
printf '  5014  4801 S claude --resume\n'
printf '  5015  4800 S node /usr/local/bin/claude --resume\n'
printf '    1     0 S /sbin/launchd\n'
PSTUB
chmod +x "$STUB_BIN/ps"

# the agent list is the pane order, dead excluded; each line carries id,
# target, path, kind and state — navigation cycles on the id (field one)
agents_full=$(TMUX_FZF_MRU=0 "$REPO_ROOT/scripts/.pane-render" agents)
agents=$(printf '%s\n' "$agents_full" | cut -d$'\x1f' -f1)
assert_eq "agent panes in server order" "$(printf '%s\n' '%0' '%3' '%5')" "$agents"
assert_contains "agent lines carry the kind" "claude" "$agents_full"

nav() { # nav <pane-id> <direction> — run one nav and return its tmux log
    : > "$STUB_TMUX_LOG"
    STUB_PANE_ID="$1" TMUX_FZF_MRU=0 "$REPO_ROOT/scripts/agent-nav.sh" "$2" >/dev/null 2>&1
    cat "$STUB_TMUX_LOG"
}

log=$(nav %3 next)
assert_contains "next from an agent focuses the following one" "select-pane -t %5" "$log"
assert_contains "and its window follows the client" "select-window -t ops:0" "$log"

log=$(nav %5 next)
assert_contains "next wraps at the end to the first agent" "select-pane -t %0" "$log"

log=$(nav %0 prev)
assert_contains "prev from the first agent lands on the last" "select-pane -t %5" "$log"

# a non-agent pane: next starts at the first agent, prev at the last
log=$(nav %1 next)
assert_contains "next from a shell starts at the first agent" "select-pane -t %0" "$log"
log=$(nav %1 prev)
assert_contains "prev from a shell starts at the last agent" "select-pane -t %5" "$log"

# parity: the rust cycle choice and the bash wrap arithmetic must pick the
# same pane from every start, wrapping included
for pair in "%3 next" "%5 next" "%0 prev" "%3 prev" "%1 next" "%1 prev"; do
    set -- $pair
    : > "$STUB_TMUX_LOG"
    STUB_PANE_ID="$1" TMUX_FZF_MRU=0 "$REPO_ROOT/scripts/agent-nav.sh" "$2" >/dev/null 2>&1
    r="$(grep -m1 'select-pane' "$STUB_TMUX_LOG")"
    : > "$STUB_TMUX_LOG"
    STUB_PANE_ID="$1" TMUX_FZF_MRU=0 TMUX_FZF_NO_RUST=1 "$REPO_ROOT/scripts/agent-nav.sh" "$2" >/dev/null 2>&1
    b="$(grep -m1 'select-pane' "$STUB_TMUX_LOG")"
    assert_eq "cycle parity for $1 $2" "$b" "$r"
done

finish "agent-nav.t.sh"