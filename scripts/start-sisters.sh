#!/usr/bin/env bash
#
# Open one kitty tab per sister repository, each titled with the sister's name
# and running claude in it.
#
# A sister is a directory holding both .git and .planning. That pair is the
# discriminator: .git alone matches ordinary checkouts that carry no agent.
#
# Sisters are found by scanning a base directory, which defaults to the current
# one. Repositories that live elsewhere but belong to the same fleet are named
# individually with --extra.
#
# This is general tooling and knows nothing about any particular fleet. Which
# directory holds a fleet, and which of its members leads, are inputs: --dir and
# either --leader or a .fleet-leader file sitting beside the repositories. Keep
# it that way. A fleet's membership and its leader both change, and a name baked
# in here would outlive both.
#
# Each session runs under `direnv exec`, so it comes up with its repository's own
# environment. See needs_direnv below for why the working directory alone is not
# enough.

set -euo pipefail

PROGNAME=${0##*/}
# The directory to scan defaults to where the caller is standing, NOT to where
# this script lives: it ships with the harness and is run against whichever
# fleet directory is meant.
BASE_DIR=$PWD
EXTRA_ROOT=${LISP_WORKSPACE:-}

CLAUDE_BIN=claude
DIRENV_BIN=direnv
USE_DIRENV=1
# 1 starts every session with DSMR_RECALL=1.
RECALL=0
PERMISSION_MODE=auto
# Seconds to wait between one session starting and the next, drawn fresh for
# each gap. Both zero starts them as fast as kitty accepts them.
STAGGER_MIN=3
STAGGER_MAX=10
KITTY_SOCKET=${KITTY_LISTEN_ON:-}
ONLY=()
EXCLUDE=()
EXTRA=()
LEADER=""
LEADER_FILE=.fleet-leader
LEADER_FROM_FILE=0
LEADER_CMD="/leader"
WORKER_CMD="/worker"
FLEET_TAG=""
DRY_RUN=0
LIST_ONLY=0
FORCE=0
NEW_WINDOW=0
NO_SCAN=0
SESSION_LOG_DIR=""

usage() {
    cat <<EOF
$PROGNAME - open a kitty tab per sister repository, running claude in each.

Usage:
  $PROGNAME [options]

A sister is a directory containing both .git and .planning. Each one gets a
kitty tab named after it, with its own directory as the working directory.

Scanning:
  -d, --dir DIR         Directory holding the fleet's repositories
                        (default: the current directory, now $BASE_DIR)
  -e, --extra LIST      Comma-separated repositories outside that directory to
                        include as well. Each is either a path, or a bare name
                        resolved against --extra-root. Same .git plus .planning
                        requirement applies, and a name that fails it is an
                        error rather than a silent omission.
      --extra-root DIR  Where bare --extra names are resolved
                        (default: \$LISP_WORKSPACE${EXTRA_ROOT:+, currently $EXTRA_ROOT})
  -S, --no-scan         Do not scan --dir at all; use only what --extra names
  -o, --only LIST       Comma-separated names to include, excluding all others
  -x, --exclude LIST    Comma-separated names to skip

Ordering:
  -L, --leader NAME     Bring this one up FIRST, so the leader is running before
                        the sisters that report to it. Named on the command line
                        it is an assertion, so a name not found is an error.
      --leader-file F   File in the scanned directory naming the leader
                        (default: $LEADER_FILE). One name, first line. A leader
                        from the file is a default, so if a filter excludes it
                        the run continues with a note instead of failing.

Roles:
  Each tab opens with a starting prompt so the session comes up in its role: the
  leader tab gets $LEADER_CMD, every other tab gets $WORKER_CMD. Both are slash
  commands resolved by claude itself.
      --leader-cmd CMD  Starting prompt for the leader tab (default: $LEADER_CMD)
      --worker-cmd CMD  Starting prompt for every other tab (default: $WORKER_CMD)
      --fleet-tag TAG   Appended to the worker prompt, e.g. "$WORKER_CMD TAG".
                        Omit to let each repo's own .envrc select its bus.
      --no-role         Open a bare session with no starting prompt at all

Launching:
  Every tab of a run opens in one OS window (kitty's top-level window, not a
  window inside a tab). With --window, a new OS window takes the first tab and
  the rest join it. Without --window, run inside the kitty it addresses and
  every tab joins the OS window you ran it from; run anywhere else and every
  tab joins the OS window the first tab opened in. Before each later launch the
  run asks kitty which windows that OS window holds, so a session that exits
  does not move the rest. The run stops, and lists the repositories it did not
  start, when that OS window has closed or kitty refuses a launch. Running the
  same command again skips the repositories whose tab is open and starts the
  rest.
  While kitty has focus, tabs open without taking focus from the tab you are
  working in, except the first tab of a --window run. Otherwise each new tab
  becomes the active tab, because kitty's --keep-focus would ask the window
  system for focus.
  -p, --permission-mode MODE
                        Value passed to claude --permission-mode
                        (default: $PERMISSION_MODE)
  -c, --command BIN     Program to run in each tab (default: $CLAUDE_BIN)
      --no-direnv       Start each session without its repository's .envrc.
                        The environment a repository's .envrc exports is how its
                        session finds its own bus identity and its own image, so
                        only pass this for a fleet that keeps that elsewhere.
      --recall          Start each session with DSMR_RECALL=1, which turns on the
                        subagent-routing mod's recall and identification hold
      --stagger MIN-MAX Seconds to wait between one session starting and the
                        next, drawn fresh for each gap (default: $STAGGER_MIN-$STAGGER_MAX).
                        Sessions always start in the declared order, leader
                        first; this governs only the gap between them. A burst
                        of simultaneous starts contends on shared per-user
                        state, and a session that loses that race is not told.
      --no-stagger      Start them as fast as kitty accepts them
  -w, --window          Put the tabs in a new OS window, even when run inside kitty
  -t, --to SOCKET       kitty remote control socket, e.g. unix:/tmp/kitty-1234
                        (default: \$KITTY_LISTEN_ON, else auto-discovered)
  -f, --force           Open a tab even if one with that title already exists
      --session-log DIR Record each session's terminal from its first byte to
                        DIR/NAME.typescript, with timing in DIR/NAME.timing.
                        Anything a session prints before claude takes over the
                        screen is otherwise gone the moment it is cleared.
                        Replay one with: scriptreplay -T NAME.timing NAME.typescript

Reporting:
  -l, --list            List the sisters that would be used, then exit
  -n, --dry-run         Print the commands instead of running them
  -h, --help            Show this help

Examples:
  $PROGNAME --list                     # fleet in the current directory
  $PROGNAME --dir ~/src/some-fleet --list
  $PROGNAME --extra boomer,zebra --list
  $PROGNAME --extra boomer,zebra
  $PROGNAME --leader valis
  $PROGNAME --only valis,seven
  $PROGNAME --no-scan --extra boomer,zebra
  $PROGNAME --extra /path/to/elsewhere/repo --dry-run
  $PROGNAME --no-scan --extra myrepo --leader myrepo   # a one-repo fleet

Requires kitty remote control. If the script cannot reach kitty, check that
kitty.conf sets 'allow_remote_control yes' and a 'listen_on' socket, or pass
--to explicitly.
EOF
}

die() {
    printf '%s: %s\n' "$PROGNAME" "$*" >&2
    exit 1
}

# Split a comma-separated option value into the named array.
split_into() {
    local -n target=$1
    local IFS=,
    # shellcheck disable=SC2034  # written through the nameref, read by the caller
    read -r -a target <<<"$2"
}

contains() {
    local needle=$1 item
    shift
    for item in "$@"; do
        [[ $item == "$needle" ]] && return 0
    done
    return 1
}

# A repository's .envrc is what makes its session that sister rather than a
# generic one: the bus identity it answers to and the image it drives are both
# exported there. direnv loads such a file from a shell hook, and kitty execs the
# command with no shell in between, so a tab opened in the right directory still
# comes up with none of it. `direnv exec DIR` reads the file directly, which is
# the same environment the hook would have produced.
needs_direnv() {
    ((USE_DIRENV)) || return 1
    [[ -e ${1%/}/.envrc ]] || return 1
    return 0
}

is_sister_dir() {
    local dir=${1%/}
    [[ -e $dir/.git ]] || return 1
    # -e follows the symlink and -L catches it when its target is missing, so a
    # sister whose planning link is broken is still found rather than hidden.
    [[ -e $dir/.planning || -L $dir/.planning ]] || return 1
    return 0
}

# Long options taking a value accept both "--opt value" and "--opt=value". The
# two forms are interchangeable in most tools, so rejecting one reads as the
# option not existing at all rather than as a spelling to correct.
# An unrecognised name is left alone so the parser below reports it as the typo
# it is, rather than as a good option used wrongly.
VALUED_OPTS=(--dir --extra --extra-root --only --exclude --leader --leader-file
             --leader-cmd --worker-cmd --fleet-tag --permission-mode --command --to
             --stagger --session-log)
FLAG_OPTS=(--no-role --no-direnv --no-scan --no-stagger --window --force --list
           --dry-run --help --recall)

while [[ $# -gt 0 ]]; do
    if [[ $1 == --*=* ]]; then
        if contains "${1%%=*}" "${VALUED_OPTS[@]}"; then
            set -- "${1%%=*}" "${1#*=}" "${@:2}"
        elif contains "${1%%=*}" "${FLAG_OPTS[@]}"; then
            die "${1%%=*} takes no value (try --help)"
        fi
    fi
    case $1 in
        -d|--dir)              [[ $# -ge 2 ]] || die "$1 needs a value"; BASE_DIR=$2; shift 2 ;;
        -e|--extra)            [[ $# -ge 2 ]] || die "$1 needs a value"; split_into EXTRA "$2"; shift 2 ;;
        --extra-root)          [[ $# -ge 2 ]] || die "$1 needs a value"; EXTRA_ROOT=$2; shift 2 ;;
        -o|--only)             [[ $# -ge 2 ]] || die "$1 needs a value"; split_into ONLY "$2"; shift 2 ;;
        -x|--exclude)          [[ $# -ge 2 ]] || die "$1 needs a value"; split_into EXCLUDE "$2"; shift 2 ;;
        -L|--leader)           [[ $# -ge 2 ]] || die "$1 needs a value"; LEADER=$2; shift 2 ;;
        --leader-file)         [[ $# -ge 2 ]] || die "$1 needs a value"; LEADER_FILE=$2; shift 2 ;;
        --leader-cmd)          [[ $# -ge 2 ]] || die "$1 needs a value"; LEADER_CMD=$2; shift 2 ;;
        --worker-cmd)          [[ $# -ge 2 ]] || die "$1 needs a value"; WORKER_CMD=$2; shift 2 ;;
        --fleet-tag)           [[ $# -ge 2 ]] || die "$1 needs a value"; FLEET_TAG=$2; shift 2 ;;
        --no-role)             LEADER_CMD=""; WORKER_CMD=""; shift ;;
        -p|--permission-mode)  [[ $# -ge 2 ]] || die "$1 needs a value"; PERMISSION_MODE=$2; shift 2 ;;
        -c|--command)          [[ $# -ge 2 ]] || die "$1 needs a value"; CLAUDE_BIN=$2; shift 2 ;;
        --no-direnv)           USE_DIRENV=0; shift ;;
        --recall)              RECALL=1; shift ;;
        --session-log)         [[ $# -ge 2 ]] || die "$1 needs a value"; SESSION_LOG_DIR=$2; shift 2 ;;
        --no-stagger)          STAGGER_MIN=0; STAGGER_MAX=0; shift ;;
        --stagger)
            [[ $# -ge 2 ]] || die "$1 needs a value"
            [[ $2 =~ ^([0-9]+)-([0-9]+)$ ]] || die "--stagger wants MIN-MAX in whole seconds, e.g. 3-10"
            STAGGER_MIN=${BASH_REMATCH[1]}
            STAGGER_MAX=${BASH_REMATCH[2]}
            ((STAGGER_MIN <= STAGGER_MAX)) || die "--stagger minimum $STAGGER_MIN exceeds maximum $STAGGER_MAX"
            shift 2 ;;
        -t|--to)               [[ $# -ge 2 ]] || die "$1 needs a value"; KITTY_SOCKET=$2; shift 2 ;;
        -S|--no-scan)          NO_SCAN=1; shift ;;
        -w|--window)           NEW_WINDOW=1; shift ;;
        -f|--force)            FORCE=1; shift ;;
        -l|--list)             LIST_ONLY=1; shift ;;
        -n|--dry-run)          DRY_RUN=1; shift ;;
        -h|--help)             usage; exit 0 ;;
        --)                    shift; break ;;
        -*)                    die "unknown option: $1 (try --help)" ;;
        *)                     die "unexpected argument: $1 (try --help)" ;;
    esac
done

names=()
paths=()

# Register one sister, applying the include and exclude filters. A name already
# present wins, so a scanned sister is never displaced by an --extra of the same
# name and no repository gets two tabs.
add_sister() {
    local name=$1 path=$2
    ((${#ONLY[@]})) && ! contains "$name" "${ONLY[@]}" && return 0
    ((${#EXCLUDE[@]})) && contains "$name" "${EXCLUDE[@]}" && return 0
    ((${#names[@]})) && contains "$name" "${names[@]}" && return 0
    names+=("$name")
    paths+=("$path")
    return 0
}

if ((!NO_SCAN)); then
    [[ -d $BASE_DIR ]] || die "not a directory: $BASE_DIR"
    BASE_DIR=$(cd -- "$BASE_DIR" && pwd)
    for dir in "$BASE_DIR"/*/; do
        is_sister_dir "$dir" || continue
        name=${dir%/}
        add_sister "${name##*/}" "${name}"
    done
fi

# Repositories outside the scanned directory. Unlike a scan, where a directory
# that does not qualify is simply not a sister, a name given here was asked for
# by hand, so failing to qualify is reported rather than skipped.
for spec in ${EXTRA[@]+"${EXTRA[@]}"}; do
    [[ -n $spec ]] || continue
    if [[ $spec == */* || $spec == /* ]]; then
        path=$spec
    else
        [[ -n $EXTRA_ROOT ]] ||
            die "--extra '$spec' is a bare name but no --extra-root is set and LISP_WORKSPACE is empty"
        path="${EXTRA_ROOT%/}/$spec"
    fi
    [[ -d $path ]] || die "--extra '$spec' is not a directory: $path"
    path=$(cd -- "$path" && pwd)
    is_sister_dir "$path" ||
        die "--extra '$spec' is not a sister: $path lacks .git or .planning"
    add_sister "${path##*/}" "$path"
done

if ((${#names[@]} == 0)); then
    if ((NO_SCAN)); then
        die "--no-scan was given and --extra named nothing usable"
    fi
    die "no sisters found in $BASE_DIR (a sister needs both .git and .planning)"
fi

# The leader comes up first, so it is running before the sisters that report to
# it. Who leads is DATA, never baked into this script: a fleet's membership and
# its leader change, and a name compiled in here would outlive both.
if [[ -z $LEADER && -r "$BASE_DIR/$LEADER_FILE" ]]; then
    LEADER=$(head -n1 -- "$BASE_DIR/$LEADER_FILE" | tr -d '[:space:]')
    LEADER_FROM_FILE=1
fi

if [[ -n $LEADER ]]; then
    if contains "$LEADER" "${names[@]}"; then
        lead_names=("$LEADER")
        lead_paths=()
        for i in "${!names[@]}"; do
            [[ ${names[i]} == "$LEADER" ]] && lead_paths=("${paths[i]}")
        done
        for i in "${!names[@]}"; do
            if [[ ${names[i]} != "$LEADER" ]]; then
                lead_names+=("${names[i]}")
                lead_paths+=("${paths[i]}")
            fi
        done
        names=("${lead_names[@]}")
        paths=("${lead_paths[@]}")
    elif ((LEADER_FROM_FILE)); then
        # A leader named by the file is a default, and a filter that excludes it
        # is a deliberate act, so proceed rather than argue with the caller.
        printf '%s: note: leader %s is not in this set; continuing without it\n' \
            "$PROGNAME" "$LEADER" >&2
    else
        # A leader named on the command line is an assertion, so failing to find
        # it is an error, exactly as for --only.
        die "--leader '$LEADER' is not among the sisters found (try --list)"
    fi
fi

# Names given to --only that matched nothing are almost always a typo, and
# silently starting a smaller fleet than asked for is the failure worth catching.
if ((${#ONLY[@]})); then
    missing=()
    for want in "${ONLY[@]}"; do
        contains "$want" "${names[@]}" || missing+=("$want")
    done
    ((${#missing[@]})) && die "requested but not found: ${missing[*]}"
fi

if ((LIST_ONLY)); then
    for i in "${!names[@]}"; do
        mark=""
        if [[ -n $LEADER && ${names[i]} == "$LEADER" ]]; then
            mark=" (leader, first)${LEADER_CMD:+ -> $LEADER_CMD}"
        else
            mark="${WORKER_CMD:+ -> $WORKER_CMD${FLEET_TAG:+ $FLEET_TAG}}"
        fi
        printf '%-16s %s%s\n' "${names[i]}" "${paths[i]}" "$mark"
    done
    exit 0
fi

# Resolve the remote control socket. Inside kitty this is already set; outside,
# kitty appends its pid to the configured listen_on path, so a single running
# instance can be identified but several cannot be told apart from here.
#
# A dry run must work with no kitty at all, since its whole purpose is to show
# what would happen before committing to it, often from somewhere else entirely.
if [[ -z $KITTY_SOCKET ]]; then
    # The socket library sits beside this script in a checkout and under
    # ../lib/dsmr-mcp once installed; it is needed only to discover a socket.
    self_dir=$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")
    sockets_lib=""
    for lib in "$self_dir/kitty-sockets.sh" "$self_dir/../lib/dsmr-mcp/kitty-sockets.sh"; do
        if [[ -r $lib ]]; then sockets_lib=$lib; break; fi
    done
    [[ -n $sockets_lib ]] || die "kitty-sockets.sh not found beside $self_dir or under ../lib/dsmr-mcp; pass --to"
    # shellcheck source=/dev/null  # path is computed from this script's own location
    source "$sockets_lib"
    candidates=()
    kitty_socket_paths candidates
    case ${#candidates[@]} in
        1)
            KITTY_SOCKET="unix:${candidates[0]}"
            ;;
        0)
            if ((DRY_RUN)); then
                KITTY_SOCKET='<no-socket-found>'
            else
                die "cannot find a kitty socket; run this from kitty or pass --to"
            fi
            ;;
        *)
            if ((DRY_RUN)); then
                KITTY_SOCKET='<several-sockets-found>'
            else
                die "several kitty sockets found; choose one with --to: ${candidates[*]}"
            fi
            ;;
    esac
fi

command -v kitten >/dev/null || die "kitten not found on PATH"

# A missing recorder costs the log, never the bring-up: the fleet still starts,
# and you are told plainly that this run was not recorded.
SCRIPT_BIN=""
if [[ -n $SESSION_LOG_DIR ]]; then
    if SCRIPT_BIN=$(command -v script); then
        ((DRY_RUN)) || mkdir -p -- "$SESSION_LOG_DIR"
    else
        printf '%s: script(1) not found, so these sessions will NOT be recorded\n' "$PROGNAME" >&2
        SESSION_LOG_DIR=""
    fi
fi

# An .envrc that was never approved makes `direnv exec` refuse to run the command
# at all, so the tab would open and die. Check every repository before opening
# anything: a fleet half up, with the other half's tabs gone by the time anyone
# looks, is the state that costs an afternoon to understand.
if ((!DRY_RUN)) && ((USE_DIRENV)); then
    needs_direnv_any=0
    for path in "${paths[@]}"; do
        needs_direnv "$path" && needs_direnv_any=1
    done
    if ((needs_direnv_any)) && ! command -v "$DIRENV_BIN" >/dev/null; then
        die "$DIRENV_BIN not found on PATH, and these repositories carry a .envrc.
Without it each session starts without its own bus identity and image settings.
Install direnv, or pass --no-direnv if this fleet keeps that elsewhere."
    fi
    # A repository with no .envrc is not an error here, since a fleet may keep its
    # settings elsewhere, but it is worth saying: nothing distinguishes that
    # session from any other, so it reaches no bus and drives no image of its own.
    bare=()
    for i in "${!names[@]}"; do
        [[ -e ${paths[i]}/.envrc ]] || bare+=("${names[i]}")
    done
    ((${#bare[@]})) &&
        printf '%s: note: no .envrc, so no environment of their own: %s\n' \
            "$PROGNAME" "${bare[*]}" >&2

    blocked=()
    for i in "${!names[@]}"; do
        needs_direnv "${paths[i]}" || continue
        "$DIRENV_BIN" exec "${paths[i]}" true >/dev/null 2>&1 || blocked+=("${names[i]}")
    done
    if ((${#blocked[@]})); then
        printf '%s: these repositories have a .envrc that direnv will not load:\n' "$PROGNAME" >&2
        for name in "${blocked[@]}"; do
            for i in "${!names[@]}"; do
                [[ ${names[i]} == "$name" ]] && printf '  direnv allow %s\n' "${paths[i]}" >&2
            done
        done
        die "approve them and run again, or pass --no-direnv to start without them"
    fi
fi

kitty_rc() { kitten @ --to "$KITTY_SOCKET" "$@"; }

# Read `kitten @ ls` JSON on stdin. Print the id of the OS window holding
# window $1, or nothing.
os_of_window() {
    jq -r --argjson w "$1" '[.[] | select(any(.tabs[].windows[]; .id == $w)) | .id] | first // empty'
}
# Read `kitten @ ls` JSON on stdin. Print the id of every window in OS window $1.
window_ids_in() {
    jq -r --argjson os "$1" '.[] | select(.id == $os) | .tabs[].windows[].id'
}

if ((!DRY_RUN)); then
    command -v jq >/dev/null 2>&1 || die "jq not found; it reads kitty's window list"
    kitty_rc ls >/dev/null 2>&1 ||
        die "kitty remote control is not answering on $KITTY_SOCKET"
fi

# Titles of tabs that already exist, so a second run does not duplicate them.
existing=""
if ((!FORCE && !DRY_RUN)); then
    existing=$(kitty_rc ls 2>/dev/null |
        grep -o '"title": "[^"]*"' |
        sed 's/.*: "//; s/"$//' || true)
fi

# The PATH a session comes up with.
#
# `kitten @ launch` builds the child from the KITTY SERVER's environment, not
# from this script's, and kitty execs argv with no shell in between, so no rc
# file runs and nothing rebuilds PATH on the way in. A directory that is on PATH
# here is therefore not on PATH in the session. Both of the operator's personal
# bin directories were missing from every sister for exactly this reason, which
# is what makes an installed tool answer "command not found" and get written up
# as an upstream packaging fault rather than as a lookup failure.
#
# Hand the session an explicit PATH instead: this script's own, with the two
# directories ENSURED rather than assumed, so a launcher started from a stripped
# environment still produces a session that can resolve them.
session_path=$PATH
for _d in "$HOME/.local/bin" "$HOME/.npm-global/bin"; do
    case ":$session_path:" in
        *":$_d:"*) ;;
        *) session_path="$_d:$session_path" ;;
    esac
done
unset _d

# The OS window every tab of the run joins (kitty's id for it), set once.
# Inside the driven kitty it is the caller's own, provided kitty lists the
# caller's window; a stale KITTY_WINDOW_ID is treated as not inside kitty.
# Otherwise it is set from the first launch.
os_id=""
if ((!NEW_WINDOW && !DRY_RUN)) && [[ -n ${KITTY_LISTEN_ON:-} && $KITTY_LISTEN_ON == "$KITTY_SOCKET" &&
    ${KITTY_WINDOW_ID:-} =~ ^[1-9][0-9]*$ ]]; then
    os_id=$(kitty_rc ls 2>/dev/null | os_of_window "$KITTY_WINDOW_ID") || true
    [[ -n $os_id ]] ||
        printf '%s: KITTY_WINDOW_ID=%s is not a window in %s; placing tabs as if outside kitty\n' \
            "$PROGNAME" "$KITTY_WINDOW_ID" "$KITTY_SOCKET" >&2
fi
# A dry run does not ask kitty; it shows a placeholder where the run would match.
dry_inside=0
if ((NEW_WINDOW == 0 && DRY_RUN)) && [[ -n ${KITTY_LISTEN_ON:-} && $KITTY_LISTEN_ON == "$KITTY_SOCKET" &&
    ${KITTY_WINDOW_ID:-} =~ ^[1-9][0-9]*$ ]]; then
    dry_inside=1
fi

# Print the repositories from index $1 on that this run would still start.
pending_from() {
    local j
    for ((j = $1; j < ${#names[@]}; j++)); do
        if ((!FORCE)) && [[ -n $existing ]] && grep -qxF -- "${names[j]}" <<<"$existing"; then
            continue
        fi
        printf '%s\n' "${names[j]}"
    done
}

# End a run that cannot go on, with exit 1. $1 is the index of the first
# repository not attempted, $2 is 1 when kitty refused a launch (non-zero
# exit), $3 is the diagnostic.
stop_run() {
    local list=() n
    printf '%s: %s\n' "$PROGNAME" "$3" >&2
    if (($2)) && [[ -n ${match:-} ]]; then
        printf '%s: the launch named %s; kitty refuses a launch when none of those windows is open\n' \
            "$PROGNAME" "$match" >&2
    fi
    while IFS= read -r n; do list+=("$n"); done < <(pending_from "$1")
    if ((${#list[@]})); then
        printf '%s: not started: %s\n' "$PROGNAME" "${list[*]}" >&2
        ((FORCE)) ||
            printf '%s: running the same command again skips repositories whose tab is open and starts the rest\n' \
                "$PROGNAME" >&2
    fi
    printf '\n%d opened, %d skipped, %d not started\n' "$launched" "$skipped" "${#list[@]}"
    exit 1
}

launched=0
skipped=0
for i in "${!names[@]}"; do
    name=${names[i]}
    path=${paths[i]}

    if ((!FORCE)) && [[ -n $existing ]] && grep -qxF -- "$name" <<<"$existing"; then
        printf 'skip   %s (a tab with that title is already open; --force to add another)\n' "$name"
        ((skipped++)) || true
        continue
    fi

    # Without a match kitty puts a new tab in its active OS window, which follows
    # focus while a run waits out the stagger. Name every window the OS window
    # holds now, so a session that has exited does not strand the rest.
    launch_args=(launch --type=tab)
    match=""
    ls_json=""
    if [[ -n $os_id ]]; then
        if ! ls_json=$(kitty_rc ls 2>/dev/null); then
            stop_run "$i" 0 "kitty stopped answering on $KITTY_SOCKET"
        fi
        members=$(window_ids_in "$os_id" <<<"$ls_json")
        [[ -n $members ]] || stop_run "$i" 0 "OS window $os_id is no longer open"
        while IFS= read -r a; do match+=${match:+ or }window_id:$a; done <<<"$members"
        launch_args+=(--match "$match")
    elif ((DRY_RUN && (dry_inside || launched > 0))); then
        launch_args+=(--match '<ids of the windows in the OS window>')
    fi
    launch_args+=(--tab-title "$name" --cwd "$path")
    # The first tab opens the new OS window; the rest join it.
    if ((NEW_WINDOW && launched == 0)); then
        launch_args=(launch --type=os-window --tab-title "$name" --cwd "$path")
    else
        # On kitty 0.51.1, --keep-focus re-activates kitty's last active
        # window, which asks the window system to focus kitty when no kitty
        # OS window has focus. Pass it only while kitty reports a focused OS
        # window; when the listing fails, omit it and let the launch report
        # any fault.
        if ((DRY_RUN)); then
            launch_args=("${launch_args[@]:0:2}" "'<--keep-focus while a kitty OS window has focus>'" "${launch_args[@]:2}")
        else
            [[ -n $ls_json ]] || ls_json=$(kitty_rc ls 2>/dev/null) || ls_json=""
            if jq -e 'any(.[]; .is_focused)' >/dev/null 2>&1 <<<"$ls_json"; then
                launch_args=("${launch_args[@]:0:2}" --keep-focus "${launch_args[@]:2}")
            fi
        fi
    fi
    # Every session is given the PATH computed above. Without it a session
    # inherits whatever the kitty server happened to start with.
    launch_args+=(--env "PATH=$session_path")
    # A fleet that opts in to recall sets the mod's gate in every session.
    ((RECALL)) && launch_args+=(--env DSMR_RECALL=1)
    # The role prompt. kitty execs argv directly with no shell between, so a
    # leading slash reaches claude literally and resolves as a slash command.
    role_prompt=""
    if [[ -n $LEADER && $name == "$LEADER" ]]; then
        role_prompt=$LEADER_CMD
    else
        role_prompt=$WORKER_CMD
        [[ -n $role_prompt && -n $FLEET_TAG ]] && role_prompt="$role_prompt $FLEET_TAG"
    fi

    launch_args+=(--)
    # The recorder wraps everything else, direnv included, so what direnv says
    # on the way in is captured along with the session.
    if [[ -n $SESSION_LOG_DIR ]]; then
        launch_args+=("$SCRIPT_BIN" --quiet --flush --return
                      --log-timing "$SESSION_LOG_DIR/$name.timing"
                      --log-out "$SESSION_LOG_DIR/$name.typescript" --)
    fi
    needs_direnv "$path" && launch_args+=("$DIRENV_BIN" exec "$path")
    launch_args+=("$CLAUDE_BIN" --permission-mode "$PERMISSION_MODE")
    [[ -n $role_prompt ]] && launch_args+=("$role_prompt")

    # Sessions start one at a time with a gap between them, in the declared
    # order: the leader is up before the workers that report to it. The gap is
    # what keeps them from arriving as a burst. Eleven sessions starting in the
    # same second contend on the same per-user state, and the loser of that race
    # is not told it lost; it comes up looking ordinary. The interval is varied
    # rather than fixed so the starts do not re-align on whatever period a fixed
    # one happened to share with something else.
    #
    # The gap goes BEFORE each launch after the first, so nothing waits at the
    # end, and a skipped repository does not spend one.
    if ((launched > 0 && STAGGER_MAX > 0)); then
        delay=$((RANDOM % (STAGGER_MAX - STAGGER_MIN + 1) + STAGGER_MIN))
        if ((DRY_RUN)); then
            printf '  (wait %ss)\n' "$delay"
        else
            printf '  waiting %ss before %s\n' "$delay" "$name"
            sleep "$delay"
        fi
    fi

    if ((DRY_RUN)); then
        shown=()
        for a in "${launch_args[@]}"; do
            if ((${#shown[@]})) && [[ ${shown[-1]} == --match ]]; then a="'$a'"; fi
            shown+=("$a")
        done
        printf 'kitten @ --to %s %s\n' "$KITTY_SOCKET" "${shown[*]}"
    else
        # Kitty's refusal text reads as a parse error, so only the exit status
        # tells a refusal from success.
        if ! new_id=$(kitty_rc "${launch_args[@]}"); then
            stop_run "$i" 1 "kitty did not open $name"
        fi
        printf 'opened %s\n' "$name"
        ((launched++)) || true
        if [[ -z $os_id ]] && [[ -n $(pending_from "$((i + 1))") ]]; then
            [[ $new_id =~ ^[1-9][0-9]*$ ]] ||
                stop_run "$((i + 1))" 0 "the launch of $name printed no window id (got: ${new_id:-nothing}), so the OS window for the rest is unknown"
            os_id=$(kitty_rc ls 2>/dev/null | os_of_window "$new_id") || true
            [[ -n $os_id ]] ||
                stop_run "$((i + 1))" 0 "window $new_id is not listed by kitty, so the OS window for the rest is unknown"
        fi
        continue
    fi
    ((launched++)) || true
done

if ((DRY_RUN)); then
    printf '\n%d tab(s) would be opened\n' "$launched"
else
    printf '\n%d opened, %d skipped\n' "$launched" "$skipped"
fi
