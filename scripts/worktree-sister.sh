#!/usr/bin/env bash
#
# Give a branch its own git worktree and its own sister session.
#
# create makes a worktree of a main checkout under the scratch root, gives it a
# private view of the repository's planning bucket, writes an .envrc that gives
# the session a stable bus identity and a hermetic worker rooted at the
# worktree, registers the sister in the bucket as sisters/<name>/WORKTREE, adds
# the worktree's path as a member line of her fleet's config when that file
# exists, and opens a /worker tab for it through the fleet launcher. teardown
# removes the line again.
#
# The view is the directory sisters/<name>/ in the bucket. It holds a relative
# symlink to every other top-level bucket entry, and her own real PARK*,
# BLOCKED*, CURRENT-CONTEXT*, and LEFT files, so a write to one of those never
# reaches the leader's copy. The worktree's .planning links to the path the
# SessionStart hook computes for the worktree, and that path links to the view,
# so the hook finds .planning already linked and leaves it alone.
#
# Exit status: 0 done, 1 refused, 2 usage error, 3 environment unsupported.

set -euo pipefail

PROGNAME=${0##*/}
SELF_DIR=$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")
SCRATCH_ROOT=${DSMR_SCRATCH_ROOT:-$HOME/SourceCode/lisp-scratch}
# Ignored paths teardown deletes without a copy: compiled Lisp and the CI
# cache. Any other ignored file is archived first.
REGENERABLE_RE='(\.fasl$|^\.fasls/|^\.ci-cache/)'
RESERVED=(default cursors watch roster members bus.wal broker.lock submit.ipc pub.ipc . ..)
WORKSPACE=${LISP_WORKSPACE:-$HOME/SourceCode/lisp}
WORKSPACE=${WORKSPACE%/}
FLEET_CONFIG_DIR=${DSMR_FLEET_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/dsmr-mcp/fleet}
# shellcheck disable=SC2034  # read by the fleet-config.sh functions
FC_PROG=$PROGNAME

cleanup() {
    if ((${#FC_TMPS[@]} > 0)); then rm -f -- "${FC_TMPS[@]}"; fi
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
    printf 'Run make install-worktree-sister to deploy it with this script.\n' >&2
    exit 3
}
source_lib fleet-config.sh
source_lib planning-bucket.sh

# precious_files WT: print the ignored files of WT that are not regenerable,
# NUL-separated, relative to WT. The .planning link and .envrc are not listed.
precious_files() {
    local rel
    git -C "$1" ls-files -z --others --ignored --exclude-standard 2>/dev/null |
        while IFS= read -r -d '' rel; do
            [[ $rel != .planning && $rel != .envrc ]] || continue
            if [[ $rel =~ $REGENERABLE_RE ]]; then continue; fi
            printf '%s\0' "$rel"
        done
}

# Regenerable paths left out of a nested directory at any depth; the same
# set REGENERABLE_RE names at the worktree root. tar keeps links as links.
NESTED_TAR_EXCLUDES=(--exclude=.ci-cache --exclude=.fasls --exclude='*.fasl')

# precious_size WT: print the bytes precious_files lists would archive: file
# sizes, and for a nested directory the size of its filtered tar stream.
precious_size() {
    local wt=$1 rel total=0 n
    while IFS= read -r -d '' rel; do
        if [[ $rel == */ ]]; then
            n=$(tar -C "$wt/${rel%/}" "${NESTED_TAR_EXCLUDES[@]}" -cf - . 2>/dev/null | wc -c)
        else
            n=$(stat -c %s -- "$wt/$rel" 2>/dev/null || echo 0)
        fi
        total=$((total + n))
    done < <(precious_files "$wt")
    printf '%d\n' "$total"
}

# archive_ignored WT DEST: copy the files precious_files lists into DEST at the
# same relative paths, keeping each file's mode. DEST and the directories made
# under it are mode 700. Fails on the first copy that fails; the caller
# removes DEST.
archive_ignored() {
    local wt=$1 dest=$2 rel
    (
        umask 077
        mkdir -p -- "$dest" || exit 1
        while IFS= read -r -d '' rel; do
            # git lists an ignored directory that holds a .git (a nested clone
            # or a linked worktree) as one entry with a trailing slash.
            if [[ $rel == */ ]]; then
                rel=${rel%/}
                mkdir -p -- "$dest/$rel" || exit 1
                tar -C "$wt/$rel" "${NESTED_TAR_EXCLUDES[@]}" -cf - . | tar -C "$dest/$rel" -xpf - || exit 1
                continue
            fi
            if [[ $rel == */* ]]; then mkdir -p -- "$dest/${rel%/*}" || exit 1; fi
            cp -pP -- "$wt/$rel" "$dest/$rel" || exit 1
        done < <(precious_files "$wt")
    )
}

usage() {
    cat <<EOF
$PROGNAME - give a branch its own worktree and sister session.

Usage:
  $PROGNAME create [options] REPO BRANCH
  $PROGNAME teardown [--repo R] [--force] [-n] NAME

create:
  Makes a worktree of REPO (a main checkout with a .planning bucket) at
  \$DSMR_SCRATCH_ROOT/<repo>-<slug> (default root: ~/SourceCode/lisp-scratch),
  on BRANCH. BRANCH is created from --base when it does not exist locally.
  REPO's checked-out branch, HEAD, and tracked files are not changed.

      --name N      Sister name and bus identity (default: <repo>-integration)
      --bus B       Bus to join (default: \$DSMR_BUS_SELECTOR; one is required)
      --fleet F     Fleet whose config, F.conf in \$FLEET_CONFIG_DIR, gets the
                    worktree's path as a member line (default: the bus). With
                    no such file, no line is written and none is created.
      --slug S      Worktree directory suffix (default: BRANCH's last component)
      --base REF    Start point for a new BRANCH (default: REPO's HEAD)
      --no-launch   Create and register, but open no tab
  -n, --dry-run     Validate, print each step, and change nothing

  Names, buses, and slugs take [A-Za-z0-9._-] only, at most 32 characters, and
  not one of: ${RESERVED[*]}.

teardown:
  Removes a sister's worktree once she has parked at its HEAD, left the bus, and
  stopped her watcher, and the worktree holds no modified or untracked files
  and every commit is on a remote. Ignored files never refuse. Compiled Lisp
  (*.fasl, .fasls/) and .ci-cache/ are deleted with the worktree, and a note
  lists them. Every other ignored file is copied into ignored-files/ beside her
  records first, at the same relative paths and with its mode, and a note gives
  the archive path and the count. An ignored directory, such as a nested
  repository, is copied with its links kept as links, leaving out .ci-cache,
  .fasls, and *.fasl at any depth, and counts as one. The dry run and the note
  give the count and the size.
  When that copy fails nothing is removed.
  Her records move to sisters-retired/ in the bucket, and the branch is kept.
  The worktree's member line leaves the fleet config recorded at create.

      --repo R      Main checkout holding the registration (default: the
                    repository containing the working directory)
      --force       Remove even when not left, unparked, blocked, dirty, or unpushed;
                    never while her watcher answers live
  -n, --dry-run     Run the checks, print what would be removed, change nothing

Exit status: 0 done, 1 refused, 2 usage error, 3 environment unsupported.
EOF
}

refuse()      { printf '%s: %s\n' "$PROGNAME" "$*" >&2; exit 1; }
usage_error() { printf '%s: %s (try --help)\n' "$PROGNAME" "$*" >&2; exit 2; }
unsupported() { printf '%s: %s\n' "$PROGNAME" "$*" >&2; exit 3; }

contains() {
    local needle=$1 item
    shift
    for item in "$@"; do
        [[ $item == "$needle" ]] && return 0
    done
    return 1
}

# Print the reason WORD (labelled KIND) breaks the name rules, or nothing.
name_problem() {
    local kind=$1 word=$2
    if [[ -z $word ]]; then
        printf '%s is empty' "$kind"
    elif ((${#word} > 32)); then
        printf '%s %s is longer than 32 characters' "$kind" "$word"
    elif [[ ! $word =~ ^[A-Za-z0-9._-]+$ ]]; then
        printf '%s %s holds characters outside [A-Za-z0-9._-]' "$kind" "$word"
    elif contains "$word" "${RESERVED[@]}"; then
        printf '%s %s is reserved' "$kind" "$word"
    fi
}

has_space() { [[ $1 =~ [[:space:]] ]]; }

# Print the value of KEY from a key: value registration FILE.
field() { awk -v k="$2:" '$1 == k { print $2; exit }' "$1"; }

# Bucket entries a sister keeps as her own files instead of links to the shared
# ones: her park, block, context, and departure records.
own_entry() {
    case $1 in PARK*|BLOCKED*|CURRENT-CONTEXT*|LEFT|WORKTREE) return 0 ;; esac
    return 1
}

# The fleet launcher: $DSMR_START_SISTERS, else the one beside this script,
# else the maintained checkout's copy.
find_launcher() {
    local c
    for c in "${DSMR_START_SISTERS:-}" "$SELF_DIR/start-sisters.sh" \
             "$HOME/SourceCode/lisp/dsmr-mcp/scripts/start-sisters.sh"; do
        [[ -n $c && -x $c ]] && { printf '%s\n' "$c"; return 0; }
    done
    return 1
}

cmd_create() {
    local name="" bus=${DSMR_BUS_SELECTOR:-} fleet="" slug="" base="" launch=1 dry=0
    local args=()
    while (($#)); do
        case $1 in
            --name=*|--bus=*|--fleet=*|--slug=*|--base=*) set -- "${1%%=*}" "${1#*=}" "${@:2}"; continue ;;
            --name)  (($# >= 2)) || usage_error "$1 needs a value"; name=$2; shift 2 ;;
            --bus)   (($# >= 2)) || usage_error "$1 needs a value"; bus=$2; shift 2 ;;
            --fleet) (($# >= 2)) || usage_error "$1 needs a value"; fleet=$2; shift 2 ;;
            --slug)  (($# >= 2)) || usage_error "$1 needs a value"; slug=$2; shift 2 ;;
            --base)  (($# >= 2)) || usage_error "$1 needs a value"; base=$2; shift 2 ;;
            --no-launch)    launch=0; shift ;;
            -n|--dry-run)   dry=1; shift ;;
            -h|--help)      usage; exit 0 ;;
            --)             shift; args+=("$@"); break ;;
            -*)             usage_error "unknown option: $1" ;;
            *)              args+=("$1"); shift ;;
        esac
    done
    ((${#args[@]} == 2)) || usage_error "create takes REPO and BRANCH"
    local repo_arg=${args[0]} branch=${args[1]}

    command -v git >/dev/null || unsupported "git not found on PATH"
    command -v direnv >/dev/null || unsupported "direnv not found on PATH; install it"

    # Every check runs before anything is changed.
    [[ -d $repo_arg ]] || refuse "not a directory: $repo_arg"
    local repo top common
    repo=$(cd -- "$repo_arg" && pwd -P)
    has_space "$repo" && refuse "repository path holds whitespace: $repo; move it or use another checkout"
    top=$(git -C "$repo" rev-parse --show-toplevel 2>/dev/null) ||
        refuse "not a git repository: $repo"
    common=$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir)
    [[ $top == "$repo" && $(dirname -- "$common") == "$repo" ]] ||
        refuse "$repo is not a main checkout; name the repository's main checkout, not a linked worktree or a subdirectory"
    local repo_name=${repo##*/}
    [[ -d $repo/.planning ]] ||
        refuse "$repo/.planning does not resolve to a directory; link it to the repository's planning bucket"
    local bucket
    bucket=$(readlink -f -- "$repo/.planning")

    git check-ref-format --branch "$branch" >/dev/null 2>&1 ||
        refuse "not a valid branch name: $branch"

    [[ -n $name ]] || name=$repo_name-integration
    if [[ -z $slug ]]; then
        slug=${branch##*/}
        slug=${slug//[^A-Za-z0-9._-]/-}
    fi
    [[ -n $bus ]] || refuse "no bus: pass --bus, or set DSMR_BUS_SELECTOR"
    [[ -n $fleet ]] || fleet=$bus
    local kind word problem
    for kind in name bus fleet slug; do
        case $kind in name) word=$name ;; bus) word=$bus ;; fleet) word=$fleet ;; slug) word=$slug ;; esac
        problem=$(name_problem "$kind" "$word")
        [[ -z $problem ]] || refuse "$problem; choose another with --$kind"
    done
    [[ $name != "$repo_name" ]] ||
        refuse "name $name is the repository's own bus name; choose another with --name"

    local reg=$bucket/sisters/$name/WORKTREE
    if [[ -e $reg ]]; then
        refuse "$name is already registered for $(field "$reg" worktree); retire it first with: $PROGNAME teardown --repo $repo $name"
    fi
    if [[ -e $bucket/sisters/$name || -L $bucket/sisters/$name ]]; then
        refuse "$bucket/sisters/$name exists without a registration; move it to $bucket/sisters-retired/ first"
    fi

    local root=$SCRATCH_ROOT
    [[ -d $root ]] && root=$(cd -- "$root" && pwd -P)
    local dest=$root/$repo_name-$slug
    has_space "$dest" && refuse "destination path holds whitespace: $dest; set DSMR_SCRATCH_ROOT"
    [[ -e $dest || -L $dest ]] && refuse "destination exists: $dest; choose another with --slug"
    # The hook path the worktree's .planning will link to. Only an empty
    # directory or a link into a sisters/ view may already stand there.
    local hookdir
    hookdir=$(hook_planning_dir "$dest")
    if [[ -L $hookdir ]]; then
        [[ $(readlink -- "$hookdir") == "$bucket"/sisters/* ]] ||
            refuse "$hookdir is a link that points elsewhere; remove it, then run again"
    elif [[ -e $hookdir ]]; then
        [[ -d $hookdir && -z $(ls -A -- "$hookdir") ]] ||
            refuse "$hookdir exists and is not empty; move it aside, then run again"
    fi

    local start have_branch=0 track=() remotes=() r
    if git -C "$repo" show-ref --verify --quiet "refs/heads/$branch"; then
        have_branch=1
        [[ -z $base ]] || refuse "branch $branch exists, so --base $base would not be used; drop --base"
        start=$branch
    else
        # A branch only a remote has is tracked, not started afresh from HEAD.
        while IFS= read -r r; do
            git -C "$repo" show-ref --verify --quiet "refs/remotes/$r/$branch" && remotes+=("$r")
        done < <(git -C "$repo" remote)
        if ((${#remotes[@]} > 1)); then
            refuse "branch $branch exists on several remotes (${remotes[*]}); check it out in $repo first"
        elif ((${#remotes[@]} == 1)); then
            [[ -z $base ]] || refuse "branch $branch exists as ${remotes[0]}/$branch, so --base $base would not be used; drop --base"
            start=${remotes[0]}/$branch
            track=(--track)
        else
            start=${base:-HEAD}
        fi
    fi
    git -C "$repo" rev-parse --verify --quiet "$start^{commit}" >/dev/null ||
        refuse "start point is not a commit: $start"
    if git -C "$repo" cat-file -e "$start:.envrc" 2>/dev/null; then
        refuse "$start tracks .envrc; start from a commit without it"
    fi
    if git -C "$repo" cat-file -e "$start:.planning" 2>/dev/null; then
        refuse "$start tracks .planning; start from a commit without it"
    fi
    if [[ -e $repo/.envrc ]] && ! direnv exec "$repo" true >/dev/null 2>&1; then
        refuse "direnv will not load $repo/.envrc; run 'direnv allow $repo' after reading it, then run again"
    fi

    local conf=$FLEET_CONFIG_DIR/$fleet.conf
    local launcher="" logdir="" recall_arg=""
    # A fleet whose config turns recall on starts her with the mod's gate set.
    # The config is read before anything is created, so one that does not
    # parse refuses the create.
    if [[ -f $conf ]]; then
        fc_read "$conf" "$WORKSPACE" || refuse "$conf does not parse; nothing was created"
        [[ $FC_RECALL != on ]] || recall_arg=--recall
    fi
    if ((launch)); then
        launcher=$(find_launcher) || unsupported "start-sisters.sh not found; set DSMR_START_SISTERS"
        logdir=${DSMR_BRINGUP_LOG_ROOT:-${XDG_STATE_HOME:-$HOME/.local/state}/dsmr-mcp/bringup}/$name-$(date -u +%Y%m%dT%H%M%SZ)
    fi

    if ((dry)); then
        if ((have_branch)); then
            printf 'would run: git -C %s worktree add %s %s\n' "$repo" "$dest" "$branch"
        else
            printf 'would run: git -C %s worktree add %s-b %s %s %s\n' "$repo" "${track[*]:+${track[*]} }" "$branch" "$dest" "$start"
        fi
        printf 'would write: %s, with a link to each shared entry of %s\n' "$reg" "$bucket"
        printf 'would link: %s -> %s\n' "$hookdir" "$bucket/sisters/$name"
        printf 'would link: %s/.planning -> %s\n' "$dest" "$hookdir"
        printf 'would ignore .planning and .envrc in the common info/exclude, where not already ignored\n'
        printf 'would write: %s/.envrc (bus %s, agent %s, hermetic)\n' "$dest" "$bus" "$name"
        printf 'would run: direnv allow %s\n' "$dest"
        if [[ -f $conf ]]; then
            printf 'would add: %s as a member line of %s\n' "$dest" "$conf"
        else
            printf 'would add no member line: %s does not exist\n' "$conf"
        fi
        if ((launch)); then
            printf 'would run: %s --no-scan --extra %s --no-stagger --permission-mode auto --session-log %s%s\n' \
                "$launcher" "$dest" "$logdir" "${recall_arg:+ $recall_arg}"
        fi
        return 0
    fi

    if ((have_branch)); then
        git -C "$repo" worktree add "$dest" "$branch" >&2 || refuse "git worktree add failed; nothing was created"
    else
        git -C "$repo" worktree add ${track[@]+"${track[@]}"} -b "$branch" "$dest" "$start" >&2 || refuse "git worktree add failed; nothing was created"
    fi

    # From here a failure leaves a worktree; say which step and how to clear it.
    failed() {
        printf '%s: %s failed after the worktree was created at %s\n' "$PROGNAME" "$1" "$dest" >&2
        printf 'clear it with: %s teardown --repo %s --force %s\n' "$PROGNAME" "$repo" "$name" >&2
        exit 1
    }

    dest=$(cd -- "$dest" && pwd -P) || failed "resolving the worktree path"
    # No -p on the last mkdir: a concurrent create for the same name fails here.
    mkdir -p -- "$bucket/sisters" || failed "creating $bucket/sisters"
    mkdir -- "$bucket/sisters/$name" || failed "creating the registration directory"
    printf 'name: %s\nrepo: %s\nworktree: %s\nbranch: %s\nbus: %s\nfleet: %s\ncreated: %s\n' \
        "$name" "$repo" "$dest" "$branch" "$bus" "$fleet" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        >"$reg" || failed "writing $reg"
    local entry
    while IFS= read -r -d '' entry; do
        entry=${entry##*/}
        own_entry "$entry" && continue
        ln -s -- "../../$entry" "$bucket/sisters/$name/$entry" || failed "linking $entry into the view"
    done < <(find "$bucket" -mindepth 1 -maxdepth 1 -print0)
    hookdir=$(hook_planning_dir "$dest")
    mkdir -p -- "${hookdir%/*}" || failed "creating ${hookdir%/*}"
    [[ -L $hookdir ]] && { rm -- "$hookdir" || failed "replacing $hookdir"; }
    [[ -d $hookdir ]] && { rmdir -- "$hookdir" || failed "replacing $hookdir"; }
    ln -s -- "$bucket/sisters/$name" "$hookdir" || failed "linking $hookdir"
    ln -sT -- "$hookdir" "$dest/.planning" || failed "linking $dest/.planning"

    local exclude path
    exclude=$(git -C "$dest" rev-parse --path-format=absolute --git-path info/exclude) ||
        failed "locating info/exclude"
    for path in .planning .envrc; do
        git -C "$dest" check-ignore -q -- "$path" && continue
        mkdir -p -- "$(dirname -- "$exclude")" || failed "creating $(dirname -- "$exclude")"
        if [[ -s $exclude && -n $(tail -c1 -- "$exclude") ]]; then
            printf '\n' >>"$exclude" || failed "writing $exclude"
        fi
        printf '%s\n' "$path" >>"$exclude" || failed "writing $exclude"
    done

    {
        printf '# Generated by %s for worktree sister %s.\n' "$PROGNAME" "$name"
        printf '# The repository .envrc follows unchanged, then the worktree sister block.\n'
        [[ -e $repo/.envrc ]] && cat -- "$repo/.envrc"
        printf '\n# >>> worktree sister >>>\n'
        printf 'export DSMR_WORKTREE_SISTER=%q\n' "$name"
        printf 'export DSMR_BUS_AGENT=%q\n' "$name"
        printf 'export DSMR_BUS_SELECTOR=%q\n' "$bus"
        printf 'export DSMR_BUS_DIRECT_ADDRESSING=1\n'
        # shellcheck disable=SC2016  # the expansion belongs in the written .envrc
        printf 'export DSMR_RELATED_PROJECTS=%q"${DSMR_RELATED_PROJECTS:+:$DSMR_RELATED_PROJECTS}"\n' "$dest/"
        printf 'export DSMR_MODE=hermetic\n'
        printf 'unset DSMR_SLYNK_ATTACH\n'
        printf '# <<< worktree sister <<<\n'
    } >"$dest/.envrc" || failed "writing $dest/.envrc"

    direnv allow "$dest" || failed "direnv allow $dest"

    local config_line
    if [[ -f $conf ]]; then
        fc_set_member_state "$conf" "$WORKSPACE" "$dest" active || failed "adding the member line to $conf"
        config_line="config    $conf (member line added)"
    else
        config_line="config    no $conf; she is not in any launch list"
    fi

    if ((launch)); then
        mkdir -p -- "$logdir" || failed "creating $logdir"
        (cd -- "$dest" && "$launcher" --no-scan --extra "$dest" --no-stagger \
            --permission-mode auto --session-log "$logdir" ${recall_arg:+"$recall_arg"}) || failed "the launcher"
    fi

    printf '\nworktree  %s\nbranch    %s\nbus       %s\nname      %s\n' "$dest" "$branch" "$bus" "$name"
    printf '%s\n' "$config_line"
    printf '\nShe enrolls herself on bus %s at bring-up.\n' "$bus"
    if ((launch)); then
        printf 'Her tab is titled %s and may wait at the folder-trust question.\n' "${dest##*/}"
        printf 'She is up only when RESUMED %s arrives on the bus.\n' "$name"
    else
        printf 'No tab was opened (--no-launch).\n'
    fi
}

cmd_teardown() {
    local repo_opt="" force=0 dry=0 args=()
    while (($#)); do
        case $1 in
            --repo=*)       set -- --repo "${1#*=}" "${@:2}"; continue ;;
            --repo)         (($# >= 2)) || usage_error "$1 needs a value"; repo_opt=$2; shift 2 ;;
            --force)        force=1; shift ;;
            -n|--dry-run)   dry=1; shift ;;
            -h|--help)      usage; exit 0 ;;
            --)             shift; args+=("$@"); break ;;
            -*)             usage_error "unknown option: $1" ;;
            *)              args+=("$1"); shift ;;
        esac
    done
    ((${#args[@]} == 1)) || usage_error "teardown takes NAME"
    local name=${args[0]}
    command -v git >/dev/null || unsupported "git not found on PATH"

    local problem
    problem=$(name_problem name "$name")
    [[ -z $problem ]] || refuse "$problem"
    local where
    if [[ -n $repo_opt ]]; then
        where=$repo_opt
    else
        where=$(git rev-parse --show-toplevel 2>/dev/null) ||
            refuse "the working directory is not in a repository; pass --repo"
    fi
    [[ -d $where/.planning ]] || refuse "$where/.planning does not resolve to a directory; pass --repo"
    local bucket sdir reg
    bucket=$(readlink -f -- "$where/.planning")
    sdir=$bucket/sisters/$name
    reg=$sdir/WORKTREE
    if [[ ! -f $reg ]]; then
        local registered=() r
        for r in "$bucket"/sisters/*/WORKTREE; do
            [[ -f $r ]] && registered+=("$(basename -- "$(dirname -- "$r")")")
        done
        refuse "$name is not registered in $bucket; registered: ${registered[*]:-none}"
    fi
    local repo wt branch bus fleet
    repo=$(field "$reg" repo)
    wt=$(field "$reg" worktree)
    branch=$(field "$reg" branch)
    bus=$(field "$reg" bus)
    [[ -n $repo && -n $wt && -n $branch && -n $bus ]] ||
        refuse "$reg lacks a repo, worktree, branch or bus field; repair it by hand"
    # Registrations made before --fleet existed name the bus as the fleet.
    fleet=$(field "$reg" fleet)
    [[ -n $fleet ]] || fleet=$bus
    local conf=$FLEET_CONFIG_DIR/$fleet.conf

    local leave="send to $name by name, then run teardown again: LEAVE: commit and push $branch, park, bus-leave, reap your watcher"
    local hard=() soft=() advice=() need_leave=0 left_forced=0

    # Removing the directory the caller stands in strands its shell.
    local here
    here=$(pwd -P)
    [[ $here == "$wt" || $here == "$wt"/* ]] &&
        hard+=("the working directory is inside $wt; run teardown from the main checkout")

    # Only a directory git lists as a worktree is ever removed.
    local listed=0
    if grep -qxF "worktree $wt" < <(git -C "$repo" worktree list --porcelain 2>/dev/null); then
        listed=1
    else
        hard+=("git does not list $wt as a worktree of $repo; nothing is removed, inspect it by hand")
    fi

    # A live watcher means she is still listening; --force never overrides it.
    local watch=${DSMR_BUS_WATCH:-$HOME/.local/bin/dsmr-bus-watch} answer rc
    if [[ ! -x $watch ]]; then
        hard+=("cannot tell whether $name is listening: $watch not found; set DSMR_BUS_WATCH")
    else
        rc=0
        answer=$("$watch" --check-live --bus "$bus" --agent "$name" --namespace "$wt/" 2>/dev/null) || rc=$?
        case $rc in
            1) ;;
            0)  hard+=("$name is still listening ($answer)")
                need_leave=1
                advice+=("if her session is gone, stop her watcher with: $watch --reap --all-buses --agent $name --namespace $wt/") ;;
            *)  hard+=("cannot tell whether $name is listening: --check-live exited $rc (${answer:-no answer})") ;;
        esac
    fi

    # Her LEFT file, written after she stops her watcher, must be non-empty.
    if [[ ! -s $sdir/LEFT ]]; then
        soft+=("$name has not left: $sdir/LEFT is missing or empty")
        if ((force)); then left_forced=1; else need_leave=1; fi
    fi

    # PARK.md names the worktree's HEAD.
    local head="" parked
    if ((listed)); then head=$(git -C "$wt" rev-parse HEAD 2>/dev/null) || head=""; fi
    if [[ ! -f $sdir/PARK.md ]]; then
        soft+=("$name has not parked: $sdir/PARK.md is missing")
    elif [[ $(grep -c '^sha:' "$sdir/PARK.md") != 1 ]]; then
        soft+=("$sdir/PARK.md holds other than exactly one sha: line")
    else
        parked=$(awk '/^sha:/ { print $2 }' "$sdir/PARK.md")
        if ((${#parked} < 7)) || [[ -z $head || ${head#"$parked"} == "$head" ]]; then
            soft+=("$sdir/PARK.md names ${parked:-no sha}, not the worktree HEAD ${head:-(unreadable)}")
        fi
    fi

    # An open block is a question nobody has answered.
    [[ -s $sdir/BLOCKED.md ]] && soft+=("$sdir/BLOCKED.md is open; resolve it first")

    # Work that exists only in this worktree.
    local ignored="" precious_n=0 precious_bytes=0
    if ((listed)) && [[ -d $wt ]]; then
        # Modified and untracked files refuse. Regenerable ignored caches are
        # deleted with the worktree and listed in a note; every other ignored
        # file is archived with her records before the removal.
        local dirty
        dirty=$(git -C "$wt" status --porcelain --untracked-files=all 2>/dev/null || true)
        [[ -z $dirty ]] ||
            soft+=("$wt holds uncommitted or untracked files: $(head -3 <<<"$dirty" | tr '\n' ' ')")
        local ignored_all
        ignored_all=$(git -C "$wt" ls-files --others --ignored --exclude-standard 2>/dev/null |
                      grep -vxE '\.planning|\.envrc' || true)
        ignored=$(grep -E "$REGENERABLE_RE" <<<"$ignored_all" || true)
        precious_n=$(precious_files "$wt" | tr -cd '\0' | wc -c)
        if ((precious_n > 0)); then precious_bytes=$(precious_size "$wt"); fi
        local unpushed
        unpushed=$(git -C "$wt" rev-list --count HEAD --not --remotes 2>/dev/null || echo unknown)
        [[ $unpushed == 0 ]] ||
            soft+=("$wt holds $unpushed commit(s) on no remote-tracking ref; push $branch")
    fi

    local m
    if ((${#hard[@]})) || { ((${#soft[@]})) && ((!force)); }; then
        for m in ${hard[@]+"${hard[@]}"} ${soft[@]+"${soft[@]}"}; do
            printf '%s: refused: %s\n' "$PROGNAME" "$m" >&2
        done
        ((need_leave)) && printf '%s: %s\n' "$PROGNAME" "$leave" >&2
        for m in ${advice[@]+"${advice[@]}"}; do printf '%s: %s\n' "$PROGNAME" "$m" >&2; done
        ((${#soft[@]})) && ((!${#hard[@]})) &&
            printf '%s: --force removes it anyway, keeping the branch and her records\n' "$PROGNAME" >&2
        exit 1
    fi
    for m in ${soft[@]+"${soft[@]}"}; do
        printf '%s: forced past: %s\n' "$PROGNAME" "$m" >&2
    done

    if [[ -n $ignored ]]; then
        local n_ignored shown
        n_ignored=$(grep -c '' <<<"$ignored")
        shown=$(head -5 <<<"$ignored" | paste -sd' ')
        if ((n_ignored > 5)); then
            printf 'note: git worktree remove deletes these ignored files: %s (and %d more)\n' "$shown" "$((n_ignored - 5))"
        else
            printf 'note: git worktree remove deletes these ignored files: %s\n' "$shown"
        fi
    fi

    local stamp archive
    stamp=$(date -u +%Y%m%dT%H%M%SZ)
    archive=$bucket/sisters-retired/$name-$stamp
    if ((dry)); then
        printf 'would remove the worktree %s (branch %s is kept)\n' "$wt" "$branch"
        printf 'would archive %s to %s\n' "$sdir" "$archive"
        if ((precious_n > 0)); then
            printf 'would archive %d ignored file(s) in %s/ignored-files (about %d bytes)\n' "$precious_n" "$archive" "$precious_bytes"
        fi
        if [[ -f $conf ]]; then
            printf 'would remove the member line for %s from %s\n' "$wt" "$conf"
        else
            printf 'would change no config: %s does not exist\n' "$conf"
        fi
        return 0
    fi

    # Ignored files that are not regenerable travel with her records. A failed
    # copy refuses before anything is removed.
    local kept_ignored=$sdir/ignored-files
    if ((precious_n > 0)); then
        [[ ! -e $kept_ignored ]] ||
            refuse "$kept_ignored already exists; nothing was removed, inspect it by hand"
        if ! archive_ignored "$wt" "$kept_ignored"; then
            rm -rf -- "$kept_ignored"
            refuse "cannot copy the ignored files of $wt to $kept_ignored; nothing was removed"
        fi
    fi

    # The links go first and alone, so nothing below can reach the bucket. The
    # hook path is removed only when it links to her own view.
    local link=$wt/.planning target="" hookdir hooktarget=""
    hookdir=$(hook_planning_dir "$wt")
    if [[ -L $link ]]; then
        target=$(readlink -- "$link")
        rm -- "$link"
    elif [[ -e $link ]]; then
        refuse "$link is not a symlink; nothing is removed, inspect it by hand"
    fi
    if [[ -L $hookdir && $(readlink -- "$hookdir") == "$sdir" ]]; then
        hooktarget=$sdir
        rm -- "$hookdir"
        rmdir -- "${hookdir%/*}" 2>/dev/null || true
    fi
    local remove=(worktree remove)
    ((force)) && remove+=(--force)
    if ! git -C "$repo" "${remove[@]}" "$wt"; then
        if [[ -n $hooktarget ]]; then
            mkdir -p -- "${hookdir%/*}" && ln -s -- "$hooktarget" "$hookdir"
        fi
        [[ -n $target ]] && ln -s -- "$target" "$link"
        if ((precious_n > 0)); then rm -rf -- "$kept_ignored"; fi
        refuse "git worktree remove $wt failed; the .planning links are restored"
    fi
    mkdir -p -- "$bucket/sisters-retired"
    mv -- "$sdir" "$archive"

    printf 'removed   %s\nbranch    %s (kept)\narchived  %s\n' "$wt" "$branch" "$archive"
    if ((precious_n > 0)); then
        printf 'note: archived %d ignored file(s) in %s/ignored-files (about %d bytes)\n' "$precious_n" "$archive" "$precious_bytes"
    fi
    if ((left_forced)); then
        printf 'she never left the bus; disenroll her with:\n'
        printf '  bus-roster {"action": "disenroll", "agent": "%s/%s", "bus": "%s"}\n' "$wt" "$name" "$bus"
    fi
    printf 'close the tab titled %s\n' "${wt##*/}"

    # The worktree is gone, so a failed config edit cannot undo it; report the
    # file and exit non-zero.
    if [[ ! -f $conf ]]; then
        printf 'config    no %s; nothing to remove\n' "$conf"
    elif fc_set_member_state "$conf" "$WORKSPACE" "$wt" absent; then
        if [[ $FC_RESULT == absent ]]; then
            printf 'config    %s (member line removed)\n' "$conf"
        else
            printf 'config    %s held no line for %s\n' "$conf" "$wt"
        fi
    else
        printf '%s: could not remove the member line for %s from %s; edit it by hand\n' "$PROGNAME" "$wt" "$conf" >&2
        return 1
    fi
}

(($#)) || { usage >&2; exit 2; }
case $1 in
    create)    shift; cmd_create "$@" ;;
    teardown)  shift; cmd_teardown "$@" ;;
    -h|--help) usage ;;
    *)         usage_error "unknown subcommand: $1" ;;
esac
