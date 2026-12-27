#!/usr/bin/env bash
# Tests for scripts/.envs — FZF_DEFAULT_OPTS construction and preview arrays.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

# Pin the colour baseline: the shell running the suite may itself be
# NO_COLOR/TERM=dumb, and the construction checks below assert exact strings.
unset NO_COLOR
export TERM=xterm-256color

# Desktop defaults: geometry + preview window prepended, user options last
# (fzf applies last occurrence wins, so the user's flags override the
# plugin's defaults).
out=$(bash -c '
    FZF_DEFAULT_OPTS="--no-bold"
    source "'"$REPO_ROOT"'/scripts/.envs"
    printf "%s\n%s" "$FZF_DEFAULT_OPTS" "$(printf "%s\n" "${TMUX_FZF_PREVIEW_OPTIONS[@]}")"')
assert_contains "desktop geometry prepended first" "--tmux center,62% -m --preview-window :follow --no-bold" "$out"
assert_contains "preview window default in env" "--preview-window :follow" "$out"
assert_contains "preview command in options" "$REPO_ROOT/scripts/.preview {}" "$out"

# The picker-side marker is read before the plugin prepends its own options:
# the compact layout owns the tree popup size, and the width knob feeds it.
out=$(bash -c '
    FZF_DEFAULT_OPTS="--tmux center,80%,50%"
    source "'"$REPO_ROOT"'/scripts/.envs"
    printf "%s %s" "$TMUX_FZF_COMPACT" "$TMUX_FZF_POPUP_WIDTH"')
assert_eq "compact marker and width knob" "0 62" "$out"

# User --preview-window replaces the plugin's :follow default (later wins)
out=$(bash -c '
    FZF_DEFAULT_OPTS="--preview-window right:60%:wrap-word"
    source "'"$REPO_ROOT"'/scripts/.envs"
    printf "%s" "$FZF_DEFAULT_OPTS"')
assert_eq "user preview window comes after the default" \
    "--tmux center,62% -m --preview-window :follow --preview-window right:60%:wrap-word" "$out"

# Compact client: near-fullscreen geometry + inline info, preview command off,
# and the chrome-strip APPENDED after the user's options so it wins there —
# padding and footer would eat the few lines a phone has.
out=$(bash -c '
    TMUX_FZF_CLIENT_WIDTH=100 TMUX_FZF_CLIENT_HEIGHT=20
    FZF_DEFAULT_OPTS="--padding=1,2 --footer=hi --popup=center,60%,60%"
    source "'"$REPO_ROOT"'/scripts/.envs"
    printf "%s\narr:%d" "$FZF_DEFAULT_OPTS" "${#TMUX_FZF_PREVIEW_OPTIONS[@]}"')
assert_eq "compact geometry and chrome win after user pins" \
    "-m --padding=1,2 --footer=hi --popup=center,60%,60% --tmux center,96%,88% --style=minimal --info=hidden --padding=0 --footer= --no-footer-border
arr:2" "$out"

# A real phone: Termius portrait reports 82x42 — width alone makes it compact
out=$(bash -c '
    TMUX_FZF_CLIENT_WIDTH=82 TMUX_FZF_CLIENT_HEIGHT=42
    FZF_DEFAULT_OPTS="--popup=center,60%,60%"
    source "'"$REPO_ROOT"'/scripts/.envs"
    printf "%s" "$FZF_DEFAULT_OPTS"')
assert_contains "82x42 phone client gets fullscreen geometry" \
    "--popup=center,60%,60% --tmux center,96%,88%" "$out"

# Wide-but-short client is compact too (height alone triggers)
out=$(bash -c '
    TMUX_FZF_CLIENT_WIDTH=400 TMUX_FZF_CLIENT_HEIGHT=15
    source "'"$REPO_ROOT"'/scripts/.envs"
    printf "%s" "$FZF_DEFAULT_OPTS"')
assert_contains "short client is compact" "--tmux center,96%,88%" "$out"

# Non-numeric geometry from an exotic client must not break anything
out=$(bash -c '
    TMUX_FZF_CLIENT_WIDTH=weird TMUX_FZF_CLIENT_HEIGHT=20
    source "'"$REPO_ROOT"'/scripts/.envs"
    printf "%s" "$FZF_DEFAULT_OPTS"')
assert_contains "non-numeric dimensions fall back to desktop" "--tmux center,62%" "$out"

# TMUX_FZF_PREVIEW=0: the split preview command and its window default are
# gone — your own FZF_DEFAULT_OPTS preview (if any) applies untouched — while
# the fullscreen previewer's bind stays: a compact client's only preview
out=$(bash -c '
    TMUX_FZF_PREVIEW=0
    source "'"$REPO_ROOT"'/scripts/.envs"
    printf "arr:%d\n%s" "${#TMUX_FZF_PREVIEW_OPTIONS[@]}" "${TMUX_FZF_PREVIEW_OPTIONS[*]}"')
assert_eq "preview off: only the fullscreen bind stays" \
    "arr:2
--bind alt-v:execute-silent($REPO_ROOT/scripts/.preview-full {})" "$out"

# Client pinning: TMUX_FZF_CLIENT_ARG
out=$(bash -c '
    TMUX_FZF_CLIENT=/dev/ttys004
    source "'"$REPO_ROOT"'/scripts/.envs"
    printf "%s" "$TMUX_FZF_CLIENT_ARG"')
assert_eq "client arg pins the client" "-c /dev/ttys004" "$out"

finish "envs"

# Accessibility tiers: NO_COLOR and TERM=dumb strip fzf's colours, appended
# after every other option so they win.
out=$(bash -c 'NO_COLOR=1 source "'"$REPO_ROOT"'/scripts/.envs"; printf "%s" "$FZF_DEFAULT_OPTS"')
assert_contains "NO_COLOR strips colour last" "--no-color" "$out"
out=$(bash -c 'TERM=dumb source "'"$REPO_ROOT"'/scripts/.envs"; printf "%s" "$FZF_DEFAULT_OPTS"')
assert_contains "TERM=dumb strips colour last" "--no-color" "$out"

# Truncation marks the cut with an ellipsis and leaves short text alone.
out=$(bash -c 'source "'"$REPO_ROOT"'/scripts/.envs"; tmux_fzf_trunc 5 "abcdefgh"')
assert_eq "trunc marks the cut with an ellipsis" "abcd…" "$out"
out=$(bash -c 'source "'"$REPO_ROOT"'/scripts/.envs"; tmux_fzf_trunc 9 "abc"')
assert_eq "trunc leaves short text alone" "abc" "$out"
