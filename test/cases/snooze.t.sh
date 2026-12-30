#!/usr/bin/env bash
# Per-session snooze (P0-6): snoozes.json mutes a session for a duration —
# its panes read parked, the status segment drops the session from every
# count, and its transitions fire no notification until the deadline. The
# CLI (toggle, duration grammar, escape round-trip), the state pin (both
# halves), the segment exclusion with bash/rust parity, the expiry prune,
# the notification check point and the picker's z bind all get a case.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

stub_tmux
export HOME="$SANDBOX"   # sidecars live under $HOME/.cache/tmux-agent-status
PR="$REPO_ROOT/scripts/.pane-render"
BIN="$REPO_ROOT/rust/tmfzf-board/target/release/tmfzf-board"
SF="$XDG_CACHE_HOME/tmux-fzf/snoozes.json"
US=$(printf '\037')

# near <expected> <actual> — the expiry arithmetic allows the second a
# command substitution costs
near() { # near <seconds> <expiry>
    local d=$(( ${2:-0} - $(date +%s) ))
    [ $d -ge $(( $1 - 3 )) ] && [ $d -le $(( $1 + 3 )) ]
}

# --- 1. the CLI: default toggle, the duration grammar, clearing, invalid
"$PR" snooze dev
now=$(date +%s)
e=$("$PR" snooze-expiry dev)
near 1800 "$e" \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the default toggle snoozes for ~30 minutes"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL default snooze is not ~30 minutes ($e vs $now)"; }

"$PR" snooze dev
[ -z "$("$PR" snooze-expiry dev)" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the second toggle wakes the session"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the second toggle did not wake"; }
[ "$(cat "$SF")" = "{}" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   waking leaves an empty object"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL waking left: $(cat "$SF")"; }

for spec in "45m 2700" "2h 7200" "1h30m 5400" "30s 30" "15 900" "1d 86400"; do
    set -- $spec
    "$PR" snooze dev "$1"
    near "$2" "$("$PR" snooze-expiry dev)" \
        && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   duration $1 sets the expiry"; } \
        || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL duration $1: expiry $("$PR" snooze-expiry dev)"; }
done

"$PR" snooze dev wake
[ -z "$("$PR" snooze-expiry dev)" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   wake clears the snooze"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL wake did not clear"; }
"$PR" snooze dev 45m
"$PR" snooze dev 0
[ -z "$("$PR" snooze-expiry dev)" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   a 0 duration clears the snooze"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL 0 did not clear"; }

"$PR" snooze dev 45m
cp "$SF" "$SANDBOX/snoozes.before"
"$PR" snooze dev 3x
[ $? -eq 1 ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   an invalid duration exits 1"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL an invalid duration did not exit 1"; }
cmp -s "$SANDBOX/snoozes.before" "$SF" \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the invalid duration left the file untouched"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the invalid duration rewrote the file"; }

# the default length is a knob, and a bad value falls back to 1800
"$PR" snooze dev wake
TMUX_FZF_SNOOZE_SECS=60 "$PR" snooze dev
near 60 "$("$PR" snooze-expiry dev)" \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   TMUX_FZF_SNOOZE_SECS sets the default"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL TMUX_FZF_SNOOZE_SECS ignored"; }
for bad in abc 0 -5; do
    "$PR" snooze dev wake
    TMUX_FZF_SNOOZE_SECS="$bad" "$PR" snooze dev
    near 1800 "$("$PR" snooze-expiry dev)" \
        && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   a bad default ($bad) falls back to 1800"; } \
        || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL a bad default ($bad) did not fall back"; }
done
"$PR" snooze dev wake

# a second snooze keeps the first: no clobbering, and the list sees both
"$PR" snooze ops wake
"$PR" snooze dev 30m
"$PR" snooze ops 45m
near 1800 "$("$PR" snooze-expiry dev)" \
    && near 2700 "$("$PR" snooze-expiry ops)" \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   snoozing a second session keeps the first"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the second snooze clobbered the first"; }
[ "$("$PR" snoozes | wc -l | tr -d ' ')" = "2" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   snoozes lists both active sessions"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL snoozes did not list both"; }
"$PR" snoozes | grep -q "$US" \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the list is US-delimited"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the list lost the delimiter"; }

# escaped session names round-trip through the JSON writer and scanner
"$PR" snooze 'q"t' 5m
near 300 "$("$PR" snooze-expiry 'q"t')" \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   a quoted session name round-trips"; } \
    || { TESTS_FAIL=$((TESTS_PASS+1)); echo "  FAIL the quoted name did not round-trip"; }
grep -q 'q\\"t' "$SF" \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the quote is JSON-escaped in the file"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the file holds an unescaped quote"; }
"$PR" snooze 'a\b' 5m
near 300 "$("$PR" snooze-expiry 'a\b')" \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   a backslash session name round-trips"; } \
    || { TESTS_FAIL=$((TESTS_PASS+1)); echo "  FAIL the backslash name did not round-trip"; }

# pane targets resolve to their session; a bare name is used as-is
"$PR" snooze dev wake; "$PR" snooze ops wake
STUB_SESSION_NAME=ops "$PR" snooze %3 10m
near 600 "$("$PR" snooze-expiry ops)" \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   a %id target resolves through tmux"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the %id target did not resolve"; }
STUB_SESSION_NAME=dev "$PR" snooze dev:2.2 5m
near 300 "$("$PR" snooze-expiry dev)" \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   a pane target resolves to its session"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the pane target did not resolve"; }
[ -z "$("$PR" snooze-expiry nosuch)" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   snooze-expiry is empty for an awake session"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL snooze-expiry answered for an awake session"; }

# --- 2. the state pin: a snoozed session's panes read parked, in both
# halves, and the plain shell stays stateless
run_state_checks() { # run_state_checks <label> — the pin, one path
    local label="$1" out st3 st5 row0 row1 row3
    out=$("$PR" agents)
    st3=$(printf '%s\n' "$out" | awk -F "$US" '$1 == "%3" { print $5 }')
    st5=$(printf '%s\n' "$out" | awk -F "$US" '$1 == "%5" { print $5 }')
    [ "$st3" = "parked" ] \
        && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   $label the agent pane reads parked"; } \
        || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL $label agents state is '$st3'"; }
    [ "$st5" != "parked" ] && [ -n "$st5" ] \
        && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   $label the awake session is untouched"; } \
        || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL $label the awake session changed ($st5)"; }
    out=$("$PR" flat)
    row3=$(printf '%s\n' "$out" | grep '^dev:2\.3')
    row1=$(printf '%s\n' "$out" | grep '^dev:2\.1')
    row0=$(printf '%s\n' "$out" | grep '^dev:2\.0')
    case "$row3" in *⏸*)
        TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   $label the flat list shows the snoozed pane parked" ;;
        *) TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL $label flat row: $row3" ;;
    esac
    case "$row1" in *⏸*)
        TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   $label a snoozed native-busy pane reads parked" ;;
        *) TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL $label native row: $row1" ;;
    esac
    case "$row0" in *⏸*)
        TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL $label the plain shell leaked a state" ;;
        *) TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   $label the plain shell stays stateless" ;;
    esac
    out=$("$PR" refresh)
    printf '%s\n' "$out" | grep '^dev:2\.3' | grep -q '⏸' \
        && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   $label the tree shows the snoozed pane parked"; } \
        || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL $label the tree did not pin the pane"; }
    [ "$("$REPO_ROOT/scripts/agent-hub.sh" state %3)" = "parked" ] \
        && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   $label agent-hub state reads parked"; } \
        || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL agent-hub state is not parked"; }
    TMUX_FZF_PANE_STATE=parked "$PR" refresh | grep -q '^dev:2\.3' \
        && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   $label the parked filter keeps it"; } \
        || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL $label the parked filter dropped it"; }
    TMUX_FZF_PANE_STATE=ask "$PR" refresh | grep -q '^dev:2\.3' \
        && { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL $label the ask filter kept it"; } \
        || { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   $label the ask filter drops it"; }
}

"$PR" snooze dev wake; "$PR" snooze ops wake
"$PR" snooze dev
export TMUX_FZF_NO_RUST=1
run_state_checks bash
unset TMUX_FZF_NO_RUST
if [ -x "$BIN" ]; then
    a="$(TMUX_FZF_NO_RUST=1 "$PR" agents)"; b="$("$PR" agents)"
    [ "$a" = "$b" ] \
        && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the agents contract matches in both halves"; } \
        || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL agents differ between the halves"; }
    "$PR" snooze dev wake
    "$PR" snooze dev
    run_state_checks rust
fi

# --- 3. the segment: snoozed sessions drop out of every count
"$PR" snooze dev wake; "$PR" snooze ops wake
"$PR" snooze dev
out=$("$PR" status)
case "$out" in
    *⣽*) TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL a snoozed session's running count leaked" ;;
    *)    TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the snoozed session drops out of the counts" ;;
esac
case "$out" in
    *󰺃*) TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the awake session still counts" ;;
    *)    TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the awake session stopped counting" ;;
esac
"$PR" snooze ops
out=$("$PR" status)
[ -z "$out" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   a fully snoozed server prints an empty segment"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the segment is not empty: $out"; }
if [ -x "$BIN" ]; then
    a="$(TMUX_FZF_NO_RUST=1 "$PR" status)"
    b="$("$BIN" segment)"
    [ "$a" = "$b" ] \
        && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the segment matches in both halves under a snooze"; } \
        || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL segment parity: '$a' vs '$b'"; }
fi

# an expired entry is ignored by every reader and pruned by the next write
"$PR" snooze dev wake; "$PR" snooze ops wake
printf '{\n  "dev": %s\n}\n' "$(( $(date +%s) - 100 ))" > "$SF"
out=$("$PR" status)
case "$out" in
    *⣽*) TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   an expired entry is ignored" ;;
    *)    TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the expired entry still pins the pane" ;;
esac
"$PR" snooze ops 5m
grep -q '"dev"' "$SF" \
    && { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the expired entry was not pruned"; } \
    || { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the next write prunes the expired entry"; }
near 300 "$("$PR" snooze-expiry ops)" \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the write kept the live entry"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the write lost the live entry"; }

# --- 4. notifications: snoozed transitions fire nothing and do not re-fire
TAS="$HOME/.cache/tmux-agent-status/panes"
mkdir -p "$TAS"
CACHE="$XDG_CACHE_HOME/tmux-fzf/notify-state"
export STUB_NOTIFY_LOG="$SANDBOX/notify.log"
for tool in osascript notify-send curl; do
    cat > "$STUB_BIN/$tool" <<STUB
#!/usr/bin/env bash
printf '%s\t%s\n' "$tool" "\$*" >> "\$STUB_NOTIFY_LOG"
STUB
    chmod +x "$STUB_BIN/$tool"
done
quiet_for() { sleep 0.3; }

"$PR" snooze dev wake; "$PR" snooze ops wake
rm -f "$CACHE" "$STUB_NOTIFY_LOG"
printf 'working\n' > "$TAS/dev_%3.status"
TMUX_FZF_NOTIFY=1 TMUX_FZF_NO_RUST=1 "$PR" status >/dev/null 2>&1   # seed: every pane silent
printf 'ask\n' > "$TAS/dev_%3.status"
"$PR" snooze dev
TMUX_FZF_NOTIFY=1 TMUX_FZF_NO_RUST=1 "$PR" status >/dev/null 2>&1
quiet_for
[ ! -s "$STUB_NOTIFY_LOG" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   a transition inside the snooze fires nothing"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the snoozed transition fired: $(cat "$STUB_NOTIFY_LOG")"; }
grep -q "$(printf '%%3\task')" "$CACHE" \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the snoozed transition still rides the cache"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the cache missed the snoozed transition"; }
"$PR" snooze dev    # wake
TMUX_FZF_NOTIFY=1 TMUX_FZF_NO_RUST=1 "$PR" status >/dev/null 2>&1
quiet_for
[ ! -s "$STUB_NOTIFY_LOG" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   leaving the snooze does not re-fire it"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the wake re-fired: $(cat "$STUB_NOTIFY_LOG")"; }
printf 'working\n' > "$TAS/dev_%3.status"
TMUX_FZF_NOTIFY=1 TMUX_FZF_NO_RUST=1 "$PR" status >/dev/null 2>&1
printf 'ask\n' > "$TAS/dev_%3.status"
TMUX_FZF_NOTIFY=1 TMUX_FZF_NO_RUST=1 "$PR" status >/dev/null 2>&1
quiet_for
grep -q 'needs you in dev' "$STUB_NOTIFY_LOG" \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   after the wake a new transition fires normally"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the post-wake transition fired nothing"; }

if [ -x "$BIN" ]; then
    # the rust half runs the same check on the same cache: the snoozed
    # transition is recorded as the real state and fires nothing
    rm -f "$CACHE" "$STUB_NOTIFY_LOG"
    printf 'working\n' > "$TAS/dev_%3.status"
    TMUX_FZF_NOTIFY=1 "$BIN" segment >/dev/null 2>&1   # seed
    printf 'ask\n' > "$TAS/dev_%3.status"
    "$PR" snooze dev
    TMUX_FZF_NOTIFY=1 "$BIN" segment >/dev/null 2>&1
    quiet_for
    [ ! -s "$STUB_NOTIFY_LOG" ] \
        && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   rust: the snoozed transition fires nothing"; } \
        || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL rust fired: $(cat "$STUB_NOTIFY_LOG")"; }
    grep -q "$(printf '%%3\task')" "$CACHE" \
        && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   rust: the cache holds the real state"; } \
        || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL rust cache missed the transition"; }
    "$PR" snooze dev    # wake
    TMUX_FZF_NOTIFY=1 "$BIN" segment >/dev/null 2>&1
    quiet_for
    [ ! -s "$STUB_NOTIFY_LOG" ] \
        && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   rust: the wake does not re-fire"; } \
        || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL rust re-fired on wake"; }
fi

# --- 5. the picker: the z bind, the header hint, and the bind's command
stub_fzf_pick "$SANDBOX/fzf-dump"
"$REPO_ROOT/scripts/pane.sh" switch >/dev/null 2>&1
ARGV=$(sed -n '/== ARGV/,/== ENV/p' "$SANDBOX/fzf-dump")
assert_contains "z is bound in the switch picker" "z:execute-silent(" "$ARGV"
assert_contains "the z bind snoozes the row's target" "snooze {1}" "$ARGV"
assert_contains "the z bind rebuilds list and header" "+transform-header(" "$ARGV"
HDR=$("$PR" header switch)
assert_contains "the header teaches the snooze key" "z: snooze session" "$HDR"
"$PR" snooze dev wake
"$PR" snooze dev:2.2
[ -n "$("$PR" snooze-expiry dev)" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   snoozing a tree-row target mutes its session"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the tree-row target did not mute"; }

finish "snooze.t.sh"
