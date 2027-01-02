#!/usr/bin/env bash
# Structural prompt detection: the capture heuristic must match the shape of
# a prompt, not only its phrasing (recon's pane_status, src/session.rs:1124).
# A selection menu ("❯ 1. Yes", "❯2. No") or "Esc to cancel" in any case
# reads ask; a line starting with the activity glyphs ⏺ or · and carrying
# "…" reads busy — and the frozen-spinner demotion still decides running
# vs done for it. Ordinary output (a plain list line, the " · " detail
# separator, a ❯ without digits+period, a glyph without …) flips nothing.
# Every scenario runs through both halves: TMUX_FZF_NO_RUST=1 (bash) and,
# when the binary is built, the rust snapshot.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

sep=$'\x1f'
stub_tmux
export HOME="$SANDBOX"
export TMUX_FZF_DIR="$REPO_ROOT"
export TMUX_FZF_PANE_CACHE="$SANDBOX/pc"
export TMUX_FZF_MRU=0
mkdir -p "$TMUX_FZF_PANE_CACHE" "$SANDBOX/struct"
export STUB_STRUCT_DIR="$SANDBOX/struct"

# Wrap the stub tmux: capture-pane serves per-pane structural fixtures —
# "<id>.txt" static, "<id>.frames" one frame per line cycled through a
# counter (the two-sample check sees motion) — and falls through to the
# stock stub for every pane and command without a fixture.
mv "$STUB_BIN/tmux" "$STUB_BIN/tmux.real"
cat > "$STUB_BIN/tmux" <<EOF
#!/usr/bin/env bash
if [ "\$1" = capture-pane ] && [ -n "\${STUB_STRUCT_DIR:-}" ]; then
    pane=\$(printf '%s' "\$*" | sed -n 's/.*-t \([^ ]*\).*/\1/p')
    if [ -f "\$STUB_STRUCT_DIR/\$pane.frames" ]; then
        n=\$(wc -l < "\$STUB_STRUCT_DIR/\$pane.frames" | tr -d ' ')
        c=0
        [ -f "\$STUB_STRUCT_DIR/\$pane.c" ] && c=\$(<"\$STUB_STRUCT_DIR/\$pane.c")
        sed -n "\$(( c % n + 1 ))p" "\$STUB_STRUCT_DIR/\$pane.frames"
        echo \$(( c + 1 )) > "\$STUB_STRUCT_DIR/\$pane.c"
        exit 0
    fi
    if [ -f "\$STUB_STRUCT_DIR/\$pane.txt" ]; then
        cat "\$STUB_STRUCT_DIR/\$pane.txt"
        exit 0
    fi
fi
exec "$STUB_BIN/tmux.real" "\$@"
EOF
chmod +x "$STUB_BIN/tmux"

state_of() { # state_of <pane-id> — the pane's state from the agents contract
    "$REPO_ROOT/scripts/.pane-render" agents 2>/dev/null |
        awk -F"$sep" -v p="$1" '$1 == p { print $5 }'
}

# check_state <name> <pane> <expected> — every scenario asserts through the
# bash half and, when the binary is built, the rust half.
RUST_BIN="$REPO_ROOT/rust/tmfzf-board/target/release/tmfzf-board"
check_state() {
    local name="$1" pane="$2" want="$3" got
    got="$(TMUX_FZF_NO_RUST=1 state_of "$pane")"
    assert_eq "$name [bash]" "$want" "$got"
    if [ -x "$RUST_BIN" ]; then
        got="$(state_of "$pane")"
        assert_eq "$name [rust]" "$want" "$got"
    fi
}

# reset_fix — a clean slate per scenario: fixtures, the rotation counters,
# and the persistent capture/CPU samples that could prove (or fake) rotation.
reset_fix() {
    rm -f "$SANDBOX/struct"/*.txt "$SANDBOX/struct"/*.frames "$SANDBOX/struct"/*.c
    rm -rf "$XDG_CACHE_HOME/tmux-fzf/cap" "$XDG_CACHE_HOME/tmux-fzf/stuck" \
        "$TMUX_FZF_PANE_CACHE/finished"
}

# 1. a selection menu reads ask: the ❯ N. form, with or without the space
reset_fix
printf 'Select an action:\n\n ❯ 1. Yes\n   2. No\n' > "$SANDBOX/struct/%3.txt"
check_state "a ❯ 1. selection menu reads ask" %3 ask

reset_fix
printf 'Choose one:\n❯2. No\n  1. Yes\n' > "$SANDBOX/struct/%3.txt"
check_state "a ❯2. menu without the space reads ask" %3 ask

# 2. "Esc to cancel" in any case reads ask — both agent panes at once
reset_fix
printf 'Proceed? [ESC TO CANCEL]\n' > "$SANDBOX/struct/%3.txt"
printf 'Working? esc to cancel\n' > "$SANDBOX/struct/%5.txt"
check_state "ESC TO CANCEL reads ask" %3 ask
check_state "esc to cancel reads ask" %5 ask

# 3. the activity glyphs read busy, and the rotation logic still decides:
#    rotating ⏺ progress lines (same glyph, changing text) read running …
reset_fix
cat > "$SANDBOX/struct/%3.frames" <<'EOF'
⏺ Analyzing src/main.rs…
⏺ Analyzing src/lib.rs…
EOF
check_state "rotating ⏺ progress lines read running" %3 running

# … and so do alternating ⏺/· lines (the glyph token itself rotates)
reset_fix
cat > "$SANDBOX/struct/%3.frames" <<'EOF'
⏺ Analyzing src/main.rs…
· Writing src/lib.rs…
EOF
check_state "alternating ⏺ and · lines read running" %3 running

# 4. a frozen ⏺ line is a remnant, not a turn: an identical cap sample (same
#    token, same screen fingerprint) demotes it — done inside the window,
#    ready after it. The sample is planted ahead of the check: a cold sample
#    reads running provisionally first and clears on the next refresh.
reset_fix
printf '⏺ Running tests…\n  42 passed\n' > "$SANDBOX/struct/%3.txt"
cap_seed %3 ⏺ 5 $'⏺ Running tests…\n  42 passed'
STUB_LAST_OUT_3=$(date +%s) \
    check_state "a frozen ⏺ line is demoted to done" %3 done
reset_fix
printf '⏺ Running tests…\n  42 passed\n' > "$SANDBOX/struct/%3.txt"
cap_seed %3 ⏺ 5 $'⏺ Running tests…\n  42 passed'
STUB_LAST_OUT_3=$(( $(date +%s) - 120 )) \
    check_state "an aged frozen ⏺ line reads ready" %3 ready

# 5. ordinary output flips nothing: plain text, the " · " detail separator,
#    a list line without ❯, a ❯ without digits+period, a glyph without …
reset_fix
printf 'hello world\n$ ' > "$SANDBOX/struct/%3.txt"
STUB_LAST_OUT_3=$(date +%s) \
    check_state "plain output reads done, not ask" %3 done

reset_fix
printf 'a · b\nproj · main ✗\n1. Buy milk\n2. Eggs\n❯ 1\n⏺ finished\n· done\n' \
    > "$SANDBOX/struct/%5.txt"
STUB_LAST_OUT_5=$(date +%s) \
    check_state "separators, bare lists and bare glyphs flip nothing" %5 done

finish "structural.t.sh"
