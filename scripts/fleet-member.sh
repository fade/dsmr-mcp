#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Membership acts on a running fleet, run from the leader's terminal.
#
#   fleet-member.sh add LEADER REPO [--no-launch] [--dry-run]
#   fleet-member.sh -h | --help
#
# add puts one repository in the fleet: her config line, her row in the fleet's
# map, her bus tag, the host check, and her tab, each step reported. It ends at
# "started, not announced": she is in the fleet when she announces herself on
# the bus, not when her tab opens.
#
# The config file LEADER.conf is the record of who starts. The sister's
# repository is written only by the bus tag step, through assign-bus.sh.
#
# Exit status: 0 done, 1 an act failed or was refused, 2 usage or config error.

set -euo pipefail

PROG=fleet-member.sh
# shellcheck disable=SC2034  # read by the fleet-config.sh functions
FC_PROG=$PROG

WORKSPACE=${LISP_WORKSPACE:-$HOME/SourceCode/lisp}
WORKSPACE=${WORKSPACE%/}
FLEET_CONFIG_DIR=${DSMR_FLEET_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/dsmr-mcp/fleet}
CHECKOUT=$HOME/SourceCode/lisp/dsmr-mcp

SELF=$(readlink -f -- "${BASH_SOURCE[0]}")
SELF_DIR=${SELF%/*}

usage() {
    cat <<USAGE_EOF
fleet-member.sh: add one repository to a running fleet.

  fleet-member.sh add LEADER REPO [--no-launch] [--dry-run]
  fleet-member.sh -h | --help

LEADER names the fleet; its config is LEADER.conf in $FLEET_CONFIG_DIR.
REPO is a name under $WORKSPACE, an absolute path, or a ~/ path.

  add   put REPO in the config and the fleet's map, set its bus tag, run the
        host check, and start its tab alone. Ends "started, not announced":
        she is up when RESUMED arrives from her.

  --no-launch   record her and tag her, but open no tab
  --dry-run     print every step as "would ..." and change nothing

Exit status: 0 done, 1 an act failed or was refused, 2 usage or config error.
USAGE_EOF
}

usage_error() {
    printf '%s: %s\n\n' "$PROG" "$1" >&2
    usage >&2
    exit 2
}

fail() {
    printf '%s: %s\n' "$PROG" "$*" >&2
    exit 1
}

cleanup() {
    if ((${#FC_TMPS[@]} > 0)); then rm -f -- "${FC_TMPS[@]}"; fi
}
trap cleanup EXIT

# The config grammar sits beside this script in a checkout and under
# ../lib/dsmr-mcp once installed.
fc_lib=
for cand in "$SELF_DIR/fleet-config.sh" "$SELF_DIR/../lib/dsmr-mcp/fleet-config.sh"; do
    if [[ -r $cand ]]; then fc_lib=$cand; break; fi
done
if [[ -z $fc_lib ]]; then
    printf '%s: fleet-config.sh not found at %s or %s\n' "$PROG" "$SELF_DIR/fleet-config.sh" "$SELF_DIR/../lib/dsmr-mcp/fleet-config.sh" >&2
    printf 'Run make install-fleet-member to deploy it with this script.\n' >&2
    exit 2
fi
# shellcheck source=scripts/fleet-config.sh
source "$fc_lib"

[[ $WORKSPACE == /* ]] || {
    printf '%s: LISP_WORKSPACE must be an absolute path: %s\n' "$PROG" "$WORKSPACE" >&2
    exit 2
}

# parse_args SUBCOMMAND ARGS...: set M_LEADER, M_REPO, M_LAUNCH, M_DRY.
M_LEADER='' M_REPO='' M_LAUNCH=1 M_DRY=0
parse_args() {
    local sub=$1 pos=0
    shift
    while (($#)); do
        case $1 in
            --dry-run) M_DRY=1 ;;
            --no-launch)
                [[ $sub == add ]] || usage_error "--no-launch belongs to add"
                M_LAUNCH=0
                ;;
            -h|--help) usage; exit 0 ;;
            -*) usage_error "unknown option: $1" ;;
            *)
                pos=$((pos + 1))
                case $pos in
                    1) M_LEADER=$1 ;;
                    2) M_REPO=$1 ;;
                    *) usage_error "too many arguments: $1" ;;
                esac
                ;;
        esac
        shift
    done
    ((pos >= 1)) || usage_error "$sub needs a fleet name"
    if [[ ! $M_LEADER =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
        usage_error "not a fleet name: $M_LEADER"
    fi
    ((pos >= 2)) || usage_error "$sub needs a repository"
}

# load_fleet LEADER: read the fleet's config into the FC_ results.
FLEET_CONFIG=
load_fleet() {
    FLEET_CONFIG=$FLEET_CONFIG_DIR/$1.conf
    if [[ ! -f $FLEET_CONFIG || ! -r $FLEET_CONFIG ]]; then
        printf '%s: no config for fleet %s: %s is missing or unreadable\n' "$PROG" "$1" "$FLEET_CONFIG" >&2
        exit 2
    fi
    fc_read "$FLEET_CONFIG" "$WORKSPACE" || exit 2
}

# resolve_repo ARG: set REPO_DIR (absolute, symlinks resolved) and REPO_NAME.
REPO_DIR='' REPO_NAME=''
resolve_repo() {
    local arg=$1 r
    if [[ $arg == */* || $arg == . || $arg == .. ]]; then
        [[ $arg != \~/* ]] || arg=$HOME/${arg:2}
        r=$arg
    else
        r=$(fc_resolve_entry "$arg" "$WORKSPACE") || fail "$r"
    fi
    [[ -d $r ]] || fail "no such directory: $r"
    REPO_DIR=$(cd -P -- "$r" && pwd)
    REPO_NAME=${REPO_DIR##*/}
}

# is_sister_dir DIR: .git, and .planning or a symlink at its name.
is_sister_dir() {
    [[ -e $1/.git ]] && [[ -e $1/.planning || -L $1/.planning ]]
}

# config_entry: the token to write for REPO_DIR: its name when it sits directly
# under the workspace, else its absolute path.
config_entry() {
    if [[ ${REPO_DIR%/*} == "$WORKSPACE" ]]; then
        printf '%s\n' "$REPO_NAME"
    else
        printf '%s\n' "$REPO_DIR"
    fi
}

# refuse_scanned: stop when the fleet's scan already starts or excludes REPO_DIR.
refuse_scanned() {
    local x
    ((FC_SCAN)) || return 0
    [[ ${REPO_DIR%/*} == "$(readlink -m -- "$FC_DIR")" ]] || return 0
    for x in "${FC_EXCLUDES[@]}"; do
        [[ $x != "$REPO_NAME" ]] || fail "$REPO_NAME is excluded from the scan of $FC_DIR in $FLEET_CONFIG; remove the exclude line first"
    done
    fail "$REPO_NAME is already started by the scan of $FC_DIR in $FLEET_CONFIG"
}

# The fleet's map. Its Members table is the first table under a "* Members"
# heading; a later table lists repositories that are not members and is never
# read or written. A repo cell carries =name= markup, which the leader's
# roster reader requires.

# map_range FILE: set MAP_START and MAP_END to the first and last line of the
# Members table. Fail when the file has no such table.
MAP_START=0 MAP_END=0
map_range() {
    local file=$1 n=0 line in_members=0 start=0 end=0
    while IFS= read -r line || [[ -n $line ]]; do
        n=$((n + 1))
        if ((!in_members)); then
            if [[ $line =~ ^\*+[[:space:]]+Members([[:space:]]+:[^[:space:]]+:)?[[:space:]]*$ ]]; then
                in_members=1
            fi
            continue
        fi
        [[ $line =~ ^\* ]] && break
        if [[ $line =~ ^[[:space:]]*\| ]]; then
            ((start)) || start=$n
            end=$n
        elif ((start)); then
            break
        fi
    done <"$file"
    ((start)) || return 1
    MAP_START=$start
    MAP_END=$end
}

# map_cell LINE: set CELL to the trimmed first cell of a table row.
CELL=
map_cell() {
    CELL=${1#*|}
    CELL=${CELL%%|*}
    CELL=${CELL#"${CELL%%[![:space:]]*}"}
    CELL=${CELL%"${CELL##*[![:space:]]}"}
}

# map_is_separator LINE: succeed for a |---+---| rule.
map_is_separator() {
    [[ $1 == *-* && -z ${1//[[:space:]|+-]/} ]]
}

# map_scan FILE: read the Members table into MAP_NAMES (the =name= cells of
# its data rows), MAP_NAME_LINES (their line numbers), and MAP_BAD (data rows
# whose repo cell lacks the markup). Rows above the first rule are the header.
MAP_NAMES=() MAP_NAME_LINES=() MAP_BAD=()
map_scan() {
    local file=$1 i first_data=-1 lineno
    local -a lines
    MAP_NAMES=()
    MAP_NAME_LINES=()
    MAP_BAD=()
    map_range "$file" || return 1
    mapfile -t lines <"$file"
    for ((i = MAP_START - 1; i < MAP_END; i++)); do
        if map_is_separator "${lines[i]}"; then
            first_data=$((i + 1))
            break
        fi
    done
    ((first_data >= 0)) || first_data=$MAP_START
    for ((i = first_data; i < MAP_END; i++)); do
        map_is_separator "${lines[i]}" && continue
        lineno=$((i + 1))
        map_cell "${lines[i]}"
        if [[ $CELL =~ ^=([A-Za-z0-9_.-]+)=$ ]]; then
            MAP_NAMES+=("${BASH_REMATCH[1]}")
            MAP_NAME_LINES+=("$lineno")
        else
            MAP_BAD+=("${lines[i]}")
        fi
    done
}

# _map_validate FILE: succeed when FILE still has its Members table.
_map_validate() {
    map_range "$1"
}

# map_add FILE NAME PATH BUS: append the member's row after the last row of the
# Members table. Sets MAP_RESULT to added or already.
MAP_RESULT=
map_add() {
    local rc=0
    fc_lock "$1" || return 1
    _map_add_locked "$@" || rc=$?
    fc_unlock
    return "$rc"
}

_map_add_locked() {
    local file=$1 name=$2 path=$3 bus=$4 i
    local -a lines
    map_scan "$file" || {
        printf '%s: %s: no table under a "* Members" heading\n' "$PROG" "$file" >&2
        return 1
    }
    for i in "${MAP_NAMES[@]}"; do
        if [[ $i == "$name" ]]; then
            MAP_RESULT=already
            return 0
        fi
    done
    mapfile -t lines <"$file"
    fc_mktmp "$file" || return 1
    {
        printf '%s\n' "${lines[@]:0:MAP_END}"
        printf '| =%s= | %s | sister | %s |\n' "$name" "$path" "$bus"
        if ((MAP_END < ${#lines[@]})); then printf '%s\n' "${lines[@]:MAP_END}"; fi
    } >"$FC_TMP"
    fc_replace "$file" "$FC_TMP" _map_validate || return 1
    MAP_RESULT=added
}

# find_assign_bus: print the bus tag script's path.
find_assign_bus() {
    local c
    for c in "${DSMR_ASSIGN_BUS:-}" "$HOME/.claude/skills/fleet/assign-bus.sh" \
             "$SELF_DIR/../skills/fleet/assign-bus.sh" "$CHECKOUT/skills/fleet/assign-bus.sh"; do
        [[ -n $c && -r $c ]] && { printf '%s\n' "$c"; return 0; }
    done
    return 1
}

# find_launcher: the fleet launcher, as worktree-sister.sh finds it.
find_launcher() {
    local c
    for c in "${DSMR_START_SISTERS:-}" "$SELF_DIR/start-sisters.sh" "$CHECKOUT/scripts/start-sisters.sh"; do
        [[ -n $c && -x $c ]] && { printf '%s\n' "$c"; return 0; }
    done
    return 1
}

cmd_add() {
    parse_args add "$@"
    load_fleet "$M_LEADER"
    resolve_repo "$M_REPO"
    is_sister_dir "$REPO_DIR" || fail "$REPO_DIR is not a sister (it lacks .git or .planning); adopt it first"
    refuse_scanned

    local name=$REPO_NAME bus=$FC_BUS entry assign launcher="" preflight line out rc=0 skip logdir
    entry=$(config_entry)

    if [[ -n $FC_MAP ]]; then
        [[ -f $FC_MAP ]] || fail "map file missing: $FC_MAP"
        map_scan "$FC_MAP" || fail "$FC_MAP: no table under a \"* Members\" heading"
    fi
    assign=$(find_assign_bus) || fail "assign-bus.sh not found; set DSMR_ASSIGN_BUS or deploy the fleet skill"
    if ((M_LAUNCH)); then
        launcher=$(find_launcher) || fail "start-sisters.sh not found or not executable; set DSMR_START_SISTERS"
    fi
    preflight=${DSMR_PREFLIGHT:-$SELF_DIR/preflight.sh}
    [[ -x $preflight ]] || preflight=$CHECKOUT/scripts/preflight.sh

    if ((M_DRY)); then
        fc_member_state "$FLEET_CONFIG" "$WORKSPACE" "$entry"
        printf 'would config %s active (now %s) in %s\n' "$name" "$FC_STATE" "$FLEET_CONFIG"
        if [[ -n $FC_MAP ]]; then
            printf 'would map %s row in %s\n' "$name" "$FC_MAP"
        else
            printf 'would map %s none (the config has no map line)\n' "$name"
        fi
        printf 'would bus %s tag %s through %s\n' "$name" "$bus" "$assign"
        printf 'would hostcheck %s with %s\n' "$name" "$preflight"
        if ((M_LAUNCH)); then
            printf 'would launch %s with %s\n' "$name" "$launcher"
        else
            printf 'would not launch %s (--no-launch)\n' "$name"
        fi
        return 0
    fi

    fc_set_member_state "$FLEET_CONFIG" "$WORKSPACE" "$entry" active || exit 1
    printf 'config %s %s\n' "$name" "$FC_RESULT"

    if [[ -n $FC_MAP ]]; then
        map_add "$FC_MAP" "$name" "$REPO_DIR" "$bus" || exit 1
        if [[ $MAP_RESULT == added ]]; then
            printf 'map %s added to %s\n' "$name" "$FC_MAP"
        else
            printf 'map %s already in %s\n' "$name" "$FC_MAP"
        fi
    else
        printf 'map %s none (the config has no map line)\n' "$name"
    fi

    out=$(bash "$assign" --tag "$bus" --apply --yes "$REPO_DIR" 2>&1) || rc=$?
    skip=
    while IFS= read -r line; do
        if [[ $line == "$name"[[:space:]]* ]]; then
            line=${line#"$name"}
            line=${line#"${line%%[![:space:]]*}"}
            printf 'bus %s %s\n' "$name" "$line"
            [[ $line == SKIP* ]] && skip=$line
        fi
    done <<<"$out"
    if [[ -n $skip ]]; then
        fail "$name: the bus tag was not set ($skip); nothing was launched. Fix that, then run add again: the config and map already hold her"
    fi
    if ((rc != 0)); then
        printf '%s\n' "$out" >&2
        fail "$name: assign-bus.sh exited $rc; nothing was launched"
    fi

    if [[ ${DSMR_SKIP_PREFLIGHT:-0} == 1 ]]; then
        printf 'hostcheck %s skipped (DSMR_SKIP_PREFLIGHT=1)\n' "$name"
    elif [[ -x $preflight ]]; then
        "$preflight" --fleet-dir "$FC_DIR" --repo "$REPO_DIR" || fail "$name: the host check failed, so she was NOT started. Clear the items above, or set DSMR_SKIP_PREFLIGHT=1 to launch anyway"
        printf 'hostcheck %s ok\n' "$name"
    else
        printf 'hostcheck %s none (no host check at %s)\n' "$name" "$preflight"
    fi

    if ((!M_LAUNCH)); then
        printf 'launch %s none (--no-launch)\n' "$name"
        printf 'in the config, not started (--no-launch): %s on bus %s\n' "$name" "$bus"
        return 0
    fi
    logdir=${DSMR_BRINGUP_LOG_ROOT:-${XDG_STATE_HOME:-$HOME/.local/state}/dsmr-mcp/bringup}/$name-$(date -u +%Y%m%dT%H%M%SZ)
    mkdir -p -- "$logdir"
    (cd -- "$REPO_DIR" && "$launcher" --no-scan --extra "$REPO_DIR" --no-stagger --session-log "$logdir") ||
        fail "$name: the launcher failed; see $logdir"
    printf 'launch %s ok (log %s)\n' "$name" "$logdir"
    printf 'started, not announced: %s on bus %s; she is up when RESUMED %s arrives\n' "$name" "$bus" "$name"
}

sub=${1-}
case $sub in
    '') usage_error "name a subcommand" ;;
    -h|--help) usage; exit 0 ;;
    add) shift; cmd_add "$@" ;;
    *) usage_error "unknown subcommand: $sub" ;;
esac
