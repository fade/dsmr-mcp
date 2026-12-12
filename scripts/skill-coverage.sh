#!/usr/bin/env bash
#
# Check that a skill's SKILL.md lost no text against an older revision of it:
# every old line must survive in the new SKILL.md or in a reference/*.md file
# beside it, and the parts an agent acts on must stay in SKILL.md itself.
#
# Usage:
#   scripts/skill-coverage.sh [--rules] --base REV NAME...
#       Read skills/NAME/SKILL.md at REV with git show and check it against
#       the working directory skills/NAME.
#   scripts/skill-coverage.sh [--rules] --old FILE --dir DIR
#       Check FILE against the skill directory DIR.
#
#   --rules  also list every restated rule head beside its replacement; the
#            listing never changes the exit status.
#
# Lines compare after trimming leading and trailing whitespace; blank lines
# and fence lines are not checked. Findings, one per line:
#   missing L<n>             old line in neither SKILL.md nor reference/*.md
#   not-in-skill L<n>        fenced line, heading or lone code-span command
#                            absent from SKILL.md itself
#   headings-differ          heading list differs in text or order
#   frontmatter-differs      frontmatter not byte-identical
#   unlinked reference/F.md  reference file named nowhere in SKILL.md
#   unrestated-rule L<n>     rule head neither kept nor in reference/restated.tsv
#   restatement-missing L<n> mapped replacement is not a line of SKILL.md
#   bad-map-entry            malformed, duplicate, non-rule or redundant entry
#   retirement-missing L<n>  retired.tsv replacement is not a line of SKILL.md
# A rule head is an old line outside fences that, after an optional list
# marker and an optional leading "**", opens with U+26D4, U+2B50 or U+26A0.
# restated.tsv holds "<old line number> TAB <restating SKILL.md line>"; "#"
# lines and blank lines are ignored. Only reference/*.md counts as moved text.
# reference/retired.tsv retires old text on purpose. It holds "<n> TAB <line>"
# or "<first>-<last> TAB <line>": the old line numbers retired, and the
# SKILL.md line that now does their job. Retired lines are exempt from
# missing and not-in-skill. An entry is a bad-map-entry when it is malformed,
# runs backwards or past the old file's end, covers a heading or a rule head
# (a rule head goes through restated.tsv), overlaps another entry, or covers
# no line that is not already kept verbatim in SKILL.md.
#
# Exit: 0 clean, 1 any finding, 2 usage error, unreadable input or failed
# git show. Writes nothing inside the tree.

set -uo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

usage() {
    printf 'usage: %s [--rules] --base REV NAME...\n       %s [--rules] --old FILE --dir DIR\n' "$0" "$0" >&2
    exit 2
}

SCRATCH=$(mktemp -d) || exit 2
trap 'rm -rf "$SCRATCH"' EXIT

# File text reaches awk only as input records; values pass through ENVIRON.
# shellcheck disable=SC2016 # awk program text, not shell expansions
AWK_PROG='
function trim(s) { sub(/^[[:space:]]+/, "", s); sub(/[[:space:]]+$/, "", s); return s }
function is_fence(t) { return substr(t, 1, 3) == "```" }
function is_heading(raw) { return raw ~ /^(#|##|###|####|#####|######) / }
function is_rule(t,   s) {
    s = t
    sub(/^(- |\* |[0-9]+\. )/, "", s)
    sub(/^\*\*/, "", s)
    return index(s, G1) == 1 || index(s, G2) == 1 || index(s, G3) == 1
}
BEGIN { G1 = "\342\233\224"; G2 = "\342\255\220"; G3 = "\342\232\240" }
FNR == 1 { infence = 0 }
kind == "map" {
    if ($0 ~ /^[[:space:]]*$/ || $0 ~ /^#/) next
    tab = index($0, "\t")
    num = tab ? substr($0, 1, tab - 1) : ""
    rep = tab ? trim(substr($0, tab + 1)) : ""
    nm++
    mraw[nm] = $0; mnum[nm] = num; mrep[nm] = rep
    next
}
kind == "retired" {
    if ($0 ~ /^[[:space:]]*$/ || $0 ~ /^#/) next
    tab = index($0, "\t")
    nr++
    rraw[nr] = $0
    rspec[nr] = tab ? substr($0, 1, tab - 1) : ""
    rrep[nr] = tab ? trim(substr($0, tab + 1)) : ""
    next
}
kind == "new" {
    t = trim($0)
    newset[t] = 1
    nn++; newraw[nn] = $0
    if (is_fence(t)) { infence = !infence; next }
    if (!infence && is_heading($0)) { nh++; newhead[nh] = $0 }
    next
}
kind == "ref" { refset[trim($0)] = 1; next }
kind == "old" {
    t = trim($0)
    no = FNR; oldraw[no] = $0; oldt[no] = t
    if (is_fence(t)) { oldfence[no] = 1; infence = !infence; next }
    oldin[no] = infence
    if (!infence && is_heading($0)) { oh++; oldhead[oh] = $0; ishead[no] = 1 }
    if (!infence && t != "" && is_rule(t)) { rule[no] = 1; nrule++ }
    next
}
END {
    for (i = 1; i <= nr; i++) {
        spec = rspec[i]
        if (spec !~ /^[0-9]+(-[0-9]+)?$/ || rrep[i] == "") { print "bad-map-entry " rraw[i] ": not <n>[-<n>] TAB <line>"; continue }
        first = spec; last = spec
        if (index(spec, "-")) { first = substr(spec, 1, index(spec, "-") - 1); last = substr(spec, index(spec, "-") + 1) }
        first += 0; last += 0
        if (first < 1 || last < first || last > no) { print "bad-map-entry " rraw[i] ": range not inside the old file"; continue }
        why = ""; checked = 0; keptn = 0
        for (l = first; l <= last && why == ""; l++) {
            if (l in ishead) why = "L" l " is a heading"
            else if (l in rule) why = "L" l " is a rule head (use restated.tsv)"
            else if (l in retired) why = "overlaps another entry at L" l
        }
        if (why != "") { print "bad-map-entry " rraw[i] ": " why; continue }
        for (l = first; l <= last; l++) {
            t = oldt[l]
            if (t == "" || (l in oldfence)) continue
            checked++
            if (t in newset) keptn++
        }
        if (checked == keptn) { print "bad-map-entry " rraw[i] ": every line is kept verbatim or none is checked"; continue }
        for (l = first; l <= last; l++) retired[l] = i
        nretired += checked - keptn
        if (!(rrep[i] in newset)) print "retirement-missing L" first ": " rrep[i]
    }
    for (i = 1; i <= nm; i++) {
        n = mnum[i]
        if (n !~ /^[0-9]+$/ || mrep[i] == "") { print "bad-map-entry " mraw[i] ": not <number> TAB <line>"; continue }
        n += 0
        if (!(n in rule)) { print "bad-map-entry " mraw[i] ": L" n " is not a rule head"; continue }
        if (n in mapped) { print "bad-map-entry " mraw[i] ": duplicate L" n; continue }
        if (oldt[n] in newset) { print "bad-map-entry " mraw[i] ": L" n " is kept verbatim"; continue }
        mapped[n] = mrep[i]
    }
    for (l = 1; l <= no; l++) {
        t = oldt[l]
        if (t == "" || (l in oldfence)) continue
        if (l in retired) continue
        if (!(t in newset) && !(t in refset)) print "missing L" l ": " t
        if (oldin[l]) {
            if (!(t in newset)) print "not-in-skill L" l ": " t
        } else if (is_heading(oldraw[l])) {
            if (!(t in newset)) print "not-in-skill L" l ": " t
        } else if (t ~ /^`[^`]*`[,.:;]?$/) {
            span = t; sub(/^`/, "", span); sub(/`[,.:;]?$/, "", span)
            if (index(span, " ")) {
                found = 0
                for (k = 1; k <= nn && !found; k++) if (index(newraw[k], span)) found = 1
                if (!found) print "not-in-skill L" l ": " t
            }
        }
        if (l in rule) {
            if (t in newset) kept++
            else if (l in mapped) {
                restated++
                if (!(mapped[l] in newset)) print "restatement-missing L" l ": " mapped[l]
            } else print "unrestated-rule L" l ": " t
        }
    }
    m = (oh > nh) ? oh : nh
    for (i = 1; i <= m; i++) {
        if (oldhead[i] != newhead[i]) {
            print "headings-differ: old \"" oldhead[i] "\" new \"" newhead[i] "\""
            break
        }
    }
    for (l = 1; l <= no; l++)
        if (l in mapped) print "RULES restated L" l ": " oldt[l] " => " mapped[l]
    printf "COUNTS rule_heads=%d kept=%d restated=%d retired=%d\n", nrule, kept, restated, nretired
}
'

# frontmatter FILE: lines 1 through the second "---" line.
frontmatter() {
    awk '{ print } /^---$/ && ++n == 2 { exit }' "$1"
}

# check_skill LABEL OLD DIR: print the report; return 0, 1 or 2.
check_skill() {
    local label=$1 old=$2 dir=$3
    local new=$dir/SKILL.md refdir=$dir/reference map retired
    local -a refs=() args=()
    local f out findings rules counts before after refbytes=0 nfind

    if [[ ! -r $old ]]; then printf 'error: cannot read %s\n' "$old" >&2; return 2; fi
    if [[ ! -r $new ]]; then printf 'error: cannot read %s\n' "$new" >&2; return 2; fi
    if [[ -d $refdir ]]; then
        for f in "$refdir"/*.md; do [[ -e $f ]] && refs+=("$f"); done
    fi
    map=/dev/null
    [[ -f $refdir/restated.tsv ]] && map=$refdir/restated.tsv
    retired=/dev/null
    [[ -f $refdir/retired.tsv ]] && retired=$refdir/retired.tsv

    args=(kind=map "$map" kind=retired "$retired" kind=new "$new")
    for f in "${refs[@]}"; do
        if [[ ! -r $f ]]; then printf 'error: cannot read %s\n' "$f" >&2; return 2; fi
        args+=(kind=ref "$f")
        refbytes=$((refbytes + $(wc -c <"$f")))
    done
    args+=(kind=old "$old")

    out=$(LC_ALL=C awk "$AWK_PROG" "${args[@]}") || { printf 'error: awk failed on %s\n' "$label" >&2; return 2; }
    findings=$(printf '%s\n' "$out" | grep -vE '^(RULES|COUNTS) ')
    rules=$(printf '%s\n' "$out" | sed -n 's/^RULES //p')
    counts=$(printf '%s\n' "$out" | sed -n 's/^COUNTS //p')

    if ! cmp -s <(frontmatter "$old") <(frontmatter "$new"); then
        findings+=$'\n''frontmatter-differs'
    fi
    for f in "${refs[@]}"; do
        grep -qF "reference/${f##*/}" "$new" || findings+=$'\n'"unlinked reference/${f##*/}"
    done
    findings=$(printf '%s\n' "$findings" | sed '/^$/d')

    before=$(wc -c <"$old"); after=$(wc -c <"$new")
    printf 'skill=%s before=%d after=%d percent=%s reference=%d reference_files=%d %s\n' \
        "$label" "$before" "$after" "$(awk -v a="$after" -v b="$before" 'BEGIN { printf "%.1f", b ? a * 100 / b : 0 }')" \
        "$refbytes" "${#refs[@]}" "$counts"
    [[ -n $findings ]] && printf '%s\n' "$findings"
    [[ $RULES == 1 && -n $rules ]] && printf '%s\n' "$rules"
    if [[ -z $findings ]]; then
        printf 'coverage OK %s\n' "$label"
        return 0
    fi
    nfind=$(printf '%s\n' "$findings" | wc -l)
    printf 'coverage FAILED %s: %d finding(s)\n' "$label" "$nfind"
    return 1
}

RULES=0 BASE='' OLD='' DIR=''
NAMES=()
while (($#)); do
    case $1 in
        --rules) RULES=1; shift ;;
        --base) (($# >= 2)) || usage; BASE=$2; shift 2 ;;
        --old) (($# >= 2)) || usage; OLD=$2; shift 2 ;;
        --dir) (($# >= 2)) || usage; DIR=$2; shift 2 ;;
        -*) usage ;;
        *) NAMES+=("$1"); shift ;;
    esac
done

status=0
if [[ -n $BASE ]]; then
    [[ -z $OLD && -z $DIR && ${#NAMES[@]} -gt 0 ]] || usage
    for name in "${NAMES[@]}"; do
        old=$SCRATCH/$name.old
        if ! git -C "$REPO_ROOT" show "$BASE:skills/$name/SKILL.md" >"$old"; then
            printf 'error: git show %s:skills/%s/SKILL.md failed\n' "$BASE" "$name" >&2
            exit 2
        fi
        check_skill "$name" "$old" "$REPO_ROOT/skills/$name"
        rc=$?
        ((rc > status)) && status=$rc
    done
elif [[ -n $OLD && -n $DIR ]]; then
    ((${#NAMES[@]} == 0)) || usage
    check_skill "${DIR%/}" "$OLD" "$DIR"
    status=$?
else
    usage
fi
exit "$status"
