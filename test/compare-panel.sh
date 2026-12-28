#!/usr/bin/env bash
# compare-panel.sh [ref] [query]
#
# Capture the pane picker (scripts/pane.sh switch) against the LIVE tmux
# server twice — once from the pre-Rust reference (default b146048) and once
# from the working tree — and print the panel view each one hands to fzf:
# the tree, the header, the picker options and (with a query) the pickable
# rows. Real tmux calls, real renderer, real MRU log; the picker runs with a
# recorder shim for fzf (dumps argv/stdin, then cancels), so the live server
# is never switched or modified. Finally the captured argv is replayed into
# real fzf inside a scratch tmux server, sized like the popup, for a real
# screen capture of the panel (list + header + preview).

set -u

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REF="${1:-b146048d55a7afdbbfc77ae31ccc693729c01b85}"
QUERY="${2:-}"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/tmux-fzf-compare.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

# ---------------------------------------------------------------------------
# Recorder shim: fzf answers --version, dumps argv (NUL separated) and stdin
# (the `--with-nth=2` list), then returns 130 (cancel) with no output, which
# makes pane.sh exit at its cancel guard without touching tmux.
# ---------------------------------------------------------------------------
SHIM="$TMP/bin"
mkdir -p "$SHIM"
cat > "$SHIM/fzf" <<'SHIM'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then
    printf '0.77.0 (recorder shim)\n'
    exit 0
fi
printf '%s\0' "$@" > "$FZF_CAPTURE.argv"
cat > "$FZF_CAPTURE.stdin"
printf '%s\n' "${FZF_DEFAULT_OPTS:-}" > "$FZF_CAPTURE.env"
exit 130
SHIM
chmod +x "$SHIM/fzf"

mkdir -p "$TMP/old"
git -C "$REPO" archive "$REF" | tar -x -C "$TMP/old"

# The live recency log, newest last. Seed it into both implementations' cache
# layouts (b146048: one file; master: tmux-fzf-mru/pane) so both start from
# the same history as the real picker would.
LIVE_MRU="$HOME/.cache/tmux-fzf-mru/pane"
[[ -f "$LIVE_MRU" ]] || LIVE_MRU="$HOME/.cache/tmux-fzf-pane-mru"
seed_mru() {
    local cache="$1"
    mkdir -p "$cache/tmux-fzf-mru"
    if [[ -f "$LIVE_MRU" ]]; then
        cp "$LIVE_MRU" "$cache/tmux-fzf-mru/pane"
        cp "$LIVE_MRU" "$cache/tmux-fzf-pane-mru"
    fi
}

capture() { # capture <root> <tag> — run pane.sh switch with the recorder shim
    local root="$1" tag="$2" work
    work="$TMP/$tag"
    mkdir -p "$work"
    seed_mru "$work/cache"
    FZF_CAPTURE="$work/cap" PATH="$SHIM:$PATH" \
        XDG_CACHE_HOME="$work/cache" \
        TMUX_FZF_CLIENT_WIDTH=200 TMUX_FZF_CLIENT_HEIGHT=50 \
        "$root/scripts/pane.sh" switch >"$work/stdout" 2>"$work/stderr" || true
}

strip_ansi() { sed $'s/\x1b\\[[0-9;]*m//g'; }

# Display column of the captured list (field 2, what fzf shows via
# --with-nth=2), ANSI stripped.
tree_plain() { # tree_plain <tag>
    awk -F '\037' '{ print $2 }' "$TMP/$1/cap.stdin" | strip_ansi
}

# Targets (field 1) in list order.
targets_plain() { # targets_plain <tag>
    awk -F '\037' '{ print $1 }' "$TMP/$1/cap.stdin"
}

# argv helpers
arg_of() { # arg_of <tag> <flag> — value following <flag>
    local tag="$1" flag="$2" want=0 a
    while IFS= read -r -d '' a; do
        if (( want )); then printf '%s\n' "$a"; return 0; fi
        [[ "$a" == "$flag" ]] && want=1
    done < "$TMP/$tag/cap.argv"
    return 1
}
args_of() { # args_of <tag> — flags other than --bind/--header values
    local tag="$1" a skip=0
    while IFS= read -r -d '' a; do
        if (( skip )); then skip=0; continue; fi
        case "$a" in
            --bind|--header) skip=1; continue ;;
        esac
        a="${a//$'\x1f'/<US>}"
        printf '  %s\n' "$a"
    done < "$TMP/$tag/cap.argv"
}
binds_of() { # binds_of <tag> — the --bind values, one per line
    local tag="$1" a want=0
    while IFS= read -r -d '' a; do
        if (( want )); then printf '  %s\n' "$a"; want=0; continue; fi
        [[ "$a" == "--bind" ]] && want=1
    done < "$TMP/$tag/cap.argv"
}

# Real fzf render in a scratch tmux server: the captured argv replayed in a
# detached session sized like the popup (62% x 50% of the attached client),
# with --tmux stripped (an unattached server has no client to pop up on).
# Child tmux calls (renderer, preview) inherit the real server's TMUX so they
# read the real panes, and the scratch server never shows up in the tree.
shot() { # shot <tag>
    local tag="$1" sess opts run
    sess="shot-$tag"
    opts="$(sed -E 's/^--tmux [^[:space:]]+ //' < "$TMP/$tag/cap.env")"
    run="$TMP/$tag/run-fzf.sh"
    {
        printf '#!/usr/bin/env bash\n'
        printf 'export FZF_DEFAULT_OPTS=%q\n' "$opts"
        printf 'export XDG_CACHE_HOME=%q\n' "$TMP/$tag/cache"
        printf 'mkdir -p %q\n' "$TMP/$tag/shot-cache"
        printf 'export TMUX_FZF_PANE_CACHE=%q\n' "$TMP/$tag/shot-cache"
        printf 'export TMUX=%q TMUX_PANE=\n' "${TMUX:-}"
        printf 'export PATH=%q\n' "$PATH"
        printf 'args=()\n'
        printf 'while IFS= read -r -d "" a; do args+=("$a"); done < %q\n' "$TMP/$tag/cap.argv"
        printf 'exec fzf "${args[@]}" < %q\n' "$TMP/$tag/cap.stdin"
    } > "$run"
    chmod +x "$run"
    tmux -L "$SHOT_SOCK" new-session -d -s "$sess" -x "${SHOT_W:-266}" -y "${SHOT_H:-38}" \
        "bash '$run'" 2>/dev/null || true
    sleep 1.6
    tmux -L "$SHOT_SOCK" capture-pane -p -t "$sess" 2>/dev/null |
        sed -e 's/[[:space:]]*$//' > "$TMP/$tag/shot.txt" || true
    tmux -L "$SHOT_SOCK" kill-session -t "$sess" 2>/dev/null || true
}

SHOT_SOCK="tmux-fzf-cmp-$$"
trap 'tmux -L "$SHOT_SOCK" kill-server 2>/dev/null; rm -rf "$TMP"' EXIT

# The real popup is 62% of the client width by fzf's default 50% height; use
# the largest attached client (a 429x75 terminal gives 266x38).
if read -r cw ch < <(tmux list-clients -F '#{client_width} #{client_height}' 2>/dev/null | sort -rn | head -1) \
    && [[ "$cw" =~ ^[0-9]+$ && "$ch" =~ ^[0-9]+$ ]]; then
    SHOT_W="${SHOT_W:-$(( cw * 62 / 100 ))}"
    SHOT_H="${SHOT_H:-$(( ch * 50 / 100 ))}"
fi
SHOT_W="${SHOT_W:-266}"
SHOT_H="${SHOT_H:-38}"

capture "$TMP/old" old
capture "$REPO" new
shot old
shot new

echo "================================================================"
echo " tmux: $(tmux -V)   panes: $(tmux list-panes -a -F '#{pane_id}' | wc -l | tr -d ' ')   current: $(tmux display-message -p '#S:#{window_index}.#{pane_index} (#{pane_id})')"
echo " ref:  $REF       working tree: $(git -C "$REPO" log --oneline -1 | cut -c1-60)"
if [[ -f "$LIVE_MRU" ]]; then
    echo " live MRU log (oldest→newest): $(tr '\n' ' ' < "$LIVE_MRU")"
fi
echo "================================================================"

echo
echo "################ NEW (working tree) — panel tree ################"
tree_plain new
echo
echo "################ OLD ($REF) — panel tree ################"
tree_plain old

echo
echo "################ TREE DIFF (old → new, display column) ################"
diff -u <(tree_plain old) <(tree_plain new) || true

echo
echo "################ TARGET ORDER (field 1) ################"
echo "-- old:"; targets_plain old | tr '\n' ' '; echo
echo "-- new:"; targets_plain new | tr '\n' ' '; echo

echo
echo "################ HEADER ################"
echo "-- old (as passed to --header):"
arg_of old --header || true
echo "-- new (as passed to --header):"
arg_of new --header || true

echo
echo "################ BINDS ################"
echo "-- old:"
binds_of old
echo "-- new:"
binds_of new

echo
echo "################ fzf ARGV (excluding --bind/--header values) ################"
echo "-- old:"
args_of old | head -40
echo "-- new:"
args_of new | head -40

echo
echo "################ FZF_DEFAULT_OPTS (effective, plugin-prepended) ################"
echo "-- old:"
strip_ansi < "$TMP/old/cap.env" | head -3
echo "-- new:"
strip_ansi < "$TMP/new/cap.env" | head -3

if [[ -n "$QUERY" ]]; then
    echo
    echo "################ PICKS VIEW — typed query: $QUERY ################"
    for side in old new; do
        root="$REPO"; [[ "$side" == old ]] && root="$TMP/old"
        cache="$TMP/$side/picks-cache"; mkdir -p "$cache"
        printf '\n---- %s ----\n' "$side"
        XDG_CACHE_HOME="$TMP/$side/cache" TMUX_FZF_PANE_CACHE="$cache" \
            "$root/scripts/.pane-render" refresh "$QUERY" 2>/dev/null |
            awk -F '\037' '{ print $1 "   |   " $2 }' |
            sed $'s/\x1b\\[[0-9;]*m//g' |
            grep -i -E -- "$QUERY|\[cancel\]"
    done
fi

echo
echo "################ REAL fzf RENDER (scratch ${SHOT_W:-266}x${SHOT_H:-38} session) ################"
echo "-- old ($REF):"
cat "$TMP/old/shot.txt"
echo "-- new (working tree):"
cat "$TMP/new/shot.txt"
