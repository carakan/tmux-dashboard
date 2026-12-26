#!/usr/bin/env bash
# main.sh — the launcher menu: the most-used footer at the bottom, the
# cancellation feedback, and the usage log behind them. The tmux stub logs
# every call; the fzf stub dumps argv and stdin.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

cat > "$STUB_BIN/tmux" <<'STUB'
#!/usr/bin/env bash
case "$*" in
    *pane_in_mode*) echo 0 ;;
    *) printf '%s\n' "$*" >> "${STUB_TMUX_LOG:-/dev/null}" ;;
esac
exit 0
STUB
chmod +x "$STUB_BIN/tmux"
export STUB_TMUX_LOG="$SANDBOX/tmux.log"
usage="${XDG_CACHE_HOME:-$HOME/.cache}/tmux-fzf-menu-usage"

# 1. the footer names the three most-used entries, most recent first on ties,
#    plus the cancelled counter — in fzf's footer strip, not in the list
printf 'session\nwindow\nsession\nquota\nwindow\ncancel\n' >"$usage"
stub_fzf_pick "$SANDBOX/fzf-dump" 1
"$REPO_ROOT/main.sh" >/dev/null 2>&1
# the seeded usage file migrates into the shared MRU store on first use
usage="$("$REPO_ROOT/scripts/mru.sh" file menu)"
dump="$(cat "$SANDBOX/fzf-dump")"
assert_contains "footer names the top three by use" \
    "★ window ×2  ·  session ×2  ·  quota ×1  ·  cancelled ×1" "$dump"
STDIN=$(sed -n '/== STDIN/,$p' "$SANDBOX/fzf-dump" | sed 1d)
case "$STDIN" in
    *session*window*quota*) ok=1 ;;
    *) ok= ;;
esac
assert_eq "the list itself is untouched" "1" "$ok"
assert_contains "entries carry dim descriptions" "switch, new, rename, detach, kill" "$STDIN"
# the cancel row appears once, and the invisible unit separator is padded so
# the description never sits glued to the title
gen_sep=$'\x1f'
gen_esc=$(printf '\033')
case "$(printf '%s\n' "$STDIN" | grep -c '^\[cancel\]')" in
    1) ok=1 ;;
    *) ok= ;;
esac
assert_eq "the menu offers cancel once" "1" "$ok"
case "$STDIN" in
    *"session$gen_sep"*" ${gen_esc}[2m"switch,*) ok=1 ;;
    *) ok= ;;
esac
assert_eq "titles and descriptions are separated" "1" "$ok"
case "$(cat "$SANDBOX/fzf-dump")" in
    *--preview=*) bad=1 ;;
    *) bad= ;;
esac
assert_eq "menu carries no preview panel" "" "$bad"
case "$STDIN" in
    *"session › "*) bad=1 ;;
    *) bad= ;;
esac
assert_eq "sub-items stay folded until typing" "" "$bad"
case "$(cat "$SANDBOX/fzf-dump")" in
    *change:reload*) ok=1 ;;
    *) ok= ;;
esac
assert_eq "the menu reloads on every keystroke" "1" "$ok"

# 1a. the generator folds while the query is empty and expands the child
# lines the moment one exists
sep=$'\x1f'
gen_catalog=$"session${sep}switch, new, rename, detach, kill${sep}switch new rename detach kill"$'\n'"quota${sep}claude and codex usage limits"$'\n'
out=$(TMUX_FZF_MENU_CATALOG="$gen_catalog" "$REPO_ROOT/scripts/.menu-gen")
case "$out" in
    *"›"*) bad=1 ;;
    *) bad= ;;
esac
assert_eq "an empty query folds the sub-items" "" "$bad"
out=$(TMUX_FZF_MENU_CATALOG="$gen_catalog" FZF_QUERY=detach "$REPO_ROOT/scripts/.menu-gen")
assert_contains "a query expands the matching sub-items" "session › detach" "$out"
case "$out" in
    *"[cancel]"*) ok=1 ;;
    *) ok= ;;
esac
assert_eq "the expanded list still offers cancel" "1" "$ok"

# 1b. the description is part of the line, so a query matching it expands
# the entry — "detach" is only a sub-option, never a feature name
: > "$STUB_TMUX_LOG"
export STUB_FZF_PICK_GREP='detach'
"$REPO_ROOT/main.sh" >/dev/null 2>&1
unset STUB_FZF_PICK_GREP
assert_contains "a description match dispatches its feature" \
    "scripts/session.sh" "$(cat "$STUB_TMUX_LOG")"

# 1c. an expanded child line runs its action directly: one pick, no hop
# through the sub-picker. The child lines arrive on reload, so the fzf stub
# answers with one of them instead of a line from the folded first frame.
: > "$STUB_TMUX_LOG"
cat > "$STUB_BIN/fzf" <<'STUB'
#!/usr/bin/env bash
cat >/dev/null
printf '\033[2msession › detach\033[0m\n'
STUB
chmod +x "$STUB_BIN/fzf"
"$REPO_ROOT/main.sh" >/dev/null 2>&1
assert_contains "expanded sub-item dispatches its action" \
    "scripts/session.sh detach" "$(cat "$STUB_TMUX_LOG")"
# the answer stub goes back so the grep-based picker serves the next checks
stub_fzf_pick "$SANDBOX/fzf-dump" 1

# 2. picking an entry records it and dispatches its picker
: > "$STUB_TMUX_LOG"
"$REPO_ROOT/main.sh" >/dev/null 2>&1
assert_eq "pick is logged" "session" "$(tail -1 "$usage")"
assert_contains "pick dispatches session.sh" "scripts/session.sh" "$(cat "$STUB_TMUX_LOG")"

# 3. a cancellation is logged and announced, not silent
: > "$STUB_TMUX_LOG"
export STUB_FZF_PICK_GREP='^\[cancel\]$'
"$REPO_ROOT/main.sh" >/dev/null 2>&1
assert_contains "cancellation announced" "tmux-fzf: menu cancelled" "$(cat "$STUB_TMUX_LOG")"
assert_eq "cancellation logged" "cancel" "$(tail -1 "$usage")"

# 4. with an empty log the footer stays silent — no noise on a fresh install
rm -f "$usage"
: > "$SANDBOX/fzf-dump"
unset STUB_FZF_PICK_GREP
stub_fzf_pick "$SANDBOX/fzf-dump" 1
"$REPO_ROOT/main.sh" >/dev/null 2>&1
case "$(cat "$SANDBOX/fzf-dump")" in
    *--footer*) bad=1 ;;
    *) bad= ;;
esac
assert_eq "fresh install gets no footer" "" "$bad"

finish "main.sh menu"