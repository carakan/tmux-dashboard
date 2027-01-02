#!/usr/bin/env bash
# PERF-1 — the instant open. The picker paints from the persistent cache a
# previous open's background refresh left behind (a quick minimal list when
# none exists), the full board rides the start:reload bind, and a stale auto
# serves the cached rows while one detached refresh lands behind — no open
# and no keystroke ever waits for a snapshot.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

sep=$'\x1f'
stub_tmux
stub_fzf_pick "$SANDBOX/fzf-dump"
export STUB_TMUX_LOG="$SANDBOX/tmux.log"
# the snapshot's other halves, logged so "no snapshot work" is observable
export STUB_PS_LOG="$SANDBOX/ps.log" STUB_GIT_LOG="$SANDBOX/git.log"
mv "$STUB_BIN/ps" "$STUB_BIN/ps.real"
# Unquoted heredoc: $STUB_BIN expands at generation — STUB_BIN is not
# exported, so a runtime $STUB_BIN would leave the wrapper unable to find
# ps.real and the renderer would see no process table at all.
cat > "$STUB_BIN/ps" <<PS
#!/usr/bin/env bash
printf 'ps\n' >> "\${STUB_PS_LOG:-/dev/null}"
exec "$STUB_BIN/ps.real" "\$@"
PS
cat > "$STUB_BIN/git" <<'GIT'
#!/usr/bin/env bash
printf 'git\n' >> "${STUB_GIT_LOG:-/dev/null}"
GIT
chmod +x "$STUB_BIN/ps" "$STUB_BIN/git"
mkdir -p "$XDG_CACHE_HOME/tmux-fzf-mru"
printf '%%1\n%%0\n%%2\n' > "$XDG_CACHE_HOME/tmux-fzf-mru/pane"

# --- 1. the seeded open: fzf is fed the cached tree, nothing snapshots ----
seed_picker_cache
pc="$XDG_CACHE_HOME/tmux-fzf/pane-picker"
for f in tree picks legend stamp index server; do
    [ -f "$pc/$f" ] \
        && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the refresh persists $f"; } \
        || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the refresh did not persist $f"; }
done
assert_eq "the refresh records the server identity" \
    "$(tmux display-message -p '#{socket_path} #{pid}')" "$(<"$pc/server")"
: > "$STUB_TMUX_LOG"; : > "$STUB_PS_LOG"; : > "$STUB_GIT_LOG"
"$REPO_ROOT/scripts/pane.sh" switch >/dev/null 2>&1
STDIN=$(sed -n '/== STDIN/,$p' "$SANDBOX/fzf-dump" | sed 1d)
# everything but the cancel row is the cached tree, byte for byte
assert_eq "the seeded open feeds fzf the cached tree" \
    "$(printf '%s\n' "$STDIN" | sed '$d')" "$(cat "$pc/tree")"
ARGV=$(sed -n '/== ARGV/,/== ENV/p' "$SANDBOX/fzf-dump")
assert_contains "the full board rides the start reload" "start:reload(" "$ARGV"
assert_contains "the start reload runs the full refresh" \
    ".pane-render' refresh {q})" "$ARGV"
grep -q 'capture-pane' "$STUB_TMUX_LOG" \
    && { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the seeded open captured panes"; } \
    || { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the seeded open captures nothing"; }
[ -s "$STUB_PS_LOG" ] \
    && { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the seeded open ran ps"; } \
    || { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the seeded open runs no ps"; }
[ -s "$STUB_GIT_LOG" ] \
    && { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the seeded open ran git"; } \
    || { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the seeded open runs no git"; }

# --- 2. quick: pane rows from one list-panes call, no snapshot work -------
: > "$STUB_TMUX_LOG"; : > "$STUB_PS_LOG"; : > "$STUB_GIT_LOG"
qc="$SANDBOX/qc"; mkdir -p "$qc"
QOUT=$(TMUX_FZF_PANE_CACHE="$qc" "$REPO_ROOT/scripts/.pane-render" quick 2>/dev/null)
[ -n "$QOUT" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   quick prints a list"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL quick printed nothing"; }
printf '%s\n' "$QOUT" | awk -F"$sep" '
    $3 == "cancel" { next }
    $3 !~ /^%[0-9]+$/ { bad++ }
    END { exit bad ? 1 : 0 }' \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   quick rows carry pane ids in field 3"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL quick row field 3 is not a pane id"; }
[ "$(grep -c 'list-panes' "$STUB_TMUX_LOG")" = "1" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   quick asks for the pane list exactly once"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL quick did not ask for the pane list once"; }
grep -q 'capture-pane' "$STUB_TMUX_LOG" \
    && { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL quick captured panes"; } \
    || { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   quick captures nothing"; }
[ -s "$STUB_PS_LOG" ] \
    && { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL quick ran ps"; } \
    || { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   quick runs no ps"; }
[ -s "$STUB_GIT_LOG" ] \
    && { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL quick ran git"; } \
    || { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   quick runs no git"; }
for f in tree picks legend stamp index; do
    [ -f "$qc/$f" ] \
        && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   quick seeds its cache dir ($f)"; } \
        || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL quick did not seed $f"; }
done
# the quick list is minimal: targets and names, no states, no subprocesses
printf '%s\n' "$QOUT" | sed 's/\x1b\[[0-9;]*m//g' \
    | grep -q '⣽\|⣾\|⣻\|⣟\|⣏\|⣧\|⣦\|⣤\|✓\|⚠\|󰺃\|⏳\|󱠢' \
    && { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL quick leaked enrichment"; } \
    || { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   quick carries no glyphs or subprocess rows"; }
printf '%s\n' "$QOUT" | cut -d"$sep" -f1 | grep -q 'dev:2.3' \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   quick lists pane targets"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL quick is missing a pane target"; }

# --- 3. a stale auto serves the cache and refreshes behind it -------------
sc="$SANDBOX/sc"; mkdir -p "$sc"
TMUX_FZF_PANE_CACHE="$sc" "$REPO_ROOT/scripts/.pane-render" refresh >/dev/null 2>&1
echo 0 > "$sc/stamp"
printf '%s\n' "dev:9.9${sep}STALE-SERVED${sep}%9" >> "$sc/tree"
: > "$STUB_TMUX_LOG"
SOUT=$(TMUX_FZF_PANE_CACHE="$sc" "$REPO_ROOT/scripts/.pane-render" auto 2>/dev/null)
[[ "$SOUT" == *"STALE-SERVED"* ]] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   a stale auto serves the cached rows at once"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL a stale auto did not serve the cached rows"; }
# the refresh lands behind: the lock is held while it runs and released
# after, and the tmux log proves it ran
_wait=0
while [ -d "$sc/.refresh.lock" ] && [ $_wait -lt 100 ]; do
    sleep 0.1; _wait=$((_wait + 1))
done
[ -s "$STUB_TMUX_LOG" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the detached refresh ran behind the served list"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the detached refresh never ran"; }
[ ! -d "$sc/.refresh.lock" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the refresh lock is released"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the refresh lock outlived the refresh"; }
# a held lock stacks nothing: with the lock in hand a further stale auto
# serves the cache and spawns no second refresh
mkdir -p "$sc/.refresh.lock"
printf '%s\n' "$(date +%s)" > "$sc/.refresh.lock/at"
: > "$STUB_TMUX_LOG"
echo 0 > "$sc/stamp"
TMUX_FZF_PANE_CACHE="$sc" "$REPO_ROOT/scripts/.pane-render" auto >/dev/null 2>&1
[ ! -s "$STUB_TMUX_LOG" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   a held lock stacks no refresh"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL a held lock stacked a refresh"; }
# a stale lock is reclaimed: one backdated refresh claims it and runs again
printf '%s\n' "$(( $(date +%s) - 60 ))" > "$sc/.refresh.lock/at"
: > "$STUB_TMUX_LOG"
echo 0 > "$sc/stamp"
TMUX_FZF_PANE_CACHE="$sc" "$REPO_ROOT/scripts/.pane-render" auto >/dev/null 2>&1
_wait=0
while { [ ! -s "$STUB_TMUX_LOG" ] || [ -d "$sc/.refresh.lock" ]; } && [ $_wait -lt 100 ]; do
    sleep 0.1; _wait=$((_wait + 1))
done
[ -s "$STUB_TMUX_LOG" ] && [ ! -d "$sc/.refresh.lock" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   a stale lock is reclaimed and the refresh runs"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL a stale lock was not reclaimed"; }
rm -rf "$sc/.refresh.lock"

# --- 4. L3: the seed gate — a stale or foreign cache seeds the quick list --
# the sentinel row can only reach fzf from the persistent cache
seed_picker_cache
printf '%s\n' "dev:9.9${sep}SEED-SENTINEL${sep}%9" >> "$pc/tree"

# a stamp older than the bound rejects the cache (default bound: 120 s)
echo "$(( $(date +%s) - 300 ))" > "$pc/stamp"
stub_fzf_pick "$SANDBOX/fzf-dump-l3a"
"$REPO_ROOT/scripts/pane.sh" switch >/dev/null 2>&1
STDIN=$(sed -n '/== STDIN/,$p' "$SANDBOX/fzf-dump-l3a" | sed 1d)
printf '%s\n' "$STDIN" | grep -q 'SEED-SENTINEL' \
    && { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL an aged stamp seeded the cached tree"; } \
    || { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   a stamp past TMUX_FZF_PANE_SEED_MAX_AGE seeds the quick list"; }
[ -n "$STDIN" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the aged seed still hands fzf a list"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the aged seed handed fzf nothing"; }

# a wider bound accepts the same cache again
stub_fzf_pick "$SANDBOX/fzf-dump-l3b"
TMUX_FZF_PANE_SEED_MAX_AGE=600 "$REPO_ROOT/scripts/pane.sh" switch >/dev/null 2>&1
STDIN=$(sed -n '/== STDIN/,$p' "$SANDBOX/fzf-dump-l3b" | sed 1d)
printf '%s\n' "$STDIN" | grep -q 'SEED-SENTINEL' \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   a wider bound re-trusts an old cache"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL a wider bound did not re-trust the cache"; }

# a different server identity rejects it even with a fresh stamp
echo "$(date +%s)" > "$pc/stamp"
stub_fzf_pick "$SANDBOX/fzf-dump-l3c"
STUB_SERVER_IDENTITY='other-server 9999' "$REPO_ROOT/scripts/pane.sh" switch >/dev/null 2>&1
STDIN=$(sed -n '/== STDIN/,$p' "$SANDBOX/fzf-dump-l3c" | sed 1d)
printf '%s\n' "$STDIN" | grep -q 'SEED-SENTINEL' \
    && { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL another server's cache seeded the tree"; } \
    || { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   a cache from another server seeds the quick list"; }

# a cache written under another identity is foreign to this server, and
# native to that one
seed_picker_cache STUB_SERVER_IDENTITY='foreign-server 111'
printf '%s\n' "dev:9.9${sep}FOREIGN-SENTINEL${sep}%9" >> "$pc/tree"
stub_fzf_pick "$SANDBOX/fzf-dump-l3d"
"$REPO_ROOT/scripts/pane.sh" switch >/dev/null 2>&1
STDIN=$(sed -n '/== STDIN/,$p' "$SANDBOX/fzf-dump-l3d" | sed 1d)
printf '%s\n' "$STDIN" | grep -q 'FOREIGN-SENTINEL' \
    && { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL a foreign cache seeded the tree"; } \
    || { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   opening on another server seeds the foreign cache quick"; }
stub_fzf_pick "$SANDBOX/fzf-dump-l3e"
STUB_SERVER_IDENTITY='foreign-server 111' "$REPO_ROOT/scripts/pane.sh" switch >/dev/null 2>&1
STDIN=$(sed -n '/== STDIN/,$p' "$SANDBOX/fzf-dump-l3e" | sed 1d)
printf '%s\n' "$STDIN" | grep -q 'FOREIGN-SENTINEL' \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   opening on that server seeds its cache"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL that server's own cache did not seed"; }

# a cache without the server file — an older install's — degrades to quick
seed_picker_cache
rm "$pc/server"
printf '%s\n' "dev:9.9${sep}NOID-SENTINEL${sep}%9" >> "$pc/tree"
stub_fzf_pick "$SANDBOX/fzf-dump-l3f"
"$REPO_ROOT/scripts/pane.sh" switch >/dev/null 2>&1
STDIN=$(sed -n '/== STDIN/,$p' "$SANDBOX/fzf-dump-l3f" | sed 1d)
printf '%s\n' "$STDIN" | grep -q 'NOID-SENTINEL' \
    && { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL a server-less cache seeded the tree"; } \
    || { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   a cache without the server file seeds the quick list"; }
[ -n "$STDIN" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the server-less seed still hands fzf a list"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the server-less seed handed fzf nothing"; }

# --- 5. L4: the filter travels with the tree it filtered ------------------
# end a session filtered, as ctrl-x would: each cycle re-renders and
# persists; three stops down the filter is "running" (%3 dev, %5 ops, %4
# judged done on its trusted sample, so ops has no running pane)
cap_seed %4 '⣾' 5 "⣾ thinking"$'\n'"esc to interrupt"
unset TMUX_FZF_PANE_STATE
pcy="$SANDBOX/pc-l4"; rm -rf "$pcy"; mkdir -p "$pcy"
for _ in 1 2 3; do
    TMUX_FZF_PANE_CACHE="$pcy" TMUX_FZF_MRU=0 \
        "$REPO_ROOT/scripts/.pane-render" cycle >/dev/null 2>&1
done
assert_eq "the cycled filter is what the cache persisted" \
    "running" "$(<"$XDG_CACHE_HOME/tmux-fzf/pane-picker/state_filter")"
printf '%s\n' "$(<"$XDG_CACHE_HOME/tmux-fzf/pane-picker/tree")" \
    | cut -d"$sep" -f1 | grep -q '^ops' \
    && { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the persisted tree kept a filtered-out session"; } \
    || { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the persisted tree is the filtered one"; }

# the next open, with no filter of its own, must seed tree and filter
# together: the list is the filtered tree and the header names the filter
stub_fzf_pick "$SANDBOX/fzf-dump-l4"
"$REPO_ROOT/scripts/pane.sh" switch >/dev/null 2>&1
STDIN=$(sed -n '/== STDIN/,$p' "$SANDBOX/fzf-dump-l4" | sed 1d)
ARGV=$(sed -n '/== ARGV/,/== ENV/p' "$SANDBOX/fzf-dump-l4")
assert_contains "the seeded list keeps the filtered pane" "dev:2.3" "$STDIN"
printf '%s\n' "$STDIN" | cut -d"$sep" -f1 | grep -q '^ops' \
    && { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the seeded list kept a filtered-out session"; } \
    || { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the seeded list is the filtered tree"; }
assert_contains "the seeded header names the persisted filter" \
    "ctrl-x: filter by agent state (running)" "$ARGV"

# the start:reload path re-applies the filter: a refresh over the cache dir
# a seed produces keeps filtering
rl="$SANDBOX/pc-reload"; rm -rf "$rl"; mkdir -p "$rl"
for f in tree picks legend stamp index state_filter; do
    printf '%s\n' "$(<"$XDG_CACHE_HOME/tmux-fzf/pane-picker/$f")" > "$rl/$f"
done
RLOUT=$(TMUX_FZF_PANE_CACHE="$rl" TMUX_FZF_MRU=0 \
    "$REPO_ROOT/scripts/.pane-render" refresh 2>/dev/null)
assert_contains "the reload keeps the filtered pane" "dev:2.3" "$RLOUT"
printf '%s\n' "$RLOUT" | cut -d"$sep" -f1 | grep -q '^ops' \
    && { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the reload dropped the filter"; } \
    || { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the reload re-applies the persisted filter"; }

# an unfiltered render clears a filter the next open would otherwise inherit
rl="$SANDBOX/pc-clear"; rm -rf "$rl"; mkdir -p "$rl"
TMUX_FZF_PANE_CACHE="$rl" TMUX_FZF_MRU=0 \
    "$REPO_ROOT/scripts/.pane-render" refresh >/dev/null 2>&1
[ ! -f "$XDG_CACHE_HOME/tmux-fzf/pane-picker/state_filter" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   an unfiltered render clears the stale filter"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL an unfiltered render kept the stale filter"; }

finish "pane-open.t.sh"