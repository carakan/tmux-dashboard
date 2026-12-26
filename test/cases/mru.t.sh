#!/usr/bin/env bash
# The MRU bookkeeping every picker is wired into: per-namespace append-only
# logs, recency suggestions, the prune walk, the legacy single-argument form
# the pane hook uses, and the rust/awk parity for the delegated subcommands.
REAL_HOME="$HOME"
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

mru="$REPO_ROOT/scripts/mru.sh"
bin="$REPO_ROOT/rust/tmfzf-board/target/release/tmfzf-board"

# 1. the legacy pane logs migrate on first use: old pane file and old menu
#    usage file both move under the new per-namespace directory
printf '%%9\n%%8\n%%9\n' > "${XDG_CACHE_HOME:-$HOME/.cache}/tmux-fzf-pane-mru"
printf 'session\nwindow\n' > "${XDG_CACHE_HOME:-$HOME/.cache}/tmux-fzf-menu-usage"
assert_eq "legacy pane log migrates" "%9" "$("$mru" last pane)"
assert_eq "legacy menu log migrates" "window" "$("$mru" last menu)"
assert_eq "the migrated pane log survives" "%9" "$(tail -1 "${XDG_CACHE_HOME:-$HOME/.cache}/tmux-fzf-mru/pane")"

# 2. record/last/list: append-only, newest last on disk, newest first on read
"$mru" record pane %5
"$mru" record pane %6
"$mru" record pane %5
assert_eq "last is the newest key" "%5" "$("$mru" last pane)"
assert_eq "list is newest first, deduplicated" $'%5\n%6\n%9\n%8' "$("$mru" list pane)"
"$mru" record %4
assert_eq "the single-argument hook form records" "%4" "$("$mru" last pane)"

# 3. top orders by use count, most recent first on ties
"$mru" record m1 alpha
"$mru" record m1 beta
"$mru" record m1 alpha
"$mru" record m1 gamma
"$mru" record m1 alpha
assert_eq "top orders by count then recency" \
    $'3|alpha\n1|gamma\n1|beta' "$("$mru" top m1 | tr $'\x1f' '|')"
assert_eq "the footer names the last key" "★ last: alpha" "$("$mru" footer m1)"

# 4. suggest puts the last-used key first and keeps everything else in order
"$mru" record m1 b
assert_eq "suggest hoists the last key" $'b\na\nc' \
    "$(printf 'a\nb\nc\n' | "$mru" suggest m1)"

# 5. prune drops dead panes and keeps file order for the readers
cat > "$STUB_BIN/tmux" <<'STUB'
#!/usr/bin/env bash
case "$1" in
    list-panes) printf '%s\n' '%5' '%7' ;;
esac
STUB
chmod +x "$STUB_BIN/tmux"
"$mru" record pane %5
"$mru" record pane %6
"$mru" record pane %7
"$mru" record pane %5
"$mru" prune pane
assert_eq "prune drops dead panes, newest first" $'%5\n%7' "$("$mru" list pane)"

# 6. TMUX_FZF_MRU=0 turns the whole feature off without unhooking it
: > "$("$mru" file off1)" 2>/dev/null
mkdir -p "${XDG_CACHE_HOME:-$HOME/.cache}/tmux-fzf-mru"
printf 'keepme\n' > "${XDG_CACHE_HOME:-$HOME/.cache}/tmux-fzf-mru/off1"
TMUX_FZF_MRU=0 "$mru" record off1 newkey
assert_eq "record is a no-op when off" "keepme" "$(cat "${XDG_CACHE_HOME:-$HOME/.cache}/tmux-fzf-mru/off1")"
assert_eq "suggest passes stdin through when off" $'a\nb' \
    "$(printf 'a\nb\n' | TMUX_FZF_MRU=0 "$mru" suggest off1)"

# 7. the delegated subcommands match the awk fallback byte for byte
if [ -x "$bin" ]; then
    printf 'x\ny\nx\nz\nx\n' > "$("$mru" file par)"
    assert_eq "top parity rust vs awk" \
        "$(TMUX_FZF_NO_RUST=1 "$mru" top par 99)" "$("$mru" top par 99)"
    assert_eq "last parity rust vs awk" \
        "$(TMUX_FZF_NO_RUST=1 "$mru" last par)" "$("$mru" last par)"
    assert_eq "footer parity rust vs awk" \
        "$(TMUX_FZF_NO_RUST=1 "$mru" footer par)" "$("$mru" footer par)"
    pfile="$("$mru" file par)"
    printf 'x\ny\nx\nz\nx\n' > "$pfile"
    "$bin" mru prune par
    awk_pruned="$(cat "$pfile")"
    printf 'x\ny\nx\nz\nx\n' > "$pfile"
    "$mru" prune par
    assert_eq "prune parity rust vs awk" "$awk_pruned" "$(cat "$pfile")"
else
    echo "  skip: rust parity (binary absent)"
fi

finish "mru bookkeeping"