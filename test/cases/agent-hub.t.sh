#!/usr/bin/env bash
# agent-hub — the opt-in bundle: list/state/send/wait/spawn/focus/close, the
# spawn-lineage graph, the persistent sidebar window, session workspaces,
# snapshot/restore and naming. Nothing here is bound by main.tmux.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

stub_tmux
export STUB_TMUX_LOG="$SANDBOX/tmux.log"
export HOME="$SANDBOX"

# list: every agent with kind, state, target and path
out=$("$REPO_ROOT/scripts/agent-hub.sh" list)
assert_contains "list shows the agent kind" "claude" "$out"
assert_contains "list shows the target" "dev:2.3" "$out"

# state: a spinner capture means running, an empty pane means idle
assert_eq "state of a busy pane" "running" "$("$REPO_ROOT/scripts/agent-hub.sh" state %3)"
assert_eq "state of an idle pane" "idle" "$("$REPO_ROOT/scripts/agent-hub.sh" state %1)"

# send types into the pane and presses Enter
: > "$STUB_TMUX_LOG"
"$REPO_ROOT/scripts/agent-hub.sh" send %3 "run the tests" >/dev/null 2>&1
log=$(cat "$STUB_TMUX_LOG")
assert_contains "send types the text literally" "send-keys -t %3 -l -- run the tests" "$log"
assert_contains "send presses Enter" "send-keys -t %3 Enter" "$log"

# wait returns as soon as the pane is not running
assert_eq "wait on an idle pane returns idle" "idle" "$("$REPO_ROOT/scripts/agent-hub.sh" wait %1 5)"

# spawn launches an agent and records the lineage
: > "$STUB_TMUX_LOG"
pane=$(STUB_PANE_ID=%3 STUB_NEW_PANE=%9 "$REPO_ROOT/scripts/agent-hub.sh" spawn claude "$HOME" 2>/dev/null | tail -1)
assert_eq "spawn prints the new pane" "%9" "$pane"
assert_contains "spawn records the lineage" $'\t%9\t%3' "$(cat "$XDG_CACHE_HOME/tmux-fzf-lineage")"

# the graph shows the recorded child as gone (the stub never lists it)
out=$("$REPO_ROOT/scripts/agent-hub.sh" graph %3)
assert_contains "graph shows the spawned child" "child:  %9 (gone)" "$out"

# focus and close address the pane directly
: > "$STUB_TMUX_LOG"
"$REPO_ROOT/scripts/agent-hub.sh" focus %5 >/dev/null 2>&1
assert_contains "focus selects the pane" "select-pane -t %5" "$(cat "$STUB_TMUX_LOG")"
: > "$STUB_TMUX_LOG"
"$REPO_ROOT/scripts/agent-hub.sh" close %5 >/dev/null 2>&1
assert_contains "close kills the pane" "kill-pane -t %5" "$(cat "$STUB_TMUX_LOG")"

# sidebar: open creates a window running the watch loop, close kills it
: > "$STUB_TMUX_LOG"
"$REPO_ROOT/scripts/agent-hub.sh" sidebar open >/dev/null 2>&1
assert_contains "sidebar open creates the agents window" \
    "new-window -d -P -F #{window_id} -n agents" "$(cat "$STUB_TMUX_LOG")"
assert_eq "sidebar records its window" "%9" "$(cat "$XDG_CACHE_HOME/tmux-fzf-sidebar")"
: > "$STUB_TMUX_LOG"
"$REPO_ROOT/scripts/agent-hub.sh" sidebar close >/dev/null 2>&1
assert_contains "sidebar close kills the window" "kill-window -t %9" "$(cat "$STUB_TMUX_LOG")"

# workspaces: sessions carry a @tmux_fzf_ws option
: > "$STUB_TMUX_LOG"
"$REPO_ROOT/scripts/agent-hub.sh" workspace create work >/dev/null 2>&1
assert_contains "workspace create tags the session" \
    "set-option -q -t dev @tmux_fzf_ws work" "$(cat "$STUB_TMUX_LOG")"
: > "$STUB_TMUX_LOG"
"$REPO_ROOT/scripts/agent-hub.sh" workspace switch work >/dev/null 2>&1
assert_contains "workspace switch jumps to a member" "switch-client" "$(cat "$STUB_TMUX_LOG")"
out=$("$REPO_ROOT/scripts/agent-hub.sh" workspace list)
assert_contains "workspace list shows the tag" "work" "$out"
"$REPO_ROOT/scripts/agent-hub.sh" workspace destroy work >/dev/null 2>&1
out=$("$REPO_ROOT/scripts/agent-hub.sh" workspace list)
assert_contains "workspace destroy untags" "(none)" "$out"

# snapshot saves every pane; restore brings the layout back
: > "$STUB_TMUX_LOG"
"$REPO_ROOT/scripts/agent-hub.sh" snapshot >/dev/null 2>&1
assert_contains "snapshot reports the count" "panes saved" "$(cat "$STUB_TMUX_LOG")"
assert_eq "snapshot has one line per pane" "6" "$(grep -c '' "$XDG_CACHE_HOME/tmux-fzf-snapshot")"
: > "$STUB_TMUX_LOG"
"$REPO_ROOT/scripts/agent-hub.sh" restore >/dev/null 2>&1
assert_contains "restore completes" "restore: layout back" "$(cat "$STUB_TMUX_LOG")"

# name: without the claude CLI it falls back to the directory basename
: > "$STUB_TMUX_LOG"
"$REPO_ROOT/scripts/agent-hub.sh" name %3 >/dev/null 2>&1
assert_contains "name renames the window after the directory" \
    "rename-window -t %3 -- w3" "$(cat "$STUB_TMUX_LOG")"

finish "agent-hub.t.sh"