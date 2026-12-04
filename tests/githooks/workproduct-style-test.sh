#!/usr/bin/env bash
# Out of band test for the style tier of the work-product commit lint.
#
# Drives real commits through this tree's hooks in a scratch repository: only a
# commit attempt shows whether the lint stops it. Each blocking rule has a case
# that must be refused and one that must be accepted, so a lint that refuses
# everything fails here, as does one that refuses nothing. Warn-only rules are
# checked for the warning they print.
#
# Usage: bash tests/githooks/workproduct-style-test.sh
set -u

here=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

pass=0; fail=0
EM=$(printf '\xe2\x80\x94')

repo="$scratch/repo"
git init -q "$repo"
git -C "$repo" config user.name "Hook Test"
git -C "$repo" config user.email "hook-test@example.invalid"
git -C "$repo" config commit.gpgsign false
for f in dsmr-workproduct-lint.sh dsmr-shell-lint.sh commit-msg pre-commit; do
  cp "$here/scripts/githooks/$f" "$repo/.git/hooks/$f"
  chmod 755 "$repo/.git/hooks/$f"
done
printf 'seed\n' > "$repo/seed.txt"
git -C "$repo" add seed.txt
git -C "$repo" commit -q --no-verify -m "seed"

# expect NAME refused|accepted PATH CONTENT [MESSAGE]
expect() {
  local name="$1" want="$2" path="$3" content="$4" msg="${5:-add a file}"
  mkdir -p "$(dirname "$repo/$path")"
  printf '%s\n' "$content" > "$repo/$path"
  git -C "$repo" add -- "$path"
  if git -C "$repo" commit -q -m "$msg" >"$scratch/out" 2>&1; then got=accepted; else got=refused; fi
  if [ "$got" = "$want" ] && [ "$want" = refused ] && ! grep -q 'style:' "$scratch/out"; then
    fail=$((fail + 1)); echo "FAIL  $name: refused, but not by the style tier"; sed 's/^/        /' "$scratch/out"
  elif [ "$got" = "$want" ]; then
    pass=$((pass + 1)); echo "ok    $name ($got)"
  else
    fail=$((fail + 1)); echo "FAIL  $name: wanted $want, got $got"; sed 's/^/        /' "$scratch/out"
  fi
  git -C "$repo" reset -q --hard HEAD
}

# Prose files take the block tier.
expect "clean prose"                 accepted docs/a.md  "The server reads the core at start."
expect "long dash in prose"          refused  docs/b.md  "The server reads the core ${EM} at start."
expect "load-bearing in prose"       refused  docs/c.org "This check is load-bearing."
expect "delve in prose"              refused  README.md  "Let us delve into the details."
expect "worth noting in prose"       refused  docs/d.md  "It's worth noting that the core is rebuilt."
expect "one warn word in prose"      accepted docs/e.md  "The parser is robust against truncated input."

# Source files only warn, and the warning must be printed.
expect "long dash in source"         accepted src/a.lisp "(defun f () \"a ${EM} b\")"
if grep -q 'long dash or stock phrase in source' "$scratch/out"; then
  pass=$((pass + 1)); echo "ok    source warning printed"
else
  fail=$((fail + 1)); echo "FAIL  source warning not printed"
fi

# Exemptions.
expect "skill file exempt"           accepted skills/x/SKILL.md "Delve ${EM} load-bearing."
ATTR="Gener""ated with Cla""ude Code"
IDX="pha""se-3"
PLAN=".plan""ning/STATE.md"   # split so this file does not hold the string it tests
expect "agent definition exempt"     accepted agents/x.md "Write to ${PLAN} ${EM} then stop."
expect "agents README not exempt"    refused  agents/README.md "Agents ${EM} here."
# expect_blocked NAME PATH CONTENT: refused by any tier.
expect_blocked() {
  local name="$1" path="$2" content="$3"
  mkdir -p "$(dirname "$repo/$path")"
  printf '%s\n' "$content" > "$repo/$path"
  git -C "$repo" add -- "$path"
  if git -C "$repo" commit -q -m "add a file" >"$scratch/out" 2>&1; then
    fail=$((fail + 1)); echo "FAIL  $name: accepted"
  else
    pass=$((pass + 1)); echo "ok    $name (refused)"
  fi
  git -C "$repo" reset -q --hard HEAD
}
expect_blocked "planning reference outside agents/"   docs/planref.md "See ${PLAN}."
expect_blocked "attribution in an agent definition"   agents/x.md "${ATTR}, and see ${PLAN}."
expect_blocked "planning index in an agent definition" agents/x.md "Run ${IDX} first."
expect_blocked "planning reference two levels down"   agents/sub/x.md "See ${PLAN}."
expect "agents subdirectory README linted" refused agents/sub/README.md "Agents ${EM} here."
expect_blocked "skill file still refuses a planning reference" skills/x/SKILL.md "See ${PLAN}."
expect "licence file exempt"         accepted LICENSE "Copyright ${EM} all rights."
expect "style guide exempt"          accepted docs/writing-style.org "Never write load-bearing or delve."
git -C "$repo" config --add dsmr.workproductlint.styleexempt 'fixtures/*'
expect "configured exemption"        accepted fixtures/f.md "A ${EM} fixture."
git -C "$repo" config --unset-all dsmr.workproductlint.styleexempt

# Commit messages.
expect "clean message"               accepted docs/m1.md "Plain." "docs: describe the core rebuild"
expect "dash in message"             refused  docs/m2.md "Plain." "docs: describe the core ${EM} rebuild"
expect "stock phrase in message"     refused  docs/m3.md "Plain." "$(printf 'docs: tidy\n\nIn conclusion, this is better.')"
expect "one warn word in message"    accepted docs/m4.md "Plain." "$(printf 'docs: tidy\n\nThe parser is robust now.')"
expect "dense warn words in message" refused  docs/m5.md "Plain." "$(printf 'docs: tidy\n\nA robust fix.\nIt serves as a base.\nWe leverage it fully.')"
expect "code with a mind warns only" accepted docs/m6.md "Plain." "$(printf 'docs: tidy\n\nThe server sees the variable.')"
if grep -q 'code described as having a mind' "$scratch/out"; then
  pass=$((pass + 1)); echo "ok    code-with-a-mind warning printed"
else
  fail=$((fail + 1)); echo "FAIL  code-with-a-mind warning not printed"
fi

# The attribution trailer is a mark-and-name line, not the name anywhere.
TRAILER=$(printf '\xf0\x9f\x84\xaf Brian O'"'"'Reilly <fade@deepsky.com>, 2026')
printf 'docs: tidy\n\nAuthor: Brian O'"'"'Reilly wrote this.\n' > "$scratch/notrailer.txt"
if (cd "$repo" && bash .git/hooks/dsmr-workproduct-lint.sh --check-file "$scratch/notrailer.txt") 2>&1 \
     | grep -q 'no attribution trailer'; then
  pass=$((pass + 1)); echo "ok    name in the body does not count as a trailer"
else
  fail=$((fail + 1)); echo "FAIL  name in the body hid a missing trailer"
fi
printf 'docs: tidy\n\nPlain body.\n\n%s\n' "$TRAILER" > "$scratch/trailer.txt"
if (cd "$repo" && bash .git/hooks/dsmr-workproduct-lint.sh --check-file "$scratch/trailer.txt") 2>&1 \
     | grep -q 'no attribution trailer'; then
  fail=$((fail + 1)); echo "FAIL  a real trailer was reported missing"
else
  pass=$((pass + 1)); echo "ok    a real trailer is recognized"
fi

# The dsmr.attribution.glyph override, including none for a repository that takes no trailer.
TRAILER_C=$(printf '\xc2\xa9 Brian O'"'"'Reilly <fade@deepsky.com>, 2026')
SIGN_C=$(printf '\xc2\xa9')
# The unknown-value cases rely on the derivation yielding copyright.
if [ ! -f "$repo/LICENSE" ] || grep -qiE 'affero|AGPL' "$repo/LICENSE"; then
  fail=$((fail + 1)); echo "FAIL  glyph cases: fixture: no non-AGPL LICENSE, so the derivation would not yield copyright"
fi
# Without shellcheck on PATH the shell-lint companion writes a notice to stderr
# on every commit, and the silent cases assert empty stderr.
git -C "$repo" config --bool dsmr.shellcheck.enabled false
# expect_attr NAME accepted|refused NEEDLE MESSAGE: commits a fresh file with
# MESSAGE. Empty NEEDLE: the commit stderr must be empty (git runs commit-msg
# with its stdout on stderr). Otherwise the output must name NEEDLE.
expect_attr() {
  local name="$1" want="$2" needle="$3" msg="$4" got why=""
  mkdir -p "$repo/docs"
  printf '%s\n' "$name" > "$repo/docs/glyph.md"
  git -C "$repo" add docs/glyph.md
  printf '%s\n' "$msg" > "$scratch/attr-msg.txt"
  if git -C "$repo" commit -q -F "$scratch/attr-msg.txt" >"$scratch/attr.out" 2>"$scratch/attr.err"; then
    got=accepted
  else
    got=refused
  fi
  if [ "$got" != "$want" ]; then
    why="wanted $want, got $got"
  elif [ -z "$needle" ] && [ -s "$scratch/attr.err" ]; then
    why="commit wrote to stderr"
  elif [ -n "$needle" ] && ! cat "$scratch/attr.out" "$scratch/attr.err" | grep -aqF -- "$needle"; then
    why="output does not name '$needle'"
  fi
  if [ -z "$why" ]; then
    pass=$((pass + 1)); echo "ok    $name ($want)"
  else
    fail=$((fail + 1)); echo "FAIL  $name: $why"
    cat -v "$scratch/attr.out" | sed 's/^/        out: /'
    cat -v "$scratch/attr.err" | sed 's/^/        err: /'
  fi
  git -C "$repo" reset -q --hard HEAD
}
git -C "$repo" config dsmr.attribution.glyph none
expect_attr "glyph none: no trailer, no warning" accepted "" \
  "$(printf 'docs: tidy\n\nPlain body.')"
expect_attr "glyph none: copyleft trailer refused" refused "takes no attribution trailer" \
  "$(printf 'docs: tidy\n\nPlain body.\n\n%s' "$TRAILER")"
expect_attr "glyph none: copyright trailer refused" refused "takes no attribution trailer" \
  "$(printf 'docs: tidy\n\nPlain body.\n\n%s' "$TRAILER_C")"
expect_attr "glyph none: copyright sign in prose is not a trailer" accepted "" \
  "$(printf 'docs: note the %s year in the notice\n\nPlain body.' "$SIGN_C")"
# The derivation here yields copyright, so the copyleft mark is the wrong one:
# with none, the wrong-mark check must not run at all.
expect_attr "glyph none: copyleft mark in prose is not a trailer" accepted "" \
  "$(printf 'docs: note the %s mark\n\nPlain body.' "$(printf '\xf0\x9f\x84\xaf')")"
if cat "$scratch/attr.out" "$scratch/attr.err" | grep -aqF -- 'wrong attribution mark'; then
  fail=$((fail + 1)); echo "FAIL  glyph none: the wrong-mark check ran"
else
  pass=$((pass + 1)); echo "ok    glyph none: the wrong-mark check does not run"
fi
expect_attr "glyph none: mark and name mid-line is not a trailer" accepted "" \
  "$(printf 'docs: tidy\n\nThe old notice read %s Brian O'"'"'Reilly 2019.' "$SIGN_C")"
git -C "$repo" config dsmr.attribution.glyph bogus
expect_attr "unrecognized glyph value: missing trailer still warns" accepted "no attribution trailer found" \
  "$(printf 'docs: tidy\n\nPlain body.')"
expect_attr "unrecognized glyph value: copyleft trailer refused as the wrong mark" refused "wrong attribution mark" \
  "$(printf 'docs: tidy\n\nPlain body.\n\n%s' "$TRAILER")"
if cat "$scratch/attr.out" "$scratch/attr.err" | grep -aqF -- 'glyph copyleft|copyright|none'; then
  pass=$((pass + 1)); echo "ok    wrong-mark remedy names the none value"
else
  fail=$((fail + 1)); echo "FAIL  wrong-mark remedy names the none value"
fi
expect_attr "unrecognized glyph value: copyright trailer accepted, value reported" accepted \
  "dsmr.attribution.glyph is 'bogus', which is not recognized" \
  "$(printf 'docs: tidy\n\nPlain body.\n\n%s' "$TRAILER_C")"
if grep -aqF 'Accepted values: copyleft, copyright, none' "$scratch/attr.err" \
   && [ "$(grep -ac 'not recognized' "$scratch/attr.err")" = 1 ]; then
  pass=$((pass + 1)); echo "ok    unrecognized glyph value: one warning naming the accepted values"
else
  fail=$((fail + 1)); echo "FAIL  unrecognized glyph value: one warning naming the accepted values"
fi
for bad in None off ""; do
  git -C "$repo" config dsmr.attribution.glyph "$bad"
  expect_attr "unrecognized glyph '$bad': warned, commit accepted" accepted \
    "dsmr.attribution.glyph is '$bad', which is not recognized" \
    "$(printf 'docs: tidy\n\nPlain body.\n\n%s' "$TRAILER_C")"
done
for good in copyleft copyright none; do
  git -C "$repo" config dsmr.attribution.glyph "$good"
  case "$good" in
    copyleft) body=$(printf 'docs: tidy\n\nPlain body.\n\n%s' "$TRAILER") ;;
    copyright) body=$(printf 'docs: tidy\n\nPlain body.\n\n%s' "$TRAILER_C") ;;
    *) body=$(printf 'docs: tidy\n\nPlain body.') ;;
  esac
  expect_attr "recognized glyph '$good': no warning" accepted "" "$body"
  if grep -aq 'not recognized' "$scratch/attr.out" "$scratch/attr.err"; then
    fail=$((fail + 1)); echo "FAIL  recognized glyph '$good' drew the unrecognized warning"
  fi
done
git -C "$repo" config --unset dsmr.attribution.glyph
git -C "$repo" config --unset dsmr.shellcheck.enabled

# Tier 2 of the glyph derivation reads a licence file by its title or SPDX
# identifier, not by any mention of AGPL. The texts are recordings, or edits of
# recordings, named in fixtures/licences/SOURCE.
lic_fx="$here/tests/githooks/fixtures/licences"
# lic_fixture_fail NAME REASON: count the case as failed when its fixture is not the intended one.
lic_fixture_fail() {
  fail=$((fail + 1)); echo "FAIL  $1: fixture: $2"
}
# lic_repo NAME FIXTURE: create a scratch repository NAME whose LICENSE is FIXTURE
# and set lic_dir to its path. Runs in the calling shell, so a failed check is
# counted; lic_dir is then empty and expect_mark and expect_commit skip it.
lic_dir=
lic_repo() {
  local d="$scratch/lic-$1" f
  lic_dir=
  git init -q "$d"
  git -C "$d" config user.name "Hook Test"
  git -C "$d" config user.email "hook-test@example.invalid"
  git -C "$d" config commit.gpgsign false
  git -C "$d" config --bool dsmr.shellcheck.enabled false
  for f in dsmr-workproduct-lint.sh dsmr-shell-lint.sh commit-msg pre-commit; do
    cp "$here/scripts/githooks/$f" "$d/.git/hooks/$f"
    chmod 755 "$d/.git/hooks/$f"
  done
  cp "$lic_fx/$2" "$d/LICENSE"
  printf 'seed\n' > "$d/seed.txt"
  git -C "$d" add seed.txt LICENSE
  git -C "$d" commit -q --no-verify -m "seed"
  if [ -n "$(git -C "$d" config --get dsmr.attribution.glyph 2>/dev/null)" ]; then
    lic_fixture_fail "licence scratch repository $1" "dsmr.attribution.glyph is set at some config level"
    return 0
  fi
  if [ -n "$(git -C "$d" remote)" ]; then
    lic_fixture_fail "licence scratch repository $1" "the repository has a remote"
    return 0
  fi
  lic_dir=$d
}
# expect_mark NAME DIR WANT: attribution_glyph in DIR, sourced under pipefail.
expect_mark() {
  local name="$1" dir="$2" want="$3" got
  [ -n "$dir" ] || return 0
  got=$(cd "$dir" && set -o pipefail && . .git/hooks/dsmr-workproduct-lint.sh && attribution_glyph)
  if [ "$got" = "$want" ]; then
    pass=$((pass + 1)); echo "ok    $name"
  else
    fail=$((fail + 1)); echo "FAIL  $name: wanted $want, got $got"
  fi
}
# expect_commit NAME DIR accepted|refused TRAILER: commit through the real hooks.
expect_commit() {
  local name="$1" dir="$2" want="$3" trailer="$4" got why=""
  [ -n "$dir" ] || return 0
  mkdir -p "$dir/docs"
  printf '%s\n' "$name" > "$dir/docs/licence-case.md"
  git -C "$dir" add docs/licence-case.md
  printf 'docs: tidy\n\nPlain body.\n\n%s\n' "$trailer" > "$scratch/lic-msg.txt"
  if git -C "$dir" commit -q -F "$scratch/lic-msg.txt" >"$scratch/lic.out" 2>&1; then got=accepted; else got=refused; fi
  if [ "$got" != "$want" ]; then
    why="wanted $want, got $got"
  elif [ "$want" = refused ] && ! grep -aqF 'wrong attribution mark' "$scratch/lic.out"; then
    why="refused, but output does not name 'wrong attribution mark'"
  elif [ "$want" = accepted ] && grep -aqF 'wrong attribution mark' "$scratch/lic.out"; then
    why="accepted, but output names 'wrong attribution mark'"
  fi
  if [ -z "$why" ]; then
    pass=$((pass + 1)); echo "ok    $name"
  else
    fail=$((fail + 1)); echo "FAIL  $name: $why"
    cat -v "$scratch/lic.out" | sed 's/^/        /'
  fi
  git -C "$dir" reset -q --hard HEAD
}
# Each GPL-3.0 fixture must mention Affero or AGPL outside its title.
for g in LICENSE.gpl-3.0-fsf LICENSE.gpl-3.0-spdx; do
  if ! grep -qiE 'affero general public license|AGPL' "$lic_fx/$g"; then
    lic_fixture_fail "licence: $g" "does not mention Affero or AGPL"
  fi
done
if ! sed -n 1,40p "$lic_fx/LICENSE.agpl-3.0-fsf" | grep -qiE '^[[:space:]]+GNU AFFERO GENERAL PUBLIC LICENSE'; then
  lic_fixture_fail "licence: LICENSE.agpl-3.0-fsf" "title line does not open with whitespace"
fi
if sed -n 1p "$lic_fx/LICENSE.agpl-3.0-org" | grep -qiE 'AFFERO GENERAL PUBLIC LICENSE' \
   || ! sed -n 3p "$lic_fx/LICENSE.agpl-3.0-org" | grep -qE '^\* GNU AFFERO GENERAL PUBLIC LICENSE'; then
  lic_fixture_fail "licence: LICENSE.agpl-3.0-org" "title is not a '* ' heading on line 3, or line 1 holds it"
fi
if ! grep -qiE 'AGPL' "$lic_fx/asd-license-line"; then
  lic_fixture_fail "licence: asd-license-line" "does not mention AGPL"
fi
lic_repo gpl LICENSE.gpl-3.0-fsf; r_gpl=$lic_dir
lic_repo gpl-spdx LICENSE.gpl-3.0-spdx; r_gpl_spdx=$lic_dir
lic_repo agpl LICENSE.agpl-3.0-fsf; r_agpl=$lic_dir
lic_repo agpl-spdx LICENSE.agpl-3.0-spdx; r_agpl_spdx=$lic_dir
lic_repo agpl-org LICENSE.agpl-3.0-org; r_agpl_org=$lic_dir
if ! grep -qE 'SPDX-License-Identifier:' "$lic_fx/LICENSE.agpl-spdx-id" \
   || grep -qiE 'GNU AFFERO GENERAL PUBLIC LICENSE' "$lic_fx/LICENSE.agpl-spdx-id"; then
  lic_fixture_fail "licence: LICENSE.agpl-spdx-id" "has no SPDX identifier line, or has a title"
fi
if ! grep -qE 'SPDX-License-Identifier:' "$lic_fx/LICENSE.gpl-2.0-spdx-id" \
   || grep -qiE 'affero|AGPL' "$lic_fx/LICENSE.gpl-2.0-spdx-id"; then
  lic_fixture_fail "licence: LICENSE.gpl-2.0-spdx-id" "has no SPDX identifier line, or mentions Affero or AGPL"
fi
lic_repo agpl-id LICENSE.agpl-spdx-id; r_agpl_id=$lic_dir
lic_repo gpl2-id LICENSE.gpl-2.0-spdx-id; r_gpl2_id=$lic_dir
lic_repo outrank LICENSE.gpl-3.0-fsf; r_outrank=$lic_dir

# Fixture shape checks for the added cases, then repositories for them.
lic_has() { grep -aqiE "$2" "$lic_fx/$1"; }
if ! LC_ALL=C head -c3 "$lic_fx/LICENSE.agpl-bom" | od -An -tx1 | grep -q 'ef bb bf'; then
  lic_fixture_fail "licence: LICENSE.agpl-bom" "does not start with a UTF-8 BOM"
fi
if ! sed -n 1p "$lic_fx/LICENSE.agpl-org-title" | grep -qE '^#\+TITLE: GNU Affero General Public License$'; then
  lic_fixture_fail "licence: LICENSE.agpl-org-title" "line 1 is not the Org title"
fi
if ! sed -n 1p "$lic_fx/LICENSE.agpl-licence-spelling" | grep -qE 'AFFERO GENERAL PUBLIC LICENCE$'; then
  lic_fixture_fail "licence: LICENSE.agpl-licence-spelling" "line 1 does not carry the LICENCE spelling"
fi
if sed -n 1,40p "$lic_fx/LICENSE.gpl-3.0-late-title" | grep -qiE 'affero' \
   || ! sed -n '41,$p' "$lic_fx/LICENSE.gpl-3.0-late-title" | grep -qE '^GNU Affero General Public License$'; then
  lic_fixture_fail "licence: LICENSE.gpl-3.0-late-title" "an Affero title is inside line 40, or no line past 40 opens with it"
fi
if ! sed -n 1,40p "$lic_fx/LICENSE.gpl-3.0-midline" | grep -qE '^[A-Za-z].*GNU Affero General Public License' \
   || sed -n 1,40p "$lic_fx/LICENSE.gpl-3.0-midline" | grep -qiE '^[[:space:]*#=]*GNU AFFERO GENERAL PUBLIC LICEN'; then
  lic_fixture_fail "licence: LICENSE.gpl-3.0-midline" "the Affero mention is not mid-line within 40 lines, or a line opens with it"
fi
if ! sed -n 1p "$lic_fx/LICENSE.agpl-long-line" | grep -qiE '^[[:space:]]*GNU AFFERO GENERAL PUBLIC LICENSE' \
   || [ "$(sed -n 3p "$lic_fx/LICENSE.agpl-long-line" | wc -c)" -lt 300000 ]; then
  lic_fixture_fail "licence: LICENSE.agpl-long-line" "line 1 is not the title, or line 3 is under 300000 bytes"
fi
lic_has LICENSE.spdx-or-agpl-second '^[^[:alnum:]]*SPDX-License-Identifier: MIT OR AGPL-' \
  || lic_fixture_fail "licence: LICENSE.spdx-or-agpl-second" "AGPL is not the second operand"
lic_has LICENSE.spdx-agpl-parens 'SPDX-License-Identifier: \(AGPL-' \
  || lic_fixture_fail "licence: LICENSE.spdx-agpl-parens" "the identifier is not parenthesised"
lic_repo agpl-bom LICENSE.agpl-bom; r_bom=$lic_dir
lic_repo agpl-orgtitle LICENSE.agpl-org-title; r_orgtitle=$lic_dir
lic_repo agpl-licence LICENSE.agpl-licence-spelling; r_licence=$lic_dir
lic_repo gpl-late LICENSE.gpl-3.0-late-title; r_late=$lic_dir
lic_repo gpl-midline LICENSE.gpl-3.0-midline; r_midline=$lic_dir
lic_repo agpl-long LICENSE.agpl-long-line; r_long=$lic_dir
lic_repo spdx-or LICENSE.spdx-or-agpl-second; r_spdx_or=$lic_dir
lic_repo spdx-parens LICENSE.spdx-agpl-parens; r_spdx_parens=$lic_dir
lic_has LICENSE.spdx-agpl-nospace 'SPDX-License-Identifier:AGPL-' \
  || lic_fixture_fail "licence: LICENSE.spdx-agpl-nospace" "there is a space after the colon, or no AGPL identifier"
lic_has LICENSE.spdx-licenseref-agpl 'SPDX-License-Identifier: LicenseRef-AGPL-' \
  || lic_fixture_fail "licence: LICENSE.spdx-licenseref-agpl" "the identifier is not a LicenseRef- naming AGPL-"
lic_repo spdx-nospace LICENSE.spdx-agpl-nospace; r_spdx_nospace=$lic_dir
lic_repo spdx-ref LICENSE.spdx-licenseref-agpl; r_spdx_ref=$lic_dir
[ -n "$r_outrank" ] && cp "$lic_fx/asd-license-line" "$r_outrank/system.asd"
expect_mark "licence: GPL-3.0 FSF text gives copyright" "$r_gpl" copyright
expect_mark "licence: GPL-3.0 SPDX list text gives copyright" "$r_gpl_spdx" copyright
expect_mark "licence: AGPL-3.0 FSF text gives copyleft" "$r_agpl" copyleft
expect_mark "licence: AGPL-3.0 SPDX list text gives copyleft" "$r_agpl_spdx" copyleft
expect_mark "licence: AGPL-3.0 Org text gives copyleft" "$r_agpl_org" copyleft
expect_mark "licence: GPL-3.0 licence file outranks an AGPL system definition" "$r_outrank" copyright
expect_mark "licence: AGPL SPDX identifier gives copyleft" "$r_agpl_id" copyleft
expect_mark "licence: GPL-2.0 SPDX identifier gives copyright" "$r_gpl2_id" copyright
expect_mark "licence: AGPL title after a UTF-8 BOM gives copyleft" "$r_bom" copyleft
expect_mark "licence: Org #+TITLE: AGPL gives copyleft" "$r_orgtitle" copyleft
expect_mark "licence: AGPL title spelled LICENCE gives copyleft" "$r_licence" copyleft
expect_mark "licence: AGPL title then a 300 KB line gives copyleft" "$r_long" copyleft
expect_mark "licence: SPDX expression naming AGPL second gives copyleft" "$r_spdx_or" copyleft
expect_mark "licence: parenthesised SPDX AGPL identifier gives copyleft" "$r_spdx_parens" copyleft
expect_mark "licence: SPDX AGPL identifier with no space after the colon gives copyleft" "$r_spdx_nospace" copyleft
expect_mark "licence: SPDX LicenseRef naming AGPL- gives copyright" "$r_spdx_ref" copyright
expect_mark "licence: Affero title past line 40 gives copyright" "$r_late" copyright
expect_mark "licence: Affero mention mid-line gives copyright" "$r_midline" copyright
expect_commit "licence: GPL-3.0 repository: copyleft mark refused" "$r_gpl" refused "$TRAILER"
expect_commit "licence: GPL-3.0 repository: copyright sign accepted" "$r_gpl" accepted "$TRAILER_C"
expect_commit "licence: AGPL-3.0 repository: copyright sign refused" "$r_agpl" refused "$TRAILER_C"
expect_commit "licence: AGPL-3.0 repository: copyleft mark accepted" "$r_agpl" accepted "$TRAILER"

# A repository that ships the hooks as a template carries the lint's own files
# at another path. The inputs are this checkout's real hook files, copied byte
# for byte; the control line is cut from the lint's own UNIVERSAL definition.
tpl="$scratch/tpl"
git init -q "$tpl"
git -C "$tpl" config user.name "Hook Test"
git -C "$tpl" config user.email "hook-test@example.invalid"
git -C "$tpl" config commit.gpgsign false
git -C "$tpl" config --bool dsmr.shellcheck.enabled false
for f in dsmr-workproduct-lint.sh dsmr-shell-lint.sh commit-msg pre-commit; do
  cp "$here/scripts/githooks/$f" "$tpl/.git/hooks/$f"
  chmod 755 "$tpl/.git/hooks/$f"
done
printf 'seed\n' > "$tpl/seed.txt"
git -C "$tpl" add seed.txt
git -C "$tpl" commit -q --no-verify -m "seed"
# expect_tpl NAME accepted|refused KIND SRC DEST [GITOPT]: stage DEST in the
# template scratch repository and commit, with git run under GITOPT when given.
# KIND file copies SRC, a path in this checkout, and fails the case when SRC is
# missing or empty; KIND text writes SRC itself as the file content.
expect_tpl() {
  local name="$1" want="$2" kind="$3" src="$4" dest="$5" gopt="${6:-}" got base
  base=$(git -C "$tpl" rev-parse HEAD)
  mkdir -p "$(dirname "$tpl/$dest")"
  if [ "$kind" = file ]; then
    if [ ! -s "$src" ]; then lic_fixture_fail "$name" "missing or empty source $src"; return 0; fi
    cp "$src" "$tpl/$dest"
  else
    printf '%s\n' "$src" > "$tpl/$dest"
  fi
  if [ -n "${tpl_pre:-}" ]; then
    mkdir -p "$(dirname "$tpl/$tpl_pre")"; cp "$tpl_lint" "$tpl/$tpl_pre"; git -C "$tpl" add -- "$tpl_pre"
  fi
  git -C "$tpl" add -- "$dest"
  printf 'chore: carry a hook\n\n%s\n' "$TRAILER" > "$scratch/tpl-msg.txt"
  # shellcheck disable=SC2086  # GITOPT is one optional global option
  if git -C "$tpl" $gopt commit -q -F "$scratch/tpl-msg.txt" >"$scratch/tpl.out" 2>&1; then got=accepted; else got=refused; fi
  if [ "$got" = "$want" ]; then
    pass=$((pass + 1)); echo "ok    $name ($got)"
  else
    fail=$((fail + 1)); echo "FAIL  $name: wanted $want, got $got"; sed 's/^/        /' "$scratch/tpl.out"
  fi
  git -C "$tpl" reset -q --hard "$base"
}
tpl_line=$(grep -m1 '^UNIVERSAL=' "$here/scripts/githooks/dsmr-workproduct-lint.sh")
if [ -z "$tpl_line" ]; then lic_fixture_fail "template copy control" "no UNIVERSAL line in the lint"; tpl_line='x'; fi
tpl_lint="$here/scripts/githooks/dsmr-workproduct-lint.sh"
expect_tpl "template copy of the work-product lint is accepted" accepted file \
  "$tpl_lint" git/template/hooks/dsmr-workproduct-lint.sh
expect_tpl "template copy is accepted under git --literal-pathspecs" accepted file \
  "$tpl_lint" git/template/hooks/dsmr-workproduct-lint.sh --literal-pathspecs
expect_tpl "a banned definition line in another hook file is refused" refused text \
  "$tpl_line" git/template/hooks/other.sh
# The name alone is not an exemption: the same banned line without the lint's title.
expect_tpl "a file named like the lint without its title is refused" refused text \
  "$tpl_line" git/template/hooks/dsmr-workproduct-lint.sh
# A prose file beside the copy keeps the style tier: a widened exemption would pass it.
expect_tpl "a prose file under the template hooks keeps the style tier" refused text \
  "It is worth noting that this holds." git/template/hooks/README.md
# A path starting 0: must not borrow a real copy's title through index-stage syntax.
tpl_pre=x/dsmr-workproduct-lint.sh
expect_tpl "a banned file at a 0: path beside a real copy is refused" refused text \
  "$tpl_line" 0:x/dsmr-workproduct-lint.sh
tpl_pre=

# The tier can be switched off per repository.
git -C "$repo" config --bool dsmr.workproductlint.style false
expect "style tier disabled"         accepted docs/off.md "A ${EM} dash."
git -C "$repo" config --unset dsmr.workproductlint.style

# Checking a file directly, as for a pull request body.
printf 'In conclusion, it works.\n' > "$scratch/body.md"
if bash "$repo/.git/hooks/dsmr-workproduct-lint.sh" --check-file "$scratch/body.md" >/dev/null 2>&1; then
  fail=$((fail + 1)); echo "FAIL  --check-file accepted a stock phrase"
else
  pass=$((pass + 1)); echo "ok    --check-file refuses a stock phrase"
fi
printf 'The server reads the core.\n' > "$scratch/body2.md"
if (cd "$repo" && bash .git/hooks/dsmr-workproduct-lint.sh --check-file "$scratch/body2.md") >/dev/null 2>&1; then
  pass=$((pass + 1)); echo "ok    --check-file accepts plain text"
else
  fail=$((fail + 1)); echo "FAIL  --check-file refused plain text"
fi
printf '## In conclusion\n\nThe server reads the core.\n' > "$scratch/body3.md"
if (cd "$repo" && bash .git/hooks/dsmr-workproduct-lint.sh --check-file "$scratch/body3.md") >/dev/null 2>&1; then
  fail=$((fail + 1)); echo "FAIL  --check-file skipped a Markdown heading"
else
  pass=$((pass + 1)); echo "ok    --check-file reads Markdown headings"
fi

# Binary and non-UTF-8 staged content leaves stderr empty, and every check still reads the text.
skip=0
# An earlier case commits a non-AGPL LICENSE; pin the mark TRAILER carries.
git -C "$repo" config dsmr.attribution.glyph copyleft
# Only the NUL case exercises shell lint; the rest run without shellcheck.
git -C "$repo" config --bool dsmr.shellcheck.enabled false
# A non-UTF-8 byte is binary to grep only under a UTF-8 LC_CTYPE, so the cases
# below run under one whatever the caller's locale is. The hooks under test set
# LC_ALL=C per command.
utf8=$(locale -a 2>/dev/null | grep -aiE '^(C|en_US|en_CA)\.utf-?8$' | head -1)
if [ -n "$utf8" ]; then export LC_ALL="$utf8"; fi
# Live only when a bare grep really reports the byte as binary.
locale_live=no
if printf 'a\377\n' | grep a 2>&1 | grep -q 'binary file matches'; then locale_live=yes; fi

# expect_quiet NAME refused|accepted [HEADER [SUBJECT]]: files are already staged
# in $repo. SUBJECT replaces the commit subject. Passes when all of these hold:
#   - the outcome is WANT
#   - the pre-commit stderr is empty
#   - accepted: the commit stderr is empty
#   - refused: the pre-commit stdout or the commit output names HEADER
# Skips when no UTF-8 locale is live, or when shell lint is on and shellcheck is
# missing (its notice goes to stderr).
expect_quiet() {
  local name="$1" want="$2" header="${3:-}" subject="${4:-chore: add a fixture}" got why=""
  if [ "$locale_live" != yes ]; then
    skip=$((skip + 1))
    echo "SKIP  $name: no UTF-8 locale is installed, so grep would not read the byte as binary"
    git -C "$repo" reset -q --hard HEAD
    return
  fi
  if [ "$(git -C "$repo" config --bool --get dsmr.shellcheck.enabled)" != false ] \
     && ! command -v shellcheck >/dev/null 2>&1; then
    skip=$((skip + 1))
    echo "SKIP  $name: shellcheck is not on PATH; the shell-lint companion reports that on stderr"
    git -C "$repo" reset -q --hard HEAD
    return
  fi
  (cd "$repo" && bash .git/hooks/pre-commit) >"$scratch/pc.out" 2>"$scratch/pc.err"
  if printf '%s\n\n%s\n' "$subject" "$TRAILER" \
       | git -C "$repo" commit -q -F - >"$scratch/cm.out" 2>"$scratch/cm.err"; then
    got=accepted
  else
    got=refused
  fi
  if [ "$got" != "$want" ]; then
    why="wanted $want, got $got"
  elif [ -s "$scratch/pc.err" ]; then
    why="pre-commit wrote to stderr"
  elif [ "$want" = accepted ] && [ -s "$scratch/cm.err" ]; then
    why="commit wrote to stderr"
  elif [ "$want" = refused ] \
       && ! cat "$scratch/pc.out" "$scratch/cm.out" "$scratch/cm.err" | grep -aqF -- "$header"; then
    why="the refusal does not name '$header'"
  fi
  if [ -z "$why" ]; then
    pass=$((pass + 1)); echo "ok    $name ($want, stderr empty)"
  else
    fail=$((fail + 1)); echo "FAIL  $name: $why"
    cat -v "$scratch/pc.err" | sed 's/^/        pre-commit: /'
    cat -v "$scratch/cm.err" | sed 's/^/        commit: /'
  fi
  git -C "$repo" reset -q --hard HEAD
}

# fixture_fail NAME REASON: count the case as failed when its fixture is not the
# intended one, so a control cannot pass vacuously.
fixture_fail() {
  fail=$((fail + 1)); echo "FAIL  $1: fixture: $2"
  git -C "$repo" reset -q --hard HEAD
}

# 400 bytes, byte i = (i*167 mod 255) + 1: no NUL, two 0xFF, one newline.
make_blob() {
  LC_ALL=C awk 'BEGIN { for (i = 0; i < 400; i++) printf "%c", (i * 167 % 255) + 1 }' > "$1"
}
numstat_text() {
  git -C "$repo" diff --cached --numstat -- "$1" | grep -qE '^[0-9]+[[:space:]]+[0-9]+[[:space:]]'
}

n="binary blob stays quiet"
make_blob "$repo/blob.bin"
git -C "$repo" add blob.bin
size=$(wc -c < "$repo/blob.bin")
nuls=$(LC_ALL=C tr -cd '\000' < "$repo/blob.bin" | wc -c)
ffs=$(LC_ALL=C tr -cd '\377' < "$repo/blob.bin" | wc -c)
if [ "$size" -ne 400 ]; then fixture_fail "$n" "size is $size, not 400"
elif [ "$nuls" -ne 0 ]; then fixture_fail "$n" "holds a NUL"
elif [ "$ffs" -lt 1 ]; then fixture_fail "$n" "holds no 0xFF byte"
elif ! numstat_text blob.bin; then fixture_fail "$n" "git treats the blob as binary"
else expect_quiet "$n" accepted
fi

n="long dash in prose beside a binary blob"
mkdir -p "$repo/docs" "$repo/bin"
printf 'The server reads the core %s at start.\n' "$EM" > "$repo/docs/dash-beside-blob.md"
make_blob "$repo/bin/beside.bin"
git -C "$repo" add docs/dash-beside-blob.md bin/beside.bin
expect_quiet "$n" refused "long dash in prose"

n="attribution on a line with a non-UTF-8 byte"
mkdir -p "$repo/docs"
{ printf 'ok\n'; printf '%s \377\n' "$ATTR"; } > "$repo/docs/latin1.md"
git -C "$repo" add docs/latin1.md
expect_quiet "$n" refused "AI-attribution"

n="long dash on a prose line with a non-UTF-8 byte"
mkdir -p "$repo/docs"
printf 'a %s b \351\n' "$EM" > "$repo/docs/latin1-dash.md"
git -C "$repo" add docs/latin1-dash.md
expect_quiet "$n" refused "long dash in prose"

n="attribution after a late NUL byte"
mkdir -p "$repo/notes"
{ head -c 8200 /dev/zero | LC_ALL=C tr '\000' 'a'; printf '\nxx\000yy\n%s\n' "$ATTR"; } > "$repo/notes/late-nul.txt"
git -C "$repo" add notes/late-nul.txt
if [ "$(LC_ALL=C tr -cd '\000' < "$repo/notes/late-nul.txt" | wc -c)" -ne 1 ]; then fixture_fail "$n" "holds no NUL"
elif ! numstat_text notes/late-nul.txt; then fixture_fail "$n" "git treats the file as binary"
else expect_quiet "$n" refused "AI-attribution"
fi

n="long dash on a commit message line with a non-UTF-8 byte"
mkdir -p "$repo/docs"
printf 'Plain.\n' > "$repo/docs/msg-case.md"
git -C "$repo" add docs/msg-case.md
expect_quiet "$n" refused "long dash in the message" "$(printf 'docs: a %s b \377' "$EM")"

# Real gzip output: byte 0x00 sits in the header's first line.
git -C "$repo" config --unset dsmr.shellcheck.enabled
n="NUL in the first line of a staged blob"
printf 'seed\n' | gzip -n > "$repo/seed.txt.gz"
git -C "$repo" add seed.txt.gz
if [ "$(LC_ALL=C tr -cd '\000' < "$repo/seed.txt.gz" | wc -c)" -lt 1 ]; then fixture_fail "$n" "holds no NUL"
elif ! git -C "$repo" diff --cached --numstat -- seed.txt.gz | grep -qE '^-[[:space:]]+-[[:space:]]'; then
  fixture_fail "$n" "git treats the blob as text"
else expect_quiet "$n" accepted
fi

echo "style lint: $pass passed, $fail failed, $skip skipped"
[ "$fail" -eq 0 ]
