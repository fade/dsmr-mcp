#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# The shell steps of adopting a repository into the fleet, one subcommand per
# step so each can be run and reported alone:
#
#   check       read-only: one line per fact about the repository
#   link        point the repository's planning link at its bucket
#   gsd         leave planning state that gsd-tools reports healthy
#   hooks       install the shared commit hooks
#   prove-load  load the repository's system in a fresh SBCL
#   lists       report the ignore pattern lists against the source of record
#   trust       set the repository's folder trust in a Claude Code config file
#   gitignore   remove machine-local lines from a tracked .gitignore on a branch
#   first-commit  make the first commit of a repository that has none
#   github      create a private GitHub repository for the repository, under the
#               owner --owner names, else the owner line of the fleet config
#               --fleet names, else the account gh is signed in to
#
# Every subcommand reads the repository's disposition from the line
# `export DSMR_PROJECT_DISPOSITION=<value>` in its .envrc, never sourcing it and
# never taking it from an argument; a repository that records none is refused.
#
# Exit status: 0 done, 1 refused or failed, 2 usage error, 3 environment
# unsupported, 4 the system loaded from outside the repository.

set -euo pipefail

PROGNAME=${0##*/}
SELF_DIR=$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")
PLAN_NAME=.planning
DISPOSITIONS=(ours contributing forked)
SHARED_HOOKS=(dsmr-workproduct-lint.sh dsmr-shell-lint.sh commit-msg)
ALL_HOOKS=("${SHARED_HOOKS[@]}" pre-commit)

TMPS=()
cleanup() {
    if ((${#TMPS[@]} > 0)); then rm -f -- "${TMPS[@]}"; fi
}
trap cleanup EXIT

# Source LIB from beside this script (a checkout) or from ../lib/dsmr-mcp
# (installed); stop naming both places when neither holds it.
source_lib() {
    local lib=$1 cand
    for cand in "$SELF_DIR/$lib" "$SELF_DIR/../lib/dsmr-mcp/$lib"; do
        if [[ -r $cand ]]; then
            # shellcheck source=/dev/null
            source "$cand"
            return 0
        fi
    done
    printf '%s: %s not found at %s or %s\n' "$PROGNAME" "$lib" "$SELF_DIR/$lib" "$SELF_DIR/../lib/dsmr-mcp/$lib" >&2
    printf 'Run make install-adopt-repo to deploy it with this script.\n' >&2
    exit 3
}
source_lib planning-bucket.sh
source_lib release-paths.sh
source_lib fleet-config.sh
# shellcheck disable=SC2034  # read by the fleet-config.sh functions
FC_PROG=$PROGNAME

usage() {
    cat <<EOF
Usage: $PROGNAME SUBCOMMAND [--repo R] [options]

Subcommands:
  check               print one line per fact: disposition, ignore rules, planning
                      link, GSD health, hooks, HEAD, origin, trust. Changes nothing.
  link                link R's planning directory to its bucket, once git reports
                      both it and .envrc ignored. Never replaces a tracked or real
                      planning directory, or a link to another target.
  gsd                 write the GSD state files that are absent and require
                      gsd-tools to report the state healthy.
  hooks               install the shared commit hooks; install pre-commit only
                      where none exists.
  prove-load          load R's system in a fresh SBCL with no user init and fail
                      unless it loaded from R.   [--system NAME]
  lists               report each ignore pattern list against the source of record.
  trust               set R's folder trust in the Claude Code config. Ours or forked
                      only. Backs the file up at mode 600, changes one value, and
                      prints no content.   [--claude-config FILE]
                      Nothing locks the file against a running session. trust
                      compares the file's inode, size, time, and hash just before
                      the rename and retries up to three times; a write landing
                      between that comparison and the rename is still lost.
  gitignore           on a new branch, remove the given lines from the tracked
                      .gitignore as one commit. Ours or forked only; each line must
                      already be in the local exclude. Never pushes.
                      --lines-from FILE  [--branch NAME]
  first-commit        commit the working tree of a repository with no commit. Ours
                      or forked only. Refuses while an untracked path matches the
                      git template's exclude file (or DSMR_GIT_EXCLUDE_TEMPLATE)
                      or the apparatus paths .envrc and .dsmr-slynk.port, and is
                      not yet ignored. The exclude record is not read.
                      [--subject S]
  github              create a private GitHub repository from R and push it. Ours
                      only, with no origin and at least one commit; gh runs once.
                      The owner is --owner NAME, else the owner line of the config
                      --fleet LEADER names, else gh's own default (the account it
                      is signed in to). The owner is printed before gh runs.
                      [--owner NAME] [--fleet LEADER]

Options:
  --repo R            repository (default: the one containing the working directory)
  --claude-config F   Claude Code config for trust and check (default: \$HOME/.claude.json)
  --lines-from F      file with one .gitignore pattern per line (gitignore)
  --branch NAME       branch for the .gitignore fix (default: local-ignores)
  --subject S         first-commit subject (default: chore: initial commit)
  --owner NAME        GitHub account or organization for github
  --fleet LEADER      read the owner from LEADER.conf in the fleet config directory
  -h, --help          this text

The disposition comes from R's .envrc (DSMR_PROJECT_DISPOSITION); record it with
project-doctor first.

Environment: DSMR_GSD_TOOLS, DSMR_QUICKLISP_SETUP, DSMR_PROVE_LOAD_TIMEOUT,
DSMR_GIT_EXCLUSION_JS, DSMR_GIT_EXCLUDE_TEMPLATE, DSMR_CORE, SBCL, DSMR_GH,
DSMR_FLEET_CONFIG_DIR, LISP_WORKSPACE.

Exit status: 0 done, 1 refused or failed, 2 usage error, 3 environment
unsupported, 4 the system loaded from outside the repository.
EOF
}

refuse()      { printf '%s: %s\n' "$PROGNAME" "$*" >&2; exit 1; }
usage_error() { printf '%s: %s (try --help)\n' "$PROGNAME" "$*" >&2; exit 2; }
unsupported() { printf '%s: %s\n' "$PROGNAME" "$*" >&2; exit 3; }

# Set REPO to the physical top level of the repository holding DIR.
resolve_repo() {
    local dir=${1:-.} top
    [[ -d $dir ]] || refuse "not a directory: $dir"
    top=$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null) ||
        refuse "not a git repository: $dir"
    REPO=$(cd -- "$top" && pwd -P)
}

# Set DISPOSITION to the value the last export line of REPO's .envrc records.
# The file is read as text and never sourced.
read_disposition() {
    local envrc=$REPO/.envrc line="" value d
    if [[ -r $envrc ]]; then
        line=$(grep -E '^[[:space:]]*export[[:space:]]+DSMR_PROJECT_DISPOSITION=' "$envrc" | tail -n 1 || true)
    fi
    if [[ -z $line ]]; then
        refuse "no disposition recorded in $envrc; run project-doctor with a disposition first"
    fi
    value=${line#*DSMR_PROJECT_DISPOSITION=}
    value=${value%%#*}
    value=${value//[[:space:]]/}
    value=${value//\"/}
    value=${value//\'/}
    for d in "${DISPOSITIONS[@]}"; do
        if [[ $value == "$d" ]]; then DISPOSITION=$d; return 0; fi
    done
    refuse "unrecognized disposition '$value' in $envrc; expected ours, contributing, or forked"
}

ignored() { git -C "$REPO" check-ignore -q -- "$1" 2>/dev/null; }

# Print the bucket REPO's planning link must name.
expected_bucket() { hook_planning_dir "$REPO"; }

# Print the state of REPO's planning path: tracked, link, wrong-target,
# real-directory, or missing.
planning_state() {
    local path=$REPO/$PLAN_NAME want have
    if [[ -n $(git -C "$REPO" ls-files -- "$PLAN_NAME") ]]; then
        echo tracked
    elif [[ -L $path ]]; then
        want=$(expected_bucket)
        have=$(readlink -- "$path")
        if [[ $have == "$want" || $(readlink -f -- "$path") == "$(readlink -f -m -- "$want")" ]]; then
            echo link
        else
            echo wrong-target
        fi
    elif [[ -e $path ]]; then
        echo real-directory
    else
        echo missing
    fi
}

# Print the hook source directory: beside this script, else the installed one.
hook_source_dir() {
    local c
    for c in "$SELF_DIR/githooks" "$SELF_DIR/../lib/dsmr-mcp/githooks"; do
        if [[ -d $c ]]; then printf '%s\n' "$c"; return 0; fi
    done
    unsupported "no githooks directory at $SELF_DIR/githooks or $SELF_DIR/../lib/dsmr-mcp/githooks; run make install-adopt-repo"
}

# Print REPO's hooks directory as an absolute path.
repo_hooks_dir() {
    local h
    h=$(git -C "$REPO" rev-parse --git-path hooks)
    case $h in /*) printf '%s\n' "$h" ;; *) printf '%s/%s\n' "$REPO" "$h" ;; esac
}

# Print the gsd-tools script path, or nothing.
find_gsd_tools() {
    local c
    for c in "${DSMR_GSD_TOOLS:-}" "$HOME/.claude/gsd-core/bin/gsd-tools.cjs"; do
        if [[ -n $c && -r $c ]]; then printf '%s\n' "$c"; return 0; fi
    done
    return 1
}

# Print the status field of gsd-tools' health answer for REPO.
gsd_status() {
    local tools=$1 out
    out=$(cd -- "$REPO" && node "$tools" validate health 2>/dev/null || true)
    printf '%s\n' "$out" | sed -n 's/^[[:space:]]*"status":[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1
}

# Print yes, no, or unknown: the trust flag of REPO's entry in the Claude Code
# config FILE. Reads one value; nothing else of FILE leaves jq.
trust_state() {
    local file=$1 out
    if [[ ! -r $file ]] || ! command -v jq >/dev/null; then echo unknown; return 0; fi
    out=$(jq -r --arg k "$REPO" 'if .projects[$k].hasTrustDialogAccepted == true then "yes" else "no" end' "$file" 2>/dev/null) || out=unknown
    printf '%s\n' "$out"
}

# cmd_check CONFIG: CONFIG is the Claude Code config the trust line reads.
cmd_check() {
    local hook_dir src state status="absent" tools h
    printf 'disposition %s\n' "$DISPOSITION"
    if ignored "$PLAN_NAME"; then echo "ignored $PLAN_NAME yes"; else echo "ignored $PLAN_NAME no"; fi
    if ignored .envrc; then echo "ignored .envrc yes"; else echo "ignored .envrc no"; fi
    state=$(planning_state)
    printf 'planning %s\n' "$state"
    if [[ $state == link ]] && tools=$(find_gsd_tools) && [[ -e $REPO/$PLAN_NAME/config.json ]]; then
        status=$(gsd_status "$tools")
        [[ -n $status ]] || status=unknown
    fi
    printf 'gsd %s\n' "$status"
    hook_dir=$(repo_hooks_dir)
    src=$(hook_source_dir)
    for h in "${ALL_HOOKS[@]}"; do
        if [[ ! -e $hook_dir/$h ]]; then
            printf 'hooks %s missing\n' "$h"
        elif cmp -s -- "$src/$h" "$hook_dir/$h"; then
            printf 'hooks %s installed\n' "$h"
        else
            printf 'hooks %s differs\n' "$h"
        fi
    done
    if git -C "$REPO" rev-parse -q --verify HEAD >/dev/null 2>&1; then echo "head yes"; else echo "head no"; fi
    if git -C "$REPO" remote get-url origin >/dev/null 2>&1; then echo "origin yes"; else echo "origin no"; fi
    printf 'trust %s\n' "$(trust_state "$1")"
}

cmd_link() {
    local state bucket
    state=$(planning_state)
    [[ $state != tracked ]] ||
        refuse "git tracks $REPO/$PLAN_NAME; remove it from the index in the repository's own history first"
    ignored "$PLAN_NAME" ||
        refuse "git does not report $PLAN_NAME ignored in $REPO; add it to .git/info/exclude first (project-doctor repairs the exclude)"
    ignored .envrc ||
        refuse "git does not report .envrc ignored in $REPO; add it to .git/info/exclude first (project-doctor repairs the exclude)"
    case $state in
        real-directory) refuse "$REPO/$PLAN_NAME is a real directory; move its contents into the bucket by hand, then remove it" ;;
        wrong-target)  refuse "$REPO/$PLAN_NAME links to $(readlink -- "$REPO/$PLAN_NAME"), not the bucket $(expected_bucket); repoint it by hand" ;;
        link)          printf 'already linked %s -> %s\n' "$REPO/$PLAN_NAME" "$(expected_bucket)"; return 0 ;;
    esac
    bucket=$(expected_bucket)
    mkdir -p -- "$bucket"
    ln -s -- "$bucket" "$REPO/$PLAN_NAME"
    printf 'linked %s -> %s\n' "$REPO/$PLAN_NAME" "$bucket"
}

# Write FILE from stdin when it is absent; report kept otherwise.
write_absent() {
    local file=$1
    if [[ -e $file ]]; then
        printf 'kept %s\n' "$file"
        cat >/dev/null
    else
        cat >"$file"
        printf 'wrote %s\n' "$file"
    fi
}

cmd_gsd() {
    local tools plan_dir=$REPO/$PLAN_NAME name=${REPO##*/} status
    [[ $(planning_state) == link ]] ||
        refuse "$REPO/$PLAN_NAME is not linked to the repository's bucket; run $PROGNAME link first"
    tools=$(find_gsd_tools) ||
        unsupported "gsd-tools not found at \$DSMR_GSD_TOOLS (${DSMR_GSD_TOOLS:-unset}) or $HOME/.claude/gsd-core/bin/gsd-tools.cjs"
    command -v node >/dev/null || unsupported "node not found on PATH"
    (cd -- "$REPO" && node "$tools" config-new-project >/dev/null 2>&1) ||
        refuse "gsd-tools config-new-project failed in $REPO"

    write_absent "$plan_dir/PROJECT.md" <<EOF
# $name

## What This Is

Repository $name, adopted into the fleet. Replace this paragraph with what it is for.

Disposition: $DISPOSITION (DSMR_PROJECT_DISPOSITION in .envrc)

## Core Value

To be stated by the first planning session.

## Requirements

None recorded yet.
EOF
    write_absent "$plan_dir/ROADMAP.md" <<EOF
# Roadmap: $name

No milestone yet.
EOF
    write_absent "$plan_dir/REQUIREMENTS.md" <<EOF
# Requirements: $name

None recorded yet.
EOF
    write_absent "$plan_dir/STATE.md" <<EOF
---
gsd_state_version: "1.0"
status: planning
---

# State: $name

No milestone yet.
EOF
    status=$(gsd_status "$tools")
    if [[ $status == healthy ]]; then
        echo "gsd healthy"
        return 0
    fi
    printf 'gsd %s\n' "${status:-unknown}"
    return 1
}

cmd_hooks() {
    local src dest h
    src=$(hook_source_dir)
    dest=$(repo_hooks_dir)
    mkdir -p -- "$dest"
    for h in "${SHARED_HOOKS[@]}"; do
        install_hook "$src/$h" "$dest/$h"
        printf 'installed %s\n' "$h"
    done
    if [[ ! -e $dest/pre-commit ]]; then
        install_hook "$src/pre-commit" "$dest/pre-commit"
        printf 'installed pre-commit\n'
    elif cmp -s -- "$src/pre-commit" "$dest/pre-commit"; then
        printf 'installed pre-commit (already the shared one)\n'
    else
        printf 'kept pre-commit (differs from the shared one)\n'
    fi
}

# Copy FROM to TO through a temporary name beside it, mode 755.
install_hook() {
    local from=$1 to=$2 tmp
    tmp=$(dirname -- "$to")/.${to##*/}.adopt-tmp
    TMPS+=("$tmp")
    cp -- "$from" "$tmp"
    chmod 755 -- "$tmp"
    mv -f -- "$tmp" "$to"
}

cmd_prove_load() {
    local system=$1 asds=() a status
    case $REPO in *\"*|*\\*) refuse "repository path holds a double quote or backslash: $REPO; move the repository" ;; esac
    command -v "${SBCL:-sbcl}" >/dev/null || unsupported "${SBCL:-sbcl} not found on PATH; set SBCL"
    if [[ -z $system ]]; then
        for a in "$REPO"/*.asd; do
            [[ -e $a ]] && asds+=("$a")
        done
        ((${#asds[@]} == 1)) ||
            refuse "expected one .asd at the top of $REPO, found ${#asds[@]}${asds[*]:+: ${asds[*]}}; pass --system NAME"
        system=${asds[0]##*/}
        system=${system%.asd}
    fi
    [[ $system =~ ^[A-Za-z0-9._/+-]+$ ]] || refuse "system name '$system' holds characters outside [A-Za-z0-9._/+-]"

    status=0
    ADOPT_PROVE_REPO=$REPO ADOPT_PROVE_SYSTEM=$system \
        ADOPT_PROVE_QL=${DSMR_QUICKLISP_SETUP:-$HOME/quicklisp/setup.lisp} \
        timeout "${DSMR_PROVE_LOAD_TIMEOUT:-300}" "${SBCL:-sbcl}" \
        --noinform --non-interactive --no-userinit --no-sysinit \
        --eval '(require :asdf)' \
        --eval '(let ((ql (sb-ext:posix-getenv "ADOPT_PROVE_QL"))) (when (and ql (probe-file ql)) (load ql)))' \
        --eval '(asdf:initialize-source-registry (list :source-registry (list :tree (uiop:ensure-directory-pathname (sb-ext:posix-getenv "ADOPT_PROVE_REPO"))) :inherit-configuration))' \
        --eval '(let ((system (sb-ext:posix-getenv "ADOPT_PROVE_SYSTEM")) (repo (sb-ext:posix-getenv "ADOPT_PROVE_REPO")))
                  (handler-case
                      (progn
                        (asdf:load-system system)
                        (let ((dir (asdf:system-source-directory (asdf:find-system system))))
                          (cond ((uiop:pathname-equal (truename dir) (truename (uiop:ensure-directory-pathname repo)))
                                 (format t "loaded ~A from ~A~%" system repo)
                                 (finish-output)
                                 (sb-ext:exit :code 0 :abort t))
                                (t
                                 (format *error-output* "system ~A loaded from ~A, not from ~A~%" system dir repo)
                                 (finish-output *error-output*)
                                 (sb-ext:exit :code 4 :abort t)))))
                    (error (c)
                      (format *error-output* "load of ~A failed: ~A~%" system c)
                      (finish-output *error-output*)
                      (sb-ext:exit :code 1 :abort t))))' \
        || status=$?
    case $status in
        0) return 0 ;;
        4) exit 4 ;;
        124) printf '%s: load of %s timed out after %ss\n' "$PROGNAME" "$system" "${DSMR_PROVE_LOAD_TIMEOUT:-300}" >&2; return 1 ;;
        *) printf '%s: load of %s in %s did not succeed (status %s)\n' "$PROGNAME" "$system" "$REPO" "$status" >&2; return 1 ;;
    esac
}

cmd_lists() {
    local core home glob="" hookjs hooklist compare=() status=0
    if [[ -n ${DSMR_CORE:-} ]]; then
        core=$DSMR_CORE
    else
        home=$(dsmr_home) || exit 3
        core=$home/current/core/dsmr.core
    fi
    glob=$(git config --global --type=path core.excludesFile 2>/dev/null || true)
    if [[ -n $glob && -r $glob ]]; then
        compare+=("$glob")
        printf '%s: compare-%d is the global excludes file %s\n' "$PROGNAME" "${#compare[@]}" "$glob" >&2
    fi
    hookjs=${DSMR_GIT_EXCLUSION_JS:-$HOME/.claude/scripts/git-exclusion.js}
    if [[ -r $hookjs ]] && command -v node >/dev/null; then
        hooklist=$(mktemp "${TMPDIR:-/tmp}/adopt-repo-hooklist.XXXXXX")
        TMPS+=("$hooklist")
        node -e 'for (const p of require(process.argv[1]).AI_PATTERNS) console.log(p)' "$hookjs" >"$hooklist" ||
            refuse "could not read AI_PATTERNS from $hookjs"
        compare+=("$hooklist")
        printf '%s: compare-%d is the session hook pattern list %s\n' "$PROGNAME" "${#compare[@]}" "$hookjs" >&2
    else
        printf '%s: no session hook pattern list at %s; skipped\n' "$PROGNAME" "$hookjs" >&2
    fi
    local joined="" c
    for c in "${compare[@]+"${compare[@]}"}"; do joined=${joined:+$joined:}$c; done

    DSMR_EXCLUDE_COMPARE=$joined "${SBCL:-sbcl}" --core "$core" --noinform --non-interactive \
        --no-sysinit --no-userinit --eval '(dsmr-mcp/src/project-exclude:exclude-record-main)' || status=$?
    case $status in
        0) return 0 ;;
        2) exit 2 ;;
        3) printf '%s: no pattern source of record is configured (DSMR_EXCLUDE_RECORD)\n' "$PROGNAME" >&2; exit 3 ;;
        *) printf '%s: the exclude report exited %s using %s\n' "$PROGNAME" "$status" "$core" >&2; return 1 ;;
    esac
}

# Print FILE's identity: inode, size, modification time, and content hash.
file_identity() { stat -c '%i %s %y' -- "$1"; sha256sum -- "$1"; }

# Succeed when NEW differs from OLD only in KEY's trust flag: both parse, and
# the documents agree outside KEY's entry and on the entry's other keys.
# Content stays in shell variables and never reaches output.
trust_rewrite_ok() {
    local old=$1 new=$2 key=$3 a b
    # shellcheck disable=SC2016  # $k is a jq variable, not a shell expansion
    local outside='del(.projects[$k]) | if (.projects == {} or .projects == null) then del(.projects) else . end'
    # shellcheck disable=SC2016  # $k is a jq variable, not a shell expansion
    local entry='(.projects[$k] // {}) | del(.hasTrustDialogAccepted)'
    jq empty "$new" 2>/dev/null || return 1
    a=$(jq -S --arg k "$key" "$outside" "$old" 2>/dev/null) || return 1
    b=$(jq -S --arg k "$key" "$outside" "$new" 2>/dev/null) || return 1
    [[ $a == "$b" ]] || return 1
    a=$(jq -S --arg k "$key" "$entry" "$old" 2>/dev/null) || return 1
    b=$(jq -S --arg k "$key" "$entry" "$new" 2>/dev/null) || return 1
    [[ $a == "$b" ]]
}

# Set REPO's trust flag in the Claude Code config FILE: back FILE up at mode
# 600, build the change beside FILE, replace FILE only when it did not change
# meanwhile (three tries), then re-read the flag.
cmd_trust() {
    local file=$1 key=$REPO tmp bak old_umask id0 id1 vok built=0 named=$1
    [[ $DISPOSITION != contributing ]] ||
        refuse "$REPO is a contributing repository; trust is left to the stall check"
    command -v jq >/dev/null || unsupported "jq not found on PATH"
    [[ -f $file ]] || refuse "no Claude Code config at $file; pass --claude-config FILE"
    # Write through a symlink to its target, so the link survives the replace.
    # The backup stays beside the path as named: a link into a dotfiles working
    # tree would otherwise put a copy of the config in that tree.
    file=$(readlink -f -- "$file")
    case $(trust_state "$file") in
        yes) printf 'trust %s already trusted\n' "$key"; return 0 ;;
        unknown) refuse "cannot read the trust flag in $file; check that it is valid JSON" ;;
    esac

    old_umask=$(umask)
    umask 077
    bak=$named.bak-adopt-$(date -u +%Y%m%dT%H%M%SZ)
    cp -- "$file" "$bak"
    chmod 600 -- "$bak"
    [[ $(stat -c %a -- "$bak") == 600 ]] || refuse "backup $bak is not mode 600; remove it and check the umask"

    for _ in 1 2 3; do
        id0=$(file_identity "$file")
        tmp=$(mktemp "$(dirname -- "$file")/.${file##*/}.adopt-XXXXXX")
        TMPS+=("$tmp")
        jq --arg k "$key" '.projects = ((.projects // {}) | .[$k] = ((.[$k] // {}) + {hasTrustDialogAccepted: true}))' \
            "$file" >"$tmp" 2>/dev/null || refuse "could not build the new config; $file is unchanged (backup $bak)"
        vok=0
        trust_rewrite_ok "$file" "$tmp" "$key" || vok=1
        id1=$(file_identity "$file")
        if [[ $id0 != "$id1" ]]; then
            rm -f -- "$tmp"
            continue
        fi
        [[ $vok -eq 0 ]] || refuse "the new config differs from $file outside the trust flag; $file is unchanged (backup $bak)"
        chmod --reference="$file" -- "$tmp"
        # The last check sits directly before the rename; nothing locks the file.
        if [[ $(file_identity "$file") != "$id0" ]]; then
            rm -f -- "$tmp"
            continue
        fi
        mv -f -- "$tmp" "$file"
        built=1
        break
    done
    umask "$old_umask"
    ((built)) || refuse "$file changed during every rewrite attempt; it is being written continuously, retry later (backup $bak)"
    [[ $(trust_state "$file") == yes ]] ||
        refuse "the re-read of $file does not show the trust flag set; restore it from $bak"
    printf 'trust %s set\n' "$key"
    printf 'backup %s\n' "$bak"
}

# Refuse unless the disposition is ours or forked.
require_own_repo() {
    [[ $DISPOSITION != contributing ]] ||
        refuse "$REPO is a contributing repository; $1 acts on repositories of ours or forked only"
}

# Print the attribution footer line for a commit in REPO (nothing when the
# repository takes no trailer). The mark comes from the commit hook's own
# derivation, run in REPO.
commit_footer() {
    local name email hook glyph mark
    name=$(git -C "$REPO" config user.name || true)
    email=$(git -C "$REPO" config user.email || true)
    [[ -n $name && -n $email ]] ||
        refuse "git user.name or user.email is unset in $REPO; set both before committing"
    hook=$(hook_source_dir)/dsmr-workproduct-lint.sh
    [[ -r $hook ]] || unsupported "commit hook not found at $hook; run make install-adopt-repo"
    # shellcheck source=/dev/null  # resolved at run time from the hook directory
    glyph=$(cd -- "$REPO" && source "$hook" >/dev/null 2>&1 && attribution_glyph) || glyph=""
    case $glyph in
        copyleft)  mark=$(printf '\xf0\x9f\x84\xaf') ;;
        copyright) mark=$(printf '\xc2\xa9') ;;
        none)      return 0 ;;
        *)         refuse "could not derive the attribution mark in $REPO from $hook" ;;
    esac
    printf '%s %s <%s>, %s\n' "$mark" "$name" "$email" "$(date +%Y)"
}

# Print the path of REPO's local exclude file.
local_exclude() {
    local p
    p=$(git -C "$REPO" rev-parse --git-path info/exclude)
    case $p in /*) printf '%s\n' "$p" ;; *) printf '%s/%s\n' "$REPO" "$p" ;; esac
}

# Print S without leading and trailing whitespace.
trim() {
    local s=$1
    s=${s#"${s%%[![:space:]]*}"}
    s=${s%"${s##*[![:space:]]}"}
    printf '%s' "$s"
}

# Succeed when the trimmed line WANT is one of the lines of FILE.
file_has_line() {
    local want=$1 file=$2 l
    while IFS= read -r l || [[ -n $l ]]; do
        [[ $(trim "$l") == "$want" ]] && return 0
    done <"$file"
    return 1
}

# Undo a half-made fix branch: restore .gitignore, return to START, drop BRANCH.
gitignore_rollback() {
    local start=$1 branch=$2
    git -C "$REPO" reset -q -- .gitignore 2>/dev/null || true
    git -C "$REPO" checkout -q -- .gitignore 2>/dev/null || true
    git -C "$REPO" switch -q "$start" 2>/dev/null || true
    git -C "$REPO" branch -q -D "$branch" 2>/dev/null || true
}

# Remove the lines in LINESFILE from the tracked .gitignore on a new branch,
# commit once, and return to the starting branch.
cmd_gitignore() {
    local linesfile=$1 branch=${2:-local-ignores} start excl wanted=() l t kept tmp remains=0 msg footer sha last_nl=1 last_kept=0 w
    require_own_repo gitignore
    [[ -n $linesfile ]] || usage_error "gitignore needs --lines-from FILE"
    [[ -r $linesfile ]] || refuse "cannot read $linesfile; pass the pattern lines the doctor reported, one per line"
    git -C "$REPO" rev-parse -q --verify HEAD >/dev/null 2>&1 || refuse "$REPO has no commit; use first-commit"
    git -C "$REPO" ls-files --error-unmatch -- .gitignore >/dev/null 2>&1 ||
        refuse "git does not track .gitignore in $REPO; there is nothing to fix"
    git -C "$REPO" diff --cached --quiet || refuse "the index of $REPO has staged changes; commit or unstage them first"
    git -C "$REPO" diff --quiet -- .gitignore || refuse "$REPO/.gitignore has unstaged changes; commit or restore it first"
    git check-ref-format --branch "$branch" >/dev/null 2>&1 || refuse "'$branch' is not a valid branch name"
    ! git -C "$REPO" show-ref --verify --quiet "refs/heads/$branch" || refuse "branch $branch exists in $REPO; pass --branch NAME"
    start=$(git -C "$REPO" symbolic-ref -q --short HEAD) || refuse "$REPO is on a detached HEAD; switch to a branch first"
    excl=$(local_exclude)
    [[ -r $excl ]] || refuse "no local exclude file at $excl"
    while IFS= read -r l || [[ -n $l ]]; do
        t=$(trim "$l")
        [[ -n $t ]] && wanted+=("$t")
    done <"$linesfile"
    ((${#wanted[@]})) || refuse "$linesfile holds no lines"
    for t in "${wanted[@]}"; do
        file_has_line "$t" "$REPO/.gitignore" || refuse "'$t' is not in $REPO/.gitignore"
        file_has_line "$t" "$excl" || refuse "'$t' is not in the local exclude $excl; removing it would unignore it"
    done
    footer=$(commit_footer)
    msg='chore: keep machine-local ignores out of the tracked tree'
    [[ -z $footer ]] || msg=$msg$'\n\n'$footer

    git -C "$REPO" switch -q -c "$branch" || refuse "could not create branch $branch in $REPO"
    tmp=$(mktemp "${TMPDIR:-/tmp}/adopt-repo-gitignore.XXXXXX")
    TMPS+=("$tmp")
    [[ -z $(tail -c 1 "$REPO/.gitignore") ]] || last_nl=0
    {
        while IFS= read -r l || [[ -n $l ]]; do
            t=$(trim "$l")
            kept=1
            for w in "${wanted[@]}"; do [[ $t == "$w" ]] && kept=0; done
            last_kept=$kept
            ((kept)) || continue
            if [[ -n $t && $t != '#'* ]]; then remains=1; fi
            printf '%s\n' "$l"
        done <"$REPO/.gitignore"
    } >"$tmp"
    if ((remains)); then
        ((last_nl || !last_kept)) || truncate -s -1 -- "$tmp"
        cat -- "$tmp" >"$REPO/.gitignore"
        git -C "$REPO" add -- .gitignore
    else
        git -C "$REPO" rm -q -f -- .gitignore
    fi
    if ! printf '%s\n' "$msg" | git -C "$REPO" commit -q -F -; then
        gitignore_rollback "$start" "$branch"
        refuse "the commit on $branch was refused; the repository is back on $start"
    fi
    sha=$(git -C "$REPO" rev-parse --short HEAD)
    git -C "$REPO" switch -q "$start" || refuse "could not return to $start; the fix is on $branch at $sha"
    printf 'branch %s commit %s\n' "$branch" "$sha"
}

# Apparatus and run-time paths the doctor excludes from an owned repository
# beside the template: the :ours profile's local-only paths and
# runtime-local-paths. Counterpart of %exclude-patterns in
# src/project-doctor.lisp; change the two together.
FIRST_COMMIT_EXTRA_EXCLUDES=(.envrc .dsmr-slynk.port)

# Refuse when an untracked path that the repository's own ignore rules leave
# visible matches the git template's exclude file (overridable by
# DSMR_GIT_EXCLUDE_TEMPLATE) or FIRST_COMMIT_EXTRA_EXCLUDES. The exclude record
# is not read. add -A would commit such a path.
refuse_unexcluded_metadata() {
    local tpl=${DSMR_GIT_EXCLUDE_TEMPLATE:-$HOME/.config/git/template/info/exclude} leaked p
    local -a extra=()
    [[ -r $tpl ]] || refuse "the exclude pattern template $tpl is missing or unreadable; nothing was committed"
    for p in "${FIRST_COMMIT_EXTRA_EXCLUDES[@]}"; do extra+=("--exclude=$p"); done
    leaked=$(comm -z -23 \
                 <(git -C "$REPO" ls-files --others --exclude-standard -z | sort -z) \
                 <(git -C "$REPO" ls-files --others --exclude-standard --exclude-from="$tpl" "${extra[@]}" -z | sort -z) |
             tr '\0' '\n')
    [[ -z $leaked ]] ||
        refuse "untracked paths that match the exclude template or the doctor's apparatus paths would be committed: $(head -5 <<<"$leaked" | paste -sd' '); run the project-doctor repair to add the patterns to the local exclude, then retry"
}

# Make the first commit of REPO from its working tree. Refuses before staging
# when refuse_unexcluded_metadata finds a path, and commits nothing when a
# staged path matches an ignore rule.

cmd_first_commit() {
    local subject=${1:-chore: initial commit} p footer msg bad="" sha
    require_own_repo first-commit
    ! git -C "$REPO" rev-parse -q --verify HEAD >/dev/null 2>&1 || refuse "$REPO already has a commit"
    ignored "$PLAN_NAME" || refuse "git does not report $PLAN_NAME ignored in $REPO; add it to .git/info/exclude first"
    ignored .envrc || refuse "git does not report .envrc ignored in $REPO; add it to .git/info/exclude first"
    footer=$(commit_footer)
    refuse_unexcluded_metadata
    git -C "$REPO" add -A
    while IFS= read -r -d '' p; do
        if git -C "$REPO" check-ignore -q --no-index -- "$p"; then bad=$p; break; fi
    done < <(git -C "$REPO" diff --cached --name-only -z)
    if [[ -n $bad ]]; then
        git -C "$REPO" reset -q
        refuse "'$bad' is staged and matches an ignore rule; nothing was committed (remove it from the tree or the rule)"
    fi
    if git -C "$REPO" diff --cached --quiet; then
        refuse "nothing to commit in $REPO"
    fi
    msg=$subject
    [[ -z $footer ]] || msg=$msg$'\n\n'$footer
    printf '%s\n' "$msg" | git -C "$REPO" commit -q -F - || refuse "the first commit was refused; the files are staged in $REPO"
    sha=$(git -C "$REPO" rev-parse --short HEAD)
    printf 'first commit %s\n' "$sha"
}

# Create a private GitHub repository from REPO with gh, once. Only the exit
# status of gh is read; its own output stays for the operator.
cmd_github() {
    local owner_arg=$1 fleet=$2 gh status=0 owner="" origin="" conf ws name
    [[ $DISPOSITION == ours ]] ||
        refuse "$REPO is $DISPOSITION; a GitHub repository is created for repositories of ours only"
    ! git -C "$REPO" remote get-url origin >/dev/null 2>&1 ||
        refuse "$REPO already has an origin remote; nothing to create"
    git -C "$REPO" rev-parse -q --verify HEAD >/dev/null 2>&1 || refuse "$REPO has no commit; run first-commit first"
    if [[ -n ${DSMR_GH:-} ]]; then
        gh=$DSMR_GH
        [[ -x $gh ]] || unsupported "DSMR_GH is $gh, which is not executable"
    else
        gh=$(command -v gh) || unsupported "gh not found on PATH; install it or set DSMR_GH"
    fi
    if [[ -n $owner_arg ]]; then
        owner=$owner_arg
        origin="from --owner"
    elif [[ -n $fleet ]]; then
        ws=${LISP_WORKSPACE:-$HOME/SourceCode/lisp}
        ws=${ws%/}
        conf=${DSMR_FLEET_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/dsmr-mcp/fleet}/$fleet.conf
        [[ -f $conf && -r $conf ]] || usage_error "no fleet config at $conf for --fleet $fleet"
        fc_read "$conf" "$ws" || exit 2
        owner=$FC_OWNER
        origin="from fleet $fleet, $conf"
    fi
    if [[ -n $owner ]]; then
        printf 'owner %s (%s)\n' "$owner" "$origin"
    else
        printf 'owner none: gh creates it under the account it is signed in to\n'
    fi
    name=${owner:+$owner/}${REPO##*/}
    "$gh" repo create "$name" --private --source "$REPO" --remote origin --push || status=$?
    if ((status != 0)); then
        printf '%s: gh refused (exit %s); nothing was retried\n' "$PROGNAME" "$status" >&2
        exit 1
    fi
    printf 'created private GitHub repository %s\n' "$name"
}

main() {
    local sub="" repo_arg="" system="" config="" lines="" branch="" subject="" owner="" fleet=""
    (($#)) || { usage >&2; exit 2; }
    case $1 in
        -h|--help) usage; exit 0 ;;
        check|link|gsd|hooks|prove-load|lists|trust|gitignore|first-commit|github) sub=$1; shift ;;
        *) usage_error "unknown subcommand: $1" ;;
    esac
    while (($#)); do
        case $1 in
            --repo=*|--system=*|--claude-config=*|--lines-from=*|--branch=*|--subject=*|--owner=*|--fleet=*)
                set -- "${1%%=*}" "${1#*=}" "${@:2}"; continue ;;
            --owner)
                [[ $sub == github ]] || usage_error "--owner applies to github only"
                (($# >= 2)) || usage_error "$1 needs a value"
                fc_valid_owner "$2" || usage_error "--owner takes a GitHub account or organization name of letters, digits, and hyphens: '$2'"
                owner=$2; shift 2 ;;
            --fleet)
                [[ $sub == github ]] || usage_error "--fleet applies to github only"
                (($# >= 2)) || usage_error "$1 needs a value"
                [[ $2 =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || usage_error "--fleet takes a leader name: '$2'"
                fleet=$2; shift 2 ;;
            --lines-from|--branch)
                [[ $sub == gitignore ]] || usage_error "$1 applies to gitignore only"
                (($# >= 2)) || usage_error "$1 needs a value"
                if [[ $1 == --branch ]]; then branch=$2; else lines=$2; fi
                shift 2 ;;
            --subject)
                [[ $sub == first-commit ]] || usage_error "--subject applies to first-commit only"
                (($# >= 2)) || usage_error "$1 needs a value"; subject=$2; shift 2 ;;
            --repo)   (($# >= 2)) || usage_error "$1 needs a value"; repo_arg=$2; shift 2 ;;
            --claude-config)
                [[ $sub == check || $sub == trust ]] || usage_error "--claude-config applies to check and trust only"
                (($# >= 2)) || usage_error "$1 needs a value"; config=$2; shift 2 ;;
            --system)
                [[ $sub == prove-load ]] || usage_error "--system applies to prove-load only"
                (($# >= 2)) || usage_error "$1 needs a value"; system=$2; shift 2 ;;
            -h|--help) usage; exit 0 ;;
            *) usage_error "unexpected argument: $1" ;;
        esac
    done
    command -v git >/dev/null || unsupported "git not found on PATH"
    resolve_repo "${repo_arg:-.}"
    read_disposition
    : "${config:=$HOME/.claude.json}"
    case $sub in
        check)      cmd_check "$config" ;;
        trust)      cmd_trust "$config" ;;
        gitignore)  cmd_gitignore "$lines" "$branch" ;;
        first-commit) cmd_first_commit "$subject" ;;
        github)     cmd_github "$owner" "$fleet" ;;
        link)       cmd_link ;;
        gsd)        cmd_gsd ;;
        hooks)      cmd_hooks ;;
        prove-load) cmd_prove_load "$system" ;;
        lists)      cmd_lists ;;
    esac
}

main "$@"
