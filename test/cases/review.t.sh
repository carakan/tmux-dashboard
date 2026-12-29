#!/usr/bin/env bash
# scripts/review.sh — diff review with line comments: the file list with
# +/- counts, per-line drafts that survive in a cache file, and the assembled
# numbered review round sent as one prompt. The fzf stub here replays a
# scripted sequence of picks and typed comments instead of a real terminal.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

stub_tmux
export STUB_TMUX_LOG="$SANDBOX/tmux.log"
: > "$STUB_TMUX_LOG"
export XDG_CACHE_HOME="$SANDBOX/cache"
export HOME="$SANDBOX"
R="$REPO_ROOT/scripts/review.sh"

# a scratch repo with one committed base and two dirty files
REPO="$SANDBOX/repo"
mkdir -p "$REPO"
git -C "$REPO" init -q
printf 'one\ntwo\nthree\n' > "$REPO/a.txt"
printf 'b\n' > "$REPO/b.txt"
git -C "$REPO" add -A
git -C "$REPO" -c user.email=t@e -c user.name=t commit -qm base
printf 'four\nfive\n' >> "$REPO/a.txt"
printf 'c\n' >> "$REPO/b.txt"

# the fzf stub: one scripted answer per call, dumped stdin kept per call
cat > "$STUB_BIN/fzf" <<STUB
#!/usr/bin/env bash
nf="$SANDBOX/fzf-n"
n=\$(( \$(cat "\$nf" 2>/dev/null || echo 0) + 1 ))
echo "\$n" > "\$nf"
cat > "$SANDBOX/fzf-stdin-\$n"
ans=\$(sed -n "\${n}p" "$SANDBOX/answers")
case "\$ans" in
    pick:*) sed -n "\${ans#pick:}p" "$SANDBOX/fzf-stdin-\$n" ;;
    text:*) printf '%s\n' "\${ans#text:}" ;;
    quit*) exit 1 ;;
esac
STUB
chmod +x "$STUB_BIN/fzf"
export REVIEW_FZF_ANSWERS="$SANDBOX/answers"

# 1. the changed files and their counts
out=$("$R" files "$REPO")
assert_contains "files lists the dirty files" "a.txt +2 -0" "$out"

# 2. the changed lines carry their new line numbers
out=$("$R" lines a.txt "$REPO")
assert_contains "lines carries new line numbers" "4  four" "$out"

# 3. the picker drafts a comment for a changed line
rm -f "$SANDBOX/fzf-n"
printf 'pick:1\npick:2\ntext:fix the off-by-one\nquit\n' > "$REVIEW_FZF_ANSWERS"
"$R" "$REPO" >/dev/null 2>&1 || true
out=$("$R" drafts "$REPO")
assert_contains "the draft survives in the cache" "C1" "$out"
assert_contains "the draft carries the file and line" "a.txt:5" "$out"
assert_contains "the draft carries the text" "fix the off-by-one" "$out"
case "$(sed -n '1p' "$SANDBOX/fzf-stdin-1")" in
    a.txt*) TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the file picker lists the changed files" ;;
    *)      TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the file picker lists the changed files" ;;
esac

# 4. the round goes out as one numbered prompt and the draft is marked sent
"$R" send "$REPO" %3
log="$(cat "$STUB_TMUX_LOG")"
assert_contains "the round is one numbered prompt" "review round for repo:" "$log"
assert_contains "the round numbers the draft" "1. a.txt:5: fix the off-by-one" "$log"
case "$log" in
    *"send-keys -t %3 Enter"*) TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   the round presses Enter once" ;;
    *)                         TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the round presses Enter once" ;;
esac
out=$("$R" drafts "$REPO")
assert_contains "the sent draft is marked sent" "[sent]" "$out"

# 5. a second draft; handled drafts drop out of the next round
rm -f "$SANDBOX/fzf-n"
printf 'pick:1\npick:1\ntext:rename this\nquit\n' > "$REVIEW_FZF_ANSWERS"
"$R" "$REPO" >/dev/null 2>&1 || true
"$R" handled C1 "$REPO"
: > "$STUB_TMUX_LOG"
"$R" send "$REPO" %3
log="$(cat "$STUB_TMUX_LOG")"
assert_contains "the next round renumbers from one" "1. a.txt:4: rename this" "$log"
case "$log" in
    *"off-by-one"*) TESTS_FAIL=$((TESTS_FAIL+1)); echo "  FAIL the handled draft leaked into the round" ;;
    *)              TESTS_PASS=$((TESTS_PASS+1)); echo "  ok   handled drafts drop out of the round" ;;
esac

# 6. a clean repo says so instead of opening an empty picker
CLEAN="$SANDBOX/clean"
mkdir -p "$CLEAN"
git -C "$CLEAN" init -q
printf 'x\n' > "$CLEAN/c.txt"
git -C "$CLEAN" add -A
git -C "$CLEAN" -c user.email=t@e -c user.name=t commit -qm base
: > "$STUB_TMUX_LOG"
"$R" "$CLEAN" >/dev/null 2>&1 || true
assert_contains "a clean repo reports nothing to review" "nothing to review" "$(cat "$STUB_TMUX_LOG")"

finish "review.sh"