#!/usr/bin/env bash
# Spinner vocabulary and animation. The capture heuristic is only as good as
# its frame list: an agent pane running a turn whose footer spinner shows a
# braille frame the vocabulary misses reads as not running (idle in the old
# tree, done/ready in the current one). The tests rotate a pane through the
# full omp frame set (⠇⠋⠙⠸⡆⢰⣄⣠) and the plugin's own spinner frames, and
# check the frozen-frame demotion still holds, plus the current-pane
# annotation animates on the tick.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

sep=$'\x1f'
stub_tmux
export HOME="$SANDBOX"
export TMUX_FZF_DIR="$REPO_ROOT"
export TMUX_FZF_PANE_CACHE="$SANDBOX/pc"
export TMUX_FZF_MRU=0
mkdir -p "$TMUX_FZF_PANE_CACHE"

# Wrap the stub tmux: capture-pane for %5 (the node→claude agent) returns the
# next frame of a cycle on every capture, so the renderer's two-sample check
# sees a rotating spinner; everything else falls through to the fixture.
mv "$STUB_BIN/tmux" "$STUB_BIN/tmux.real"
cat > "$STUB_BIN/tmux" <<EOF
#!/usr/bin/env bash
if [ "\$1" = capture-pane ] && printf '%s' "\$*" | grep -q -- '-t %5'; then
    c=0
    [ -f "$SANDBOX/.spinc" ] && c=\$(<"$SANDBOX/.spinc")
    read -r -a frames <<< "\${STUB_FRAMES:-⠇ ⠋ ⠙ ⠸ ⡆ ⢰ ⣄ ⣠}"
    n=\${#frames[@]}
    idx=\$(( c % n ))
    printf '╭── %s 12s │ \${STUB_BUSY_TAIL:-proj}\n' "\${frames[\$idx]}"
    echo \$(( c + 1 )) > "$SANDBOX/.spinc"
    exit 0
fi
exec "$STUB_BIN/tmux.real" "\$@"
EOF
chmod +x "$STUB_BIN/tmux"

state_of() { # state_of <pane-id> — the pane's state from the agents contract
    "$REPO_ROOT/scripts/.pane-render" agents 2>/dev/null |
        awk -F"$sep" -v p="$1" '$1 == p { print $5 }'
}

# 1. every omp spinner frame reads running: each iteration starts cold, so
# the one-shot re-sample sees the rotation between the two captures and the
# frame reads running
prevc=0
for start in 0 1 2 3 4 5 6 7; do
    echo "$start" > "$SANDBOX/.spinc"
    rm -rf "$XDG_CACHE_HOME/tmux-fzf/cap"
    st=$(state_of %5)
    if [ "$st" = "running" ]; then
        prevc=$((prevc + 1))
    else
        TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL omp frame start=$start read '$st' instead of running"
    fi
done
if [ "$prevc" -eq 8 ]; then
    TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   every omp spinner frame reads running"
else
    echo "  ($prevc of 8 omp spinner frames read running)"
fi

# 2. every frame of the plugin's own spinner cycle too (⣏⣧⣦⣤ were missing)
export STUB_FRAMES="⣽ ⣾ ⣻ ⣟ ⣏ ⣧ ⣦ ⣤"
prevc=0
for start in 0 1 2 3 4 5 6 7; do
    echo "$start" > "$SANDBOX/.spinc"
    rm -rf "$XDG_CACHE_HOME/tmux-fzf/cap"
    st=$(state_of %5)
    if [ "$st" = "running" ]; then prevc=$((prevc + 1)); else
        TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL spinner frame start=$start read '$st' instead of running"
    fi
done
if [ "$prevc" -eq 8 ]; then
    TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   every plugin spinner frame reads running"
else
    echo "  ($prevc of 8 plugin spinner frames read running)"
fi

# 3. a frame that does not move between captures is still a frozen remnant:
#    it must NOT read running. With a fresh last-output time it is done; with
#    an old one it ages out to ready. The persistent capture sample from the
#    loop above holds a different frame — which would prove rotation between
#    two refreshes — so drop it first: this phase starts with no history.
#    The first refresh after the drop re-samples inside the snapshot: the
#    identical re-capture is the frozen remnant, so the pane reads done on
#    the spot. Age the stored sample into the trusted window and the frozen
#    frame is still demoted, without a re-sample.
rm -rf "$XDG_CACHE_HOME/tmux-fzf/cap"
export STUB_FRAMES="⣠ ⣠ ⣠ ⣠"
echo 0 > "$SANDBOX/.spinc"
st=$(STUB_LAST_OUT_5=$(date +%s) state_of %5)
assert_eq "a cold frozen spinner resolves to done on the first refresh" "done" "$st"
age_cap_sample "$XDG_CACHE_HOME/tmux-fzf/cap/%5" 5
st=$(STUB_LAST_OUT_5=$(date +%s) state_of %5)
assert_eq "a frozen omp spinner frame is demoted to done" "done" "$st"
age_cap_sample "$XDG_CACHE_HOME/tmux-fzf/cap/%5" 5
st=$(STUB_LAST_OUT_5=$(( $(date +%s) - 120 )) state_of %5)
assert_eq "an aged frozen spinner frame reads ready" "ready" "$st"
unset STUB_FRAMES STUB_LAST_OUT_5

# 4. a rotating omp spinner on the CURRENT pane is annotated as running and
#    the tick advances the glyph — the animation the picker shows while open.
echo 0 > "$SANDBOX/.spinc"
export STUB_CURRENT="ops:0.1"
export TMUX_FZF_PANE_CACHE="$SANDBOX/pc2"
mkdir -p "$TMUX_FZF_PANE_CACHE"
"$REPO_ROOT/scripts/.pane-render" refresh >/dev/null 2>&1
line=$("$REPO_ROOT/scripts/.pane-render" auto "" 2>/dev/null | grep '●.*claude' | head -1)
if [[ "$line" == *"$(printf '\033[1;33m⣽\033[0m')"* ]]; then
    TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   current running pane annotation shows the busy glyph"
else
    TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL current running pane annotation lacks the busy glyph"
    echo "         line: $(printf '%q' "$line" | head -c 300)"
fi
ticked=$("$REPO_ROOT/scripts/.pane-render" tick "" 2>/dev/null | grep '●.*claude' | head -1)
if [[ "$ticked" == *"$(printf '\033[1;33m⣾\033[0m')"* ]]; then
    TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the tick advances the annotation spinner frame"
else
    TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the annotation spinner did not advance"
    echo "         line: $(printf '%q' "$ticked" | head -c 300)"
fi
unset STUB_CURRENT

finish "spinner.t.sh"
