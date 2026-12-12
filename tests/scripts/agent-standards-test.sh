#!/usr/bin/env bash
#
# Checks the work-product standards section carried by the agent
# definitions, run by `make test-agent-standards`.
#
# The section runs from its "## Work-product standards" heading to the next
# "## " heading. Both definitions must carry it, byte-identical, within its
# byte budget, with no long dash and no planning index, and naming each rule
# it exists to state. Each planted control edits a scratch copy and must make
# the check it targets fail, so a green run cannot come from a check that
# never fails.
#
# Usage: tests/scripts/agent-standards-test.sh

set -euo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
LISP_DEF=${AST_LISP_DEF:-$REPO_ROOT/agents/lisp-developer.md}
SHELL_DEF=${AST_SHELL_DEF:-$REPO_ROOT/agents/shell-developer.md}
HEADING='## Work-product standards'
BUDGET=1800

WORK=$(mktemp -d "${TMPDIR:-/tmp}/agent-standards-test.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

FAILED=0
DETAIL=''
pass() { printf 'PASS %s\n' "$1"; }
fail() { printf 'FAIL %s: %s\n' "$1" "$2"; FAILED=$((FAILED + 1)); }

# Print the section of FILE: the heading line and every line up to, not
# including, the next line starting "## ".
section() {
    awk -v h="$HEADING" '$0 == h { p = 1; print; next } p && /^## / { exit } p { print }' "$1"
}

# Each check takes the two definition files, returns 0 when it holds, and
# otherwise returns 1 with DETAIL set.
check_exists() {
    local f
    for f in "$1" "$2"; do
        if [[ -z $(section "$f") ]]; then DETAIL="no section in $f"; return 1; fi
    done
}

check_identical() {
    if ! cmp -s <(section "$1") <(section "$2"); then
        DETAIL="sections differ between $1 and $2"; return 1
    fi
}

check_budget() {
    local f n
    for f in "$1" "$2"; do
        n=$(section "$f" | wc -c)
        if (( n > BUDGET )); then DETAIL="$f section is $n bytes, budget $BUDGET"; return 1; fi
    done
}

check_dash() {
    local f n
    for f in "$1" "$2"; do
        n=$(section "$f" | LC_ALL=C.UTF-8 grep -caP '[\x{2013}\x{2014}]' || true)
        if [[ $n != 0 ]]; then DETAIL="$f section has $n lines with a long dash"; return 1; fi
    done
}

check_leak() {
    local f n
    for f in "$1" "$2"; do
        n=$(section "$f" | grep -cE 'MEM-[0-9]|[Pp]hase [0-9]|[Pp]lan [0-9]|[Ww]ave [0-9]' || true)
        if [[ $n != 0 ]]; then DETAIL="$f section has $n lines with a planning index"; return 1; fi
    done
}

check_names() {
    local f s term
    for f in "$1" "$2"; do
        s=$(section "$f")
        for term in 'planning index' 'Oxford comma' 'Canadian' 'em dash' '-ize' \
                    'attribution line' 'Never delete'; do
            if ! grep -qF -- "$term" <<<"$s"; then
                DETAIL="$f section does not name '$term'"; return 1
            fi
        done
    done
}

# Run check NAME over the two files and print its result.
run_check() {
    local name=$1
    DETAIL=''
    if "check_$name" "$2" "$3"; then pass "$name"; else fail "$name" "$DETAIL"; fi
}

# Run check NAME over a planted copy; the control passes when the check fails.
run_control() {
    local name=$1
    DETAIL=''
    if "check_$name" "$2" "$3"; then
        fail "control-$name" "check $name passed on a planted copy"
    else
        pass "control-$name"
    fi
}

# Copy FILE to OUT with LINE inserted directly after the section heading.
plant_line() {
    awk -v h="$HEADING" -v line="$2" '{ print } $0 == h { print line }' "$1" >"$3"
}

for name in exists identical budget dash leak names; do
    run_check "$name" "$LISP_DEF" "$SHELL_DEF"
done

# Planted strings are built at run time so this file carries neither a long
# dash nor a planning index.
dash=$(printf '\xe2\x80\x94')
index=$(printf 'Ph%s 41' ase)
padding=$(printf '%*s' $((BUDGET + 100)) '' | tr ' ' x)

sed 's/short kebab-case/short snake-case/' "$SHELL_DEF" >"$WORK/shell-changed.md"
if cmp -s "$SHELL_DEF" "$WORK/shell-changed.md"; then
    fail "control-identical" "the planted word change did not apply"
else
    run_control identical "$LISP_DEF" "$WORK/shell-changed.md"
fi

plant_line "$LISP_DEF" "$padding" "$WORK/lisp-padded.md"
run_control budget "$WORK/lisp-padded.md" "$SHELL_DEF"

plant_line "$LISP_DEF" "Rule one $dash rule two." "$WORK/lisp-dash.md"
run_control dash "$WORK/lisp-dash.md" "$SHELL_DEF"

plant_line "$SHELL_DEF" "Added in $index." "$WORK/shell-leak.md"
run_control leak "$LISP_DEF" "$WORK/shell-leak.md"

if (( FAILED > 0 )); then
    printf '%d check(s) failed\n' "$FAILED"
    exit 1
fi
printf 'all checks passed\n'
