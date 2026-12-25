#!/usr/bin/env bash
# tasks — a registry of long-running commands (dev servers, watchers,
# tunnels) with live state; the picker focuses, restarts or removes them.
# The fzf stub serves two prompts: the task list, then the action menu.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

stub_tmux
export STUB_TMUX_LOG="$SANDBOX/tmux.log"
export HOME="$SANDBOX"

file="$XDG_CACHE_HOME/tmux-fzf-tasks"

cat > "$STUB_BIN/fzf" <<FZF
#!/usr/bin/env bash
n=\$(cat "$SANDBOX/fzf.count" 2>/dev/null || echo 0); n=\$((n + 1)); echo "\$n" > "$SANDBOX/fzf.count"
cat > "$SANDBOX/fzf-stdin.\$n"
if [ "\$n" = 1 ]; then sed -n "\${STUB_FZF_PICK1:-1}p" "$SANDBOX/fzf-stdin.\$n"
else sed -n "\${STUB_FZF_PICK2:-1}p" "$SANDBOX/fzf-stdin.\$n"; fi
FZF
chmod +x "$STUB_BIN/fzf"

# an empty registry says so
"$REPO_ROOT/scripts/tasks.sh" >/dev/null 2>&1
assert_contains "an empty registry says so" "none recorded" "$(cat "$STUB_TMUX_LOG")"

# add: records and launches; prints the pane id
: > "$STUB_TMUX_LOG"
pane=$(STUB_NEW_PANE=%3 "$REPO_ROOT/scripts/tasks.sh" add "npm run dev" "$HOME/dev" 2>/dev/null | head -1)
assert_eq "add prints the launched pane" "%3" "$pane"
assert_contains "add records the task" "1	npm run dev	$HOME/dev	%3" "$(cat "$file")"

# a second, stopped task (its pane is gone)
printf '2\tsleep 30\t%s\t%%99\n' "$HOME" >> "$file"

# the running task shows its state; focus selects its pane
: > "$STUB_TMUX_LOG"; rm -f "$SANDBOX/fzf.count"
STUB_FZF_PICK1=1 STUB_FZF_PICK2=1 "$REPO_ROOT/scripts/tasks.sh" >/dev/null 2>&1
assert_contains "the live task shows running" "running" "$(cat "$SANDBOX/fzf-stdin.1")"
assert_contains "focus selects the task pane" "select-pane -t %3" "$(cat "$STUB_TMUX_LOG")"

# restart relaunches and re-links the pane
: > "$STUB_TMUX_LOG"; rm -f "$SANDBOX/fzf.count"
STUB_FZF_PICK1=2 STUB_FZF_PICK2=2 STUB_NEW_PANE=%8 "$REPO_ROOT/scripts/tasks.sh" >/dev/null 2>&1
assert_contains "restart relaunches the command" "sleep 30" "$(cat "$STUB_TMUX_LOG")"
assert_contains "restart re-links the pane" "2	sleep 30	$HOME	%8" "$(sed -n '2p' "$file")"

# remove drops the entry
: > "$STUB_TMUX_LOG"; rm -f "$SANDBOX/fzf.count"
STUB_FZF_PICK1=2 STUB_FZF_PICK2=3 "$REPO_ROOT/scripts/tasks.sh" >/dev/null 2>&1
assert_eq "remove drops the entry" "1" "$(grep -c '' "$file")"

finish "tasks.t.sh"