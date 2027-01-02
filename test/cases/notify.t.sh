#!/usr/bin/env bash
# TMUX_FZF_NOTIFY — opt-in transition notifications on the status tick: the
# status segment's own snapshot diffs every pane's state against
# ${XDG_CACHE_HOME:-~/.cache}/tmux-fzf/notify-state, and the transitions
# into ask ("needs you") and stuck push to the desktop (osascript, else
# notify-send) and phone (ntfy topic, Telegram bot) channels. The segment
# printout never changes — notifications are a side effect — and with the
# switch unset nothing runs at all. The rust half (tmfzf-board segment)
# implements the same check on the same cache file; the parity section at
# the end pins the two halves together.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

stub_tmux
export HOME="$SANDBOX"   # sidecars live under $HOME/.cache/tmux-agent-status
export STUB_TMUX_LOG="$SANDBOX/tmux.log"

# Channel stubs: log every invocation so a case can assert what fired.
export STUB_NOTIFY_LOG="$SANDBOX/notify.log"
rm -f "$STUB_NOTIFY_LOG"
for tool in osascript notify-send curl; do
    cat > "$STUB_BIN/$tool" <<STUB
#!/usr/bin/env bash
printf '%s\t%s\n' "$tool" "\$*" >> "\$STUB_NOTIFY_LOG"
STUB
    chmod +x "$STUB_BIN/$tool"
done

TAS="$HOME/.cache/tmux-agent-status/panes"
mkdir -p "$TAS"
CACHE="$XDG_CACHE_HOME/tmux-fzf/notify-state"
SEG="$SANDBOX/seg.out"

# The channel environment every firing scenario below turns on at once:
# desktop (the stubs above) + ntfy + Telegram.
NOTIFY_ENV="TMUX_FZF_NOTIFY=1 TMUX_FZF_NTFY_TOPIC=agents TMUX_FZF_TELEGRAM_TOKEN=tok TMUX_FZF_TELEGRAM_CHAT=42"

tick() { env $NOTIFY_ENV "$REPO_ROOT/scripts/.status" > "$SEG" 2>/dev/null; }
log_lines() { local n; n=$(grep -c . "$STUB_NOTIFY_LOG" 2>/dev/null); printf '%s' "${n:-0}"; }
wait_lines() { # wait_lines <count> — the sends are backgrounded; wait for them
    local i=0 want="$1"
    while [ $i -lt 60 ]; do
        [ "$(log_lines)" -ge "$want" ] && return 0
        sleep 0.05; i=$((i+1))
    done
    return 1
}
quiet_for() { # quiet_for — give any (wrongly) fired send a chance to land
    sleep 0.3
}

# --- 1. the first run with the switch on seeds the cache and fires nothing
# the frozen-spinner fixture (%4) must read done from the seed tick: its cap
# sample is pre-seeded so the rotation check judges it immediately instead of
# reading running provisionally
cap_seed %4 ⣾ 5 $'⣾ thinking\nesc to interrupt'
printf 'working\n' > "$TAS/dev_%3.status"
printf 'working\n' > "$TAS/ops_%5.status"
tick
[ -s "$SEG" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the seed tick still prints the segment"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the seed tick printed no segment"; }
assert_eq "the first tick seeds the notify cache" \
    "$(printf '%%1\trunning\n%%2\trunning\n%%3\trunning\n%%4\tdone\n%%5\trunning')" \
    "$(< "$CACHE")"
if [ -s "$STUB_NOTIFY_LOG" ]; then
    TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the seed tick fired: $(cat "$STUB_NOTIFY_LOG")"
else
    TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the seed tick fires nothing"
fi

# --- 2. a transition into ask fires all three channels with the message
printf 'ask\x1fapprove the rm -rf\n' > "$TAS/dev_%3.status"
tick
wait_lines 3 \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the ask transition fired nothing"; }
LOG="$(cat "$STUB_NOTIFY_LOG")"
assert_contains "the desktop channel fires with the message" \
    'display notification "needs you in dev: needs you — approve the rm -rf" with title "tmux-fzf"' \
    "$LOG"
assert_contains "the ntfy channel fires with the message" \
    '-d needs you in dev: needs you — approve the rm -rf https://ntfy.sh/agents' \
    "$LOG"
assert_contains "the telegram channel fires with the message" \
    'https://api.telegram.org/bottok/sendMessage --data-urlencode chat_id=42 --data-urlencode text=needs you in dev: needs you — approve the rm -rf' \
    "$LOG"
assert_contains "the cache records the new state" \
    "$(printf '%%3\task')" "$(< "$CACHE")"

# --- 3. the same state again fires nothing; leaving and re-entering fires again
before=$(log_lines)
tick
quiet_for
assert_eq "an unchanged state does not fire again" "$before" "$(log_lines)"

printf 'working\n' > "$TAS/dev_%3.status"
tick
quiet_for
assert_eq "leaving ask stays silent" "$before" "$(log_lines)"

printf 'ask\x1fapprove the rm -rf\n' > "$TAS/dev_%3.status"
tick
wait_lines 6 \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the re-entered ask fired nothing"; }
assert_eq "re-entering ask fires again" "3" "$(( $(log_lines) - before ))"

# --- 4. stuck fires with its own message. Stuck arrives through the capture
# path: drop the sidecar so the pane's spinner is judged — the first tick
# plants the CPU sample, the second demotes the idle tree to stuck.
rm -f "$TAS/dev_%3.status"
tick
quiet_for
assert_eq "the planted tick stays silent" "6" "$(log_lines)"
env STUB_PS_CPU="0:00.00" TMUX_FZF_STUCK_SECS=0 $NOTIFY_ENV \
    "$REPO_ROOT/scripts/.status" > "$SEG" 2>/dev/null
wait_lines 9 \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the stuck transition fired nothing"; }
LOG="$(cat "$STUB_NOTIFY_LOG")"
assert_contains "stuck fires the desktop channel" \
    'display notification "stuck in dev: stuck" with title "tmux-fzf"' "$LOG"
assert_contains "stuck fires the ntfy channel" \
    '-d stuck in dev: stuck https://ntfy.sh/agents' "$LOG"
assert_contains "the cache records stuck" \
    "$(printf '%%3\tstuck')" "$(< "$CACHE")"

# --- 5. a pane shown to a client is suppressed — but its cache row still
# updates, so the suppressed state is never re-fired later
export STUB_CLIENT_TTYS="/dev/ttys002"
export STUB_FOCUS_TTY="/dev/ttys002"
export STUB_FOCUS_PANE="%3"
before=$(log_lines)
printf 'ask\x1fsecond question\n' > "$TAS/dev_%3.status"
tick
quiet_for
assert_eq "the focused pane's transition is suppressed" "$before" "$(log_lines)"
assert_contains "the suppressed transition still updates the cache" \
    "$(printf '%%3\task')" "$(< "$CACHE")"
# the same ask on the now-unfocused pane stays silent: the cache recorded
# the suppressed tick's state, so no stale transition is left to fire
unset STUB_CLIENT_TTYS STUB_FOCUS_TTY STUB_FOCUS_PANE
tick
quiet_for
assert_eq "the suppressed state is not re-fired later" "$before" "$(log_lines)"

# --- 6. the switch off: no cache, no fires, no client probe at all
rm -f "$CACHE"
: > "$SANDBOX/tmux.log"
before=$(log_lines)
"$REPO_ROOT/scripts/.status" > "$SEG" 2>/dev/null
[ -s "$SEG" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the switch off still prints the segment"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the switch off printed no segment"; }
[ -e "$CACHE" ] \
    && { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the switch off touched the cache"; } \
    || { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the switch off leaves the cache untouched"; }
assert_eq "the switch off fires nothing" "$before" "$(log_lines)"
case "$(cat "$SANDBOX/tmux.log")" in
    *list-clients*)
        TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the switch off still probed clients" ;;
    *)
        TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the switch off does not probe clients" ;;
esac
rm -f "$CACHE"
TMUX_FZF_NOTIFY=0 "$REPO_ROOT/scripts/.status" > "$SEG" 2>/dev/null
[ -e "$CACHE" ] \
    && { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL a non-1 value still seeds the cache"; } \
    || { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   a non-1 value is off too"; }

# --- 7. parity: both halves run the same check on the same cache file —
# same messages, same cache, same segment bytes. The rust binary may be
# absent in some environments; skip the section like rust.t.sh does.
bin="$REPO_ROOT/rust/tmfzf-board/target/release/tmfzf-board"
if [ ! -x "$bin" ]; then
    echo "  skip: rust board not built (cargo build --release in rust/tmfzf-board)"
else
    parity_half() { # parity_half <label> <extra env...> — seed + ask on one half
        local label="$1"; shift
        rm -f "$CACHE" "$XDG_CACHE_HOME/tmux-fzf/seg-spin" "$SANDBOX/.cap3"
        : > "$STUB_NOTIFY_LOG"
        printf 'working\n' > "$TAS/dev_%3.status"
        printf 'working\n' > "$TAS/ops_%5.status"
        env "$@" $NOTIFY_ENV "$REPO_ROOT/scripts/.status" > "$SEG" 2>/dev/null
        printf 'ask\x1fapprove the rm -rf\n' > "$TAS/dev_%3.status"
        env "$@" $NOTIFY_ENV "$REPO_ROOT/scripts/.status" > "$SANDBOX/seg2-$label.out" 2>/dev/null
        wait_lines 3 \
            || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL parity $label fired nothing"; }
        cp "$STUB_NOTIFY_LOG" "$SANDBOX/log-$label"
        cp "$CACHE" "$SANDBOX/cache-$label" 2>/dev/null
    }
    parity_half bash TMUX_FZF_NO_RUST=1
    parity_half rust
    # the three channels are concurrent background sends: their log lines
    # land in any order, so compare the sorted contents, not the arrival
    assert_eq "the halves fire the same messages" \
        "$(LC_ALL=C sort "$SANDBOX/log-bash")" "$(LC_ALL=C sort "$SANDBOX/log-rust")"
    assert_eq "the halves write the same cache" \
        "$(< "$SANDBOX/cache-bash")" "$(< "$SANDBOX/cache-rust")"
    assert_eq "the halves print the same segment" \
        "$(< "$SANDBOX/seg2-bash.out")" "$(< "$SANDBOX/seg2-rust.out")"
fi

finish "notify transitions"
