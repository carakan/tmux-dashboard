#!/usr/bin/env bash
# MRU bookkeeping for every tmux-fzf picker.
#
#   mru.sh record [<ns>] <key>   append a key to a namespace's log (newest last)
#   mru.sh last <ns>             print the most recent key, empty when none
#   mru.sh top <ns> [n]          print "count<US>key" lines, most used first
#   mru.sh footer <ns>           the "★ last: …" strip for fzf, empty when none
#   mru.sh suggest <ns>          reorder stdin: the last-used key first
#   mru.sh prune [<ns>]          drop dead panes (pane ns), dedupe, cap the log
#   mru.sh list [<ns>]           print the log newest first, deduplicated
#   mru.sh file [<ns>]           print the log path (single source of it)
#
# One namespace per picker: session, window, command, copymode, keybinding,
# process, tasks, revive, clipboard, sidebar, menu, pane. A log is append-only,
# one key per line, newest last: "record" is a single O_APPEND write(2), atomic
# on local filesystems, so concurrent recorders cannot corrupt the file or
# lose each other's entries — that removes the whole lock/tempfile apparatus
# from the hot path (no flock, absent from stock macOS; no mktemp; nothing to
# clean up after a crash). Recency is the last occurrence and the use count is
# the number of occurrences; both fall out of one read pass, which is what
# "top" and the pickers' suggestions are built on.
#
# The legacy single-argument form (record <pane_id>, prune, list, file) keeps
# working for the pane hook in main.tmux and the renderer: "pane" is the
# default namespace and the two old log files are migrated on first use.
#
# The logs live at ${XDG_CACHE_HOME:-~/.cache}/tmux-fzf-mru/<ns>, capped at
# 200 entries for pane and 500 for everything else. TMUX_FZF_MRU=0 makes
# "record" a no-op and every reader empty, so the hooks from main.tmux can
# stay installed and the feature comes back on 1 without a reload.
#
# When the rust board binary is built, record/last/top delegate to
# "tmfzf-board mru …"; TMUX_FZF_NO_RUST=1 forces the awk path, and the
# migration test pins both to the same bytes.

mru_dir="${XDG_CACHE_HOME:-$HOME/.cache}/tmux-fzf-mru"
mru_cap_pane=200
mru_cap_other=500

CURRENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
bin="$CURRENT_DIR/../rust/tmfzf-board/target/release/tmfzf-board"

use_rust() {
    [ "${TMUX_FZF_NO_RUST:-0}" != "1" ] && [ -x "$bin" ]
}

migrate() {
    mkdir -p "$mru_dir" 2>/dev/null
    old="${XDG_CACHE_HOME:-$HOME/.cache}/tmux-fzf-pane-mru"
    if [ ! -f "$mru_dir/pane" ] && [ -f "$old" ]; then
        mv "$old" "$mru_dir/pane" 2>/dev/null || true
    fi
    old="${XDG_CACHE_HOME:-$HOME/.cache}/tmux-fzf-menu-usage"
    if [ ! -f "$mru_dir/menu" ] && [ -f "$old" ]; then
        mv "$old" "$mru_dir/menu" 2>/dev/null || true
    fi
}

cap_of() {
    [ "$1" = "pane" ] && echo "$mru_cap_pane" || echo "$mru_cap_other"
}

mru_last() {
    [ -f "$mru_dir/$1" ] || return 0
    tail -n 1 "$mru_dir/$1" 2>/dev/null || true
}

mru_top() { # mru_top <ns> [n]
    local f="$mru_dir/$1" n="${2:-0}"
    [ -f "$f" ] || return 0
    awk '
        { c[$0]++; last[$0] = NR }
        END { for (k in c) printf "%d\x1f%d\x1f%s\n", c[k], NR - last[k], k }
    ' "$f" 2>/dev/null |
        LC_ALL=C sort -t $'\x1f' -k1,1nr -k2,2n -k3,3 |
        { if [ "$n" -gt 0 ] 2>/dev/null; then head -n "$n"; else cat; fi; } |
        awk -F $'\x1f' '{ printf "%s\x1f%s\n", $1, $3 }'
}

mru_suggest() { # mru_suggest <ns> — filter stdin, last-used key first
    local f="$mru_dir/$1" last=""
    if [ "${TMUX_FZF_MRU:-1}" = "0" ] || [ ! -f "$f" ]; then
        cat
        return 0
    fi
    last="$(tail -n 1 "$f" 2>/dev/null || true)"
    [ -z "$last" ] && cat && return 0
    awk -v last="$last" '
        { line[NR] = $0; if ($0 == last) idx = NR }
        END {
            if (idx) print line[idx]
            for (i = 1; i <= NR; i++) if (i != idx) print line[i]
        }
    '
}

mru_prune() { # mru_prune [<ns>]
    local ns="${1:-pane}" f d live tmp prog
    f="$mru_dir/$ns"
    [ -f "$f" ] || return 0
    d="${f%/*}"
    if [ "$ns" = "pane" ]; then
        live="$(mktemp "$d/.tmux-fzf-mru-live.XXXXXX")"
        tmux list-panes -a -F '#{pane_id}' >"$live" 2>/dev/null || : >"$live"
    else
        live=""
    fi
    tmp="$(mktemp "$d/.tmux-fzf-mru.XXXXXX")"
    # Walk the log backwards: first hit is the newest occurrence, so dedup and
    # the cap both fall out of the walk. Output is restored to file order
    # (oldest first) for the readers.
    prog='
        NR == FNR && haslive { ok[$0] = 1; next }
        { line[NR] = $0 }
        END {
            n = 0
            for (i = NR; i >= 1; i--) {
                if (line[i] in seen) continue
                if (haslive && !(line[i] in ok)) continue
                if (n >= cap) break
                seen[line[i]] = 1
                kept[++n] = i
            }
            for (j = 1; j <= n; j++) is[kept[j]] = 1
            for (i = 1; i <= NR; i++) if (i in is) print line[i]
        }
    '
    if [ -n "$live" ]; then
        awk -v cap="$(cap_of "$ns")" -v haslive=1 "$prog" "$live" "$f" >"$tmp" 2>/dev/null
        rm -f "$live"
    else
        awk -v cap="$(cap_of "$ns")" -v haslive=0 "$prog" "$f" >"$tmp" 2>/dev/null
    fi
    mv "$tmp" "$f"
    return 0
}

# The old single-file logs move under the new directory before anything reads
# or writes, so the delegation in the rust binary sees the migrated state too.
migrate

case "${1:-}" in
    record)
        shift
        [ "${TMUX_FZF_MRU:-1}" = "0" ] && exit 0
        if [ "$#" -ge 2 ]; then ns="$1"; key="$2"; else ns="pane"; key="$1"; fi
        [ -z "$key" ] && exit 0
        if use_rust; then exec "$bin" mru record "$ns" "$key"; fi
        mkdir -p "$mru_dir" 2>/dev/null
        printf '%s\n' "$key" >>"$mru_dir/$ns"
        ;;
    last)
        ns="${2:-pane}"
        if use_rust; then exec "$bin" mru last "$ns"; fi
        mru_last "$ns"
        ;;
    top)
        ns="${2:-pane}"
        if use_rust; then exec "$bin" mru top "$ns" "${3:-0}"; fi
        mru_top "$ns" "${3:-0}"
        ;;
    footer)
        ns="${2:-pane}"
        if use_rust; then exec "$bin" mru footer "$ns"; fi
        last="$(mru_last "$ns")"
        [ -z "$last" ] && exit 0
        printf '★ last: %s' "$(printf '%s' "$last" | cut -c1-48)"
        ;;
    suggest)
        ns="${2:-pane}"
        [ "${TMUX_FZF_MRU:-1}" = "0" ] && cat && exit 0
        mru_suggest "$ns"
        ;;
    prune)
        ns="${2:-pane}"
        [ "${TMUX_FZF_MRU:-1}" = "0" ] && exit 0
        # prune stays in bash: the pane namespace filters dead panes through
        # tmux list-panes, which the binary deliberately does not reach for
        mru_prune "$ns"
        ;;
    list)
        ns="${2:-pane}"
        [ -f "$mru_dir/$ns" ] || exit 0
        # newest first, deduplicated: one reverse pass keeps the newest hit
        awk '
            { line[NR] = $0 }
            END { for (i = NR; i >= 1; i--) if (!seen[line[i]]++) print line[i] }
        ' "$mru_dir/$ns" 2>/dev/null || true
        ;;
    file)
        ns="${2:-pane}"
        printf '%s\n' "$mru_dir/$ns"
        ;;
    *)
        echo "usage: mru.sh record [<ns>] <key> | last <ns> | top <ns> [n] |" \
            "footer <ns> | suggest <ns> | prune [<ns>] | list [<ns>] | file [<ns>]" >&2
        exit 2
        ;;
esac