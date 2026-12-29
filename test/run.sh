#!/usr/bin/env bash
# Test runner: executes every test/cases/*.t.sh in its own sandbox and
# summarizes. No live tmux server and no real fzf required — both are
# stubbed (test/lib.sh).
#
#   test/run.sh          run everything
#   test/run.sh mru      run cases matching "mru" by word boundary: the
#                        pattern must be a prefix of the case name or equal
#                        to one of its hyphen-delimited segments ("state"
#                        matches state-filter and state-lifecycle, "hub"
#                        matches agent-hub; a bare substring inside a
#                        segment does not match, so "review" does not match
#                        "preview"). A pattern matching no case prints a
#                        message and exits 1.

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
pattern="${1:-}"

# Word-boundary match on the case name (the file stem): the pattern must be a
# prefix of the name or equal to one of its hyphen-delimited segments. The
# quoted "$pat" keeps the pattern literal (no glob expansion).
name_matches() {
    local pat="$1" name="$2" seg
    case "$name" in "$pat"*) return 0 ;; esac
    local IFS='-'
    for seg in $name; do
        [ "$seg" = "$pat" ] && return 0
    done
    return 1
}

pass=0; fail=0; failed_names=""; matched=0

for case_file in "$here"/cases/*.t.sh; do
    name="$(basename "$case_file" .t.sh)"
    if [ -n "$pattern" ] && ! name_matches "$pattern" "$name"; then
        continue
    fi
    matched=$((matched + 1))
    if bash "$case_file"; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1)); failed_names="$failed_names $name"
    fi
done

if [ -n "$pattern" ] && [ "$matched" -eq 0 ]; then
    echo "no test case matches '$pattern'"
    exit 1
fi

echo
echo "cases: $pass passed, $fail failed${failed_names:+ ($failed_names)}"
[ "$fail" -eq 0 ]
