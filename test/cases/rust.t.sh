#!/usr/bin/env bash
# The rust migration contract: every computation that moved into
# rust/tmfzf-board must stay byte-identical to its awk original, and the awk
# path must still work when TMUX_FZF_NO_RUST=1 forces the fallback. Also runs
# the crate's own unit tests when cargo is available.
# lib.sh scrubs HOME for hermeticity; cargo needs the real one (registry,
# config) to run the crate's tests, so capture it before the scrub.
REAL_HOME="$HOME"
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

bin="$REPO_ROOT/rust/tmfzf-board/target/release/tmfzf-board"
# the hermetic HOME has no installed plugin copy: point the binary's contract
# reader at the repo itself
export TMUX_FZF_DIR="$REPO_ROOT"
if [ ! -x "$bin" ]; then
    echo "  skip: rust board not built (cargo build --release in rust/tmfzf-board)"
    finish "rust migration (skipped, binary absent)"
    exit 0
fi

# the live server's own state flips under the case (the pane running the case
# is busy), so every check here runs against the stub server: one fixed pane
# set, one fixed capture, no retry luck needed
stub_tmux
export STUB_TMUX_LOG="$SANDBOX/tmux.log"

# The state inference can flip between two live calls, so the pair asserts
# retry until both sides observe the same snapshot before comparing.
assert_pair() { # assert_pair <name> <cmd-a> <cmd-b>
    local a b i
    for i in 1 2 3; do
        a="$(eval "$2" 2>/dev/null || true)"
        b="$(eval "$3" 2>/dev/null || true)"
        [ "$a" = "$b" ] && break
    done
    assert_eq "$1" "$a" "$b"
}

# 1. the status segment: byte-identical to .pane-render status, default and
#    re-skinned (the re-skinable table resolves the same way in both halves)
assert_pair "segment matches the awk renderer" \
    "scripts/.pane-render status" "$bin segment"
export TMUX_FZF_GLYPH_READY='·' TMUX_FZF_COLOR_ASK='#ff5555'
assert_pair "segment matches under re-skin overrides" \
    "scripts/.pane-render status" "$bin segment"
unset TMUX_FZF_GLYPH_READY TMUX_FZF_COLOR_ASK

# 1b. a published detail rides the segment in both halves: the leading
#     agent's detail follows the counts, cut to the display width alike
mkdir -p "$HOME/.cache/tmux-agent-status/panes"
cutw=$(printf 'w%.0s' $(seq 1 40))
printf "working"$'\x1f'"%s\n" "$(printf 'w%.0s' $(seq 1 50))" \
    > "$HOME/.cache/tmux-agent-status/panes/dev_%3.status"
seg="$(scripts/.pane-render status 2>/dev/null)"
assert_contains "the segment carries the cut published detail" \
    "$(printf '\033[2m%s…\033[0m' "$cutw")" "$seg"
assert_pair "segment carries the detail in both halves" \
    "scripts/.pane-render status" "$bin segment"
rm -f "$HOME/.cache/tmux-agent-status/panes/dev_%3.status"

# 2. the status segment honours TMUX_FZF_NO_RUST by falling back to awk, and
#    the fallback output is the same contract
: > "$SANDBOX/tmux.log"
assert_pair "NO_RUST fallback renders the same segment" \
    "TMUX_FZF_NO_RUST=1 scripts/.status" "scripts/.status"

# 3. the quota report: rust parsers vs the awk parsers, both response shapes
mkdir -p "$HOME/.claude"
cat > "$HOME/.claude/.credentials.json" <<'CREDS'
{"claudeAiOauth":{"accessToken":"sk-ant-oat-test","subscriptionType":"max"}}
CREDS
cat > "$SANDBOX/claude-usage.json" <<'USAGE'
{"five_hour":{"utilization":42.0,"resets_at":"2026-12-25T18:40:00.512000+00:00"},
 "limits":[{"kind":"session","group":"session","percent":3,"resets_at":"2026-12-25T18:40:00.512000+00:00","scope":null},
           {"kind":"weekly","group":"weekly","percent":20.5,"resets_at":null},
           {"kind":"weekly_model","group":"weekly","percent":41,"resets_at":"2026-12-27T09:00:00+00:00","scope":{"model":{"id":"claude-opus-4","display_name":"Opus"}}}],
 "extra_usage":{"is_enabled":false}}
USAGE
cat > "$STUB_BIN/curl" <<CURL
#!/usr/bin/env bash
printf '%s\n%s\n' "\$(cat "$SANDBOX/claude-usage.json")" "\${STUB_CURL_CODE:-200}"
CURL
chmod +x "$STUB_BIN/curl"
a="$(scripts/quota.sh --report 2>/dev/null || true)"
b="$(TMUX_FZF_NO_RUST=1 scripts/quota.sh --report 2>/dev/null || true)"
assert_eq "quota report: rust parsers match awk on limits[]" "$a" "$b"
assert_contains "the limits[] lines are the real ones" "claude — max weekly_model · Opus 41%" "$a"

cat > "$SANDBOX/claude-usage.json" <<'USAGE'
{"five_hour":{"utilization":42.0,"resets_at":"2026-12-25T18:40:00+00:00"},
 "seven_day":{"utilization":8.0,"resets_at":"2026-12-27T09:00:00+00:00"}}
USAGE
a="$(scripts/quota.sh --report 2>/dev/null || true)"
b="$(TMUX_FZF_NO_RUST=1 scripts/quota.sh --report 2>/dev/null || true)"
assert_eq "quota report: rust parsers match awk on fixed fields" "$a" "$b"

# 4. the plain status summary counts the same agents the contract lists
agents="$(scripts/.pane-render agents 2>/dev/null || true)"
# the state inference can flip between two live calls; pin both sides to one
# captured snapshot via the binary's snapshot knob
printf '%s\n' "$agents" > "$SANDBOX/agents.snapshot"
export TMUX_FZF_AGENTS_SNAPSHOT="$SANDBOX/agents.snapshot"
# $'\x1f' expanded by the shell: BSD awk does not understand \x escapes in -F
exp="$(printf '%s' "$agents" | awk -F $'\x1f' '
    $5 == "stuck" { s++ } $5 == "running" { r++ } $5 == "ask" { a++ } $5 == "ready" { i++ }
    END { printf "%d stuck  %d running  %d asking  %d ready", s, r, a, i }')"
got="$("$bin" status 2>/dev/null | head -1)"
unset TMUX_FZF_AGENTS_SNAPSHOT
assert_eq "status summary counts the contract" "$exp" "$got"

# 5. compute_snapshot parity: the rust snapshot fills the same globals the
#    bash body does — snapdump dumps them in a stable shape for comparison.
#    Run the awk side first: it populates the git cache and the wait-expiry
#    cleanup, and the rust side must read the same state back.
# two live calls can straddle an agent state flip (a pane going busy between
# them); retry the pair until it lands on one stable state
# The stub stamps the frozen-spinner pane with the current epoch; pinned here
# so the two snapshots taken a second apart compare byte for byte (field 13
# included, still inside the done window so both halves resolve it the same).
export STUB_LAST_OUT=$(( $(date +%s) - 30 ))
for attempt in 1 2 3 4 5; do
    a="$(TMUX_FZF_NO_RUST=1 "$REPO_ROOT/scripts/.pane-render" snapdump 2>/dev/null || true)"
    b="$("$REPO_ROOT/scripts/.pane-render" snapdump 2>/dev/null || true)"
    [ "$a" = "$b" ] && break
done
assert_eq "snapshot parity rust vs awk" "$a" "$b"
unset STUB_LAST_OUT

# 6. the previewer folds long lines to the window width instead of clipping:
#    nothing is cut away (the first and last tokens survive) and no line is
#    wider than the fold width
cat > "$STUB_BIN/tmux" <<'STUB'
#!/usr/bin/env bash
case "$1" in
    capture-pane)
        printf 'start %s end\n' "$(seq -s x 200 | tr -d '\n')"
        ;;
esac
STUB
chmod +x "$STUB_BIN/tmux"
pv="$(TMUX_FZF_PREVIEW_WIDTH=40 "$bin" preview '%9')"
pv_max="$(printf '%s' "$pv" | sed 's/\x1b\[[0-9;]*m//g' |
    awk '{ if (length($0) > m) m = length($0) } END { print m }')"
assert_eq "preview wraps to the fold width" "40" "$pv_max"
case "$pv" in
    *start*end*) ok=1 ;;
    *) ok= ;;
esac
assert_eq "preview folds without clipping" "1" "$ok"

# 7. the crate's own unit tests, when cargo is available
if command -v cargo >/dev/null 2>&1; then
    # cargo -q ends its output with a blank line; pin the result line itself
    out="$(cd "$REPO_ROOT/rust/tmfzf-board" && HOME="$REAL_HOME" cargo test -q 2>&1 |
        grep 'test result:' | tail -1)"
    assert_contains "crate unit tests pass" "test result: ok" "$out"
fi

finish "rust migration"