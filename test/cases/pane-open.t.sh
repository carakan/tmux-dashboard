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
cat > "$STUB_BIN/ps" <<'PS'
#!/usr/bin/env bash
printf 'ps\n' >> "${STUB_PS_LOG:-/dev/null}"
exec "$STUB_BIN/ps.real" "$@"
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
for f in tree picks legend stamp index; do
    [ -f "$pc/$f" ] \
        && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the refresh persists $f"; } \
        || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the refresh did not persist $f"; }
done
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

finish "pane-open.t.sh"