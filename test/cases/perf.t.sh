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
# stub logs every sleep a snapshot pays and the tmux stub logs every capture,
# so the one-shot re-capture batch (L1) is observable: a trusted sample pays
# no sleep and one capture, a pane with no trusted sample is captured once
# more after ONE 0.35s batch sleep shared by every cold pane of the snapshot.
# The sample is the three-line form: timestamp, busy token, screen
# fingerprint.
mv "$STUB_BIN/tmux" "$STUB_BIN/tmux.real"
cat > "$STUB_BIN/tmux" <<EOF
#!/usr/bin/env bash
if [ "\$1" = capture-pane ]; then
    printf '%s\n' "\$*" >> "$SANDBOX/cap.log"
    # %5 answers with the controllable frame — STUB_CAP_LINE, or a rotating
    # frame set via STUB_CAP_ROTATE (one frame per capture); %3 and %4
    # answer with STUB_CAP_LINE_3/4 so a case can put several panes through
    # the capture check at once; every other pane captures empty
    case "\$*" in
        *"-t %5"*)
            if [ -n "\${STUB_CAP_ROTATE:-}" ]; then
                c=0
                [ -f "$SANDBOX/.caprot" ] && c=\$(<"$SANDBOX/.caprot")
                c=\$((c+1)); echo "\$c" > "$SANDBOX/.caprot"
                read -r -a frames <<< "\$STUB_CAP_ROTATE"
                printf '%s\n' "\${frames[\$(( c % \${#frames[@]} ))]}"
            else
                printf '%s\n' "\${STUB_CAP_LINE:-⠙}"
                [ -n "\${STUB_CAP_EXTRA:-}" ] && printf '%s\n' "\$STUB_CAP_EXTRA"
            fi ;;
        *"-t %3"*) printf '%s\n' "\${STUB_CAP_LINE_3:-}" ;;
        *"-t %4"*) printf '%s\n' "\${STUB_CAP_LINE_4:-}" ;;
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
two_captures() { # two_captures <pane> <label> — the pane was captured twice:
                 # the one-shot re-sample ran for it
    local n; n=$(grep -c -- "-t $1" "$SANDBOX/cap.log" 2>/dev/null)
    [ "$n" = "2" ] \
        && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   $2"; } \
        || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL $2 ($n captures of $1)"; }
}
batch_sleeps() { # batch_sleeps <n> <label> — exactly n 0.35s sleeps in the
                 # snapshot: one per re-capture batch, never one per pane
    local n; n=$(grep -c '^0\.35$' "$SANDBOX/sleep.log" 2>/dev/null)
    [ "$n" = "$1" ] \
        && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   $2"; } \
        || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL $2 ($n 0.35s sleeps, wanted $1)"; }
}
states_of() { # states_of [env...] — one agents run, "<id>=<state>" per pane
              # in contract order: the batch cases need every pane's verdict
    env "$@" "$R" agents 2>/dev/null | awk -F"$sep" '{ print $1 "=" $5 }' | paste -sd' ' -
}

# a cold sample: the frozen remnant resolves to done INSIDE the first
# refresh — the one-shot re-capture batch captures the pane once more after
# a single 0.35s sleep, the identical re-capture is the frozen remnant, and
# the refresh stores the three-line sample (timestamp, token, screen
# fingerprint) of the re-captured screen
rm -f "$capdir/%5"
: > "$SANDBOX/sleep.log"; : > "$SANDBOX/cap.log"
st=$(state_of %5 TMUX_FZF_NO_RUST=1 STUB_CAP_LINE='⠙' STUB_LAST_OUT_5="$(date +%s)")
assert_eq "a cold frozen spinner resolves to done on the first refresh" "done" "$st"
two_captures %5 "the cold pane is re-captured once: the one-shot re-sample"
batch_sleeps 1 "the cold snapshot sleeps once for the re-sample batch"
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

# a stale sample (older than the 30s window) is not trusted: the one-shot
# re-sample judges the pane inside this refresh and replaces the sample with
# a fresh one. The clock is read before the snapshot: a sample stamped at or
# after it is the fresh one — reading it afterwards would race a second
# boundary.
now2=$(date +%s)
printf '%s\n⠙\n0\n' "$(( now2 - 120 ))" > "$capdir/%5"
: > "$SANDBOX/sleep.log"; : > "$SANDBOX/cap.log"
st=$(state_of %5 TMUX_FZF_NO_RUST=1 STUB_CAP_LINE='⠙' STUB_LAST_OUT_5="$(date +%s)")
assert_eq "a stale sample re-samples and resolves to done" "done" "$st"
two_captures %5 "the stale pane is re-captured once"
batch_sleeps 1 "the stale re-sample sleeps once"
[[ "$(sed -n 1p "$capdir/%5")" -ge "$now2" ]] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the stale sample is refreshed"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the stale sample was not refreshed"; }

# the legacy two-line form carries no fingerprint: the pane goes through the
# one-shot re-sample and the sample is replaced by the three-line form; a
# differing stored token changes nothing — the re-sample judges the screen,
# not the stale token
printf '%s\n⠙\n' "$(( $(date +%s) - 5 ))" > "$capdir/%5"
: > "$SANDBOX/sleep.log"; : > "$SANDBOX/cap.log"
st=$(state_of %5 TMUX_FZF_NO_RUST=1 STUB_CAP_LINE='⠙' STUB_LAST_OUT_5="$(date +%s)")
assert_eq "a legacy two-line sample re-samples to done" "done" "$st"
two_captures %5 "the legacy pane is re-captured once"
batch_sleeps 1 "the legacy re-sample sleeps once"
[[ "$(sed -n 3p "$capdir/%5")" =~ ^[0-9]+$ ]] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the legacy sample is replaced by the three-line form"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the legacy sample survived"; }

printf '%s\n⠋\n' "$(( $(date +%s) - 5 ))" > "$capdir/%5"
: > "$SANDBOX/sleep.log"; : > "$SANDBOX/cap.log"
st=$(state_of %5 TMUX_FZF_NO_RUST=1 STUB_CAP_LINE='⠙' STUB_LAST_OUT_5="$(date +%s)")
assert_eq "a legacy sample with a differing token re-samples to done" "done" "$st"
two_captures %5 "the differing-token legacy pane is re-captured once"
batch_sleeps 1 "the differing-token re-sample sleeps once"

# a rotating spinner with no sample: the re-sample sees the rotation, the
# pane reads running, and the stored sample carries the second frame
rm -f "$capdir/%5" "$SANDBOX/.caprot"
: > "$SANDBOX/sleep.log"; : > "$SANDBOX/cap.log"
st=$(state_of %5 TMUX_FZF_NO_RUST=1 STUB_CAP_ROTATE='⠋ ⠙')
assert_eq "a cold rotating spinner reads running" "running" "$st"
two_captures %5 "the rotating pane is re-captured once"
batch_sleeps 1 "the rotation check sleeps once"
assert_eq "the sample stores the second frame" "⠋" "$(sed -n 2p "$capdir/%5")"

# the rust half reads and writes the same sample format: a cold frozen pane
# resolves to done through the one-shot re-sample, an identical sample is
# frozen, and its fingerprint is the one the bash half computes for the same
# screen (cross-half parity)
if [ -x "$RUST_BIN" ]; then
    rm -f "$capdir/%5" "$SANDBOX/.caprot"
    : > "$SANDBOX/sleep.log"; : > "$SANDBOX/cap.log"
    st=$(state_of %5 STUB_CAP_LINE='⠙' STUB_LAST_OUT_5="$(date +%s)")
    assert_eq "rust resolves a cold frozen spinner to done on the first refresh" "done" "$st"
    two_captures %5 "rust re-captures the cold pane once: the one-shot re-sample"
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
    # the rust one-shot re-sample judges rotation too: a cold rotating pane
    # reads running and stores the second frame
    rm -f "$capdir/%5" "$SANDBOX/.caprot"
    : > "$SANDBOX/cap.log"
    st=$(state_of %5 STUB_CAP_ROTATE='⠋ ⠙')
    assert_eq "rust reads a cold rotating spinner running" "running" "$st"
    two_captures %5 "rust re-captures the rotating pane once"
    assert_eq "rust stores the second frame of the rotation" "⠋" "$(sed -n 2p "$capdir/%5")"
fi

# --- 2b. the one-shot re-capture batch (L1) ---------------------------------
# Every cold pane of one snapshot shares ONE 0.35s batch sleep — never one
# sleep per pane — and only the cold panes pay the second capture. Three
# cold frozen panes all resolve to done in the same refresh; a pane with a
# trusted sample is captured once and not re-sampled; the structural activity
# glyphs (⏺) take the same path as the braille frames.
rm -f "$capdir/%3" "$capdir/%4" "$capdir/%5" "$SANDBOX/.caprot"
: > "$SANDBOX/sleep.log"; : > "$SANDBOX/cap.log"
out=$(states_of TMUX_FZF_NO_RUST=1 STUB_CAP_LINE_3='⣾' STUB_CAP_LINE_4='⣽' STUB_CAP_LINE_5='⠙' \
    STUB_LAST_OUT_3="$(date +%s)" STUB_LAST_OUT_5="$(date +%s)")
assert_contains "the first cold frozen pane resolves to done" "%3=done" "$out"
assert_contains "the second cold frozen pane resolves to done" "%4=done" "$out"
assert_contains "the third cold frozen pane resolves to done" "%5=done" "$out"
batch_sleeps 1 "one batch sleep covers every cold pane"
two_captures %3 "cold pane %3 is captured twice"
two_captures %4 "cold pane %4 is captured twice"
two_captures %5 "cold pane %5 is captured twice"

# a trusted sample pays no second capture; the batch sleep covers only the
# cold panes
cap_seed %4 '⣽' 5 '⣽'
rm -f "$capdir/%3" "$capdir/%5"
: > "$SANDBOX/sleep.log"; : > "$SANDBOX/cap.log"
out=$(states_of TMUX_FZF_NO_RUST=1 STUB_CAP_LINE_3='⣾' STUB_CAP_LINE_4='⣽' STUB_CAP_LINE_5='⠙' \
    STUB_LAST_OUT_3="$(date +%s)" STUB_LAST_OUT_5="$(date +%s)")
assert_contains "the trusted frozen pane stays done" "%4=done" "$out"
assert_contains "the cold pane beside it still resolves" "%3=done" "$out"
assert_contains "and the other cold pane too" "%5=done" "$out"
assert_eq "the trusted pane is captured once" "1" "$(grep -c -- '-t %4' "$SANDBOX/cap.log")"
two_captures %3 "the cold pane beside the trusted one is re-captured once"
two_captures %5 "the other cold pane is re-captured once"
batch_sleeps 1 "the batch sleep runs once for the cold panes only"

# the structural activity glyphs take the same path: a cold ⏺ remnant reads
# done on the first refresh
rm -f "$capdir/%3"
: > "$SANDBOX/sleep.log"; : > "$SANDBOX/cap.log"
st=$(state_of %3 TMUX_FZF_NO_RUST=1 STUB_CAP_LINE_3=$'⏺ Running tests…\n  42 passed' \
    STUB_LAST_OUT_3="$(date +%s)")
assert_eq "a cold structural remnant resolves to done" "done" "$st"
two_captures %3 "the structural pane is re-captured once"
batch_sleeps 1 "the structural re-sample sleeps once"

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

# every agent pane carries a trusted frozen sample for this section: each
# resolves without a re-sample, so "exactly once" stays true per pane while
# the captures still run concurrently (the re-capture batch itself is
# covered by section 2b)
rm -f "$capdir/"*
cap_seed %3 '⣾' 5 $'⣾ thinking\nesc to interrupt'
cap_seed %4 '⣾' 5 $'⣾ thinking\nesc to interrupt'
cap_seed %5 '⣾' 5 $'⣾ thinking\nesc to interrupt'

capov_check "rust"
capov_check "bash" TMUX_FZF_NO_RUST=1

finish "perf.t.sh"
