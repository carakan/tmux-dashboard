#!/usr/bin/env bash
# Shared helpers for the tmux-fzf test suite. Source from a case file:
#   . "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"
#
# Every case runs in its own temp sandbox: PATH starts with a stub bin dir,
# XDG_CACHE_HOME points at the sandbox, and the environment is scrubbed of
# both the plugin's and fzf's variables, so nothing leaks in from a live
# tmux server (the test shell itself may well run inside one).

TESTS_PASS=0
TESTS_FAIL=0
SANDBOX="$(mktemp -d "${TMPDIR:-/tmp}/tmux-fzf-test.XXXXXX")"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# The rust half resolves its scripts through plugin_dir (TMUX_FZF_DIR or
# HOME/.tmux/plugins/tmux-fzf). Pin it to the repo so a case never reads a
# stale installed clone, and never depends on the caller's environment.
export TMUX_FZF_DIR="$REPO_ROOT"
STUB_BIN="$SANDBOX/bin"
export XDG_CACHE_HOME="$SANDBOX/cache"
# Hermetic HOME: the tmux-agent-status sidecar lives under $HOME/.cache, and a
# case must not inherit the live machine's entries — a sidecar row left behind
# by a previous run would change a pane's state under a later case.
export HOME="$SANDBOX/home"
mkdir -p "$STUB_BIN" "$XDG_CACHE_HOME" "$HOME"

# Scrub plugin, fzf and tmux-side variables the host shell may carry.
for _v in TMUX_FZF_OPTIONS TMUX_FZF_BIN TMUX_FZF_PANE_FORMAT TMUX_FZF_WINDOW_FORMAT \
          TMUX_FZF_SESSION_FORMAT TMUX_FZF_WINDOW_FILTER TMUX_FZF_PREVIEW \
          TMUX_FZF_PREVIEW_FOLLOW TMUX_FZF_CLIENT TMUX_FZF_CLIENT_WIDTH \
          TMUX_FZF_CLIENT_HEIGHT TMUX_FZF_MENU TMUX_FZF_SWITCH_CURRENT \
          TMUX_FZF_ORDER FZF_DEFAULT_OPTS FZF_QUERY \
          STUB_TMUX_LOG STUB_PANE_ID STUB_PANE_VANISHED STUB_LAST STUB_CURRENT \
          STUB_PANES_DIR STUB_PS_CPU \
          STUB_FZF_PICK_GREP STUB_FZF_PICK1 STUB_FZF_PICK2 STUB_FZF_VERSION \
          STUB_FZF_APPEND \
          STUB_DM_DEFAULT STUB_LIST_WINDOWS STUB_DEAD_PANES STUB_ALIVE_SESSIONS \
          STUB_FZF_ANSWERS \
          TMUX_FZF_SEND_FORCE TMUX_FZF_NO_RUST \
          TMUX_FZF_NOTIFY TMUX_FZF_NTFY_TOPIC TMUX_FZF_TELEGRAM_TOKEN \
          TMUX_FZF_TELEGRAM_CHAT \
          STUB_NEW_PANE STUB_PANE_PID STUB_PANE_PATH STUB_PANE_PATH_4 \
          STUB_SESSION_NAME \
          STUB_HAVE_DEAD STUB_CURL_CODE STUB_GIT_PATH STUB_LAST_OUT \
          STUB_CLIENT_TTYS STUB_FOCUS_TTY STUB_FOCUS_PANE STUB_NOTIFY_LOG \
          STUB_SERVER_IDENTITY \
          STUB_LAST_OUT_0 STUB_LAST_OUT_1 STUB_LAST_OUT_2 STUB_LAST_OUT_3 \
          STUB_LAST_OUT_4 STUB_LAST_OUT_5 \
          STUB_PANE_TITLE STUB_PANE_TITLE_0 STUB_PANE_TITLE_1 STUB_PANE_TITLE_2 \
          STUB_PANE_TITLE_3 STUB_PANE_TITLE_4 STUB_PANE_TITLE_5 \
          TMUX_FZF_DONE_SECS TMUX_FZF_PANE_STATE \
          TMUX_FZF_PANE_SEED_MAX_AGE \
          TMUX_FZF_GLYPH_READY TMUX_FZF_COLOR_READY TMUX_FZF_GLYPH_IDLE \
          TMUX_FZF_COLOR_IDLE; do
    unset "$_v"
done
unset _v
export PATH="$STUB_BIN:$PATH"

assert_eq() { # assert_eq <name> <expected> <actual>
    if [ "$2" == "$3" ]; then
        TESTS_PASS=$((TESTS_PASS + 1)); echo "  ok   $1"
    else
        TESTS_FAIL=$((TESTS_FAIL + 1))
        echo "  FAIL $1"; echo "    expected: $(printf '%q' "$2")"; echo "    actual:   $(printf '%q' "$3")"
    fi
}

assert_contains() { # assert_contains <name> <needle> <haystack>
    case "$3" in
        *"$2"*) TESTS_PASS=$((TESTS_PASS + 1)); echo "  ok   $1" ;;
        *) TESTS_FAIL=$((TESTS_FAIL + 1)); echo "  FAIL $1 (missing: $(printf '%q' "$2"))"
           echo "         haystack: $(printf '%q' "$3" | head -c 4000)" ;;
    esac
}

stub_tmux() { # stub_tmux — panes for the pane picker (rich rows; ids %0-%5,
              # sessions dev:2.x and ops:0.x)
    cat > "$STUB_BIN/tmux" <<STUB
#!/usr/bin/env bash
sep=$'\x1f'
# Every call is logged so a case can assert what the picker actually ran.
printf '%s\n' "\$*" >> "\${STUB_TMUX_LOG:-/dev/null}"
case "\$1" in
  -V) echo "tmux 3.5a" ;;
  display-message)
      case "\$*" in
        *"{last}"*) echo "\${STUB_LAST:-%2}" ;;
        *)
          # Additive search fixture: STUB_PANES_DIR also serves the search
          # picker's per-pane metadata — "<id>.meta" is the pane's
          # "target<US>command", printed verbatim for display-message -p -t
          # <id>. Unset, the format cases below answer as before.
          if [ -n "\${STUB_PANES_DIR:-}" ]; then
              meta_pane=\$(printf '%s' "\$*" | sed -n 's/.*-t \([^ ]*\).*/\1/p')
              if [ -f "\$STUB_PANES_DIR/\$meta_pane.meta" ]; then
                  cat "\$STUB_PANES_DIR/\$meta_pane.meta"
                  exit 0
              fi
          fi
          case "\$*" in
            *zoomed_flag*) echo 0 ;;
            *'#{pane_in_mode}'*) echo 0 ;;
            *'#S:#{window_index}.#{pane_index}'*) echo "\${STUB_CURRENT:-dev:2.1}" ;;
            # STUB_PANE_VANISHED empties the answer: a pane that died
            # between two probes reads as gone, not as another pane.
            # STUB_FOCUS_TTY/STUB_FOCUS_PANE answer the notification
            # focus probe: a query for the named client tty reports the
            # pane that client shows, so the notifier's suppression has
            # something to suppress.
            *'#{pane_id}'*)
              if [ -n "\${STUB_FOCUS_TTY:-}" ] \
                  && printf '%s' "\$*" | grep -q -- "-t \${STUB_FOCUS_TTY} "; then
                  echo "\${STUB_FOCUS_PANE:-%1}"
              else
                  [ -n "\${STUB_PANE_VANISHED:-}" ] || echo "\${STUB_PANE_ID:-%1}"
              fi ;;
            *'#{session_name}:#{window_index}'*)
                case "\$*" in
                  *"-t %3"*) echo "dev:3" ;;
                  *"-t %5"*) echo "ops:0" ;;
                  *) echo "dev:2" ;;
                esac ;;
            *'#{session_name}'*) echo "\${STUB_SESSION_NAME:-dev}" ;;
            *'#{pane_pid}'*) echo "\${STUB_PANE_PID:-5014}" ;;
            *'#{pane_current_path}'*) echo "\${STUB_PANE_PATH:-\$HOME/w3}" ;;
            # L3 fixture: the server-identity probe (#{socket_path} #{pid})
            # pane.sh's seed gate and .pane-render's persist run.
            # STUB_SERVER_IDENTITY overrides the answer so a case can pose
            # as a different tmux server.
            *'#{socket_path}'*) echo "\${STUB_SERVER_IDENTITY:-/tmp/tmux-1000/stub 4242}" ;;
            # Free-text messages (no -p format) print nothing, like real tmux —
            # the cleanup report must not leak into the caller's stdout.
            *'tmux-fzf cleanup:'*) : ;;
            # No format argument: the default display format. STUB_DM_DEFAULT
            # overrides the answer (the break action's "[session] N:wN*" probe).
            *) echo "\${STUB_DM_DEFAULT:-\${STUB_CURRENT:-dev:2.1}: vim}" ;;
          esac ;;
      esac ;;
  list-panes)
      # Knob-gated cleanup fixtures: STUB_DEAD_PANES ("<id> 1" lines) answers
      # the pane_dead format query, STUB_ALIVE_SESSIONS answers the
      # session_name format query. Unset, the rows below answer as before.
      if [ -n "\${STUB_DEAD_PANES:-}" ] && printf '%s' "\$4" | grep -q pane_dead; then
          printf '%s\n' "\$STUB_DEAD_PANES"
      elif [ -n "\${STUB_ALIVE_SESSIONS:-}" ] && [ "\$4" = '#{session_name}' ]; then
          printf '%s\n' "\$STUB_ALIVE_SESSIONS"
      elif [ "\$4" = '#{pane_id}' ]; then
          printf '%%0\n%%1\n%%2\n%%3\n%%5\n%%4\n'
      else
          # one row carries all 14 fields the renderers parse; field 13 is
          # pane_last_output_time — the epoch at which the pane last produced
          # output. Per-pane override STUB_LAST_OUT_<n> (an explicitly empty
          # value emulates tmux < 3.8), else STUB_LAST_OUT, else the default
          # (0 = old, or "now" for %4, the frozen-spinner fixture that just
          # finished). Field 14 is pane_title — the fast state hint the
          # renderers read before the capture heuristic. Per-pane override
          # STUB_PANE_TITLE_<n> (an explicitly empty value wins), else
          # STUB_PANE_TITLE, else empty (no hint).
          row() {
              local f
              printf '%s' "\$1"; shift
              for f in "\$@"; do printf '%s%s' "\$sep" "\$f"; done
              printf '\n'
          }
          last_out() { # last_out <pane-number> <default>
              local name="STUB_LAST_OUT_\$1"
              printf '%s' "\${!name-\${STUB_LAST_OUT-\$2}}"
          }
          title() { # title <pane-number>
              local name="STUB_PANE_TITLE_\$1"
              printf '%s' "\${!name-\${STUB_PANE_TITLE-}}"
          }
          now=\$(date +%s)
          gpath="\${STUB_GIT_PATH:-\$HOME/w0}"
          row '%1' 'dev:2.1' 'dev' '1' 'w1' 'vim' '0' 'vim · ~/w1 [80x24]' '~/w1' '5011' '' '' "\$(last_out 1 0)" "\$(title 1)"
          row '%0' 'dev:2.0' 'dev' '0' 'w0' 'zsh' '0' "zsh · \$gpath [80x24]" "\$gpath" '5012' '' '' "\$(last_out 0 0)" "\$(title 0)"
          row '%2' 'dev:2.2' 'dev' '2' 'w2' 'htop' '0' "htop · \$HOME/dev/authservice [80x24]" "\$HOME/dev/authservice" '5013' '' '' "\$(last_out 2 0)" "\$(title 2)"
          row '%3' 'dev:2.3' 'dev' '3' 'w3' 'claude' '0' 'claude · ~/w3 [80x24] ●' '~/w3' '5014' '' '' "\$(last_out 3 0)" "\$(title 3)"
          row '%5' 'ops:0.1' 'ops' '0' 'w0' 'node' '0' 'claude · ~/ops-wt [80x24] 󰩨' '~/ops-wt' '5015' '' '' "\$(last_out 5 0)" "\$(title 5)"
          # %4's path (field 9) is overridable with STUB_PANE_PATH_4 — the
          # omp adapter cases move it to exercise the session-dir lookup
          row '%4' 'ops:0.0' 'ops' '0' 'w0' 'claude' '0' 'claude · ~/ops [80x24]' "\${STUB_PANE_PATH_4:-~/ops}" '5016' '' '' "\$(last_out 4 "\$now")" "\$(title 4)"
          # STUB_SSH_PANE adds a pane mid-ssh (root 5017): the ps stub gains
          # its shell and ssh lines — the ssh command carried by STUB_SSH_CMD
          # — so the destination-label cases exercise the real argv parse
          if [ -n "\${STUB_SSH_PANE:-}" ]; then
              row '%6' 'dev:2.6' 'dev' '6' 'w6' 'ssh' '0' 'ssh · ~/w6 [80x24]' '~/w6' '5017' '' '' "\$(last_out 6 0)" "\$(title 6)"
          fi
      fi ;;
  capture-pane)
      # Additive search fixture: STUB_PANES_DIR holds per-pane fixture files
      # — "<id>.txt" is the pane's scrollback. A case for the search picker
      # sets it; unset, the built-in captures below answer as before.
      if [ -n "\${STUB_PANES_DIR:-}" ]; then
          cap_pane=\$(printf '%s' "\$*" | sed -n 's/.*-t \([^ ]*\).*/\1/p')
          if [ -f "\$STUB_PANES_DIR/\$cap_pane.txt" ]; then
              cat "\$STUB_PANES_DIR/\$cap_pane.txt"
              exit 0
          fi
      fi
      case "\$*" in
        # %3's spinner rotates on every capture, so a re-sample sees motion;
        # %4's is frozen: a remnant of a turn that already finished
        *%3*) c=0
              [ -f "$SANDBOX/.cap3" ] && c=\$(<"$SANDBOX/.cap3")
              c=\$((c+1)); echo "\$c" > "$SANDBOX/.cap3"
              case \$((c % 4)) in
                0) f='⣽' ;; 1) f='⣾' ;; 2) f='⣻' ;; *) f='⣟' ;;
              esac
              printf '%s thinking\nesc to interrupt\n' "\$f" ;;
        *%4*) printf '⣾ thinking\nesc to interrupt\n' ;;
        *-ep*) echo "CAPTURED:\$*" ;;
        *) : ;;
      esac ;;
  list-sessions) printf 'dev\nops\n' ;;
  # Knob-gated: STUB_CLIENT_TTYS (one tty per line) is the client list the
  # notification focus probe reads. Unset, no client exists and the probe
  # suppresses nothing.
  list-clients) [ -n "\${STUB_CLIENT_TTYS:-}" ] && printf '%s\n' "\$STUB_CLIENT_TTYS" ;;
  # Knob-gated: STUB_LIST_WINDOWS carries "N: name" lines for the break
  # action's window-index probe. Unset, list-windows answers nothing.
  list-windows) [ -n "\${STUB_LIST_WINDOWS:-}" ] && printf '%s\n' "\$STUB_LIST_WINDOWS" ;;
  set-option)
      ses=\$(printf '%s' "\$*" | sed -n 's/.*-t \([^ ]*\) .*/\1/p')
      if printf '%s' "\$*" | grep -q -- '-qu'; then
          rm -f "$SANDBOX/opt.\$ses"
      else
          printf '%s' "\${@: -1}" > "$SANDBOX/opt.\$ses"
      fi ;;
  show-option)
      ses=\$(printf '%s' "\$*" | sed -n 's/.*-t \([^ ]*\) .*/\1/p')
      [ -f "$SANDBOX/opt.\$ses" ] && cat "$SANDBOX/opt.\$ses"
      ;;
  new-window) echo "\${STUB_NEW_PANE:-%9}" ;;
esac
exit 0
STUB
    # ps fixture: claude pane %3 (pid 5014) runs five direct subprocesses plus
    # grandchildren (bash→rg, node→esbuild); pane %5's root is a node wrapper
    # running claude — the interpreter rule must still mark it agent and the
    # tree must show it under the claude name; the non-agent zsh pane (5012)
    # has a child that must NOT be listed
    cat > "$STUB_BIN/ps" <<'PSTUB'
#!/usr/bin/env bash
# -o time= serves cumulative CPU times from one env knob so the stuck-state
# checks can hold a process tree still or move it between renders
if [ "${1:-}" = "-o" ] && [ "${2:-}" = "time=" ]; then
    shift 2
    [ "${1:-}" = "-p" ] && shift
    for p in "$@"; do printf '%s\n' "${STUB_PS_CPU:-0:00.00}"; done
    exit 0
fi
# PERF-4 batch form: one ps answers every deferred stuck check — the snapshot
# asks "ps -o pid= -o time= -p <pids...>" and parses "pid time" pairs
if [ "${1:-}" = "-o" ] && [ "${2:-}" = "pid=" ] && [ "${3:-}" = "-o" ] && [ "${4:-}" = "time=" ]; then
    shift 4
    [ "${1:-}" = "-p" ] && shift
    for p in "$@"; do printf '%s %s\n' "$p" "${STUB_PS_CPU:-0:00.00}"; done
    exit 0
fi
printf '  5015  4800 S node /usr/local/bin/claude --resume\n'
printf '  5016  4802 S claude --resume\n'
printf '  5014  4801 S claude --resume\n'
printf '  5021  5014 S bash -c rg -n pattern src\n'
printf '  5022  5014 R node server.js\n'
printf '  5023  5014 Z (gzip)\n'
printf '  5024  5014 S tail -f /var/log/system.log\n'
printf '  5025  5014 S sleep 30\n'
printf '  5031  5012 S vim -O notes.md\n'
printf '  5041  5021 S rg -n pattern src\n'
printf '  5042  5022 R esbuild --watch\n'
printf '    1     0 S /sbin/launchd\n'
# the ssh fixture pane: a login shell under the pane root, ssh under it —
# STUB_SSH_CMD carries the ssh command line the label rewrite must parse
if [ -n "${STUB_SSH_PANE:-}" ]; then
    printf '  5017  4803 S -zsh\n'
    printf '  5018  5017 S %s\n' "${STUB_SSH_CMD:-ssh macbook}"
fi
PSTUB
    chmod +x "$STUB_BIN/tmux" "$STUB_BIN/ps"
}

# stub_fzf_pick <dumpfile> [pick-line] — fzf that logs argv, FZF_DEFAULT_OPTS
# and stdin, then returns the Nth line (default 1) like a real pick. The stdin
# copy is needed because a plain pipe cannot be read twice: cat draining the
# dump would leave head at EOF and the picker would never record a pick.
stub_fzf_pick() {
    cat > "$STUB_BIN/fzf" <<STUB
#!/usr/bin/env bash
# fzf --version asks for the version without reading a list; the stub
# reports one (STUB_FZF_VERSION) so the picker can gate its features.
case "\$1" in
  --version) echo "\${STUB_FZF_VERSION:-0.76.0} (stub)"; exit 0 ;;
esac
stdin_copy="\${TMPDIR:-/tmp}/fzf-stub-stdin.$$"
cat > "\$stdin_copy"
{
    echo "== ARGV"
    for a in "\$@"; do echo "  <\$a>"; done
    echo "== ENV"
    echo "  <\${FZF_DEFAULT_OPTS-UNSET}>"
    echo "== STDIN"
    cat "\$stdin_copy"
} | if [ -n "\${STUB_FZF_APPEND:-}" ]; then cat >> "$1"; else cat > "$1"; fi
if [ -n "\${STUB_FZF_PICK_GREP-}" ]; then
    grep -m1 "\$STUB_FZF_PICK_GREP" "\$stdin_copy"
else
    sed -n "${2:-1}p" "\$stdin_copy"
fi
rm -f "\$stdin_copy"
STUB
    chmod +x "$STUB_BIN/fzf"
}

seed_picker_cache() { # seed_picker_cache [VAR=val ...] — populate the
              # persistent picker cache (${XDG_CACHE_HOME}/tmux-fzf/pane-picker)
              # the way a previous open's background refresh would have left
              # it: one full .pane-render refresh under the given environment.
              # PERF-1: the picker seeds fzf from that cache (a quick minimal
              # list when none exists), and the full snapshot arrives through
              # the start:reload bind, which the stub fzf only records — so
              # every tree assertion needs the cache seeded first.
    local pc="$SANDBOX/pc-seed"
    rm -rf "$pc" "$XDG_CACHE_HOME/tmux-fzf/pane-picker"
    mkdir -p "$pc"
    env TMUX_FZF_PANE_CACHE="$pc" "$@" "$REPO_ROOT/scripts/.pane-render" refresh >/dev/null 2>&1
    rm -rf "$pc"
}

fnv32() { # fnv32 <text> — FNV-1a/32 over the text's bytes, printed in
          # decimal: the same fingerprint the renderers compute for the cap
          # sample's screen-fingerprint field (od byte values, 32-bit FNV
          # multiply-wrap — the same shape scripts/.pane-render's
          # cap_fingerprint walks).
    local h=2166136261 b
    for b in $(printf '%s' "$1" | od -An -v -tu1); do
        h=$(( (h ^ b) * 16777619 % 4294967296 ))
    done
    printf '%s' "$h"
}

cap_seed() { # cap_seed <pid> <token> <age-secs> <capture-text> — plant a
             # trusted three-line cap sample (timestamp, busy token, screen
             # fingerprint) so the next refresh judges the pane's spinner
             # instead of reading running provisionally. The capture text is
             # the pane's capture as the shell holds it — trailing newlines
             # stripped — exactly what the renderer hashes.
    mkdir -p "$XDG_CACHE_HOME/tmux-fzf/cap"
    printf '%s\n%s\n%s\n' "$(( $(date +%s) - ${3:-5} ))" "$2" "$(fnv32 "$4")" \
        > "$XDG_CACHE_HOME/tmux-fzf/cap/$1"
}

age_cap_sample() { # age_cap_sample <file> <secs> — backdate a cap sample's
                   # timestamp into the trusted window, keeping token and
                   # fingerprint: the next refresh judges the stored screen
    { echo "$(( $(date +%s) - $2 ))"; sed -n '2,$p' "$1"; } > "$1.tmp" && mv "$1.tmp" "$1"
}

finish() { # finish <case-name> — report and clean the sandbox
    local name="$1"
    if [ "$TESTS_FAIL" -eq 0 ]; then
        echo "ok   $name ($TESTS_PASS checks)"
        rm -rf "$SANDBOX"
        exit 0
    fi
    echo "FAIL $name ($TESTS_FAIL of $((TESTS_PASS + TESTS_FAIL)) checks failed)"
    echo "  sandbox kept: $SANDBOX"
    exit 1
}
