#!/usr/bin/env bash
# Renderer caches that keep a refresh cheap: the persistent git badge cache
# (shared across picker opens, stale queries run concurrently) and the
# spinner-token capture sample that lets a pane already proven to rotate skip
# the 0.35s re-sample sleep. Both halves (awk/bash and rust) read and write
# the same cache files and the same token format.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

sep=$'\x1f'
stub_tmux
export HOME="$SANDBOX"
R="$REPO_ROOT/scripts/.pane-render"
RUST_BIN="$REPO_ROOT/rust/tmfzf-board/target/release/tmfzf-board"

make_repo() { # make_repo <dir> <branch>
    mkdir -p "$1"
    git -C "$1" init -q
    git -C "$1" config user.email t@example.com
    git -C "$1" config user.name tester
    echo one > "$1/f.txt"
    git -C "$1" add f.txt
    git -C "$1" commit -qm one
    git -C "$1" checkout -q -B "$2"
}

# --- 1. the persistent git badge cache -------------------------------------
# the htop pane (%2) works in $HOME/dev/authservice: a real repo with a dirty
# file, so the cold refresh has to query git for it
repo1="$HOME/dev/authservice"
make_repo "$repo1" feat
echo two >> "$repo1/f.txt"
REAL_GIT="$(command -v git)"
GITLOG="$SANDBOX/git.log"
cat > "$STUB_BIN/git" <<EOF
#!/usr/bin/env bash
case " \$* " in
  *" status "*)
    printf 'start\n' >> "$GITLOG"
    sleep "\${STUB_GIT_DELAY:-0}"
    "$REAL_GIT" "\$@"
    rc=\$?
    printf 'end\n' >> "$GITLOG"
    exit \$rc ;;
esac
exec "$REAL_GIT" "\$@"
EOF
chmod +x "$STUB_BIN/git"

rm -rf "$XDG_CACHE_HOME/tmux-fzf/git"
: > "$GITLOG"
out=$(TMUX_FZF_NO_RUST=1 "$R" refresh 2>/dev/null)
assert_contains "a cold refresh pays a git status call" "start" "$(cat "$GITLOG")"
assert_contains "the branch badge reaches the tree" "$(printf '\033[2m')⎇feat" "$out"
assert_contains "the dirty marker reaches the tree" "$(printf '\033[33m')±" "$out"
cachef="$XDG_CACHE_HOME/tmux-fzf/git/$(printf '%s' "$repo1" | tr -c 'A-Za-z0-9_.-' '_')"
if [ -f "$cachef" ] && [ "$(wc -l < "$cachef" | tr -d ' ')" = "3" ]; then
    TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the badge cache lives in the persistent cache dir"
else
    TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the badge cache is missing or malformed: $cachef"
fi

# a second refresh inside the 30s window pays no git call and still badges
: > "$GITLOG"
out=$(TMUX_FZF_NO_RUST=1 "$R" refresh 2>/dev/null)
assert_eq "a second refresh within the TTL pays no git call" "" "$(cat "$GITLOG")"
assert_contains "the cached badge survives without a git call" "⎇feat" "$out"

# an entry past the TTL is queried again, and the new answer replaces the old
git -C "$repo1" commit -qam two
now=$(date +%s)
while IFS= read -r cf; do
    { echo $((now - 120)); sed -n '2,3p' "$cf"; } > "$cf.tmp" && mv "$cf.tmp" "$cf"
done < <(find "$XDG_CACHE_HOME/tmux-fzf/git" -type f)
: > "$GITLOG"
out=$(TMUX_FZF_NO_RUST=1 "$R" refresh 2>/dev/null)
assert_contains "a stale entry pays a fresh git call" "start" "$(cat "$GITLOG")"
case "$out" in
    *"±"*)
        TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL a stale dirty marker outlived the commit" ;;
    *)
        TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   a stale entry drops the old dirty marker" ;;
esac

# both halves share the cache: whichever one filled it, the other reads it
# without a git call, and both halves write the same three-line row
if [ -x "$RUST_BIN" ]; then
    : > "$GITLOG"
    out=$(TMUX_FZF_NO_RUST=1 "$R" refresh 2>/dev/null)   # bash fills warm
    : > "$GITLOG"
    "$R" refresh >/dev/null 2>&1                          # rust reads bash's row
    assert_eq "rust reads the bash git cache without a git call" "" "$(cat "$GITLOG")"
    rm -rf "$XDG_CACHE_HOME/tmux-fzf/git"
    : > "$GITLOG"
    "$R" refresh >/dev/null 2>&1                          # rust fills cold
    assert_contains "rust pays the cold git call" "start" "$(cat "$GITLOG")"
    : > "$GITLOG"
    out=$(TMUX_FZF_NO_RUST=1 "$R" refresh 2>/dev/null)   # bash reads rust's
    assert_eq "bash reads the rust git cache without a git call" "" "$(cat "$GITLOG")"
    assert_contains "the rust-written cache still badges" "⎇feat" "$out"
fi

# stale queries run concurrently: with three repo directories and a slow git,
# every query starts before any of them ends (serial would interleave
# start/end pairs)
repo2="$SANDBOX/repo2"
repo3="$SANDBOX/repo3"
make_repo "$repo2" main
make_repo "$repo3" main
export STUB_GIT_PATH="$repo2"
export STUB_PANE_PATH_4="$repo3"   # %4's path — is an agent pane, still a dir
rm -rf "$XDG_CACHE_HOME/tmux-fzf/git"
: > "$GITLOG"
STUB_GIT_DELAY=0.4 TMUX_FZF_NO_RUST=1 "$R" refresh >/dev/null 2>&1
nstart=$(grep -c '^start$' "$GITLOG")
nend=$(grep -c '^end$' "$GITLOG")
last_start=$(grep -n '^start$' "$GITLOG" | tail -1 | cut -d: -f1)
first_end=$(grep -n '^end$' "$GITLOG" | head -1 | cut -d: -f1)
if [ "$nstart" -ge 3 ] && [ "$nstart" -eq "$nend" ] && [ -n "$last_start" ] && [ -n "$first_end" ] && [ "$last_start" -lt "$first_end" ]; then
    TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   stale git queries run concurrently ($nstart started before the first ended)"
else
    TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL stale git queries ran one by one ($nstart starts, $nend ends)"
fi
unset STUB_GIT_PATH STUB_PANE_PATH_4

# --- 2. the spinner-token capture sample ------------------------------------
# %5 is the agent whose capture the wrapper makes controllable; the sleep
# stub logs the re-sample instead of blocking the test, so both the state and
# whether the 0.35s sleep was paid are observable
mv "$STUB_BIN/tmux" "$STUB_BIN/tmux.real"
cat > "$STUB_BIN/tmux" <<EOF
#!/usr/bin/env bash
if [ "\$1" = capture-pane ]; then
    # %5 answers with the controllable frame; every other pane captures
    # empty, so no other agent pane pays a re-sample during the check
    case "\$*" in
        *"-t %5"*)
            printf '%s\n' "\${STUB_CAP_LINE:-⠙}"
            [ -n "\${STUB_CAP_EXTRA:-}" ] && printf '%s\n' "\$STUB_CAP_EXTRA" ;;
    esac
    exit 0
fi
exec "$STUB_BIN/tmux.real" "\$@"
EOF
chmod +x "$STUB_BIN/tmux"
cat > "$STUB_BIN/sleep" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$SANDBOX/sleep.log"
exit 0
EOF
chmod +x "$STUB_BIN/sleep"

state_of() { # state_of <pane-id> [env...] — the pane state from the agents contract
    local p="$1"; shift
    env "$@" "$R" agents 2>/dev/null | awk -F"$sep" -v p="$p" '$1 == p { print $5 }'
}
capdir="$XDG_CACHE_HOME/tmux-fzf/cap"
mkdir -p "$capdir"
now=$(date +%s)

# a recent sample carrying a different spinner token proves rotation: running
# without paying the sleep
printf '%s\n⠋\n' "$((now - 5))" > "$capdir/%5"
: > "$SANDBOX/sleep.log"
st=$(state_of %5 TMUX_FZF_NO_RUST=1 STUB_CAP_LINE='⠙')
assert_eq "a differing recent spinner token reads running" "running" "$st"
if grep -q '0\.35' "$SANDBOX/sleep.log"; then
    TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the rotating pane still paid the re-sample sleep"
else
    TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   a proven rotating pane skips the re-sample sleep"
fi
assert_eq "the sample stores the spinner token, not the capture" "⠙" "$(sed -n 2p "$capdir/%5")"
[[ "$(sed -n 1p "$capdir/%5")" =~ ^[0-9]+$ ]] && [ "$(sed -n 1p "$capdir/%5")" -ge "$now" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the sample carries its timestamp"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the sample timestamp is missing"; }

# an identical token proves nothing: sleep once and see the frozen frame
printf '%s\n⠙\n' "$((now - 5))" > "$capdir/%5"
: > "$SANDBOX/sleep.log"
st=$(state_of %5 TMUX_FZF_NO_RUST=1 STUB_CAP_LINE='⠙')
grep -q '0\.35' "$SANDBOX/sleep.log" \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   an identical token falls back to the re-sample sleep"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL an identical token skipped the sleep"; }
[ "$st" != "running" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   a frozen spinner is not running"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL a frozen spinner read running"; }

# unrelated output changing does not read as rotation: the token is equal,
# only the rest of the screen moved
printf '%s\n⠙\n' "$((now - 5))" > "$capdir/%5"
: > "$SANDBOX/sleep.log"
st=$(state_of %5 TMUX_FZF_NO_RUST=1 STUB_CAP_LINE='⠙' STUB_CAP_EXTRA='elapsed 42s')
grep -q '0\.35' "$SANDBOX/sleep.log" \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   a changed screen with the same token is not rotation"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL a changed screen with the same token skipped the sleep"; }
[ "$st" != "running" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   same token plus screen change stays not running"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL same token plus screen change read running"; }

# a stale sample (older than the 30s window) is not trusted: sleep
printf '%s\n⠋\n' "$((now - 120))" > "$capdir/%5"
: > "$SANDBOX/sleep.log"
st=$(state_of %5 TMUX_FZF_NO_RUST=1 STUB_CAP_LINE='⠙')
grep -q '0\.35' "$SANDBOX/sleep.log" \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   a stale sample falls back to the sleep"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL a stale sample skipped the sleep"; }
[ "$st" != "running" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   a stale sample does not read running" ; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL a stale sample read running"; }

# the rust half reads the same token sample the bash half writes, and writes
# the same two-line format for the bash half
if [ -x "$RUST_BIN" ]; then
    printf '%s\n⠋\n' "$((now - 5))" > "$capdir/%5"
    st=$(state_of %5 STUB_CAP_LINE='⠙')
    assert_eq "rust honours the shared spinner-token sample" "running" "$st"
    printf '%s\n⠙\n' "$((now - 5))" > "$capdir/%5"
    st=$(state_of %5 STUB_CAP_LINE='⠙')
    [ "$st" != "running" ] \
        && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   rust's identical token falls back to the sleep"; } \
        || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL rust's identical token read running"; }
    assert_eq "rust writes the same timestamp+token sample" "⠙" "$(sed -n 2p "$capdir/%5")"
fi

finish "perf.t.sh"
