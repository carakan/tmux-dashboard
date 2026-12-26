#!/usr/bin/env bash
# Tests for scripts/menu.sh — TMUX_FZF_MENU pair parsing (choices only reach
# fzf), regex-safe command lookup, direct tmux execution, and the popup
# branch. The tmux stub logs every call and never executes anything.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

cat > "$STUB_BIN/tmux" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${STUB_TMUX_LOG:-/dev/null}"
exit 0
STUB
chmod +x "$STUB_BIN/tmux"
export STUB_TMUX_LOG="$SANDBOX/tmux.log"

# The "axb / echo decoy" pair is the regex trap: an item "a.b" must resolve
# by exact match, not by the old sed "/a.b/" which would hit "axb" first.
export TMUX_FZF_MENU=$'list files\nls -la\nopen readme\nnano notes.md\naxb\necho decoy\na.b\ncat x.y'

# 1. fzf sees one quicksilver line per pair — the choice, a unit separator,
# the command in dim ANSI — so the query can match the command too, plus
# [cancel]; the dim code hides the command behind the bright choice
esc=$(printf '\033')
sep=$'\x1f'
exp="list files${sep}${esc}[2mls -la${esc}[0m"$'\n'
exp+="open readme${sep}${esc}[2mnano notes.md${esc}[0m"$'\n'
exp+="axb${sep}${esc}[2mecho decoy${esc}[0m"$'\n'
exp+="a.b${sep}${esc}[2mcat x.y${esc}[0m"$'\n[cancel]'
stub_fzf_pick "$SANDBOX/fzf-dump" 1
"$REPO_ROOT/scripts/menu.sh" >/dev/null 2>&1
STDIN=$(sed -n '/== STDIN/,$p' "$SANDBOX/fzf-dump" | sed 1d)
assert_eq "fzf sees choices with dim commands" "$exp" "$STDIN"
case "$(cat "$SANDBOX/fzf-dump")" in
    *--preview*--ansi* | *--ansi*--preview*) ok=1 ;;
    *) ok= ;;
esac
assert_eq "menu peeks before the jump" "1" "$ok"

# 2. the pick runs exactly the paired command, through tmux -c
assert_eq "pick runs its paired command" "-c ls -la" "$(head -1 "$STUB_TMUX_LOG")"

# 3. dotted item: exact match, not regex (must not run "echo decoy")
: > "$STUB_TMUX_LOG"
export STUB_FZF_PICK_GREP='^a\.b'
"$REPO_ROOT/scripts/menu.sh" >/dev/null 2>&1
assert_eq "dotted item resolves by exact match" "-c cat x.y" "$(head -1 "$STUB_TMUX_LOG")"

# 4. [cancel] runs nothing
: > "$STUB_TMUX_LOG"
export STUB_FZF_PICK_GREP='^\[cancel\]$'
"$REPO_ROOT/scripts/menu.sh" >/dev/null 2>&1
assert_eq "cancel runs nothing" "" "$(cat "$STUB_TMUX_LOG")"

# 5. popup branch: geometry flags, command as a single argument
: > "$STUB_TMUX_LOG"
export STUB_FZF_PICK_GREP='^list files'
TMUX_FZF_MENU_POPUP=1 TMUX_FZF_MENU_POPUP_WIDTH=70% TMUX_FZF_MENU_POPUP_HEIGHT=40% \
    "$REPO_ROOT/scripts/menu.sh" >/dev/null 2>&1
assert_eq "popup branch runs with geometry" "popup -xC -yC -w70% -h40% ls -la" \
"$(head -1 "$STUB_TMUX_LOG")"

# 6. the query can match the command text: "notes.md" expands the open readme
# entry and runs nano notes.md
: > "$STUB_TMUX_LOG"
export STUB_FZF_PICK_GREP='notes\.md'
"$REPO_ROOT/scripts/menu.sh" >/dev/null 2>&1
assert_eq "command text is searchable" "-c nano notes.md" "$(head -1 "$STUB_TMUX_LOG")"

# 7. a trailing odd choice is offered; picking it runs nothing (no command
# line exists for it — the guard, not an empty tmux call)
export TMUX_FZF_MENU=$'alpha\ncmd-a\nbeta\ncmd-b\ngamma'
stub_fzf_pick "$SANDBOX/fzf-dump" 1
"$REPO_ROOT/scripts/menu.sh" >/dev/null 2>&1
STDIN=$(sed -n '/== STDIN/,$p' "$SANDBOX/fzf-dump" | sed 1d)
exp2="alpha${sep}${esc}[2mcmd-a${esc}[0m"$'\n'
exp2+="beta${sep}${esc}[2mcmd-b${esc}[0m"$'\n'
exp2+="gamma"$'\n[cancel]'
assert_eq "trailing odd choice is offered" "$exp2" "$STDIN"
: > "$STUB_TMUX_LOG"
export STUB_FZF_PICK_GREP='^gamma$'
"$REPO_ROOT/scripts/menu.sh" >/dev/null 2>&1
assert_eq "choice without a command runs nothing" "" "$(cat "$STUB_TMUX_LOG")"

finish "menu.sh"