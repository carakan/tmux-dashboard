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

# agent work: the .tasks sidecar contract and the omp transcript replay show
# up in the picker with per-agent progress
sep=$'\x1f'
mkdir -p "$XDG_CACHE_HOME/tmux-agent-status/panes"
printf 'agent\n' > "$XDG_CACHE_HOME/tmux-agent-status/panes/main_%9.agent"
printf 'agent\n' > "$XDG_CACHE_HOME/tmux-agent-status/panes/main_%7.agent"
printf 'doing%s\twatch the logs\ntodo%s\twrite the release notes\n' "$sep" "$sep" \
    > "$XDG_CACHE_HOME/tmux-agent-status/panes/main_%7.tasks"
mkdir -p "$HOME/.omp/agent/sessions/-w1"
cat > "$HOME/.omp/agent/sessions/-w1/2026-01-01T00-00-00_z.jsonl" <<'JSONL'
{"role":"tool","name":"todo","arguments":{"op":"init","i":"seed","items":["fix the parser","ship it"]}}
{"role":"tool","name":"todo","arguments":{"op":"done","i":"x","items":["fix the parser"]}}
JSONL
# a nested home path resolves through the home form of the session dir:
# a dash plus the path relative to $HOME, slashes turned into dashes
mkdir -p "$HOME/.omp/agent/sessions/-deep-nested-dir"
cat > "$HOME/.omp/agent/sessions/-deep-nested-dir/t.jsonl" <<'JSONL'
{"role":"tool","name":"todo","arguments":{"op":"init","i":"seed","items":["draft the plan","ship it"]}}
{"role":"tool","name":"todo","arguments":{"op":"done","i":"x","items":["draft the plan"]}}
JSONL
printf 'agent\n' > "$XDG_CACHE_HOME/tmux-agent-status/panes/main_%8.agent"
# the agent panes run omp: the ps fixture has to know their roots, the same
# way lib.sh's fixture knows the lib stub's pids
cat > "$STUB_BIN/ps" <<'PSTUB'
#!/usr/bin/env bash
printf '%s\n' '9001 1 Sl+ omp --continue' '9002 1 Sl+ omp --continue' '9003 1 Sl+ omp --continue'
PSTUB
chmod +x "$STUB_BIN/ps"
cat > "$STUB_BIN/tmux" <<STUB
#!/usr/bin/env bash
case "\$1" in
    list-panes)
        if [ "\$4" = '#{pane_id}' ]; then
            printf '%%9\n%%7\n%%8\n'
        else
            # ten fields, unit separated: the \037 escapes keep the field
            # order readable instead of counting printf arguments
            printf '%%9\037main:0.1\037main\0370\037w1\037omp\0370\037omp · w1\037%s/w1\0379001\n' "$HOME"
            printf '%%7\037main:0.2\037main\0370\037w2\037omp\0370\037omp · w2\037%s/w2\0379002\n' "$HOME"
            printf '%%8\037main:0.3\037main\0370\037w3\037omp\0370\037omp · nested\037%s/deep/nested/dir\0379003\n' "$HOME"
        fi
        ;;
    select-pane) printf 'select-pane %s\n' "\$3" >> "$STUB_TMUX_LOG" ;;
    display-message) printf 'display %s\n' "\$*" >> "$STUB_TMUX_LOG" ;;
    capture-pane) printf 'idle prompt\n' ;;
esac
STUB
chmod +x "$STUB_BIN/tmux"

out="$("$REPO_ROOT/scripts/agent-tasks.sh" 2>/dev/null)"
case "$out" in
    *"@%9"*"1/2"*) ok=1 ;;
    *) ok= ;;
esac
assert_eq "the omp transcript replay shows progress" "1" "$ok"
case "$out" in
    *"✔ fix the parser"*"○ ship it"*) ok=1 ;;
    *) ok= ;;
esac
assert_eq "the replay carries done and open tasks" "1" "$ok"
case "$out" in
    *"@%7"*"0/2"*) ok=1 ;;
    *) ok= ;;
esac
assert_eq "the sidecar contract shows progress" "1" "$ok"
case "$out" in
    *"▶ watch the logs"*) ok=1 ;;
    *) ok= ;;
esac
assert_eq "the sidecar contract carries states" "1" "$ok"
# the nested home path finds its session dir through the home form
out="$("$REPO_ROOT/scripts/agent-tasks.sh" 2>/dev/null)"
case "$out" in
    *"@%8"*"1/2"*) ok=1 ;;
    *) ok= ;;
esac
assert_eq "the nested home path finds its session dir" "1" "$ok"

: > "$STUB_TMUX_LOG"; rm -f "$SANDBOX/fzf.count"
STUB_FZF_PICK1=2 "$REPO_ROOT/scripts/tasks.sh" >/dev/null 2>&1
dump="$(cat "$SANDBOX/fzf-stdin.1")"
case "$dump" in
    *"omp w1 (✔1/2)"*"✔ fix the parser"*) ok=1 ;;
    *) ok= ;;
esac
assert_eq "the picker shows agent work first" "1" "$ok"
assert_contains "picking a task focuses its agent" "select-pane %9" "$(cat "$STUB_TMUX_LOG")"

# parity: the rust half and the bash fallback must agree line for line, for
# the agent work and for the registry rows alike
a="$(TMUX_FZF_NO_RUST=1 "$REPO_ROOT/scripts/agent-tasks.sh" 2>/dev/null)"
b="$("$REPO_ROOT/scripts/agent-tasks.sh" 2>/dev/null)"
assert_eq "agent-tasks parity rust vs bash" "$a" "$b"

: > "$STUB_TMUX_LOG"; rm -f "$SANDBOX/fzf.count"
STUB_FZF_PICK1=1 STUB_FZF_PICK2=1 "$REPO_ROOT/scripts/tasks.sh" >/dev/null 2>&1
r="$(cat "$SANDBOX/fzf-stdin.1")"
rm -f "$SANDBOX/fzf.count"
STUB_FZF_PICK1=1 STUB_FZF_PICK2=1 TMUX_FZF_NO_RUST=1 "$REPO_ROOT/scripts/tasks.sh" >/dev/null 2>&1
n="$(cat "$SANDBOX/fzf-stdin.1")"
assert_eq "tasks picker parity rust vs bash" "$n" "$r"

finish "tasks.t.sh"