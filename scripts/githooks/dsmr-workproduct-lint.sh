#!/usr/bin/env bash
# Outward-facing work-product lint (shared by pre-commit and commit-msg).
#
# Blocks a commit whose staged content or message carries language that must
# never reach a reader of the repository: AI-authorship attribution, pointers
# to out-of-repo planning state, and internal planning/coordination indices.
# The vocabulary is fine in planning state and coordination channels; it is
# banned only at the work-product boundary (shipped files, commit messages).
#
# Two tiers:
#   universal — always enforced; these are never legitimate work product.
#   strict    - planning/coordination indices; on by default, disable per repo
#               with:  git config --bool dsmr.workproductlint.strict false
#
# It also checks the ATTRIBUTION GLYPH on a commit message. I am the attributed
# author of every work product here, so the footer always names me; what changes
# is the mark, and it follows the LICENCE rather than the repository. Work I
# start under the dsmr umbrella is AGPL-3.0-or-later and takes the copyleft
# mark. A project adopted into the workspace by the fork-upstream then
# clone-our-fork route keeps the licence it came with, so an inherited MIT
# project takes the ordinary copyright sign. We do not restate other people's
# licences in our own terms, and the mark in a trailer should not claim we did.
#
# A repository that takes no trailer at all (a third party's repository a change
# is sent to, or a store whose commits another program writes, such as a GNU
# pass store) sets git config dsmr.attribution.glyph none: the missing-trailer
# warning is then silent and a trailer line is refused.
#
# This exists because nothing enforced it: a repository inherited as MIT
# accumulated 23 commits carrying the copyleft mark, supplied by a rule that
# keyed on whose repository it was instead of on the licence. A record saying
# otherwise sat beside them the whole time and changed nothing, because a record
# is not a control.
#
# Checks ADDED lines only (git diff --cached), so pre-existing debt in a repo
# does not block unrelated commits — you fix what you touch.
#
# A repository can exempt files from the planning-path check, and from that
# check only, by listing literal paths, one per line, in a tracked file at its
# root named .dsmr-workproduct-planning-exempt (# starts a comment): a file, or
# a directory with a trailing slash. The attribution, strict, and style checks
# still run on listed files. The list is read from HEAD: an unstaged or staged
# edit exempts nothing, and an added or changed list applies from the next
# commit. An entry with a glob character, a leading colon, an absolute path, a
# . or .. or empty component, or a bare name that is a directory at HEAD is
# refused with a printed notice and the other entries still apply. The list file is always scanned, even when it lists itself. A
# repository with no list at HEAD gets the full check.

set -u

# grep -E alternations. Case-insensitive matching is applied at call time.
UNIVERSAL='co-authored-by:[[:space:]]*(claude|codex|chatgpt|gpt-|copilot|gemini|anthropic)|generated (with|by)[^\n]*(claude|codex|copilot|gpt)|🤖'
# Checked apart from UNIVERSAL: an agent definition may name the planning files.
PLANNING_REF='(^|[^[:alnum:]])\.planning/'
# Root-relative path of the repository's planning-path exemption list.
PLANNING_EXEMPT_FILE='.dsmr-workproduct-planning-exempt'

# High-precision only: hyphenated planning identifiers, constellation
# requirement indices, and coordination phrases that have no legitimate use in
# shipped text. Deliberately NOT here (too ambiguous for a hard block — left to
# the grounded instruction layer + review): bare "phase N"/"wave N" (Noise
# handshake phases, etc.), "A.1"/"B.4"/"§A.1" (RFC sections, figures, appendices),
# generic "option-N".
STRICT='(^|[^[:alnum:]])(phase|wave|plan|task|milestone)-[0-9]|(^|[^[:alnum:]])(RSLV|SERV|FACT|ZXFR|COH)-[0-9]|joint kickoff|co-owned|frozen seam|held for operator (merge|tag)'

# The style tier: long dashes and stock phrases.
#
# Stock phrases date prose and cost the reader's trust. These lists hold the
# part of the catalogue a pattern can express; the full catalogue, with when
# each pattern is legitimate, is skills/copy-editor/stock-patterns.md in
# dsmr-mcp.
#
# Non-ASCII characters are built from escapes so this file never carries the
# characters it rejects.
EM_DASH=$(printf '\xe2\x80\x94'); EN_DASH=$(printf '\xe2\x80\x93')
CURLY=$(printf '\xe2\x80\x9c|\xe2\x80\x9d|\xe2\x80\x98|\xe2\x80\x99')
ARROWS=$(printf '\xe2\x86\x92|\xe2\x87\x92|\xe2\x86\x90')
STYLE_DASH="$EM_DASH|$EN_DASH"

# Blocked in prose files and commit messages: no legitimate use in this
# project's technical writing.
STYLE_BLOCK="load[- ]bearing|\\<delv(e|es|ed|ing)\\>|\\<tapestry\\>|(it'?s|it is) worth noting|worth noting that|it bears mentioning|\\<in conclusion\\>|\\<to sum up\\>|here'?s the (thing|kicker|catch)|let'?s (dive|delve|unpack|break (this|it) down)|game[- ]changer|\\<seamless(ly)?\\>|ever[- ]evolving"

# Warned everywhere: words that are sometimes the right technical term, so one
# instance is prose and several are the defect. A commit message with that
# many lines carrying them (dsmr.workproductlint.styledensity, default 3) is
# blocked.
STYLE_WARN="\\<robust(ly|ness)?\\>|\\<leverag(e|es|ed|ing)\\>|\\<landscape\\>|\\<paradigm|\\<synerg|\\<quietly\\>|\\<fundamentally\\>|\\<remarkably\\>|\\<arguably\\>|\\<(serves|stands) as\\>|\\<(importantly|interestingly|notably),|\\<in summary\\>|think of it (as|like)|imagine a world|\\<streamlin|\\<utiliz|\\<harness(es|ed|ing)\\>|\\<humans?\\>|$CURLY|$ARROWS"

# Warned: code given a mind. A verb of perception or judgment after a code
# subject is the author's decision or the mechanism's effect misassigned.
STYLE_MIND="\\<(server|gate|hook|check|worker|watcher|broker|daemon|service|image|core|function|parser|code|program|script|lint|tool|launcher|listener|probe)s? (never |always |now |still |also )?(knows|sees|wants|decides|believes|agrees|trusts|notices|remembers|insists|claims|admits|promises|cares|thinks)\\>"

# An attribution trailer: a line that opens with either mark, whitespace, and
# the name. Used for the missing-trailer warning and the refusal under none.
TRAILER_RE="^($(printf '\xf0\x9f\x84\xaf')|$(printf '\xc2\xa9'))[[:space:]]+Brian O'Reilly"

# Which attribution mark belongs in this repository's commit trailers.
#
# Derived from the licence on disk so it cannot drift from the thing it
# describes, with an explicit override for a repository the derivation reads
# wrongly. Tiers, first to answer wins:
#   1. the explicit setting;
#   2. a licence file, read by its title or SPDX identifier (AGPL gives
#      copyleft, any other licence gives copyright);
#   3. a top-level .asd :license declaration;
#   4. an adoption remote (upstream, github-archived, or *-fork), which gives
#      copyright.
# A tree that answers none of them is treated as ours and unreleased.
#
# Override:  git config dsmr.attribution.glyph copyleft|copyright|none
# none means the repository takes no trailer. Any other value, the empty string
# included, is ignored and the derivation runs; warn_unknown_glyph reports it
# once per hook run. Values are matched case-sensitively.
#
# Kept apart from attribution_glyph because that function's stdout is captured.
# Call it once per hook run.
warn_unknown_glyph() {
  local v
  v=$(git config --get dsmr.attribution.glyph 2>/dev/null) || return 0
  case "$v" in copyleft|copyright|none) return 0 ;; esac
  echo "⚠ work-product lint: dsmr.attribution.glyph is '$v', which is not recognized (not blocking)."
  echo "    Accepted values: copyleft, copyright, none. The setting is ignored; the mark is derived from the repository."
  return 0
}
# licence_is_agpl FILE: succeed when FILE is an AGPL licence text. Within its
# first 40 lines, after dropping a UTF-8 BOM, either:
#   a line opens, after whitespace and the heading marks * # =, with the title
#   GNU AFFERO GENERAL PUBLIC LICENSE (or LICENCE), optionally behind an Org
#   #+TITLE: keyword; or
#   a line carries SPDX-License-Identifier: with an AGPL- identifier as any
#   operand of the expression.
# Both match case-insensitively. A mention elsewhere does not count: section 13
# of the GPL-3.0 text names the Affero licence.
# Known limits: a short notice with no title, a Markdown link or blockquote
# title, a non-breaking space before the title, LicenseRef- identifiers, and
# UTF-16 text all read as not AGPL.
# Counts matches rather than ending a pipeline in grep -q, so a caller's
# pipefail cannot turn a match into a miss.
licence_is_agpl() {
  local n bom
  bom=$(printf '\357\273\277')
  n=$(LC_ALL=C sed -n "1s/^$bom//;1,40p" "$1" \
        | LC_ALL=C grep -aciE '^[[:space:]*#=]*(#\+title:[[:space:]]*)?GNU AFFERO GENERAL PUBLIC LICEN[CS]E|SPDX-License-Identifier:(.*[^[:alnum:]-])?AGPL-') || true
  [ "${n:-0}" -gt 0 ]
}
# attribution_derive: print MARK|BASIS, the mark and the tier that gave it.
attribution_derive() {
  local v root f
  v=$(git config --get dsmr.attribution.glyph 2>/dev/null)
  case "$v" in copyleft|copyright|none) printf '%s|the dsmr.attribution.glyph setting' "$v"; return 0 ;; esac
  root=$(git rev-parse --show-toplevel 2>/dev/null) || { printf 'copyleft|the default, outside a work tree'; return 0; }
  for f in LICENSE LICENCE COPYING LICENSE.txt LICENSE.md COPYING.txt; do
    if [ -f "$root/$f" ]; then
      if licence_is_agpl "$root/$f"; then
        printf 'copyleft|the title or SPDX identifier in %s' "$f"
      else
        printf 'copyright|the title or SPDX identifier in %s' "$f"
      fi
      return 0
    fi
  done
  # No licence file, but a system definition may declare one. That is a positive
  # statement by the project about itself, so it outranks the inference below it.
  # Without this tier a project with an AGPL .asd and no LICENSE lands on the
  # default and is right by accident, which reads identical to being right on
  # purpose until the day the default changes or the project is adopted.
  # find rather than a glob: an unmatched *.asd is an ERROR under zsh, not an
  # empty list, and it aborts this function mid-way so it returns no mark at all.
  # A caller then compares against an empty string and every message looks
  # correct. Measured on a repository that carries no system definition.
  local decl
  decl=$(find "$root" -maxdepth 1 -name '*.asd' -exec grep -ihm1 ':license' {} + 2>/dev/null | head -1)
  if [ -n "$decl" ]; then
    if printf '%s' "$decl" | grep -qiE 'agpl|affero'; then
      printf 'copyleft|the :license declaration in a .asd'
    else
      printf 'copyright|the :license declaration in a .asd'
    fi
    return 0
  fi

  # Still nothing said outright. Before treating the tree as ours, ask whether we adopted it:
  # the fork-upstream then clone-our-fork procedure leaves a second remote behind,
  # and a project that arrived that way keeps the licence it came with whether or
  # not this checkout carries the file. Getting this wrong is not cosmetic; it
  # stamps a copyleft mark on somebody else's MIT work. Measured on a real
  # checkout that has an upstream remote and no LICENSE at all.
  if git -C "$root" remote 2>/dev/null \
       | grep -qiE '^(upstream|github-archived|.*-fork)$'; then
    printf 'copyright|an adoption remote, with no licence file or .asd licence'
    return 0
  fi
  printf 'copyleft|the default: no setting, licence file, .asd licence, or adoption remote'
}
attribution_glyph() { local d; d=$(attribution_derive) || return; printf '%s' "${d%%|*}"; }
attribution_basis() { local d; d=$(attribution_derive) || return; printf '%s' "${d#*|}"; }


strict_on() {
  local v
  v=$(git config --bool --get dsmr.workproductlint.strict 2>/dev/null)
  [ "$v" = "false" ] && return 1
  return 0
}

style_on() {
  local v
  v=$(git config --bool --get dsmr.workproductlint.style 2>/dev/null)
  [ "$v" = "false" ] && return 1
  return 0
}

style_density() {
  local v
  v=$(git config --int --get dsmr.workproductlint.styledensity 2>/dev/null)
  printf '%s' "${v:-3}"
}

# Which style treatment a staged path gets: "prose" takes the block tier, "source"
# only warns (a string literal or a test fixture can legitimately hold any of
# these), "exempt" is skipped. Licence texts are not ours to restyle, and skill
# files are agent-facing instructions written for the agent that reads them
# (skills/ is where this site keeps them, in any repository). An agent
# definition (agents/<name>.md, one level deep, README.md excepted) is exempt
# from the style tier only; the planning-path check below also skips it. The
# hook's own
# directory and the public writing-style guide are skipped because they spell
# every phrase the hook rejects.
# is_lint_copy PATH: succeed when the staged blob at PATH is a copy of this lint:
# the basename is dsmr-workproduct-lint.sh and line 2 opens with the lint's own
# title. A name alone is not enough, since any file could be given it. Line 2,
# not a whole-file hash, so a copy of an older or newer version still matches.
is_lint_copy() {
  local l
  case "${1##*/}" in dsmr-workproduct-lint.sh) ;; *) return 1 ;; esac
  l=$(git show ":0:$1" 2>/dev/null | LC_ALL=C sed -n 2p)
  case "$l" in '# Outward-facing work-product lint'*) return 0 ;; esac
  return 1
}

# lint_copy_excludes: set the array lint_ex to one literal exclude pathspec per
# staged copy of this lint.
lint_copy_excludes() {
  local f
  lint_ex=()
  while IFS= read -r -d '' f; do
    is_lint_copy "$f" && lint_ex+=(":(exclude,literal)$f")
  done < <(git diff --cached --name-only --diff-filter=ACMR -z 2>/dev/null)
  return 0
}

# planning_exempt_list: print the planning-path exemption list as committed at
# HEAD, or nothing when HEAD holds none. The index is not read, so a commit
# cannot exempt itself; an added or changed list applies from the next commit.
planning_exempt_list() {
  git show "HEAD:$PLANNING_EXEMPT_FILE" 2>/dev/null || true
  return 0
}

# exempt_entry_literal ENTRY: succeed when ENTRY is a literal repository path: a
# file, or a directory with a trailing slash. Sets exempt_reason otherwise.
# Refused: glob characters, a leading colon (pathspec magic), an absolute path,
# a . or .. or empty component, and a bare name that is a directory at HEAD.
exempt_entry_literal() {
  local e="$1"
  exempt_reason=''
  case "$e" in
    *[\*\?\[\]\\]*) exempt_reason='it holds a glob character; list literal paths' ;;
    :*) exempt_reason='it starts with a colon' ;;
    /*) exempt_reason='it is an absolute path' ;;
    .|./*|*/./*|*/.|..|../*|*/../*|*/..) exempt_reason='it holds a . or .. component' ;;
    *//*) exempt_reason='it holds an empty path component' ;;
    *) ;;
  esac
  if [ -z "$exempt_reason" ]; then
    case "$e" in
      */) ;;
      *) [ "$(git cat-file -t "HEAD:$e" 2>/dev/null)" = tree ] &&
           exempt_reason='it names a directory; end it with a slash' ;;
    esac
  fi
  [ -z "$exempt_reason" ]
}

# planning_exempt_excludes: set the array plan_ex to one exclude pathspec per
# accepted entry of the list at HEAD. A refused entry prints a notice.
planning_exempt_excludes() {
  local line reason
  plan_ex=()
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line%$'\r'}
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    case "$line" in ''|'#'*) continue ;; esac
    if exempt_entry_literal "$line"; then
      plan_ex+=(":(exclude,literal)$line")
      continue
    fi
    reason=$exempt_reason
    echo "refused exemption '$line' in $PLANNING_EXEMPT_FILE: $reason; the planning-path check still runs on those paths."
  done < <(planning_exempt_list)
  return 0
}

style_class() {
  local f="$1" g
  while IFS= read -r g; do
    [ -n "$g" ] || continue
    # shellcheck disable=SC2254  # the configured value is a glob on purpose
    case "$f" in $g) printf 'exempt'; return 0 ;; esac
  done < <(git config --get-all dsmr.workproductlint.styleexempt 2>/dev/null)
  # A copy of the work-product lint outside scripts/githooks/ (a template
  # repository ships one) holds the patterns this tier rejects.
  if is_lint_copy "$f"; then printf 'exempt'; return 0; fi
  case "$f" in
    LICENSE*|LICENCE*|COPYING*|*/LICENSE*|*/LICENCE*|*/COPYING*) printf 'exempt' ;;
    agents/README.md) printf 'prose' ;;
    skills/*|scripts/githooks/*|docs/writing-style.org) printf 'exempt' ;;
    agents/*/*) printf 'prose' ;;
    agents/*.md) printf 'exempt' ;;
    *.md|*.markdown|*.org|*.txt|*.rst|*.adoc|README*|*/README*|NEWS*|CHANGELOG*) printf 'prose' ;;
    *) printf 'source' ;;
  esac
}

# Prints "LINE: text" for each added line of one staged path, numbered as in
# the new file so a reader can jump straight to it.
# Reads bytes: gawk under a UTF-8 locale warns on stderr about a non-UTF-8 byte.
# NUL is removed because a shell variable cannot hold one.
added_lines_numbered() {
  git diff --cached --no-color -U0 -- "$1" 2>/dev/null | tr -d '\000' | LC_ALL=C awk '
    /^@@/ { split($3, a, ","); n = substr(a[1], 2) + 0; next }
    /^\+\+\+/ { next }
    /^\+/ { print n ": " substr($0, 2); n++ }'
}

# Sets STYLE_BLOCKED=1 when anything blocks; prints every finding.
STYLE_BLOCKED=0
style_report() {
  local label="$1" pattern="$2" text="$3" where="$4" hits
  hits=$(printf '%s\n' "$text" | LC_ALL=C grep -aEi -- "$pattern" 2>/dev/null) || true
  [ -n "$hits" ] || return 1
  echo "$label"
  printf '%s\n' "$hits" | sed "s|^|    ${where}|"
  return 0
}

run_style_staged() {
  local f cls text
  while IFS= read -r -d '' f; do
    cls=$(style_class "$f")
    [ "$cls" = "exempt" ] && continue
    text=$(added_lines_numbered "$f")
    [ -n "$text" ] || continue
    if [ "$cls" = "prose" ]; then
      style_report "✗ style: long dash in prose (use a hyphen, comma, colon, or full stop):" \
        "$STYLE_DASH" "$text" "$f:" && STYLE_BLOCKED=1
      style_report "✗ style: stock phrase (say it plainly):" \
        "$STYLE_BLOCK" "$text" "$f:" && STYLE_BLOCKED=1
    else
      style_report "⚠ style: long dash or stock phrase in source (not blocking; check comments and docstrings):" \
        "$STYLE_DASH|$STYLE_BLOCK" "$text" "$f:"
    fi
    style_report "⚠ style: word that is often filler or a cliche (not blocking alone):" \
      "$STYLE_WARN" "$text" "$f:"
    style_report "⚠ style: code described as having a mind (give the decision to the author):" \
      "$STYLE_MIND" "$text" "$f:"
  done < <(git diff --cached --name-only --diff-filter=ACMR -z 2>/dev/null)
  return 0
}

run_style_msg() {
  local text="$1" warns n
  text=$(printf '%s\n' "$text" | LC_ALL=C grep -an '')
  style_report "✗ style: long dash in the message (use a hyphen, comma, colon, or full stop):" \
    "$STYLE_DASH" "$text" "line " && STYLE_BLOCKED=1
  style_report "✗ style: stock phrase in the message (say it plainly):" \
    "$STYLE_BLOCK" "$text" "line " && STYLE_BLOCKED=1
  style_report "⚠ style: code described as having a mind (give the decision to the author):" \
    "$STYLE_MIND" "$text" "line "
  warns=$(printf '%s\n' "$text" | LC_ALL=C grep -aEic -- "$STYLE_WARN" 2>/dev/null) || true
  n=$(style_density)
  if [ "${warns:-0}" -ge "$n" ]; then
    style_report "✗ style: $warns lines carry filler or cliche words (refused at $n per message):" \
      "$STYLE_WARN" "$text" "line "
    STYLE_BLOCKED=1
  else
    style_report "⚠ style: word that is often filler or a cliche (not blocking alone):" \
      "$STYLE_WARN" "$text" "line "
  fi
  return 0
}

# Returns 0 = clean, 1 = blocked. Prints a report on block.
run_workproduct_lint() {
  local mode="$1"; local text="" text_plan=""
  case "$mode" in
    staged)
      # Added lines in the staged diff (strip the leading +, skip +++ headers).
      # The hook sources are excluded from their own scan, and this is not a
      # convenience. Once the lint became tracked content, its own pattern
      # definitions became staged lines, and those necessarily SPELL every string
      # it exists to reject. Without this it blocks any commit that touches it,
      # including the one that first tracked it, and the only way past would be
      # --no-verify, which is strictly worse: that turns the whole gate off for
      # the commit rather than excusing one known file.
      #
      # Scoped to the hook directory and to staged copies of the work-product
      # lint at any depth (a repository that ships the hooks as a template
      # carries one), so it silences the tool's own vocabulary and nothing else.
      # A copy is recognised by name and by the title on its second line.
      # GIT_LITERAL_PATHSPECS=0 keeps the excludes working when the caller runs
      # git --literal-pathspecs.
      #
      # An agent definition (agents/<name>.md, one level deep, not README.md)
      # stays in this scan: attribution, planning indices and the mark are
      # checked. Only the .planning/ path check skips it, because a definition
      # names the planning files its agent reads and writes; text_plan is the
      # same scan without those files.
      #
      # The same scan also leaves out the paths the repository lists in its
      # planning-path exemption list (see the header). Only text_plan changes:
      # text, which feeds the attribution and strict checks, and the style tier
      # still see listed files. The list file itself is always in text_plan.
      #
      # The diff is read as bytes. Under a UTF-8 locale grep treats a non-UTF-8
      # byte as binary, reports it on stderr, and drops the line, so a banned
      # phrase on a line with a stray byte would pass unchecked. NUL is
      # removed because a shell variable cannot hold one.
      lint_copy_excludes
      planning_exempt_excludes
      text=$(GIT_LITERAL_PATHSPECS=0 git diff --cached --no-color -U0 -- . ':(exclude)scripts/githooks/*' ${lint_ex[@]+"${lint_ex[@]}"} 2>/dev/null \
             | tr -d '\000' | LC_ALL=C grep -aE '^\+' | LC_ALL=C grep -aEv '^\+\+\+' | LC_ALL=C sed 's/^+//')
      text_plan=$({ GIT_LITERAL_PATHSPECS=0 git diff --cached --no-color -U0 -- . ':(exclude)scripts/githooks/*' ${lint_ex[@]+"${lint_ex[@]}"} ':(exclude,glob)agents/*.md' ":(exclude,literal)$PLANNING_EXEMPT_FILE" ${plan_ex[@]+"${plan_ex[@]}"} 2>/dev/null
                    GIT_LITERAL_PATHSPECS=0 git diff --cached --no-color -U0 -- agents/README.md ${plan_ex[@]+"${plan_ex[@]}"} 2>/dev/null
                    GIT_LITERAL_PATHSPECS=0 git diff --cached --no-color -U0 -- ":(literal)$PLANNING_EXEMPT_FILE" 2>/dev/null; } \
                  | tr -d '\000' | LC_ALL=C grep -aE '^\+' | LC_ALL=C grep -aEv '^\+\+\+' | LC_ALL=C sed 's/^+//')
      ;;
    msg)
      # Stop at the scissors line: `git commit -v` appends the diff below it,
      # and that diff is the staged content, already checked in staged mode.
      text=$(awk '/^# -+ >8 -+$/ { exit } !/^#/ { print }' "$2" 2>/dev/null)
      ;;
    file)
      # A file checked directly keeps every line: in a Markdown PR body a line
      # opening with # is a heading, not a git comment.
      text=$(cat "$2" 2>/dev/null)
      ;;
  esac
  [ -z "$text" ] && return 0
  [ "$mode" = staged ] || text_plan=$text

  local blocked=0 vocab_blocked=0 style_blocked=0 plan_blocked=0 uni str plan_hits
  if style_on; then
    STYLE_BLOCKED=0
    if [ "$mode" = "staged" ]; then run_style_staged; else run_style_msg "$text"; fi
    if [ "$STYLE_BLOCKED" = 1 ]; then blocked=1; style_blocked=1; fi
  fi
  uni=$(printf '%s\n' "$text" | LC_ALL=C grep -anEi "$UNIVERSAL" 2>/dev/null) || true
  if [ -n "$text_plan" ]; then
    plan_hits=$(printf '%s\n' "$text_plan" | LC_ALL=C grep -anEi "$PLANNING_REF" 2>/dev/null | sed '1s/^/\n/')
    [ -n "$plan_hits" ] && [ "$mode" = staged ] && plan_blocked=1
    uni="$uni$plan_hits"
  fi
  if [ -n "$uni" ]; then
    echo "✗ work-product lint: AI-attribution or .planning/ reference (never allowed):"
    printf '%s\n' "$uni" | sed 's/^/    /'
    blocked=1; vocab_blocked=1
  fi
  if strict_on; then
    str=$(printf '%s\n' "$text" | LC_ALL=C grep -anEi "$STRICT" 2>/dev/null) || true
    if [ -n "$str" ]; then
      echo "✗ work-product lint: internal planning/coordination index in shipped text:"
      printf '%s\n' "$str" | sed 's/^/    /'
      blocked=1; vocab_blocked=1
    fi
  fi

  # Attribution mark. Message mode only: a trailer is a property of the commit
  # message, never of the staged diff.
  #
  # The WRONG mark is a hard block, because it is unambiguous and it is the
  # defect actually seen. A MISSING trailer only warns: a merge commit written
  # by the forge carries no body, and making those uncommittable would break
  # landing a pull request to enforce a footer nobody typed.
  #
  # With the value none, only a trailer-shaped line is refused, not the bare
  # mark: a third party's message can carry the copyright sign in prose, such as
  # a notice-year bump.
  if [ "$mode" != "staged" ]; then
    local want basis; want=$(attribution_glyph); basis=$(attribution_basis)
    warn_unknown_glyph
    local wrong_mark wrong_name
    if [ "$want" = "none" ]; then
      if printf '%s\n' "$text" | LC_ALL=C grep -aqiE "$TRAILER_RE"; then
        echo "✗ work-product lint: this repository takes no attribution trailer."
        echo "    dsmr.attribution.glyph is none here: remove the line that opens with an"
        echo "    attribution mark and names Brian O'Reilly."
        echo "    If this repository does take one:"
        echo "      git config dsmr.attribution.glyph copyleft|copyright"
        blocked=1
      fi
    else
      if [ "$want" = "copyright" ]; then
        wrong_mark='\xf0\x9f\x84\xaf'; wrong_name='copyleft mark'
      else
        wrong_mark='\xc2\xa9'; wrong_name='copyright sign'
      fi
      if printf '%s\n' "$text" | LC_ALL=C grep -aq "$(printf '%b' "$wrong_mark")"; then
        echo "✗ work-product lint: wrong attribution mark for this licence."
        if [ "$want" = "copyright" ]; then
          echo "    This project takes the copyright sign, not the $wrong_name (decided by $basis)."
        else
          echo "    This project takes the copyleft mark, not the $wrong_name (decided by $basis)."
        fi
        echo "    Check that this is the right basis. To override it:"
        echo "      git config dsmr.attribution.glyph copyleft|copyright|none"
        blocked=1
      # A trailer is a line that opens with an attribution mark and the name. The
      # name alone anywhere in the text is not one: an Author: header or a body
      # that mentions it would otherwise hide a missing trailer.
      elif ! printf '%s\n' "$text" \
             | LC_ALL=C grep -aqiE "$TRAILER_RE"; then
        echo "⚠ work-product lint: no attribution trailer found (not blocking)."
        echo "    Expected a line naming Brian O'Reilly with the $( [ "$want" = copyright ] && echo 'copyright sign' || echo 'copyleft mark' )."
      fi
    fi
  fi

  if [ "$blocked" = 1 ]; then
    # Print the remedy that matches the failure. An attribution block and a
    # vocabulary block need different things done, and advice for the other one
    # sends the reader to rewrite prose that was never the problem.
    if [ "$vocab_blocked" = 1 ]; then
      cat <<'EOF'

These belong in planning state / coordination channels, never in shipped files
or commit messages. Rewrite to describe the behavior and the why.
EOF
    fi
    if [ "$style_blocked" = 1 ]; then
      cat <<'EOF'

Rewrite with the plain word, or restructure the sentence. A dash becomes a
hyphen, comma, colon, parentheses, or a full stop.
  Exempt a path here:          git config --add dsmr.workproductlint.styleexempt 'tests/fixtures/*'
  Raise the refusal count:     git config --int dsmr.workproductlint.styledensity 5
  Disable style tier here:     git config --bool dsmr.workproductlint.style false
EOF
    fi
    cat <<'EOF'
  Bypass (rare, deliberate):   git commit --no-verify
  Disable strict tier here:    git config --bool dsmr.workproductlint.strict false
EOF
    if [ "$plan_blocked" = 1 ]; then
      echo "  Path held as data:           commit .dsmr-workproduct-planning-exempt naming the file first, then the file"
    fi
    return 1
  fi
  return 0
}

# The entry point every pre-commit and commit-msg calls. A staged check also
# runs shellcheck over the staged shell scripts when dsmr-shell-lint.sh is
# installed beside this file. It rides on this call because nearly every
# repository runs its own pre-commit, and each of them already calls this one:
# installing this file and dsmr-shell-lint.sh turns shell lint on everywhere
# without replacing anyone's hook.
run_lint() {
  local status=0 here
  run_workproduct_lint "$@" || status=$?
  if [ "$1" = "staged" ]; then
    here=$(dirname "${BASH_SOURCE[0]}")
    if [ -f "$here/dsmr-shell-lint.sh" ]; then
      # shellcheck source=/dev/null  # resolved at run time beside this file
      . "$here/dsmr-shell-lint.sh"
      run_shell_lint || status=1
    fi
  fi
  return "$status"
}

# Run directly to check text that never passes through a commit, such as a pull
# request body: dsmr-workproduct-lint.sh --check-file body.md
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  case "${1:-}" in
    --check-file)
      if [ -z "${2:-}" ] || [ ! -r "$2" ]; then
        echo "usage: $0 --check-file FILE" >&2; exit 2
      fi
      run_workproduct_lint file "$2"; exit $? ;;
    *)
      echo "usage: $0 --check-file FILE   (check a PR body or any message file)" >&2
      exit 2 ;;
  esac
fi
