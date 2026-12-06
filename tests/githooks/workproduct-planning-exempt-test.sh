#!/usr/bin/env bash
# Out of band test for the planning-path exemption list of the work-product
# commit lint.
#
# Drives real commits through the hooks in a scratch repository: only a commit
# attempt shows whether the lint stops it. Every rule has a case that must be
# accepted and one that must be refused, so a lint that exempts everything fails
# here, as does one that exempts nothing.
#
# Hooks come from WORKPRODUCT_HOOKS_DIR (default: scripts/githooks of this
# checkout).
#
# Usage: bash tests/githooks/workproduct-planning-exempt-test.sh
set -u

here=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
hooks=${WORKPRODUCT_HOOKS_DIR:-$here/scripts/githooks}
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

pass=0; fail=0

# Banned literals are split so this file does not hold the strings it tests.
PLANDIR=".plan""ning/"
PLANLINE="see ${PLANDIR}STATE.md"
ATTR="Gener""ated with Cla""ude Code"
LIST=.dsmr-workproduct-planning-exempt
EM=$(printf '\xe2\x80\x94')
IDX="pha""se-3"

# red_control LABEL ANCHOR INSERT CASE...: run the suite against a scratch copy of
# the hooks with INSERT placed directly after the line ANCHOR. The control fires
# when the run fails and every named CASE reports FAIL; it is silent when the
# anchor is missing or a named case still passes.
red_control() {
  local label="$1" anchor="$2" insert="$3" d c missing=""
  shift 3
  d=$(mktemp -d -p "$scratch")
  cp "$here"/scripts/githooks/{dsmr-workproduct-lint.sh,dsmr-shell-lint.sh,commit-msg,pre-commit} "$d/"
  awk -v a="$anchor" -v ins="$insert" '{ print } $0 == a { print ins }' \
    "$here/scripts/githooks/dsmr-workproduct-lint.sh" > "$d/dsmr-workproduct-lint.sh"
  if cmp -s "$here/scripts/githooks/dsmr-workproduct-lint.sh" "$d/dsmr-workproduct-lint.sh"; then
    echo "RED CONTROL SILENT $label: anchor '$anchor' not found"; red_silent=$((red_silent + 1)); return
  fi
  if WORKPRODUCT_HOOKS_DIR="$d" bash "${BASH_SOURCE[0]}" > "$d/out" 2>&1; then
    echo "RED CONTROL SILENT $label: suite still passes"; red_silent=$((red_silent + 1)); return
  fi
  for c in "$@"; do
    grep -aqF -- "FAIL  $c:" "$d/out" || missing="$missing [$c]"
  done
  if [ -n "$missing" ]; then
    echo "RED CONTROL SILENT $label: cases still pass:$missing"; red_silent=$((red_silent + 1))
  else
    echo "red control $label: fired"; red_fired=$((red_fired + 1))
  fi
}

if [ "${1:-}" = "--red-controls" ]; then
  red_fired=0; red_silent=0
  red_control "no exemptions" 'planning_exempt_excludes() {' 'plan_ex=(); return 0' \
    "listed directory passes" "listed file passes" \
    "entry outside the repository refused, valid entry kept" \
    "staged list edit applies in the same commit" "list with CRLF line endings applies"
  red_control "no all-path refusal" 'exempt_entry_covers_all() {' 'return 1' \
    "entry '**' refused" "entry '.' refused" "entry './' refused" \
    "entry '**/*' refused" "entry '*' refused"
  red_control "git probe accepts everything" 'exempt_entry_git_ok() {' 'return 0' \
    "outside-repository entry does not open the check" \
    "entry outside the repository refused, valid entry kept"
  # shellcheck disable=SC2016  # the insert is code for the hook copy, expanded there
  red_control "list read from the working tree" 'planning_exempt_list() {' \
    'cat "$PLANNING_EXEMPT_FILE"; return 0' \
    "unstaged list edit does not widen" "staged list removal applies in the same commit"
  echo "red controls: $red_fired fired, $red_silent silent"
  [ "$red_fired" -eq 4 ] && [ "$red_silent" -eq 0 ]
  exit
fi

repo="$scratch/repo"
git init -q "$repo"
git -C "$repo" config user.name "Hook Test"
git -C "$repo" config user.email "hook-test@example.invalid"
git -C "$repo" config commit.gpgsign false
git -C "$repo" config core.autocrlf false
git -C "$repo" config dsmr.shellcheck.enabled false
for f in dsmr-workproduct-lint.sh dsmr-shell-lint.sh commit-msg pre-commit; do
  cp "$hooks/$f" "$repo/.git/hooks/$f"
  chmod 755 "$repo/.git/hooks/$f"
done
printf 'seed\n' > "$repo/seed.txt"
git -C "$repo" add seed.txt
git -C "$repo" commit -q --no-verify -m "seed"
base=$(git -C "$repo" rev-parse HEAD)

# put PATH CONTENT: write the file and stage it.
put() {
  mkdir -p "$(dirname "$repo/$1")"
  printf '%s\n' "$2" > "$repo/$1"
  git -C "$repo" add -- "$1"
}

# put_list ENTRY...: stage the list holding the repository's own list plus the
# given entries.
put_list() {
  local e
  cp "$here/$LIST" "$repo/$LIST"
  for e in "$@"; do printf '%s\n' "$e" >> "$repo/$LIST"; done
  git -C "$repo" add -- "$LIST"
}

# fixture_fail NAME REASON: count a case whose fixture is not the intended one.
fixture_fail() {
  fail=$((fail + 1)); echo "FAIL  $1: fixture: $2"
}

# run_case NAME accepted|refused NEEDLE...: commit what is staged, compare the
# outcome, require every needle in the output, return to the case base.
run_case() {
  local name="$1" want="$2" got n bad=""
  shift 2
  if git -C "$repo" commit -q -m "add a file" >"$scratch/out" 2>&1; then got=accepted; else got=refused; fi
  for n in "$@"; do
    grep -aqF -- "$n" "$scratch/out" || bad="$bad [$n]"
  done
  if [ "$got" != "$want" ]; then
    fail=$((fail + 1)); echo "FAIL  $name: wanted $want, got $got"; sed 's/^/        /' "$scratch/out"
  elif [ -n "$bad" ]; then
    fail=$((fail + 1)); echo "FAIL  $name: output lacks$bad"; sed 's/^/        /' "$scratch/out"
  else
    pass=$((pass + 1)); echo "ok    $name ($got)"
  fi
  git -C "$repo" reset -q --hard "$base"
  git -C "$repo" clean -fdq
}

# 1. No list in the index: the full check.
put tests/exclude/fixtures/exclude-record/exclude "$PLANLINE"
run_case "no list: listed path refused" refused "AI-attribution or" "$PLANLINE"

# 2. The repository's own list passes the lint, and becomes the base.
put_list
git -C "$repo" commit -q -m "add the list" >"$scratch/out" 2>&1
list_rc=$?
if [ "$list_rc" -eq 0 ] && ! grep -aqF -- "refused exemption" "$scratch/out"; then
  pass=$((pass + 1)); echo "ok    repository list passes the lint (accepted)"
else
  fail=$((fail + 1)); echo "FAIL  repository list passes the lint: status $list_rc"; sed 's/^/        /' "$scratch/out"
fi
base=$(git -C "$repo" rev-parse HEAD)
git -C "$repo" reset -q --hard "$base"

# 3-4. Listed paths carry the planning path.
put tests/exclude/fixtures/exclude-record/exclude "$PLANLINE"
run_case "listed directory passes" accepted
put src/project-exclude.lisp "(defparameter *pattern* \"${PLANDIR}\")"
run_case "listed file passes" accepted

# 5-6. Unlisted paths, including a near miss, stay refused, with the hint.
put tests/other/exclude-record "$PLANLINE"
run_case "unlisted path refused" refused "AI-attribution or" "$PLANLINE" ".dsmr-workproduct-planning-exempt"
put src/project-exclude-record.lisp "(defparameter *pattern* \"${PLANDIR}\")"
run_case "near-miss path refused" refused "AI-attribution or"

# 7. Only the planning-path check is skipped.
put tests/exclude/attribution.lisp ";; ${ATTR}"
run_case "listed file: attribution refused" refused "$ATTR"

# 8. An entry that covers every path is refused.
put_list '**'
put tests/other/exclude-record "$PLANLINE"
run_case "entry '**' refused" refused "refused exemption '**'" "AI-attribution or"

# 9. An entry git rejects is refused and the valid entry still applies.
put_list '../outside' '/abs'
put tests/exclude/fixtures/exclude-record/exclude "$PLANLINE"
run_case "entry outside the repository refused, valid entry kept" accepted \
  "refused exemption '../outside'" "refused exemption '/abs'"

# Planning index and long dash on listed paths still refuse.
put tests/exclude/index.lisp ";; Run ${IDX} first."
run_case "listed file: planning index refused" refused "internal planning/coordination index"
put tests/exclude/notes.md "The exclude list ${EM} here."
run_case "listed prose file: long dash refused" refused "long dash in prose"

# The list is read from the index.
printf '%s\n' 'tests/other/' >> "$repo/$LIST"
if git -C "$repo" diff --quiet -- "$LIST"; then
  fixture_fail "unstaged list edit does not widen" "working-tree list was not changed"
fi
put tests/other/exclude-record "$PLANLINE"
run_case "unstaged list edit does not widen" refused "$PLANLINE"
put_list 'tests/other/'
put tests/other/exclude-record "$PLANLINE"
run_case "staged list edit applies in the same commit" accepted
git -C "$repo" rm --cached -q -- "$LIST"
[ -f "$repo/$LIST" ] || fixture_fail "staged list removal applies in the same commit" "working-tree list is gone"
put tests/exclude/fixtures/exclude-record/exclude "$PLANLINE"
run_case "staged list removal applies in the same commit" refused "$PLANLINE"

# The list is always scanned, even when it names itself.
put_list "$LIST" "# ${PLANLINE}"
run_case "list naming itself is still scanned" refused "# ${PLANLINE}"

# Entries covering every path are refused.
for e in . ./ '**/*'; do
  put_list "$e"
  put tests/other/exclude-record "$PLANLINE"
  run_case "entry '$e' refused" refused "refused exemption '$e'" "$PLANLINE"
done
put_list '*'
put exclude-record.txt "$PLANLINE"
run_case "entry '*' refused" refused "refused exemption '*'" "$PLANLINE"

# A rejected entry never empties the scan for the rest of the commit.
put_list '../outside'
put tests/other/exclude-record "$PLANLINE"
run_case "outside-repository entry does not open the check" refused "$PLANLINE" "refused exemption '../outside'"

# CRLF line endings in the list.
printf '# crlf list\r\ntests/exclude/\r\n' > "$repo/$LIST"
git -C "$repo" add -- "$LIST"
git -C "$repo" show ":0:$LIST" > "$scratch/blob"
grep -aqF -- "$(printf '\r')" "$scratch/blob" || fixture_fail "list with CRLF line endings applies" "staged list holds no CR"
put tests/exclude/fixtures/exclude-record/exclude "$PLANLINE"
run_case "list with CRLF line endings applies" accepted

echo "planning exemption: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
