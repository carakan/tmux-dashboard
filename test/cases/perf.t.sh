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
# stub logs every sleep a snapshot pays (the snapshot must never sleep — the
# git stub's zero-delay sleep is a fixture artifact), and the tmux stub logs
# every capture so "one capture, no re-sample" is observable. The sample is
# the three-line form: timestamp, busy token, screen fingerprint.
mv "$STUB_BIN/tmux" "$STUB_BIN/tmux.real"
cat > "$STUB_BIN/tmux" <<EOF
#!/usr/bin/env bash
if [ "\$1" = capture-pane ]; then
    printf '%s\n' "\$*" >> "$SANDBOX/cap.log"
    # %5 answers with the controllable frame; every other pane captures
    # empty, so no other agent pane enters the sample check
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

no_sleep() { # no_sleep — the snapshot paid no sleep at all
    if grep -v '^0$' "$SANDBOX/sleep.log" 2>/dev/null | grep -q .; then
        TESTS_FAIL=$((TESTS_FAIL+1))
        echo "  FAIL $1: $(grep -v '^0$' "$SANDBOX/sleep.log" | tr '\n' ' ')"
    else
        TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   $1"
    fi
}
one_capture() { # one_capture — %5 was captured exactly once: no re-sample
    local n; n=$(grep -c -- '-t %5' "$SANDBOX/cap.log" 2>/dev/null)
    [ "$n" = "1" ] \
        && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   $1"; } \
        || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL $1 ($n captures of %5)"; }
}

# a cold sample: running provisionally, the snapshot never sleeps, and the
# refresh stores the three-line sample (timestamp, token, screen fingerprint)
# for the next refresh to judge
rm -f "$capdir/%5"
: > "$SANDBOX/sleep.log"; : > "$SANDBOX/cap.log"
st=$(state_of %5 TMUX_FZF_NO_RUST=1 STUB_CAP_LINE='⠙')
assert_eq "a cold sample reads running provisionally" "running" "$st"
no_sleep "the cold snapshot never sleeps"
one_capture "the cold pane is captured once: no re-sample"
assert_eq "the sample stores the spinner token, not the capture" "⠙" "$(sed -n 2p "$capdir/%5")"
[[ "$(sed -n 1p "$capdir/%5")" =~ ^[0-9]+$ ]] && [ "$(sed -n 1p "$capdir/%5")" -ge "$now" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the sample carries its timestamp"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the sample timestamp is missing"; }
[[ "$(sed -n 3p "$capdir/%5")" =~ ^[0-9]+$ ]] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the sample carries the screen fingerprint"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the sample fingerprint is missing"; }
[ "$(wc -l < "$capdir/%5" | tr -d ' ')" = "3" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the sample is the three-line form"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the sample is not three lines"; }

# an identical token AND fingerprint in a trusted sample: the frozen remnant
# is not running, and the snapshot still never sleeps
age_cap_sample "$capdir/%5" 5
: > "$SANDBOX/sleep.log"; : > "$SANDBOX/cap.log"
st=$(state_of %5 TMUX_FZF_NO_RUST=1 STUB_CAP_LINE='⠙')
[ "$st" != "running" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   a frozen spinner is not running"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL a frozen spinner read running"; }
no_sleep "the frozen snapshot never sleeps"
one_capture "the frozen pane is captured once: no re-sample"

# the same token with a changed screen: the screen is still changing, so the
# pane reads running — the old sleep re-sample could not tell this apart from
# rotation, and the fingerprint does
age_cap_sample "$capdir/%5" 5
: > "$SANDBOX/sleep.log"
st=$(state_of %5 TMUX_FZF_NO_RUST=1 STUB_CAP_LINE='⠙' STUB_CAP_EXTRA='elapsed 42s')
assert_eq "a changed screen with the same token reads running" "running" "$st"
no_sleep "the screen-change check never sleeps"

# a differing token in a trusted sample proves rotation: running
printf '%s\n⠋\n0\n' "$(( $(date +%s) - 5 ))" > "$capdir/%5"
: > "$SANDBOX/sleep.log"
st=$(state_of %5 TMUX_FZF_NO_RUST=1 STUB_CAP_LINE='⠙')
assert_eq "a differing recent spinner token reads running" "running" "$st"
no_sleep "the rotating snapshot never sleeps"
assert_eq "the sample stores the fresh token" "⠙" "$(sed -n 2p "$capdir/%5")"

# a stale sample (older than the 30s window) is not trusted: running
# provisionally, and the refresh replaces it with a fresh one. The clock is
# read before the snapshot: a sample stamped at or after it is the fresh one —
# reading it afterwards would race a second boundary.
now2=$(date +%s)
printf '%s\n⠙\n0\n' "$(( now2 - 120 ))" > "$capdir/%5"
: > "$SANDBOX/sleep.log"
st=$(state_of %5 TMUX_FZF_NO_RUST=1 STUB_CAP_LINE='⠙')
assert_eq "a stale sample reads running provisionally" "running" "$st"
no_sleep "the stale snapshot never sleeps"
[[ "$(sed -n 1p "$capdir/%5")" -ge "$now2" ]] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the stale sample is refreshed"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the stale sample was not refreshed"; }

# the legacy two-line form carries no fingerprint: the same token reads
# running provisionally and is replaced by the three-line form; a differing
# token reads running
printf '%s\n⠙\n' "$(( $(date +%s) - 5 ))" > "$capdir/%5"
: > "$SANDBOX/sleep.log"
st=$(state_of %5 TMUX_FZF_NO_RUST=1 STUB_CAP_LINE='⠙')
assert_eq "a legacy two-line sample reads running provisionally" "running" "$st"
no_sleep "the legacy snapshot never sleeps"
[[ "$(sed -n 3p "$capdir/%5")" =~ ^[0-9]+$ ]] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the legacy sample is replaced by the three-line form"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the legacy sample survived"; }

printf '%s\n⠋\n' "$(( $(date +%s) - 5 ))" > "$capdir/%5"
: > "$SANDBOX/sleep.log"
st=$(state_of %5 TMUX_FZF_NO_RUST=1 STUB_CAP_LINE='⠙')
assert_eq "a legacy sample with a differing token reads running" "running" "$st"

# the rust half reads and writes the same sample format: a cold sample reads
# running, an identical sample is frozen, and its fingerprint is the one the
# bash half computes for the same screen (cross-half parity)
if [ -x "$RUST_BIN" ]; then
    rm -f "$capdir/%5"
    : > "$SANDBOX/sleep.log"; : > "$SANDBOX/cap.log"
    st=$(state_of %5 STUB_CAP_LINE='⠙')
    assert_eq "rust reads a cold sample provisionally running" "running" "$st"
    [[ "$(sed -n 3p "$capdir/%5")" =~ ^[0-9]+$ ]] \
        && [ "$(wc -l < "$capdir/%5" | tr -d ' ')" = "3" ] \
        && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   rust writes the three-line sample"; } \
        || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL rust did not write the three-line sample"; }
    age_cap_sample "$capdir/%5" 5
    : > "$SANDBOX/cap.log"
    st=$(state_of %5 STUB_CAP_LINE='⠙')
    [ "$st" != "running" ] \
        && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   rust's identical token+fingerprint is not running"; } \
        || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL rust's identical sample read running"; }
    one_capture "rust captures the frozen pane once: no sleep, no re-sample"
    # the rust-written fingerprint is the one the bash half computes: the
    # bash half judges the same screen frozen too
    age_cap_sample "$capdir/%5" 5
    st=$(state_of %5 TMUX_FZF_NO_RUST=1 STUB_CAP_LINE='⠙')
    [ "$st" != "running" ] \
        && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   bash honours the rust-written frozen sample"; } \
        || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL bash disagreed with the rust fingerprint"; }
fi

# --- 3. the captures run concurrently ---------------------------------------
# PERF-4: the snapshot pre-captures nothing it can resolve earlier, and the
# captures it cannot avoid run side by side — a serial snapshot's capture
# start/end pairs interleave, a concurrent one's do not. The wrapper below
# logs a start and an end stamp around a 0.3s burn per capture, answers the
# three agent panes (%3, %4, %5) with a busy frame so all three enter the
# capture pool, and the rest answer empty. Both halves are probed: the rust
# binary and the bash fallback must overlap their captures alike, and the
# published STATUS block must keep the row order either way.
mv "$STUB_BIN/tmux" "$STUB_BIN/tmux.sec2"
cat > "$STUB_BIN/tmux" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = capture-pane ]; then
    stamp() {
        local t="\${EPOCHREALTIME:-}" s u
        if [ -n "\$t" ]; then
            s="\${t%%.*}"; u="\${t#*.}"
            printf '%s' \$(( s * 1000 + 10#\${u:0:3} ))
        else
            printf '%s' "\$(date +%s)000"
        fi
    }
    printf 'start %s %s\n' "\$(stamp)" "\$*" >> "$SANDBOX/capov.log"
    read -t 0.3 _ < /dev/zero 2>/dev/null || true
    printf 'end %s %s\n' "\$(stamp)" "\$*" >> "$SANDBOX/capov.log"
    case "\$*" in
        *"-t %3"* | *"-t %4"* | *"-t %5"*)
            printf '⣾ thinking\nesc to interrupt\n' ;;
    esac
    exit 0
fi
exec "$STUB_BIN/tmux.sec2" "\$@"
EOF
chmod +x "$STUB_BIN/tmux"

capov_check() { # capov_check <label> [env...] — one half's snapshot: every
                # unresolved pane captured once, the captures overlap, and the
                # STATUS block keeps the row order
    local label="$1"; shift
    local n c ovl st
    : > "$SANDBOX/capov.log"
    env "$@" "$R" agents >/dev/null 2>&1
    n=$(grep -c '^start' "$SANDBOX/capov.log" 2>/dev/null)
    if [ "${n:-0}" -ge 3 ]; then
        TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the $label snapshot captures every unresolved pane ($n)"
    else
        TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the $label snapshot captured only ${n:-0} panes"
    fi
    for c in '%3' '%4' '%5'; do
        n=$(grep '^start' "$SANDBOX/capov.log" 2>/dev/null | grep -c -- "-t $c")
        if [ "$n" = "1" ]; then
            TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the $label snapshot captures $c exactly once"
        else
            TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the $label snapshot captured $c $n times"
        fi
    done
    # a serial snapshot's pairs interleave (start_i < end_i < start_j); a
    # concurrent one starts every capture before the first ends
    ovl=$(awk '/^start/{s[++ns]=$2;next} /^end/{e[++ne]=$2;next}
               END{c=0; for(i=1;i<=ns;i++) for(j=i+1;j<=ns;j++)
                       if ((s[j]+0) < (e[i]+0)) c++
                   print c}' "$SANDBOX/capov.log" 2>/dev/null)
    if [ "${ovl:-0}" -ge 2 ]; then
        TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the $label captures overlap ($ovl concurrent pairs)"
    else
        TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the $label captures ran one by one ($ovl concurrent pairs)"
    fi
    st=$(env "$@" "$R" snapdump 2>/dev/null | awk -F"$sep" '
        /^STATUS$/{f=1;next} /^[A-Z]+$/{f=0} f{printf "%s%s", (n++?" ":""), $1} END{print ""}')
    if [ "$st" = "%1 %2 %3 %5 %4" ]; then
        TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the $label STATUS block keeps the row order"
    else
        TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the $label STATUS block reordered ($st)"
    fi
}

capov_check "rust"
capov_check "bash" TMUX_FZF_NO_RUST=1

finish "perf.t.sh"
