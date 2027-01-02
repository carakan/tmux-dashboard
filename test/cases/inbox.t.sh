#!/usr/bin/env bash
# The unread-completion inbox (P0-8) and the off-screen completion notice:
# the status tick (bash render_status and the rust board's print_segment,
# on their own inbox-state cache — never the notify-state one) records every
# transition INTO done as one "<pane id><US><epoch><US><session><US><kind>
# <US><detail>" entry in ${XDG_CACHE_HOME:-~/.cache}/tmux-fzf/inbox, so a
# finished turn survives the done→ready aging until the user sees it. The
# ack cache (P0-7) marks an entry read, `agent-hub.sh inbox` lists / counts /
# clears it, scripts/inbox.sh jumps to it, the menu carries an entry for it,
# and the sidebar watch prints the newest one under its header. The first
# tick seeds and records nothing; a snoozed session reads parked and never
# records; the recording runs with or without TMUX_FZF_NOTIFY.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

stub_tmux
export HOME="$SANDBOX"   # sidecars live under $HOME/.cache/tmux-agent-status
export STUB_TMUX_LOG="$SANDBOX/tmux.log"
PR="$REPO_ROOT/scripts/.pane-render"
HUB="$REPO_ROOT/scripts/agent-hub.sh"
BIN="$REPO_ROOT/rust/tmfzf-board/target/release/tmfzf-board"
TAS="$HOME/.cache/tmux-agent-status/panes"
CACHE="$XDG_CACHE_HOME/tmux-fzf"
INBOX="$CACHE/inbox"
ISTATE="$CACHE/inbox-state"
NSTATE="$CACHE/notify-state"
US=$(printf '\037')
export TMUX_FZF_PANE_CACHE="$SANDBOX/pc"
mkdir -p "$TAS" "$TMUX_FZF_PANE_CACHE"

# %4's frozen spinner defaults to a fresh done (last output "now"); push it
# out of the fixture so %3 is the only done candidate in these scenarios.
export STUB_LAST_OUT_4=0
# the frozen fixture must not read running on the first tick: seed its cap
# sample so the rotation check judges it (done, aged out to ready) from the
# start instead of reading running provisionally
cap_seed %4 ⣾ 5 $'⣾ thinking\nesc to interrupt'

portable_ago() { # portable_ago <seconds> — date n seconds ago
    if date -v-1S +%Y >/dev/null 2>&1; then
        date -v-"$1"S +%Y%m%d%H%M.%S
    else
        date -d "$1 seconds ago" +%Y%m%d%H%M.%S
    fi
}

inbox_reset() { # a clean cache: no inbox, no state cache, no sidecars, no acks
    rm -f "$INBOX" "$ISTATE" "$NSTATE"
    rm -rf "$TAS" "$CACHE/ack" "$TMUX_FZF_PANE_CACHE" "$CACHE/seg-spin"
    mkdir -p "$TAS" "$TMUX_FZF_PANE_CACHE"
}
tick_bash() { TMUX_FZF_NO_RUST=1 "$REPO_ROOT/scripts/.status" > "$SANDBOX/seg.out" 2>/dev/null; }
tick_rust() { "$REPO_ROOT/scripts/.status" > "$SANDBOX/seg.out" 2>/dev/null; }
store_norm() { # the store with every epoch normalized to one token
    [ -f "$INBOX" ] || { printf '\n'; return 0; }
    awk -F "$US" 'NF { print $1 FS "E" FS $3 FS $4 FS $5 }' "$INBOX"
}
entry_field() { # entry_field <pane> <field#> — one entry's field
    awk -F "$US" -v p="$1" -v f="$2" '$1 == p { print $f; exit }' "$INBOX" 2>/dev/null
}
store_count() { # the store's entry count, 0 when absent or empty
    local n
    n=$(grep -c . "$INBOX" 2>/dev/null)
    printf '%s\n' "${n:-0}"
}
record_done() { # record_done — seed a working pane, then finish it: the
                # seed tick alone records nothing, so one entry for %3
    inbox_reset
    printf 'working\n' > "$TAS/dev_%3.status"
    tick_bash
    printf "done${US}good result\n" > "$TAS/dev_%3.status"
    tick_bash
}

# --- 1. the seed tick records nothing, and seeds the state cache ----------
inbox_reset
printf 'working\n' > "$TAS/dev_%3.status"
tick_bash
[ -s "$SANDBOX/seg.out" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the seed tick still prints the segment"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the seed tick printed no segment"; }
[ -s "$ISTATE" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the seed tick seeds the inbox state cache"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the seed tick left no state cache"; }
[ -e "$INBOX" ] \
    && { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the seed tick recorded: $(cat "$INBOX")"; } \
    || { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the seed tick records nothing"; }
[ -e "$NSTATE" ] \
    && { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the notify-off tick touched notify-state"; } \
    || { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   notify-off leaves notify-state untouched"; }

# --- 2. a transition into done records one entry ---------------------------
printf "done${US}good result\n" > "$TAS/dev_%3.status"
tick_bash
[ "$(store_count)" = "1" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the done transition records one entry"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the done transition stored $(store_count) entries"; }
assert_eq "the entry carries the pane id" "%3" "$(entry_field %3 1)"
assert_eq "the entry carries the session" "dev" "$(entry_field %3 3)"
assert_eq "the entry carries the agent kind" "claude" "$(entry_field %3 4)"
assert_eq "the entry carries the published detail" "good result" "$(entry_field %3 5)"
case "$(entry_field %3 2)" in
    '' | *[!0-9]*)
        TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the entry epoch is not a number: $(entry_field %3 2)" ;;
    *)
        TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the entry carries an epoch" ;;
esac

# --- 3. the same done again: no duplicate, and the segment never changes --
seg1="$(cat "$SANDBOX/seg.out")"
tick_bash
seg2="$(cat "$SANDBOX/seg.out")"
[ "$(store_count)" = "1" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the same done again records no duplicate"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the same done again duplicated ($(store_count))"; }
assert_eq "the recording does not change the segment" "$seg1" "$seg2"

# --- 4. leaving done and coming back replaces the entry with a newer epoch -
e1="$(entry_field %3 2)"
# the sidecar ages past TMUX_FZF_DONE_SECS (60s) but stays inside the
# sidecar TTL (900s), so the done window ages it to ready instead of
# falling through to the capture heuristic
backdate_t="$(portable_ago 120)"
touch -t "$backdate_t" "$TAS/dev_%3.status"
tick_bash
[ "$(store_count)" = "1" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   leaving done keeps the entry (it is still unread)"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL leaving done dropped or added ($(store_count))"; }
grep -q "$(printf '%%3\tready')" "$ISTATE" \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the state cache tracks the pane back to ready"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the state cache missed the ready: $(cat "$ISTATE")"; }
sleep 1
printf "done${US}good result\n" > "$TAS/dev_%3.status"   # fresh mtime: done again
tick_bash
e2="$(entry_field %3 2)"
[ "$(store_count)" = "1" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the new completion replaces the pane's entry"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the new completion left $(store_count) entries"; }
case "$e1$e2" in
    '' | *[!0-9]*)
        TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the epochs are not numbers ($e1 $e2)" ;;
    *)
        [ "$e2" -gt "$e1" ] \
            && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the replacement entry carries a newer epoch"; } \
            || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the replacement epoch is not newer ($e1 → $e2)"; } ;;
esac

# --- 5. a pane first seen done while the state cache exists records --------
# (the cache row gone — the pane left the snapshot and is back — with the
# pane already done: the first tick seeded silently, this one must record)
inbox_reset
printf 'working\n' > "$TAS/dev_%3.status"
tick_bash                                    # seeds: %3 running, nothing stored
grep -v '^%3' "$ISTATE" > "$ISTATE.tmp" && mv -f "$ISTATE.tmp" "$ISTATE"
printf "done${US}late finish\n" > "$TAS/dev_%3.status"
tick_bash
[ "$(store_count)" = "1" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   a pane first seen done records"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL a pane first seen done stored $(store_count)"; }

# --- 6. the two halves write the same store and the same segment ----------
if [ ! -x "$BIN" ]; then
    echo "  skip: rust board not built (cargo build --release in rust/tmfzf-board)"
else
    inbox_reset
    printf 'working\n' > "$TAS/dev_%3.status"
    tick_bash
    printf "done${US}good result\n" > "$TAS/dev_%3.status"
    tick_bash
    bash_store="$(store_norm)"; bash_seg="$(cat "$SANDBOX/seg.out")"
    inbox_reset
    printf 'working\n' > "$TAS/dev_%3.status"
    tick_rust
    printf "done${US}good result\n" > "$TAS/dev_%3.status"
    tick_rust
    rust_store="$(store_norm)"; rust_seg="$(cat "$SANDBOX/seg.out")"
    assert_eq "the halves write the same store" "$bash_store" "$rust_store"
    assert_eq "the halves print the same segment" "$bash_seg" "$rust_seg"
fi

# --- 7. the CLI: inbox lists, counts, clears ------------------------------
inbox_reset
printf 'working\n' > "$TAS/dev_%3.status"
tick_bash                                    # seeds: nothing recorded yet
printf "done${US}good result\n" > "$TAS/dev_%3.status"
printf "done${US}ops wrap-up\n" > "$TAS/ops_%5.status"
tick_bash                                    # the transition tick records both
[ "$(store_count)" = "2" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   both panes' completions are stored"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL expected 2 entries, got $(store_count)"; }
out="$("$HUB" inbox 2>/dev/null)"
assert_contains "the list names the pane and its target" "%3" "$out"
assert_contains "the list carries the target column" "dev:3" "$out"
assert_contains "the list carries the kind and the age" "claude" "$out"
assert_contains "the list carries the finished age" "finished" "$out"
assert_contains "the list carries the detail" "good result" "$out"
assert_contains "the list carries the second pane too" "ops:0" "$out"
n="$("$HUB" inbox count 2>/dev/null)"
assert_eq "the count matches the store" "2" "$n"
# a dead pane's entry is pruned best-effort: %9 is not in the server
printf '%s\n' "%9${US}1${US}dev${US}claude${US}gone" >> "$INBOX"
n="$("$HUB" inbox count 2>/dev/null)"
assert_eq "a dead pane's entry is pruned from the count" "2" "$n"
"$HUB" inbox clear %3 >/dev/null 2>&1
[ "$(entry_field %3 1)" = "" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   inbox clear %3 removes that pane's entry"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL inbox clear %3 left: $(cat "$INBOX")"; }
n="$("$HUB" inbox count 2>/dev/null)"
assert_eq "the count drops with the cleared entry" "1" "$n"
# the default target is the current pane
STUB_PANE_ID=%5 "$HUB" inbox clear >/dev/null 2>&1
n="$("$HUB" inbox count 2>/dev/null)"
assert_eq "inbox clear without an argument clears the current pane" "0" "$n"
"$HUB" inbox clear all >/dev/null 2>&1
[ -e "$INBOX" ] && [ "$(store_count)" = "0" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   inbox clear all empties the store"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL inbox clear all left: $(cat "$INBOX" 2>/dev/null)"; }
out="$("$HUB" inbox 2>/dev/null)"
assert_contains "an empty inbox says so" "no unread completions" "$out"

# --- 8. the ack on view marks the entry read -------------------------------
record_done
[ "$(store_count)" = "1" ] || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the ack baseline stored nothing"; }
"$REPO_ROOT/scripts/.ack-record" %3
n="$("$HUB" inbox count 2>/dev/null)"
assert_eq "the ack clears the entry from the count" "0" "$n"
out="$("$HUB" inbox 2>/dev/null)"
assert_contains "the acked entry leaves the list" "no unread completions" "$out"
# an older ack keeps the entry: the look predates the completion
record_done
e="$(entry_field %3 2)"
mkdir -p "$CACHE/ack"
printf '%s\n' "$(( e - 30 ))" > "$CACHE/ack/%3"
n="$("$HUB" inbox count 2>/dev/null)"
assert_eq "an ack older than the completion keeps the entry" "1" "$n"

# --- 9. a snoozed session never records ------------------------------------
inbox_reset
printf "done${US}snoozed finish\n" > "$TAS/dev_%3.status"
tick_bash                                    # seeds: %3 done (nothing stored yet)
"$PR" snooze dev
tick_bash
[ -e "$INBOX" ] \
    && { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the snoozed pane recorded: $(cat "$INBOX")"; } \
    || { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the snoozed pane records nothing"; }
grep -q "$(printf '%%3\tparked')" "$ISTATE" \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the snoozed pane reads parked in the state cache"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the state cache missed the pin: $(cat "$ISTATE")"; }
# waking records the completion that finished under the snooze
"$PR" snooze dev wake
tick_bash
[ "$(store_count)" = "1" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   waking the session records the completion"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL waking left $(store_count) entries"; }

# --- 10. the notify switch stays independent --------------------------------
inbox_reset
printf 'working\n' > "$TAS/dev_%3.status"
tick_bash
printf "done${US}good result\n" > "$TAS/dev_%3.status"
tick_bash                                    # no TMUX_FZF_NOTIFY anywhere
[ "$(store_count)" = "1" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the inbox records with the notify switch off"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the notify-off tick stored nothing"; }
[ -e "$NSTATE" ] \
    && { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the inbox tick touched notify-state"; } \
    || { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the inbox tick leaves notify-state untouched"; }
# with the switch on, the same tick writes both caches
inbox_reset
printf 'working\n' > "$TAS/dev_%3.status"
TMUX_FZF_NOTIFY=1 tick_bash
printf "done${US}good result\n" > "$TAS/dev_%3.status"
TMUX_FZF_NOTIFY=1 tick_bash
[ "$(store_count)" = "1" ] && [ -s "$NSTATE" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the notify tick records both caches"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the notify tick: store=$(store_count) notify=$([ -s "$NSTATE" ] && echo yes || echo no)"; }

# --- 11. the picker: list, jump and clear; cancel does nothing -------------
record_done
: > "$STUB_TMUX_LOG"
stub_fzf_pick "$SANDBOX/fzf-dump" 1
"$REPO_ROOT/scripts/inbox.sh" >/dev/null 2>&1
STDIN=$(sed -n '/== STDIN/,$p' "$SANDBOX/fzf-dump" | sed 1d)
assert_contains "the picker lists the unread entry" "good result" "$STDIN"
case "$(printf '%s\n' "$STDIN" | tail -1)" in
    '[cancel]') TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the picker offers cancel last" ;;
    *)          TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the last row is not cancel: $(printf '%s\n' "$STDIN" | tail -1)" ;;
esac
case "$(cat "$STUB_TMUX_LOG")" in
    *"switch-client"*"-t %3"* | *"switch-client -t %3"*) ok=1 ;;
    *) ok= ;;
esac
[ -n "$ok" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the pick switches the client to the pane"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the pick did not switch: $(cat "$STUB_TMUX_LOG")"; }
case "$(cat "$STUB_TMUX_LOG")" in
    *"select-pane -t %3"*) ok=1 ;;
    *) ok= ;;
esac
[ -n "$ok" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the pick selects the pane"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the pick did not select: $(cat "$STUB_TMUX_LOG")"; }
[ "$(store_count)" = "0" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the pick clears the entry"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the pick left $(store_count) entries"; }
# the cancel row sends nothing and clears nothing
: > "$STUB_TMUX_LOG"
inbox_reset
printf 'working\n' > "$TAS/dev_%3.status"
tick_bash
printf "done${US}good result\n" > "$TAS/dev_%3.status"
tick_bash
[ "$(store_count)" = "1" ] || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the cancel baseline stored nothing"; }
export STUB_FZF_PICK_GREP='^\[cancel\]$'
"$REPO_ROOT/scripts/inbox.sh" >/dev/null 2>&1
unset STUB_FZF_PICK_GREP
case "$(cat "$STUB_TMUX_LOG")" in
    *switch-client* | *select-pane*)
        TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL cancel jumped: $(cat "$STUB_TMUX_LOG")" ;;
    *)
        TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   cancel sends nothing" ;;
esac
[ "$(store_count)" = "1" ] \
    && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   cancel clears nothing"; } \
    || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL cancel cleared the entry"; }
# an empty inbox says so instead of opening a picker
"$HUB" inbox clear all >/dev/null 2>&1
: > "$STUB_TMUX_LOG"
"$REPO_ROOT/scripts/inbox.sh" >/dev/null 2>&1
assert_contains "the empty picker says so on the status line" \
    "inbox: no unread completions" "$(cat "$STUB_TMUX_LOG")"

# --- 12. the menu: the entry sits between revive and search, and dispatches
export TMUX_FZF_MENU_USAGE=0
stub_fzf_pick "$SANDBOX/fzf-dump-m" 1
"$REPO_ROOT/main.sh" >/dev/null 2>&1
STDIN=$(sed -n '/== STDIN/,$p' "$SANDBOX/fzf-dump-m" | sed 1d)
r_line=$(printf '%s\n' "$STDIN" | grep -n '^revive' | cut -d: -f1)
i_line=$(printf '%s\n' "$STDIN" | grep -n '^inbox' | cut -d: -f1)
s_line=$(printf '%s\n' "$STDIN" | grep -n '^search' | cut -d: -f1)
case "$r_line$i_line$s_line" in
    '' | *[!0-9]*)
        TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the catalog lines are missing ($r_line/$i_line/$s_line)" ;;
    *)
        [ "$r_line" -lt "$i_line" ] && [ "$i_line" -lt "$s_line" ] \
            && { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the menu orders inbox between revive and search"; } \
            || { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the menu order is wrong ($r_line/$i_line/$s_line)"; } ;;
esac
assert_contains "the inbox entry carries a description" "unread agent completions" "$STDIN"
# picking the entry dispatches scripts/inbox.sh
: > "$STUB_TMUX_LOG"
export STUB_FZF_PICK_GREP='^inbox'
"$REPO_ROOT/main.sh" >/dev/null 2>&1
unset STUB_FZF_PICK_GREP
assert_contains "the inbox entry dispatches its picker" "scripts/inbox.sh" "$(cat "$STUB_TMUX_LOG")"
unset TMUX_FZF_MENU_USAGE

# --- 13. the sidebar watch prints the notice, and nothing without it -------
record_done
"$HUB" sidebar sidebar-watch > "$SANDBOX/watch.out" 2>/dev/null &
wpid=$!
sleep 1.5
kill "$wpid" 2>/dev/null
wait "$wpid" 2>/dev/null
out="$(cat "$SANDBOX/watch.out")"
assert_contains "the watch prints the notice line" "✓ claude in dev finished" "$out"
assert_contains "the notice carries the detail" "good result" "$out"
case "$out" in
    *$'prefix d\n✓'*) TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the notice rides under the header" ;;
    *)
        TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the notice is not under the header: $(printf '%q' "$out" | head -c 300)" ;;
esac
# no entry: the watch prints no notice at all
"$HUB" inbox clear all >/dev/null 2>&1
"$HUB" sidebar sidebar-watch > "$SANDBOX/watch2.out" 2>/dev/null &
wpid=$!
sleep 1.5
kill "$wpid" 2>/dev/null
wait "$wpid" 2>/dev/null
case "$(cat "$SANDBOX/watch2.out")" in
    *finished*) TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL an empty inbox still printed a notice" ;;
    *)          TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   an empty inbox prints no notice" ;;
esac

finish "unread-completion inbox"