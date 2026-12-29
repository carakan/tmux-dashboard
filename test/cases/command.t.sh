#!/usr/bin/env bash
# Tests for scripts/command.sh — the picker lists [cancel] ahead of the
# tmux list-commands output, records the full picked line under the
# "command" MRU namespace (mru.sh record <ns> <key>), and prefills
# `tmux command-prompt -I` with the pick's first token; [cancel] and empty
# fzf output run no command-prompt and record nothing. The MRU wiring is
# exercised end to end: the last pick hoists through `mru.sh suggest` and
# the footer label comes from `mru.sh footer command`.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

cat > "$STUB_BIN/tmux" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${STUB_TMUX_LOG:-/dev/null}"
case "$1" in
  list-commands)
      printf 'run-shell [-b] [-c path] [-d delay] command [arguments]\n'
      printf 'send-prefix [-N]\n'
      printf 'set-buffer [-aFRlp] [-b buffer-name] [text]\n'
      ;;
esac
exit 0
STUB
chmod +x "$STUB_BIN/tmux"
export STUB_TMUX_LOG="$SANDBOX/tmux.log"
MRU_COMMAND="$("$REPO_ROOT/scripts/mru.sh" file command)"

# The fzf stub dumps its stdin under an "== STDIN" marker; this pulls the
# list the picker actually fed fzf out of that dump.
stdin_of() { sed -n '/== STDIN/,$p' "$1" | sed 1d; }

# 1. the list: [cancel] leads, then the tmux list-commands output verbatim
stub_fzf_pick "$SANDBOX/fzf-dump" 1
"$REPO_ROOT/scripts/command.sh" >/dev/null 2>&1
assert_eq "command list is [cancel] + list-commands output" \
$'[cancel]\nrun-shell [-b] [-c path] [-d delay] command [arguments]\nsend-prefix [-N]\nset-buffer [-aFRlp] [-b buffer-name] [text]' \
"$(stdin_of "$SANDBOX/fzf-dump")"
assert_contains "picker announces the command header" "Select a command." \
"$(cat "$SANDBOX/fzf-dump")"

# 2. a pick records the FULL line under the command namespace and prefills
#    command-prompt with the pick's first blank-delimited token
: > "$STUB_TMUX_LOG"
export STUB_FZF_PICK_GREP='^set-buffer'
"$REPO_ROOT/scripts/command.sh" >/dev/null 2>&1
assert_eq "pick prefills command-prompt with the first token" \
"command-prompt -I set-buffer" "$(grep 'command-prompt' "$STUB_TMUX_LOG")"
assert_eq "pick is recorded under the command namespace" \
"set-buffer [-aFRlp] [-b buffer-name] [text]" "$("$REPO_ROOT/scripts/mru.sh" last command)"

# 3. [cancel] runs no command-prompt and records nothing (list-commands
#    itself is expected — it builds the list)
: > "$STUB_TMUX_LOG"
: > "$MRU_COMMAND"
export STUB_FZF_PICK_GREP='^\[cancel\]$'
"$REPO_ROOT/scripts/command.sh" >/dev/null 2>&1
assert_eq "cancel exits clean" "0" "$?"
assert_eq "cancel runs no command-prompt" "" "$(grep 'command-prompt' "$STUB_TMUX_LOG")"
assert_eq "cancel records nothing" "" "$(cat "$MRU_COMMAND")"

# 4. empty fzf output exits quietly: no command-prompt, nothing recorded
: > "$STUB_TMUX_LOG"
: > "$MRU_COMMAND"
export STUB_FZF_PICK_GREP='^__no-such-line__$'
"$REPO_ROOT/scripts/command.sh" >/dev/null 2>&1
assert_eq "empty fzf output exits clean" "0" "$?"
assert_eq "empty output runs no command-prompt" "" "$(grep 'command-prompt' "$STUB_TMUX_LOG")"
assert_eq "empty output records nothing" "" "$(cat "$MRU_COMMAND")"

# 5. MRU wiring: the last pick hoists to the top of the fzf list through
#    `mru.sh suggest` and the footer is labelled from `mru.sh footer command`
"$REPO_ROOT/scripts/mru.sh" record command 'send-prefix [-N]'
: > "$STUB_TMUX_LOG"
unset STUB_FZF_PICK_GREP
stub_fzf_pick "$SANDBOX/fzf-dump-mru" 1
"$REPO_ROOT/scripts/command.sh" >/dev/null 2>&1
assert_eq "last pick hoists above [cancel]" \
$'send-prefix [-N]\n[cancel]\nrun-shell [-b] [-c path] [-d delay] command [arguments]\nset-buffer [-aFRlp] [-b buffer-name] [text]' \
"$(stdin_of "$SANDBOX/fzf-dump-mru")"
assert_contains "footer labels the last command" "★ last: send-prefix [-N]" \
"$(cat "$SANDBOX/fzf-dump-mru")"
# and the hoisted top line is the default pick: it still runs
assert_eq "hoisted pick prefills command-prompt" \
"command-prompt -I send-prefix" "$(grep 'command-prompt' "$STUB_TMUX_LOG")"

finish "command.sh"