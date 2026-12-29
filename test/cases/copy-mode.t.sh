#!/usr/bin/env bash
# Tests for scripts/copy-mode.sh — the picker lists [cancel] ahead of the
# built-in copy-mode command list, records the full picked line under the
# "copymode" MRU namespace (mru.sh record <ns> <key>), and runs
# `tmux send-keys -X <target>` where target is the pick's first
# blank-delimited word (goto-line <line> … -> send-keys -X goto-line).
# [cancel] and empty fzf output send nothing and record nothing. The MRU
# wiring is exercised end to end: the last pick hoists through
# `mru.sh suggest` and the footer label comes from `mru.sh footer copymode`.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

cat > "$STUB_BIN/tmux" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${STUB_TMUX_LOG:-/dev/null}"
exit 0
STUB
chmod +x "$STUB_BIN/tmux"
export STUB_TMUX_LOG="$SANDBOX/tmux.log"
MRU_COPYMODE="$("$REPO_ROOT/scripts/mru.sh" file copymode)"

# The fzf stub dumps its stdin under an "== STDIN" marker; this pulls the
# list the picker actually fed fzf out of that dump.
stdin_of() { sed -n '/== STDIN/,$p' "$1" | sed 1d; }

# The built-in list, unwrapped from its assignment in the script, and two
# exact entries the picker must carry verbatim.
BUILTIN_LIST="$(awk '
    /^copy_mode_commands="/ { sub(/^copy_mode_commands="/, ""); print; next }
    /"$/                    { sub(/"$/, ""); print; exit }
                           { print }
' "$REPO_ROOT/scripts/copy-mode.sh")"
GOTO_LINE="$(grep '^goto-line ' "$REPO_ROOT/scripts/copy-mode.sh")"

# 1. the list: [cancel] leads, then the built-in copy-mode commands
stub_fzf_pick "$SANDBOX/fzf-dump" 1
export STUB_FZF_PICK_GREP='^\[cancel\]$'
"$REPO_ROOT/scripts/copy-mode.sh" >/dev/null 2>&1
assert_eq "[cancel] leads the copy-mode list" "[cancel]" \
"$(stdin_of "$SANDBOX/fzf-dump" | sed -n 1p)"
assert_eq "the built-in list follows [cancel]" \
$'[cancel]\n'"$BUILTIN_LIST" "$(stdin_of "$SANDBOX/fzf-dump")"
assert_contains "built-in goto-line entry present" "goto-line <line>" \
"$(stdin_of "$SANDBOX/fzf-dump")"
# the BUILTIN_LIST above is read from the script itself, so a bug that drops
# or reorders entries would follow it; pin the size and both ends literally
assert_eq "built-in list has 44 entries" "44" \
"$(printf '%s\n' "$BUILTIN_LIST" | wc -l | tr -d ' ')"
assert_contains "first built-in entry is append-selection" \
"append-selection    Append the selected buffer to the clipboard" \
"$(stdin_of "$SANDBOX/fzf-dump")"
assert_contains "last built-in entry is top-line" \
"top-line    Move to the top line of the buffer" \
"$(stdin_of "$SANDBOX/fzf-dump")"
assert_contains "picker announces the copy-mode header" "Select a copy-mode command." \
"$(cat "$SANDBOX/fzf-dump")"

# 2. a pick records the FULL line under the copymode namespace and sends the
#    first blank-delimited word via send-keys -X
: > "$STUB_TMUX_LOG"
: > "$MRU_COPYMODE"
export STUB_FZF_PICK_GREP='^goto-line'
"$REPO_ROOT/scripts/copy-mode.sh" >/dev/null 2>&1
assert_eq "pick sends the first word via send-keys -X" \
"send-keys -X goto-line" "$(cat "$STUB_TMUX_LOG")"
assert_eq "pick is recorded under the copymode namespace" \
"$GOTO_LINE" "$("$REPO_ROOT/scripts/mru.sh" last copymode)"

# 3. [cancel] sends nothing and records nothing
: > "$STUB_TMUX_LOG"
: > "$MRU_COPYMODE"
export STUB_FZF_PICK_GREP='^\[cancel\]$'
"$REPO_ROOT/scripts/copy-mode.sh" >/dev/null 2>&1
assert_eq "cancel exits clean" "0" "$?"
assert_eq "cancel sends nothing" "" "$(cat "$STUB_TMUX_LOG")"
assert_eq "cancel records nothing" "" "$(cat "$MRU_COPYMODE")"

# 4. empty fzf output exits quietly: no send-keys, nothing recorded
: > "$STUB_TMUX_LOG"
: > "$MRU_COPYMODE"
export STUB_FZF_PICK_GREP='^__no-such-line__$'
"$REPO_ROOT/scripts/copy-mode.sh" >/dev/null 2>&1
assert_eq "empty fzf output exits clean" "0" "$?"
assert_eq "empty output sends nothing" "" "$(cat "$STUB_TMUX_LOG")"
assert_eq "empty output records nothing" "" "$(cat "$MRU_COPYMODE")"

# 5. MRU wiring: the last pick hoists to the top of the fzf list through
#    `mru.sh suggest` and the footer is labelled from `mru.sh footer copymode`
"$REPO_ROOT/scripts/mru.sh" record copymode "$GOTO_LINE"
: > "$STUB_TMUX_LOG"
unset STUB_FZF_PICK_GREP
stub_fzf_pick "$SANDBOX/fzf-dump-mru" 1
"$REPO_ROOT/scripts/copy-mode.sh" >/dev/null 2>&1
REST="$(printf '%s\n' "$BUILTIN_LIST" | grep -vxF -- "$GOTO_LINE")"
assert_eq "last pick hoists above [cancel]" \
"$GOTO_LINE"$'\n'"[cancel]"$'\n'"$REST" "$(stdin_of "$SANDBOX/fzf-dump-mru")"
assert_contains "footer labels the last copy-mode command" "★ last: goto-line" \
"$(cat "$SANDBOX/fzf-dump-mru")"
# and the hoisted top line is the default pick: it still sends its first word
assert_eq "hoisted pick sends its first word" \
"send-keys -X goto-line" "$(cat "$STUB_TMUX_LOG")"

finish "copy-mode.sh"