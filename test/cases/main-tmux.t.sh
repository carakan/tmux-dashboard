#!/usr/bin/env bash
# main.tmux is the plugin entry point TPM executes as a bash script with its
# output discarded, so every binding and hook it emits must be correct by
# construction — errors are invisible in production. This case runs the real
# main.tmux against a dedicated knob-driven tmux stub and asserts exactly what
# it emits: the plugin-dir resolution order (tmux global environment first,
# then the shell env var, then the HOME default), the unconditional
# set-environment line, the launch-key bind (default F; TMUX_FZF_LAUNCH_KEY
# from global or shell env replaces it) carrying TMUX_FZF_CLIENT{,_WIDTH,_HEIGHT}
# and main.sh, the M-k/M-j agent-nav binds, the per-event MRU and ack hook
# guards (each family set when absent, not re-set when it survives, a
# surviving family not masking the other), the pane-exited revive guard, and
# the old-tmux failure path: a rejected pane-exited set-hook leaves main.tmux
# exit 0 and silent.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

export STUB_TMUX_LOG="$SANDBOX/tmux.log"

# Dedicated stub — the generic stub_tmux answers the pane picker's queries and
# is deliberately not reused. Every tmux call is logged to $STUB_TMUX_LOG;
# show-environment/show-hooks answers come from STUB_* knobs, and every
# scenario runs in its own subshell via env(1), so scenarios are independent.
cat > "$STUB_BIN/tmux" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${STUB_TMUX_LOG:-/dev/null}"
case "$1" in
  show-environment)
      case "$*" in
        *TMUX_FZF_DIR*)
            if [ -n "${STUB_GLOBAL_TMUX_FZF_DIR:-}" ]; then
                echo "TMUX_FZF_DIR=$STUB_GLOBAL_TMUX_FZF_DIR"
            else
                exit 1
            fi ;;
        *TMUX_FZF_LAUNCH_KEY*)
            if [ -n "${STUB_GLOBAL_LAUNCH_KEY:-}" ]; then
                echo "TMUX_FZF_LAUNCH_KEY=$STUB_GLOBAL_LAUNCH_KEY"
            else
                exit 1
            fi ;;
        *) exit 1 ;;
      esac ;;
  show-hooks)
      case "$*" in
        *after-select-pane*)   [ -n "${STUB_HOOKS_PANE:-}" ]   && printf '%s\n' "$STUB_HOOKS_PANE" ;;
        *after-select-window*) [ -n "${STUB_HOOKS_WINDOW:-}" ] && printf '%s\n' "$STUB_HOOKS_WINDOW" ;;
        *pane-exited*)         [ -n "${STUB_HOOKS_EXITED:-}" ] && printf '%s\n' "$STUB_HOOKS_EXITED" ;;
      esac ;;
  set-hook)
      case "$*" in
        *pane-exited*) [ -n "${STUB_PANE_EXITED_FAIL:-}" ] && exit 1 ;;
      esac ;;
esac
exit 0
STUB
chmod +x "$STUB_BIN/tmux"

run_main() { # run_main [env-args]... — execute the real main.tmux once with
             # the given env(1) overrides; sets RC, OUT, ERR and LOG from it.
    : > "$STUB_TMUX_LOG"
    : > "$SANDBOX/err"
    OUT="$(env "$@" bash "$REPO_ROOT/main.tmux" 2>"$SANDBOX/err")"
    RC=$?
    ERR="$(cat "$SANDBOX/err")"
    LOG="$(cat "$STUB_TMUX_LOG")"
}

# --- plugin_dir resolution: the global environment is authoritative ----------
run_main -u TMUX_FZF_LAUNCH_KEY STUB_GLOBAL_TMUX_FZF_DIR=/global/dir
assert_contains "global TMUX_FZF_DIR overrides the shell env var" \
    "set-environment -g TMUX_FZF_DIR /global/dir" "$LOG"

run_main -u TMUX_FZF_LAUNCH_KEY TMUX_FZF_DIR=/shell/dir
assert_contains "without a global value the shell env var is the fallback" \
    "set-environment -g TMUX_FZF_DIR /shell/dir" "$LOG"

run_main -u TMUX_FZF_LAUNCH_KEY -u TMUX_FZF_DIR
assert_contains "with neither set the HOME default is used" \
    "set-environment -g TMUX_FZF_DIR $HOME/.tmux/plugins/tmux-fzf" "$LOG"

# --- the launch bind: default F, client geometry, main.sh; quiet exit --------
run_main -u TMUX_FZF_LAUNCH_KEY STUB_GLOBAL_TMUX_FZF_DIR=/global/dir
assert_contains "default key F runs a detached run-shell carrying the client geometry and main.sh" \
    "bind-key F run-shell -b TMUX_FZF_CLIENT='#{client_tty}' TMUX_FZF_CLIENT_WIDTH='#{client_width}' TMUX_FZF_CLIENT_HEIGHT='#{client_height}' '/global/dir/main.sh'" \
    "$LOG"
assert_contains "M-k binds agent-nav prev for the pressing client" \
    "bind-key -T root M-k run-shell -b TMUX_FZF_CLIENT='#{client_tty}' '/global/dir/scripts/agent-nav.sh' prev" \
    "$LOG"
assert_contains "M-j binds agent-nav next for the pressing client" \
    "bind-key -T root M-j run-shell -b TMUX_FZF_CLIENT='#{client_tty}' '/global/dir/scripts/agent-nav.sh' next" \
    "$LOG"
assert_eq "main.tmux exits 0" "0" "$RC"
assert_eq "main.tmux prints nothing on stdout" "" "$OUT"
assert_eq "main.tmux prints nothing on stderr (TPM discards output)" "" "$ERR"

# --- TMUX_FZF_LAUNCH_KEY overrides the default key ---------------------------
run_main -u TMUX_FZF_LAUNCH_KEY STUB_GLOBAL_LAUNCH_KEY=Space
assert_contains "TMUX_FZF_LAUNCH_KEY from the global env replaces the launch key" \
    "bind-key Space run-shell -b" "$LOG"
assert_eq "the default F bind is gone" "0" \
    "$(printf '%s\n' "$LOG" | grep -c '^bind-key F ' || true)"

run_main -u TMUX_FZF_LAUNCH_KEY TMUX_FZF_LAUNCH_KEY=J
assert_contains "TMUX_FZF_LAUNCH_KEY from the shell env replaces the launch key" \
    "bind-key J run-shell -b TMUX_FZF_CLIENT='#{client_tty}'" "$LOG"

# --- MRU + ack hooks: installed per event when absent ------------------------
run_main -u TMUX_FZF_LAUNCH_KEY STUB_GLOBAL_TMUX_FZF_DIR=/hook/dir
assert_contains "after-select-pane gets the mru record hook when none exists" \
    "set-hook -ag after-select-pane run-shell -b '/hook/dir/scripts/mru.sh record #{pane_id}'" \
    "$LOG"
assert_contains "after-select-window gets the mru record hook when none exists" \
    "set-hook -ag after-select-window run-shell -b '/hook/dir/scripts/mru.sh record #{pane_id}'" \
    "$LOG"
assert_contains "after-select-pane gets the ack-record hook when none exists" \
    "set-hook -ag after-select-pane run-shell -b '/hook/dir/scripts/.ack-record #{pane_id}'" \
    "$LOG"
assert_contains "after-select-window gets the ack-record hook when none exists" \
    "set-hook -ag after-select-window run-shell -b '/hook/dir/scripts/.ack-record #{pane_id}'" \
    "$LOG"

# --- per-event guard: a surviving family must not mask the other event -------
run_main -u TMUX_FZF_LAUNCH_KEY STUB_GLOBAL_TMUX_FZF_DIR=/hook/dir \
    STUB_HOOKS_PANE="after-select-pane run-shell -b '/hook/dir/scripts/mru.sh record #{pane_id}'"
assert_contains "a surviving pane hook does not mask the missing window hook" \
    "set-hook -ag after-select-window run-shell -b '/hook/dir/scripts/mru.sh record #{pane_id}'" \
    "$LOG"
assert_eq "the surviving mru hook is not re-set" "0" \
    "$(printf '%s\n' "$LOG" | grep -c 'after-select-pane .*mru.sh record' || true)"
assert_contains "a surviving mru hook does not mask the missing ack hook" \
    "set-hook -ag after-select-pane run-shell -b '/hook/dir/scripts/.ack-record #{pane_id}'" \
    "$LOG"
assert_contains "the other event gets both of its hooks" \
    "set-hook -ag after-select-window run-shell -b '/hook/dir/scripts/.ack-record #{pane_id}'" \
    "$LOG"

# --- the ack guard: a complete pane event is not re-set, a foreign hook ------
# --- on the same event survives untouched -------------------------------------
PANE_HOOKS=$'after-select-pane run-shell -b \'/hook/dir/scripts/mru.sh record #{pane_id}\'\nafter-select-pane run-shell -b \'/hook/dir/scripts/.ack-record #{pane_id}\'\nafter-select-pane run-shell -b \'/other/plugin/hook.sh #{pane_id}\''
run_main -u TMUX_FZF_LAUNCH_KEY STUB_GLOBAL_TMUX_FZF_DIR=/hook/dir \
    "STUB_HOOKS_PANE=$PANE_HOOKS"
assert_eq "a surviving ack hook is not re-set" "0" \
    "$(printf '%s\n' "$LOG" | grep -c 'after-select-pane .*\.ack-record' || true)"
assert_eq "a complete pane event sets neither family" "0" \
    "$(printf '%s\n' "$LOG" | grep -c '^set-hook -ag after-select-pane' || true)"
assert_eq "the empty window event still gets both of its hooks" "2" \
    "$(printf '%s\n' "$LOG" | grep -c '^set-hook -ag after-select-window' || true)"

# --- re-source idempotence: both families survive, nothing is set ------------
PANE_HOOKS=$'after-select-pane run-shell -b \'/hook/dir/scripts/mru.sh record #{pane_id}\'\nafter-select-pane run-shell -b \'/hook/dir/scripts/.ack-record #{pane_id}\''
WIN_HOOKS=$'after-select-window run-shell -b \'/hook/dir/scripts/mru.sh record #{pane_id}\'\nafter-select-window run-shell -b \'/hook/dir/scripts/.ack-record #{pane_id}\''
run_main -u TMUX_FZF_LAUNCH_KEY STUB_GLOBAL_TMUX_FZF_DIR=/hook/dir \
    "STUB_HOOKS_PANE=$PANE_HOOKS" "STUB_HOOKS_WINDOW=$WIN_HOOKS"
assert_eq "re-sourcing with both hook families present sets neither" "0" \
    "$(printf '%s\n' "$LOG" | grep -c '^set-hook -ag after-select' || true)"

# --- revive hook: installed when absent, guarded when present ----------------
run_main -u TMUX_FZF_LAUNCH_KEY STUB_GLOBAL_TMUX_FZF_DIR=/hook/dir
assert_contains "pane-exited gets the revive-record hook when none exists" \
    "set-hook -ag pane-exited run-shell -b '/hook/dir/scripts/.revive-record #{pane_id} #{session_name} #{window_index} #{pane_current_path} #{pane_current_command}'" \
    "$LOG"

run_main -u TMUX_FZF_LAUNCH_KEY STUB_GLOBAL_TMUX_FZF_DIR=/hook/dir \
    STUB_HOOKS_EXITED="pane-exited run-shell -b '/hook/dir/scripts/.revive-record #{pane_id}'"
assert_eq "an existing revive hook is not re-set" "0" \
    "$(printf '%s\n' "$LOG" | grep -c '^set-hook -ag pane-exited' || true)"

# --- old tmux rejects pane-exited: main.tmux stays exit 0 and silent ---------
run_main -u TMUX_FZF_LAUNCH_KEY STUB_GLOBAL_TMUX_FZF_DIR=/hook/dir \
    STUB_PANE_EXITED_FAIL=1
assert_eq "a failing pane-exited set-hook does not fail main.tmux" "0" "$RC"
assert_eq "and prints nothing" "" "$ERR"

finish "main.tmux"
