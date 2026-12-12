#!/usr/bin/env bash
#
# Test of scripts/skill-coverage.sh on the leader and worker skills: the tree
# must pass against BASE, and each planted control in a scratch copy must make
# the check go red.
#
# BASE names the revision whose SKILL.md text must survive in SKILL.md or in
# reference/*.md. Text retired on purpose is listed in reference/retired.tsv,
# beside the SKILL.md line that now does its job; a rule head goes through
# reference/restated.tsv instead. The retired controls read their target from
# that file at run time, and the leader's must hold an entry so they cannot
# pass vacuously.
#
# The size caps (leader 20000 bytes, worker 17500) are a one-time acceptance
# check for slimming the two skills against BASE b32fa70, not a standing
# invariant: a later edit that grows a skill past its cap revises or drops the
# cap, never cuts a rule to fit. The worker cap rose from 17000 when the
# BLOCKED convention note went in.
#
# Usage: bash tests/scripts/skill-coverage-test.sh
#   BASE  revision to check against (default b32fa70)

set -uo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
BASE=${BASE:-b32fa70}
CHECK=$REPO_ROOT/scripts/skill-coverage.sh

PASSED=0
FAILED=0
ok()   { printf '  ok    %s\n' "$1"; PASSED=$((PASSED + 1)); return 0; }
bad()  { printf '  FAIL  %s\n        %s\n' "$1" "${2:-}"; FAILED=$((FAILED + 1)); return 0; }

# if/else rather than `cond && ok || bad`, which would also report the failure
# branch whenever the success branch returns non-zero.
try() {
    local label=$1 detail=$2
    shift 2
    if "$@"; then ok "$label"; else bad "$label" "$detail"; fi
}

SCRATCH=$(mktemp -d) || exit 1
trap 'rm -rf "$SCRATCH"' EXIT

# Control lines, verbatim from the BASE text of each skill.
declare -A LOST CMD CAP
LOST[leader]='⚠ Measured 2026-08-15: with arming last, a leader completed a bring-up, held the correct identity,'
# The leader's command control is a fenced Step 4 line kept in SKILL.md; the
# older control line is retired in reference/retired.tsv.
# shellcheck disable=SC2088 # literal skill text, not a path to expand
CMD[leader]='~/.local/bin/dsmr-bus-watch --check-live --bus <TAG> --agent <sister> --namespace <sister-root>/'
CAP[leader]=20000
LOST[worker]='is running, the identity is right. Measured 2026-08-15: a sister reached its assigned work without'
# shellcheck disable=SC2088 # literal skill text, not a path to expand
CMD[worker]='~/.local/bin/dsmr-bus-watch --park --all-buses --agent <name> --namespace <absolute-project-root>/'
CAP[worker]=17500

# drop_trimmed FILE: delete lines whose trimmed text equals $CONTROL; print
# the number deleted.
drop_trimmed() {
    local file=$1 n
    n=$(awk '{ t = $0; sub(/^[[:space:]]+/, "", t); sub(/[[:space:]]+$/, "", t)
               if (t == ENVIRON["CONTROL"]) c++ } END { print c + 0 }' "$file")
    awk '{ t = $0; sub(/^[[:space:]]+/, "", t); sub(/[[:space:]]+$/, "", t)
           if (t != ENVIRON["CONTROL"]) print }' "$file" >"$file.tmp" && mv "$file.tmp" "$file"
    printf '%s\n' "$n"
}

# fresh_copy SKILL NAME: copy skills/SKILL to scratch; print the copy's path.
fresh_copy() {
    local dst=$SCRATCH/$1-$2
    rm -rf "$dst"
    cp -R "$REPO_ROOT/skills/$1" "$dst"
    printf '%s\n' "$dst"
}

# run_check OLD DIR: run the check, store output in OUT and status in RC.
run_check() {
    OUT=$(bash "$CHECK" --old "$1" --dir "$2" 2>&1)
    RC=$?
}

for s in leader worker; do
    old=$SCRATCH/$s.old
    if ! git -C "$REPO_ROOT" show "$BASE:skills/$s/SKILL.md" >"$old" 2>/dev/null; then
        bad "[$s] git show $BASE:skills/$s/SKILL.md" "failed"
        continue
    fi
    try "[$s] the BASE text differs from the working SKILL.md" "cmp found no difference" \
        test -n "$(cmp "$old" "$REPO_ROOT/skills/$s/SKILL.md" 2>&1)"

    out=$(bash "$CHECK" --base "$BASE" "$s" 2>&1); rc=$?
    before=$(wc -c <"$old")
    try "[$s] the tree passes against BASE" "rc=$rc out=$out" \
        test "$rc" = 0 -a -n "$(printf '%s\n' "$out" | grep -E "^skill=$s before=$before ")"

    size=$(wc -c <"$REPO_ROOT/skills/$s/SKILL.md")
    try "[$s] SKILL.md is within its size cap" "size=$size cap=${CAP[$s]}" \
        test "$size" -le "${CAP[$s]}"

    dir=$(fresh_copy "$s" untouched); run_check "$old" "$dir"
    try "[$s] an untouched copy passes" "rc=$RC out=$OUT" test "$RC" = 0

    # Lost line: removed from SKILL.md and every reference file.
    dir=$(fresh_copy "$s" lost); removed=0
    export CONTROL=${LOST[$s]}
    for f in "$dir"/SKILL.md "$dir"/reference/*.md; do
        [[ -e $f ]] || continue
        removed=$((removed + $(drop_trimmed "$f")))
    done
    run_check "$old" "$dir"
    try "[$s] a line deleted from SKILL.md and reference/ goes red" "removed=$removed rc=$RC out=$OUT" \
        test "$removed" -gt 0 -a "$RC" = 1 -a -n "$(printf '%s\n' "$OUT" | grep '^missing ' | grep -F -- "$CONTROL")"

    # Command moved: every SKILL.md line containing it goes to a reference file.
    dir=$(fresh_copy "$s" command)
    mkdir -p "$dir/reference"
    grep -F -- "${CMD[$s]}" "$dir/SKILL.md" >"$SCRATCH/moved" || true
    removed=$(wc -l <"$SCRATCH/moved")
    grep -vF -- "${CMD[$s]}" "$dir/SKILL.md" >"$dir/SKILL.md.tmp"; mv "$dir/SKILL.md.tmp" "$dir/SKILL.md"
    cat "$SCRATCH/moved" >>"$dir/reference/arming-and-listening.md"
    run_check "$old" "$dir"
    try "[$s] a command moved out of SKILL.md goes red" "removed=$removed rc=$RC out=$OUT" \
        test "$removed" -gt 0 -a "$RC" = 1 \
        -a -n "$(printf '%s\n' "$OUT" | grep '^not-in-skill ')" \
        -a -z "$(printf '%s\n' "$OUT" | grep '^missing ')"

    # Description changed; the original line is kept in reference/.
    dir=$(fresh_copy "$s" description)
    mkdir -p "$dir/reference"
    grep -m1 '^description:' "$dir/SKILL.md" >>"$dir/reference/arming-and-listening.md"
    sed -i '0,/^description:/s/^description:.*/description: planted control text/' "$dir/SKILL.md"
    run_check "$old" "$dir"
    try "[$s] a changed description goes red" "rc=$RC out=$OUT" \
        test "$RC" = 1 -a -n "$(printf '%s\n' "$OUT" | grep -x 'frontmatter-differs')"

    # Unlinked reference file.
    dir=$(fresh_copy "$s" unlinked)
    mkdir -p "$dir/reference"
    printf 'control\n' >"$dir/reference/unlinked-control.md"
    run_check "$old" "$dir"
    try "[$s] an unlinked reference file goes red" "rc=$RC out=$OUT" \
        test "$RC" = 1 -a -n "$(printf '%s\n' "$OUT" | grep -xF 'unlinked reference/unlinked-control.md')"

    # Rule-head controls read their target from the map at run time.
    map=$REPO_ROOT/skills/$s/reference/restated.tsv
    entry=$( [[ -f $map ]] && grep -vE '^(#|[[:space:]]*$)' "$map" | head -n 1)
    num=${entry%%$'\t'*}
    rep=${entry#*$'\t'}

    dir=$(fresh_copy "$s" unrestated)
    if [[ -n $entry ]]; then
        grep -vF -x -- "$entry" "$dir/reference/restated.tsv" >"$SCRATCH/map"
        cp "$SCRATCH/map" "$dir/reference/restated.tsv"
        run_check "$old" "$dir"
        try "[$s] a rule head moved to reference/ without a restatement goes red" "entry=$entry rc=$RC out=$OUT" \
            test "$RC" = 1 -a -n "$(printf '%s\n' "$OUT" | grep "^unrestated-rule L$num: ")"
    else
        bad "[$s] a rule head moved to reference/ without a restatement goes red" "no entry in $map"
    fi

    dir=$(fresh_copy "$s" restatement)
    if [[ -n $entry ]]; then
        export CONTROL=$rep
        removed=$(drop_trimmed "$dir/SKILL.md")
        run_check "$old" "$dir"
        try "[$s] a restatement missing from SKILL.md goes red" "removed=$removed rc=$RC out=$OUT" \
            test "$removed" -gt 0 -a "$RC" = 1 -a -n "$(printf '%s\n' "$OUT" | grep '^restatement-missing ')"
    else
        bad "[$s] a restatement missing from SKILL.md goes red" "no entry in $map"
    fi

    # Retired controls read their target from retired.tsv at run time.
    rmap=$REPO_ROOT/skills/$s/reference/retired.tsv
    rentry=$( [[ -f $rmap ]] && grep -vE '^(#|[[:space:]]*$)' "$rmap" | head -n 1)
    if [[ $s == leader ]]; then
        try "[$s] retired.tsv holds an entry, so the retired controls cannot pass vacuously" "no entry in $rmap" \
            test -n "$rentry"
    fi
    if [[ -n $rentry ]]; then
        rspec=${rentry%%$'\t'*}
        rrep=${rentry#*$'\t'}
        rfirst=${rspec%%-*}

        dir=$(fresh_copy "$s" retired-dropped)
        grep -vF -x -- "$rentry" "$dir/reference/retired.tsv" >"$SCRATCH/rmap"
        cp "$SCRATCH/rmap" "$dir/reference/retired.tsv"
        run_check "$old" "$dir"
        try "[$s] a retired line whose entry is dropped goes red" "entry=$rentry rc=$RC out=$OUT" \
            test "$RC" = 1 -a -n "$(printf '%s\n' "$OUT" | grep -E "^(missing|not-in-skill) L$rfirst: ")"

        dir=$(fresh_copy "$s" retirement)
        export CONTROL=$rrep
        removed=$(drop_trimmed "$dir/SKILL.md")
        run_check "$old" "$dir"
        try "[$s] a retirement whose replacement line is missing goes red" "removed=$removed rc=$RC out=$OUT" \
            test "$removed" -gt 0 -a "$RC" = 1 -a -n "$(printf '%s\n' "$OUT" | grep "^retirement-missing L$rfirst: ")"

        dir=$(fresh_copy "$s" retired-heading)
        hnum=$(grep -n -m1 '^## ' "$old" | cut -d: -f1)
        printf '%s\tbash ~/.claude/skills/leader/bringup-summary.sh\n' "$hnum" >>"$dir/reference/retired.tsv"
        run_check "$old" "$dir"
        try "[$s] a retired entry over a heading goes red" "hnum=$hnum rc=$RC out=$OUT" \
            test -n "$hnum" -a "$RC" = 1 -a -n "$(printf '%s\n' "$OUT" | grep "^bad-map-entry $hnum")"
    fi
done

printf '\n%d passed, %d failed\n' "$PASSED" "$FAILED"
((FAILED == 0 && PASSED > 0))
