#!/usr/bin/env bash
# search.sh — cross-pane scrollback search: the first frame carries the
# tagged capture of every pane (the tail of each), a query re-greps the
# capture and keeps only the matches, and a pick switches the client and
# searches forward in copy mode. The tmux stub serves the panes' scrollback
# and metadata from STUB_PANES_DIR; the fzf stub dumps argv/stdin, copies the
# capture, and answers like a real --print-query pick.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

stub_tmux
us=$'\x1f'
fixtures="$SANDBOX/panes"
mkdir -p "$fixtures"
# Every pane the stub lists gets a scrollback file and a metadata file. %0
# carries 40 lines so the tail frame (the last 30 per pane) is observable:
# its first 10 lines must not be in the frame. The needle lives in exactly
# one pane's output, so a query must keep exactly that line.
{
    n=1
    while [ "$n" -le 40 ]; do
        printf 'scroll line %02d\n' "$n"
        n=$((n + 1))
    done
} > "$fixtures/%0.txt"
printf 'plain line\nneedle in %%1\nanother line\n' > "$fixtures/%1.txt"
printf 'gamma one\ngamma two\n' > "$fixtures/%2.txt"
printf 'delta one\n' > "$fixtures/%3.txt"
printf 'epsilon one\n' > "$fixtures/%5.txt"
printf 'zeta one\n' > "$fixtures/%4.txt"
i=0
for id in '%0' '%1' '%2' '%3' '%5' '%4'; do
    i=$((i + 1))
    printf 'ses:%s.1%szsh\n' "$i" "$us" > "$fixtures/$id.meta"
done
export STUB_PANES_DIR="$fixtures"
export STUB_TMUX_LOG="$SANDBOX/tmux.log"
export STUB_FZF_DUMP="$SANDBOX/fzf-dump"

# The fzf stub: dumps argv and stdin like stub_fzf_pick, copies the capture
# the picker exported (so the reload contract can be exercised directly), and
# prints the query line followed by the picked row — what a real
# --print-query pick prints.
cat > "$STUB_BIN/fzf" <<STUB
#!/usr/bin/env bash
case "\$1" in
  --version) echo "0.76.0 (stub)"; exit 0 ;;
esac
stdin_copy="\${TMPDIR:-/tmp}/fzf-stub-stdin.\$\$"
cat > "\$stdin_copy"
{
    echo "== ARGV"
    for a in "\$@"; do echo "  <\$a>"; done
    echo "== STDIN"
    cat "\$stdin_copy"
} > "\$STUB_FZF_DUMP"
[ -n "\${TMUX_FZF_SEARCH_FILE:-}" ] && cp "\$TMUX_FZF_SEARCH_FILE" "$SANDBOX/capture" 2>/dev/null
if [ -n "\${STUB_FZF_PICK_GREP-}" ]; then
    picked=\$(grep -m1 "\$STUB_FZF_PICK_GREP" "\$stdin_copy")
else
    picked=\$(sed -n "\${STUB_FZF_PICK:-1}p" "\$stdin_copy")
fi
printf '%s\n%s\n' "\${STUB_FZF_QUERY-}" "\$picked"
rm -f "\$stdin_copy"
STUB
chmod +x "$STUB_BIN/fzf"

# 1. the first frame is the tail of every pane's scrollback, each line tagged
#    with the pane id, the jump target and the command; the id column is
#    hidden from fzf and the query searches the line text only
"$REPO_ROOT/scripts/search.sh" >/dev/null 2>&1
STDIN=$(sed -n '/== STDIN/,$p' "$SANDBOX/fzf-dump" | sed 1d)
case "$STDIN" in
    *"%0${us}ses:1.1${us}zsh${us}scroll line 11"*) ok=1 ;;
    *) ok= ;;
esac
assert_eq "the first frame carries the tagged capture" "1" "$ok"
case "$STDIN" in
    *"scroll line 01"*) bad=1 ;;
    *) bad= ;;
esac
assert_eq "the tail frame drops the lines older than the last 30" "" "$bad"
case "$(printf '%s\n' "$STDIN" | sed 's/^%\([0-9]*\).*/%\1/' | sort -u | wc -l | tr -d ' ')" in
    6) ok=1 ;;
    *) ok= ;;
esac
assert_eq "every pane's scrollback is in the frame" "1" "$ok"
dump="$(cat "$SANDBOX/fzf-dump")"
case "$dump" in
    *"--print-query"*"--delimiter="*"--with-nth=2,4"*"--nth=4"*) ok=1 ;;
    *) ok= ;;
esac
assert_eq "the picker hides the id column and searches the line only" "1" "$ok"
case "$dump" in
    *"change:reload:"*"--gen"*) ok=1 ;;
    *) ok= ;;
esac
assert_eq "the picker re-greps the capture on every keystroke" "1" "$ok"

# 2. the reload contract: fzf re-runs the generator with FZF_QUERY exported.
#    A query keeps only the grep matches; an empty query returns to the tail.
out="$(TMUX_FZF_SEARCH_FILE="$SANDBOX/capture" FZF_QUERY='needle in %1' \
    "$REPO_ROOT/scripts/search.sh" --gen)"
assert_eq "a query re-greps the capture and keeps only the matches" \
    "%1${us}ses:2.1${us}zsh${us}needle in %1" "$out"
out="$(TMUX_FZF_SEARCH_FILE="$SANDBOX/capture" FZF_QUERY='' \
    "$REPO_ROOT/scripts/search.sh" --gen)"
assert_eq "an empty query returns to the tail frame" "$STDIN" "$out"

# 3. a pick switches the client to the pane and searches forward for the
#    query in copy mode; an empty query just switches
: > "$STUB_TMUX_LOG"
export STUB_FZF_QUERY='needle in %1'
export STUB_FZF_PICK_GREP='needle in %1'
"$REPO_ROOT/scripts/search.sh" >/dev/null 2>&1
unset STUB_FZF_QUERY STUB_FZF_PICK_GREP
log="$(cat "$STUB_TMUX_LOG")"
assert_contains "the pick switches the client to the pane" "switch-client -t %1" "$log"
assert_contains "the pick searches forward in copy mode" \
    "send-keys -t %1 -X copy-mode -X search-forward -- needle in %1" "$log"
: > "$STUB_TMUX_LOG"
export STUB_FZF_QUERY=''
export STUB_FZF_PICK_GREP='needle in %1'
"$REPO_ROOT/scripts/search.sh" >/dev/null 2>&1
unset STUB_FZF_QUERY STUB_FZF_PICK_GREP
log="$(cat "$STUB_TMUX_LOG")"
assert_contains "an empty query still switches" "switch-client -t %1" "$log"
case "$log" in
    *search-forward*) bad=1 ;;
    *) bad= ;;
esac
assert_eq "an empty query searches nothing" "" "$bad"

# 4. with no panes there is nothing to search: a message, not silence
cat > "$STUB_BIN/tmux" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${STUB_TMUX_LOG:-/dev/null}"
exit 0
STUB
chmod +x "$STUB_BIN/tmux"
: > "$STUB_TMUX_LOG"
"$REPO_ROOT/scripts/search.sh" >/dev/null 2>&1
rc=$?
case "$rc" in 0) ok= ;; *) ok=1 ;; esac
assert_eq "no panes exits non-zero" "1" "$ok"
assert_contains "no panes is announced" "tmux-fzf: no panes to search" "$(cat "$STUB_TMUX_LOG")"

finish "search.sh scrollback search"
