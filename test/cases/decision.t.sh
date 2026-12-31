#!/usr/bin/env bash
# Structured decisions (P0-10A): a fresh `.decision` JSON sidecar beside a
# pane's tmux-agent-status files ({"id","question","options":[{"label","send"}],
# "risk"}) reads as the needs-you state with the question as detail in both
# halves, outranks the status sidecar, is pinned by snooze and cleared by ack
# while staying listed; agent-hub.sh decision list|show|answer|clear routes
# the answer (send text + Enter, decisions.log, ack, remove), and the
# `decisions` picker answers through it.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

stub_tmux
export HOME="$SANDBOX"   # sidecars live under $HOME/.cache/tmux-agent-status
export STUB_TMUX_LOG="$SANDBOX/tmux.log"
PR="$REPO_ROOT/scripts/.pane-render"
HUB="$REPO_ROOT/scripts/agent-hub.sh"
SCAN="$REPO_ROOT/scripts/.decision-scan"
TAS="$HOME/.cache/tmux-agent-status/panes"
CACHE="$XDG_CACHE_HOME/tmux-fzf"
US=$(printf '\037')
sep=$US
export TMUX_FZF_PANE_CACHE="$SANDBOX/pc"
mkdir -p "$TAS" "$TMUX_FZF_PANE_CACHE"

portable_ago() { # portable_ago <seconds>
    if date -v-1S +%Y >/dev/null 2>&1; then
        date -v-"$1"S +%Y%m%d%H%M.%S
    else
        date -d "$1 seconds ago" +%Y%m%d%H%M.%S
    fi
}

dec_reset() { # clean the decision/sidecar/ack cache
    rm -f "$TAS"/*.decision "$TAS"/*.status "$CACHE/decisions.log" "$CACHE/snoozes.json"
    rm -rf "$CACHE/ack" "$TMUX_FZF_PANE_CACHE"
    mkdir -p "$TMUX_FZF_PANE_CACHE"
}

field_of() { # field_of <pane> <field> <bash|rust>
    local pane="$1" f="$2" kind="$3"
    if [ "$kind" = bash ]; then
        TMUX_FZF_NO_RUST=1 "$PR" agents 2>/dev/null |
            awk -F"$sep" -v p="$pane" -v f="$f" '$1 == p { print $f; exit }'
    else
        "$PR" agents 2>/dev/null |
            awk -F"$sep" -v p="$pane" -v f="$f" '$1 == p { print $f; exit }'
    fi
}

write_dec() { # write_dec <file> <json>
    printf '%s\n' "$2" > "$1"
}

# --- 1. the scanner: fields, defaults, escapes, invalid shapes -------------
dec_reset
write_dec "$TAS/dev_%3.decision" \
    '{"id":"d1","question":"Push to main?","risk":"high","options":[{"label":"Yes","send":"y"},{"label":"Open PR"}]}'
scan="$("$SCAN" "$TAS/dev_%3.decision")"
assert_eq "scanner: id, question, risk, label/send pairs (send defaults to label)" \
    "d1${US}Push to main?${US}high${US}Yes${US}y${US}Open PR${US}Open PR" "$scan"
write_dec "$TAS/dev_%3.decision" '{"question":"Q?","options":[{"label":"A"}]}'
assert_eq "scanner: risk defaults to medium and send to the label" \
    "${US}Q?${US}medium${US}A${US}A" "$("$SCAN" "$TAS/dev_%3.decision")"
write_dec "$TAS/dev_%3.decision" '{"question":"Bad risk?","risk":"weird","options":[{"label":"A"}]}'
assert_contains "scanner: unknown risk becomes medium" "${US}medium${US}" "$("$SCAN" "$TAS/dev_%3.decision")"
write_dec "$TAS/dev_%3.decision" '{"id":"x","question":"Use \"quotes\"?","options":[{"label":"a\\b","send":"s"}]}'
assert_contains "scanner: escapes resolve" "Use \"quotes\"?${US}medium${US}a\\b${US}s" "$("$SCAN" "$TAS/dev_%3.decision")"
for bad in '' '{"question":"","options":[{"label":"A"}]}' '{"question":"Q","options":[]}' '{"question":"Q","'; do
    write_dec "$TAS/dev_%3.decision" "$bad"
    if "$SCAN" "$TAS/dev_%3.decision" >/dev/null 2>&1; then
        TESTS_FAIL=$((TESTS_FAIL + 1)); echo "  FAIL the scanner accepted: $bad"
    else
        TESTS_PASS=$((TESTS_PASS + 1)); echo "  ok   the scanner rejects a malformed decision"
    fi
done

# --- 2. snapshot: a valid decision -> ask with the question as detail, in
# both halves, byte-parity, and it beats a done sidecar ---------------------
dec_reset
write_dec "$TAS/dev_%3.decision" \
    '{"id":"d1","question":"Push to main?","risk":"high","options":[{"label":"Yes","send":"y"},{"label":"Open PR"}]}'
for kind in bash rust; do
    assert_eq "decision reads as ask [$kind]" "ask" "$(field_of %3 5 "$kind")"
    assert_eq "the question is the published detail [$kind]" "Push to main?" "$(field_of %3 9 "$kind")"
done
a="$(TMUX_FZF_NO_RUST=1 "$PR" agents 2>/dev/null)"
b="$("$PR" agents 2>/dev/null)"
assert_eq "decision snapshot parity bash vs rust" "$a" "$b"
seg_out="$(TMUX_FZF_NO_RUST=1 "$PR" status 2>/dev/null)"
case "$seg_out" in
    *"󱠢 1"*) TESTS_PASS=$((TESTS_PASS + 1)); echo "  ok   the segment counts it as needs you" ;;
    *) TESTS_FAIL=$((TESTS_FAIL + 1)); echo "  FAIL the segment does not count the decision ($seg_out)" ;;
esac
# decision outranks a fresh done sidecar
printf "done${US}all good\n" > "$TAS/dev_%3.status"
assert_eq "the decision outranks a done sidecar [bash]" "ask" "$(field_of %3 5 bash)"
assert_eq "the decision outranks a done sidecar [rust]" "ask" "$(field_of %3 5 rust)"
assert_eq "the question still wins as detail [rust]" "Push to main?" "$(field_of %3 9 rust)"

# --- 3. malformed / stale decision files are ignored -----------------------
dec_reset
printf 'working\n' > "$TAS/dev_%3.status"
write_dec "$TAS/dev_%3.decision" '{"question":"","options":[{"label":"A"}]}'
assert_eq "a malformed decision is ignored [bash]" "running" "$(field_of %3 5 bash)"
assert_eq "a malformed decision is ignored [rust]" "running" "$(field_of %3 5 rust)"
dec_reset
printf 'working\n' > "$TAS/dev_%3.status"
write_dec "$TAS/dev_%3.decision" \
    '{"id":"d1","question":"Old?","risk":"low","options":[{"label":"Yes","send":"y"}]}'
touch -t "$(portable_ago 7200)" "$TAS/dev_%3.decision"
assert_eq "a stale decision is ignored [bash]" "running" "$(field_of %3 5 bash)"
assert_eq "a stale decision is ignored [rust]" "running" "$(field_of %3 5 rust)"

# --- 4. snooze pins a snoozed session to parked; the decision stays listed --
dec_reset
write_dec "$TAS/dev_%3.decision" \
    '{"id":"d1","question":"Push to main?","risk":"high","options":[{"label":"Yes","send":"y"},{"label":"Open PR"}]}'
"$PR" snooze dev >/dev/null 2>&1
assert_eq "a snoozed pane reads parked [bash]" "parked" "$(field_of %3 5 bash)"
assert_eq "a snoozed pane reads parked [rust]" "parked" "$(field_of %3 5 rust)"
assert_contains "the snoozed decision is still listed" "%3${US}d1${US}high${US}Push to main?" \
    "$("$HUB" decision list 2>/dev/null)"
"$PR" snooze dev wake >/dev/null 2>&1

# --- 5. ack newer than the decision mtime downgrades the attention, the
# decision stays listed ------------------------------------------------------
dec_reset
write_dec "$TAS/dev_%3.decision" \
    '{"id":"d1","question":"Push to main?","risk":"high","options":[{"label":"Yes","send":"y"},{"label":"Open PR"}]}'
mkdir -p "$CACHE/ack"
printf '%s\n' "$(( $(date +%s) + 10 ))" > "$CACHE/ack/%3"
assert_eq "an ack after the decision reads ready [bash]" "ready" "$(field_of %3 5 bash)"
assert_eq "an ack after the decision reads ready [rust]" "ready" "$(field_of %3 5 rust)"
assert_eq "the acked decision drops its detail [bash]" "" "$(field_of %3 9 bash)"
assert_contains "the acked decision is still listed" "%3${US}d1${US}" "$("$HUB" decision list 2>/dev/null)"

# --- 6. CLI: list, show, answer, clear --------------------------------------
dec_reset
write_dec "$TAS/dev_%3.decision" \
    '{"id":"d1","question":"Push to main?","risk":"high","options":[{"label":"Yes","send":"y"},{"label":"Open PR"}]}'
assert_eq "decision list prints the row" "%3${US}d1${US}high${US}Push to main?" "$("$HUB" decision list 2>/dev/null)"
show="$("$HUB" decision show %3 2>/dev/null)"
assert_contains "show names the question" "question: Push to main?" "$show"
assert_contains "show names the risk" "risk: high" "$show"
assert_contains "show numbers option 1 with its send text" "1) Yes -> y" "$show"
assert_contains "show numbers option 2 without a duplicate send" "2) Open PR" "$show"

: > "$STUB_TMUX_LOG"
out="$("$HUB" decision answer %3 2 2>/dev/null)"; rc=$?
assert_eq "answer exits 0" "0" "$rc"
assert_eq "answer echoes the chosen label" "Open PR" "$out"
assert_contains "answer sends the option text" "send-keys -t %3 -l -- Open PR" "$(cat "$STUB_TMUX_LOG")"
assert_contains "answer presses Enter" "send-keys -t %3 Enter" "$(cat "$STUB_TMUX_LOG")"
[ ! -f "$TAS/dev_%3.decision" ] \
    && { TESTS_PASS=$((TESTS_PASS + 1)); echo "  ok   answer removes the decision file"; } \
    || { TESTS_FAIL=$((TESTS_FAIL + 1)); echo "  FAIL answer left the decision file"; }
[ -f "$CACHE/ack/%3" ] \
    && { TESTS_PASS=$((TESTS_PASS + 1)); echo "  ok   answer writes an ack"; } \
    || { TESTS_FAIL=$((TESTS_FAIL + 1)); echo "  FAIL answer wrote no ack"; }
assert_contains "answer logs the decision" "Open PR" "$(cat "$CACHE/decisions.log" 2>/dev/null)"
assert_contains "the log line carries the id and risk" "d1${US}high" "$(cat "$CACHE/decisions.log" 2>/dev/null)"

# out of range / unknown pane: non-zero, nothing sent
dec_reset
write_dec "$TAS/dev_%3.decision" \
    '{"id":"d1","question":"Push to main?","risk":"low","options":[{"label":"Yes","send":"y"}]}'
: > "$STUB_TMUX_LOG"
"$HUB" decision answer %3 3 >/dev/null 2>&1; rc=$?
[ "$rc" -ne 0 ] \
    && { TESTS_PASS=$((TESTS_PASS + 1)); echo "  ok   an out-of-range option is refused"; } \
    || { TESTS_FAIL=$((TESTS_FAIL + 1)); echo "  FAIL an out-of-range option was accepted"; }
grep -q "send-keys" "$STUB_TMUX_LOG" \
    && { TESTS_FAIL=$((TESTS_FAIL + 1)); echo "  FAIL an out-of-range answer typed something"; } \
    || { TESTS_PASS=$((TESTS_PASS + 1)); echo "  ok   an out-of-range answer types nothing"; }
"$HUB" decision answer %9 1 >/dev/null 2>&1; rc=$?
[ "$rc" -ne 0 ] \
    && { TESTS_PASS=$((TESTS_PASS + 1)); echo "  ok   an unknown pane is refused"; } \
    || { TESTS_FAIL=$((TESTS_FAIL + 1)); echo "  FAIL an unknown pane was accepted"; }
"$HUB" decision clear %3 >/dev/null 2>&1
[ ! -f "$TAS/dev_%3.decision" ] \
    && { TESTS_PASS=$((TESTS_PASS + 1)); echo "  ok   clear removes the decision without sending"; } \
    || { TESTS_FAIL=$((TESTS_FAIL + 1)); echo "  FAIL clear left the decision file"; }

# --- 7. the picker (scripts/decisions.sh) with a two-call fzf stub ----------
dec_reset
write_dec "$TAS/dev_%3.decision" \
    '{"id":"d1","question":"Push to main?","risk":"high","options":[{"label":"Yes","send":"y"},{"label":"Open PR"}]}'
cat > "$STUB_BIN/fzf" <<'STUB'
#!/usr/bin/env bash
case "$1" in --version) echo "${STUB_FZF_VERSION:-0.76.0} (stub)"; exit 0 ;; esac
n=0
[ -f "$STUB_FZF_CTR" ] && n=$(cat "$STUB_FZF_CTR")
printf '%s\n' "$*" > "$STUB_FZF_TMP.args.$n"
cat > "$STUB_FZF_TMP.in.$n"
if [ "$n" = 0 ]; then
    sed -n "${STUB_PICK1:-1}p" "$STUB_FZF_TMP.in.$n"
else
    sed -n "${STUB_PICK2:-1}p" "$STUB_FZF_TMP.in.$n"
fi
echo $((n + 1)) > "$STUB_FZF_CTR"
STUB
chmod +x "$STUB_BIN/fzf"
export STUB_FZF_CTR="$SANDBOX/fzf.ctr" STUB_FZF_TMP="$SANDBOX/fzf.tmp"

rm -f "$STUB_FZF_CTR"
: > "$STUB_TMUX_LOG"
STUB_PICK1=1 STUB_PICK2=2 "$REPO_ROOT/scripts/decisions.sh" >/dev/null 2>&1
assert_contains "the picker answers the chosen option" "send-keys -t %3 -l -- Open PR" "$(cat "$STUB_TMUX_LOG")"
[ ! -f "$TAS/dev_%3.decision" ] \
    && { TESTS_PASS=$((TESTS_PASS + 1)); echo "  ok   the picker removes the answered decision"; } \
    || { TESTS_FAIL=$((TESTS_FAIL + 1)); echo "  FAIL the picker left the decision file"; }
assert_contains "the second picker header names the risk" "risk: high" "$(cat "$STUB_FZF_TMP.args.1" 2>/dev/null)"

# cancel on the option list sends nothing and keeps the decision
dec_reset
write_dec "$TAS/dev_%3.decision" \
    '{"id":"d1","question":"Push to main?","risk":"high","options":[{"label":"Yes","send":"y"},{"label":"Open PR"}]}'
rm -f "$STUB_FZF_CTR"
: > "$STUB_TMUX_LOG"
STUB_PICK1=1 STUB_PICK2=3 "$REPO_ROOT/scripts/decisions.sh" >/dev/null 2>&1
grep -q "send-keys" "$STUB_TMUX_LOG" \
    && { TESTS_FAIL=$((TESTS_FAIL + 1)); echo "  FAIL a cancelled picker sent something"; } \
    || { TESTS_PASS=$((TESTS_PASS + 1)); echo "  ok   a cancelled option picker sends nothing"; }
[ -f "$TAS/dev_%3.decision" ] \
    && { TESTS_PASS=$((TESTS_PASS + 1)); echo "  ok   a cancelled option picker keeps the decision"; } \
    || { TESTS_FAIL=$((TESTS_FAIL + 1)); echo "  FAIL a cancelled option picker removed the decision"; }

# no decisions: a message, no picker
dec_reset
out="$("$REPO_ROOT/scripts/decisions.sh" 2>/dev/null)"
assert_contains "the empty picker says so" "no open decisions" "$out"

# --- 8. the menu entry sits after inbox, before search ----------------------
export TMUX_FZF_MENU_USAGE=0
stub_fzf_pick "$SANDBOX/fzf-dump-m" 1
"$REPO_ROOT/main.sh" >/dev/null 2>&1
STDIN=$(sed -n '/== STDIN/,$p' "$SANDBOX/fzf-dump-m" | sed 1d)
i_line=$(printf '%s\n' "$STDIN" | grep -n '^inbox' | cut -d: -f1)
d_line=$(printf '%s\n' "$STDIN" | grep -n '^decisions' | cut -d: -f1)
s_line=$(printf '%s\n' "$STDIN" | grep -n '^search' | cut -d: -f1)
case "$i_line$d_line$s_line" in
    '' | *[!0-9]*)
        TESTS_FAIL=$((TESTS_FAIL + 1)); echo "  FAIL the catalog lines are missing ($i_line/$d_line/$s_line)" ;;
    *)
        [ "$i_line" -lt "$d_line" ] && [ "$d_line" -lt "$s_line" ] \
            && { TESTS_PASS=$((TESTS_PASS + 1)); echo "  ok   the menu orders decisions between inbox and search"; } \
            || { TESTS_FAIL=$((TESTS_FAIL + 1)); echo "  FAIL the menu order is wrong ($i_line/$d_line/$s_line)"; } ;;
esac
assert_contains "the decisions entry carries a description" "structured decisions" "$STDIN"
: > "$STUB_TMUX_LOG"
export STUB_FZF_PICK_GREP='^decisions'
"$REPO_ROOT/main.sh" >/dev/null 2>&1
unset STUB_FZF_PICK_GREP
assert_contains "the decisions entry dispatches its picker" "scripts/decisions.sh" "$(cat "$STUB_TMUX_LOG")"
unset TMUX_FZF_MENU_USAGE

finish "decision.t.sh"
