#!/usr/bin/env bash
# The AgentsTmux port: a re-skinable indicator vocabulary (glyph and color per
# state), the attention blink riding the animation tick, the git branch/dirty
# badge on pane rows, and the plan-quota menu header. Stubbed tmux, curl and
# fzf: no live server, no network.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

sep=$'\x1f'
stub_tmux

# --- re-skinable vocabulary --------------------------------------------------
# The ready glyph and color come from the environment; the override reaches
# every rendered row and survives a serve from the cache.
export TMUX_FZF_PANE_CACHE="$SANDBOX/pc"
mkdir -p "$TMUX_FZF_PANE_CACHE"
out=$(TMUX_FZF_GLYPH_READY='!' TMUX_FZF_COLOR_READY='#00ff00' \
    "$REPO_ROOT/scripts/.pane-render" refresh 2>/dev/null)
assert_contains "glyph override reaches the ready row" "claude $(printf '\033[38;2;0;255;0m')!" "$out"
assert_contains "hex color override reaches the escape" "$(printf '\033[38;2;0;255;0m')" "$out"
# the cache replays the whole first render, overrides included
out=$(TMUX_FZF_GLYPH_READY='!' "$REPO_ROOT/scripts/.pane-render" auto "" 2>/dev/null)
assert_contains "the override survives a cached serve" "claude $(printf '\033[38;2;0;255;0m')!" "$out"
# the renamed state is READY only: the old IDLE variables no longer skin anything
out=$(TMUX_FZF_GLYPH_IDLE='!' TMUX_FZF_COLOR_IDLE='#ff0000' \
    "$REPO_ROOT/scripts/.pane-render" refresh 2>/dev/null)
assert_contains "the ready row keeps the built-in glyph when the old IDLE var is set" \
    "claude $(printf '\033[32m󰺃\033[0m')" "$out"
case "$out" in
    *"$(printf '\033[38;2;255;0;0m')"*) TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the old IDLE color still paints a row" ;;
    *) TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the removed IDLE variable is ignored" ;;
esac

# --- attention blink ---------------------------------------------------------
# An ask pane pulses between the bold and the dim attention color: the tick
# swaps the color on odd frames and back on even ones, from the cache alone.
export HOME="$SANDBOX"
TAS="$SANDBOX/.cache/tmux-agent-status"
mkdir -p "$TAS/panes"
: > "$TAS/panes/dev_%0.agent"
printf 'ask\n' > "$TAS/panes/dev_%0.status"
rm -rf "$TMUX_FZF_PANE_CACHE"; mkdir -p "$TMUX_FZF_PANE_CACHE"   # fresh spin counter
bold=$(printf '\033[1;31m󱠢')
dim=$(printf '\033[2;31m󱠢')
r1=$("$REPO_ROOT/scripts/.pane-render" refresh 2>/dev/null)
if [[ "$r1" == *"$bold"* ]]; then
    TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   ask state renders the bold glyph"
else
    TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL ask state lost the bold glyph"
fi
t1=$("$REPO_ROOT/scripts/.pane-render" tick "" 2>/dev/null)
if [[ "$t1" == *"$dim"* ]]; then
    TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   a tick pulses the attention color"
else
    TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the tick did not pulse the attention color"
fi
t2=$("$REPO_ROOT/scripts/.pane-render" tick "" 2>/dev/null)
if [[ "$t2" == *"$bold"* ]]; then
    TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the pulse returns to the bold glyph"
else
    TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the pulse never returned"
fi
# the legend names the ask state "needs you" (the wire name stays ask), and
# TMUX_FZF_GLYPH_ASK still re-skins the glyph wherever it is drawn
hdr=$("$REPO_ROOT/scripts/.pane-render" header 2>/dev/null)
assert_contains "the legend labels the ask state needs you" \
    "$(printf '\033[1;31m')󱠢$(printf '\033[0m') needs you" "$hdr"
out=$(TMUX_FZF_GLYPH_ASK='*' "$REPO_ROOT/scripts/.pane-render" refresh 2>/dev/null)
case "$out" in
    *$'\033[1;31m*'* | *$'\033[2;31m*'*)
        TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   TMUX_FZF_GLYPH_ASK re-skins the ask glyph" ;;
    *)
        TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL TMUX_FZF_GLYPH_ASK did not re-skin the ask glyph" ;;
esac
rm -rf "$TAS"

# --- git branch and dirty badge ----------------------------------------------
repo="$SANDBOX/repo"
mkdir -p "$repo"
git -C "$repo" init -q
git -C "$repo" config user.email t@example.com
git -C "$repo" config user.name tester
echo one > "$repo/f.txt"
git -C "$repo" add f.txt
git -C "$repo" commit -qm one
echo two >> "$repo/f.txt"
branch=$(git -C "$repo" rev-parse --abbrev-ref HEAD)
brk_esc=$(printf '\033[2m')
dirty_esc=$(printf '\033[33m')
export STUB_GIT_PATH="$repo"
# the badge cache is persistent (the user cache dir): clear it with the
# per-picker cache so each phase queries git fresh
rm -rf "$TMUX_FZF_PANE_CACHE" "$XDG_CACHE_HOME/tmux-fzf/git"; mkdir -p "$TMUX_FZF_PANE_CACHE"
out=$("$REPO_ROOT/scripts/.pane-render" refresh 2>/dev/null)
assert_contains "branch badge on the repo pane" "$brk_esc⎇$branch" "$out"
assert_contains "dirty marker on the modified pane" "$dirty_esc±" "$out"
printf '%s\n' "$out" | grep 'htop' | grep -q '⎇' \
    && { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL a non-repo pane got a branch badge"; } \
    || { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   non-repo panes carry no badge"; }
# a clean work tree keeps the branch and drops the dirty marker
git -C "$repo" commit -qam two
rm -rf "$TMUX_FZF_PANE_CACHE" "$XDG_CACHE_HOME/tmux-fzf/git"; mkdir -p "$TMUX_FZF_PANE_CACHE"
out=$("$REPO_ROOT/scripts/.pane-render" refresh 2>/dev/null)
assert_contains "a clean tree still shows the branch" "$brk_esc⎇$branch" "$out"
printf '%s\n' "$out" | grep -q '±' \
    && { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the dirty marker outlived the edit"; } \
    || { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   a clean tree drops the dirty marker"; }

# --- plan-quota menu header ---------------------------------------------------
mkdir -p "$HOME/.claude"
cat > "$HOME/.claude/.credentials.json" <<'CREDS'
{"claudeAiOauth":{"accessToken":"sk-ant-oat-test","subscriptionType":"max"}}
CREDS
cat > "$SANDBOX/claude-usage.json" <<'USAGE'
{"limits":[{"kind":"session","group":"session","percent":3,"resets_at":null,"scope":null},
           {"kind":"weekly","group":"weekly","percent":20.5,"resets_at":null,"scope":null}]}
USAGE
cat > "$STUB_BIN/curl" <<CURL
#!/usr/bin/env bash
printf '%s\n%s\n' "\$(cat "$SANDBOX/claude-usage.json")" "\${STUB_CURL_CODE:-200}"
CURL
chmod +x "$STUB_BIN/curl"
stub_fzf_pick "$SANDBOX/fzf-dump-h"
"$REPO_ROOT/main.sh" >/dev/null 2>&1
dump=$(cat "$SANDBOX/fzf-dump-h")
assert_contains "the menu header carries the quota line" "claude — max session 3%" "$dump"
# nobody logged in: the report says so, the header drops the line and fzf
# gets no header at all — the menu stays clean on an agent-less machine
rm "$HOME/.claude/.credentials.json"
stub_fzf_pick "$SANDBOX/fzf-dump-h2"
"$REPO_ROOT/main.sh" >/dev/null 2>&1
sed -n '/== ARGV/,/== ENV/p' "$SANDBOX/fzf-dump-h2" | grep -q -- '--header' \
    && { TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL an agent-less machine still gets a header"; } \
    || { TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   an agent-less machine gets no header"; }

finish "ui.t.sh"