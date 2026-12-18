#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Membership acts on a running fleet, run from the leader's terminal.
#
#   fleet-member.sh add LEADER REPO [--no-launch] [--dry-run]
#   fleet-member.sh remove LEADER REPO [--dry-run]
#   fleet-member.sh retire LEADER REPO [--dry-run]
#   fleet-member.sh list LEADER
#   fleet-member.sh check LEADER
#   fleet-member.sh -h | --help
#
# add puts one repository in the fleet: her config line, her row in the fleet's
# map, her bus tag, the host check, and her tab, each step reported. A
# repository the fleet's scan starts gets every step but the config line. It ends at
# "started, not announced": she is in the fleet when she announces herself on
# the bus, not when her tab opens.
#
# remove parks her watch and comments her config line; the watcher is kept.
# retire, run after her LEAVE, reaps what watcher remains, then deletes her
# config line and map row. Disenrolling her on the bus roster is an MCP act the
# leader's skill performs.
#
# The config file LEADER.conf is the record of who starts. The sister's
# repository is written only by add's bus tag step, through assign-bus.sh.
#
# Exit status: 0 done, 1 an act failed or was refused (check: drift found),
# 2 usage or config error.

set -euo pipefail

PROG=fleet-member.sh
# shellcheck disable=SC2034  # read by the fleet-config.sh functions
FC_PROG=$PROG

WORKSPACE=${LISP_WORKSPACE:-$HOME/SourceCode/lisp}
WORKSPACE=${WORKSPACE%/}
FLEET_CONFIG_DIR=${DSMR_FLEET_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/dsmr-mcp/fleet}
# The host check and the launcher run from the dsmr-mcp checkout in the
# workspace when they are not beside this script: preflight.sh reads the
# checkout it sits in, so an installed copy of it would not work.
CHECKOUT=$WORKSPACE/dsmr-mcp

SELF=$(readlink -f -- "${BASH_SOURCE[0]}")
SELF_DIR=${SELF%/*}

usage() {
    cat <<USAGE_EOF
fleet-member.sh: add, remove, or retire one repository in a running fleet.

  fleet-member.sh add LEADER REPO [--no-launch] [--dry-run]
  fleet-member.sh remove LEADER REPO [--dry-run]
  fleet-member.sh retire LEADER REPO [--dry-run]
  fleet-member.sh list LEADER
  fleet-member.sh check LEADER
  fleet-member.sh -h | --help

LEADER names the fleet; its config is LEADER.conf in $FLEET_CONFIG_DIR.
REPO is a name under $WORKSPACE, an absolute path, or a ~/ path.

  add   put REPO in the config and the fleet's map, set its bus tag, run the
        host check, and start its tab alone. Ends "started, not announced":
        she is up when RESUMED arrives from her. For a scanned member that
        remove excluded, add deletes her exclude line and her "# member" line
        in one write and reports that the scan starts her again; it starts
        no tab itself. For a repository the scan starts, add does every step
        but the config line, since the scan already names her. A repository
        the scan excludes is refused unless remove wrote its exclude.

  remove  comment her config line and mark her watch parked on every bus; the
          watcher stays. The map row stays, since a disabled member is still a
          member of record. Succeeds when the fleet's bus reads parked=1, or
          when no watcher was running. Never reaps and never disenrolls.
          A member the fleet's scan starts has no line to comment: remove
          writes an "exclude NAME" line and a "# member NAME" line, so she
          stays a disabled member. An exclude line alone is not membership:
          a repository with only that, and no map row, is refused. Safe to
          run again after a failure: a disabled member goes straight to the
          park. A member already removed is reported as such, nothing is
          written, and the park is checked again.

  retire  run after her LEAVE: reap whatever watcher remains, then delete her
          config line and map row (a scanned member gets an exclude line
          and no member line). Prints the disenroll the leader's skill must
          do on the bus roster. A failed reap changes nothing, and running
          retire again repeats it. It runs for a repository in the config,
          the map, or the scan; an excluded repository with none of those
          is refused.

  Neither touches her repository or her planning directory.

  list    the fleet's settings, then each member with its state (active,
          disabled, scanned, excluded) and path.

  check   compare the config, the map's Members table, and the host's
          registrations on the fleet's bus. Prints only-config, only-map,
          unlisted-registration, unreadable-map-row (a Members row whose repo
          cell lacks =name= markup), and the notes not-registered and
          unresolvable-disabled (a "# member NAME" or "#word" line naming no
          directory). Exits 1 on any line but a note. A comment line
          "# member NAME" is a disabled member; remove writes that form. A
          config line naming a linked worktree by absolute path needs no map
          row.

  The host check (preflight.sh) and the launcher (start-sisters.sh) are found
  beside this script, then in the dsmr-mcp checkout under $WORKSPACE; they run
  from a checkout and are not installed. DSMR_PREFLIGHT and DSMR_START_SISTERS
  name them explicitly, and a value that is not an executable file is refused.
  When no host check is found, add stops before writing anything;
  DSMR_SKIP_PREFLIGHT=1 launches without one. With --no-launch neither is
  looked for or run.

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
    local sub=$1 pos=0 need=2
    shift
    case $sub in list|check) need=1 ;; esac
    while (($#)); do
        case $1 in
            --dry-run)
                ((need == 2)) || usage_error "--dry-run belongs to add, remove, and retire"
                M_DRY=1
                ;;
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
    ((pos >= need)) || usage_error "$sub needs a repository"
    ((pos <= need)) || usage_error "$sub takes only a fleet name"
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

# refuse_excluded: stop when the fleet's scan names REPO_DIR in an exclude line.
refuse_excluded() {
    local x
    ((FC_SCAN)) || return 0
    [[ ${REPO_DIR%/*} == "$(readlink -m -- "$FC_DIR")" ]] || return 0
    for x in "${FC_EXCLUDES[@]}"; do
        [[ $x != "$REPO_NAME" ]] || fail "$REPO_NAME is excluded from the scan of $FC_DIR in $FLEET_CONFIG; remove the exclude line first"
    done
}

# scan_state: set SCAN_KIND for REPO_DIR to member (the scan starts her),
# excluded (the scan names her in an exclude line), or none.
SCAN_KIND=none
scan_state() {
    local x
    SCAN_KIND=none
    ((FC_SCAN)) || return 0
    [[ ${REPO_DIR%/*} == "$(readlink -m -- "$FC_DIR")" ]] || return 0
    for x in "${FC_EXCLUDES[@]}"; do
        [[ $x != "$REPO_NAME" ]] || { SCAN_KIND=excluded; return 0; }
    done
    is_sister_dir "$REPO_DIR" && SCAN_KIND=member
    return 0
}

# exclude_from_scan NAME [ENTRY]: when the scan starts her, write an exclude
# line and report it, with a "# member ENTRY" line beside it when ENTRY is
# given; an excluded repository is reported as already excluded.
exclude_from_scan() {
    case $SCAN_KIND in
        member)
            fc_add_exclude "$FLEET_CONFIG" "$WORKSPACE" "$1" "${2:-}" || exit 1
            printf 'config %s %s from the scan of %s\n' "$1" "$FC_RESULT" "$FC_DIR"
            ;;
        excluded) printf 'config %s already excluded from the scan of %s\n' "$1" "$FC_DIR" ;;
    esac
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

# map_has_row NAME: succeed when the last map_scan found a row for NAME.
map_has_row() {
    local i
    for i in "${MAP_NAMES[@]}"; do
        [[ $i != "$1" ]] || return 0
    done
    return 1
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
    local file=$1 name=$2 path=$3 bus=$4 i row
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
    row=$(printf '| =%s= | %s | sister | %s |' "$name" "$path" "$bus")
    if ! fc_write_lines "$FC_TMP" "${lines[@]:0:MAP_END}" "$row" "${lines[@]:MAP_END}"; then
        printf '%s: %s: cannot write the edited copy; the file is unchanged\n' "$PROG" "$file" >&2
        rm -f -- "$FC_TMP"
        return 1
    fi
    fc_replace "$file" "$FC_TMP" _map_validate || return 1
    MAP_RESULT=added
}

# find_tool VAR TEST CANDIDATE...: print the path of a tool. When the variable
# VAR names a path, that path is the answer if it is a regular file that passes
# TEST (-x or -r), and is refused by name if not; it is never replaced by a
# candidate. When VAR is empty, print the first CANDIDATE that is such a file.
# On failure print the reason and return 1.
find_tool() {
    local var=$1 test=$2 c kind list="" sep=""
    shift 2
    [[ $test == -x ]] && kind="an executable file" || kind="a readable file"
    if [[ -n ${!var:-} ]]; then
        if [[ -f ${!var} ]] && { [[ $test == -x && -x ${!var} ]] || [[ $test == -r && -r ${!var} ]]; }; then
            printf '%s\n' "${!var}"
            return 0
        fi
        printf '%s is %s, which is not %s\n' "$var" "${!var}" "$kind"
        return 1
    fi
    for c in "$@"; do
        if [[ -f $c ]] && { [[ $test == -x && -x $c ]] || [[ $test == -r && -r $c ]]; }; then
            printf '%s\n' "$c"
            return 0
        fi
        list+=$sep$c
        sep=", "
    done
    printf 'not found at %s; set %s\n' "$list" "$var"
    return 1
}

cmd_add() {
    parse_args add "$@"
    load_fleet "$M_LEADER"
    resolve_repo "$M_REPO"
    is_sister_dir "$REPO_DIR" || fail "$REPO_DIR is not a sister (it lacks .git or .planning); adopt it first"

    local name=$REPO_NAME bus=$FC_BUS entry assign launcher="" preflight="" line out rc=0 skip logdir
    # A fleet whose config turns recall on starts her with the mod's gate set.
    local recall_arg=""
    [[ $FC_RECALL != on ]] || recall_arg=--recall
    entry=$(config_entry)
    # A scanned member that remove excluded: one write deletes the exclude line
    # and her disabled line, and the scan starts her again.
    fc_member_state "$FLEET_CONFIG" "$WORKSPACE" "$entry"
    scan_state
    if [[ $SCAN_KIND == excluded && $FC_STATE == disabled ]]; then
        if ((M_DRY)); then
            printf 'would config %s exclude and disabled lines deleted from %s: the scan starts her again (it scans %s)\n' "$name" "$FLEET_CONFIG" "$FC_DIR"
            return 0
        fi
        fc_remove_exclude "$FLEET_CONFIG" "$WORKSPACE" "$name" "$entry" || exit 1
        printf 'config %s exclude and disabled lines %s: the scan starts her again (it scans %s)\n' "$name" "$FC_RESULT" "$FC_DIR"
        return 0
    fi
    refuse_excluded

    if [[ -n $FC_MAP ]]; then
        [[ -f $FC_MAP ]] || fail "map file missing: $FC_MAP"
        map_scan "$FC_MAP" || fail "$FC_MAP: no table under a \"* Members\" heading"
    fi
    assign=$(find_tool DSMR_ASSIGN_BUS -r "$HOME/.claude/skills/fleet/assign-bus.sh" \
                 "$SELF_DIR/../skills/fleet/assign-bus.sh" "$CHECKOUT/skills/fleet/assign-bus.sh") ||
        fail "assign-bus.sh: $assign"
    # Neither the launcher nor the host check is needed when no tab opens.
    if ((M_LAUNCH)); then
        launcher=$(find_tool DSMR_START_SISTERS -x "$SELF_DIR/start-sisters.sh" "$CHECKOUT/scripts/start-sisters.sh") ||
            fail "start-sisters.sh: $launcher"
        if [[ ${DSMR_SKIP_PREFLIGHT:-0} != 1 ]]; then
            preflight=$(find_tool DSMR_PREFLIGHT -x "$SELF_DIR/preflight.sh" "$CHECKOUT/scripts/preflight.sh") ||
                fail "no host check: $preflight. DSMR_SKIP_PREFLIGHT=1 launches without one"
        fi
    fi

    if ((M_DRY)); then
        fc_member_state "$FLEET_CONFIG" "$WORKSPACE" "$entry"
        if [[ $SCAN_KIND == member ]]; then
            printf 'would config %s scanned: the scan of %s starts her, so no line is written\n' "$name" "$FC_DIR"
        else
            printf 'would config %s active (now %s) in %s\n' "$name" "$FC_STATE" "$FLEET_CONFIG"
        fi
        if [[ -n $FC_MAP ]]; then
            printf 'would map %s row in %s\n' "$name" "$FC_MAP"
        else
            printf 'would map %s none (the config has no map line)\n' "$name"
        fi
        printf 'would bus %s tag %s through %s\n' "$name" "$bus" "$assign"
        if ((!M_LAUNCH)); then
            printf 'would hostcheck %s none (--no-launch)\n' "$name"
        elif [[ -n $preflight ]]; then
            printf 'would hostcheck %s with %s\n' "$name" "$preflight"
        else
            printf 'would hostcheck %s skipped (DSMR_SKIP_PREFLIGHT=1)\n' "$name"
        fi
        if ((M_LAUNCH)); then
            printf 'would launch %s with %s%s\n' "$name" "$launcher" "${recall_arg:+ $recall_arg}"
        else
            printf 'would not launch %s (--no-launch)\n' "$name"
        fi
        return 0
    fi

    if [[ $SCAN_KIND == member ]]; then
        # A member line beside the scan is what sisters.sh refuses.
        printf 'config %s scanned: the scan of %s starts her, so no line is written\n' "$name" "$FC_DIR"
    else
        fc_set_member_state "$FLEET_CONFIG" "$WORKSPACE" "$entry" active || exit 1
        printf 'config %s %s\n' "$name" "$FC_RESULT"
    fi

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
        if [[ $SCAN_KIND == member ]]; then
            fail "$name: the bus tag was not set ($skip); nothing was launched. Fix that, then run add again: the scan names her and the map may already hold her"
        fi
        fail "$name: the bus tag was not set ($skip); nothing was launched. Fix that, then run add again: the config and map already hold her"
    fi
    if ((rc != 0)); then
        printf '%s\n' "$out" >&2
        fail "$name: assign-bus.sh exited $rc; nothing was launched"
    fi

    if ((!M_LAUNCH)); then
        printf 'hostcheck %s none (--no-launch)\n' "$name"
    elif [[ -z $preflight ]]; then
        printf 'hostcheck %s skipped (DSMR_SKIP_PREFLIGHT=1)\n' "$name"
    else
        "$preflight" --fleet-dir "$FC_DIR" --repo "$REPO_DIR" || fail "$name: the host check failed, so she was NOT started. Clear the items above, or set DSMR_SKIP_PREFLIGHT=1 to launch anyway"
        printf 'hostcheck %s ok\n' "$name"
    fi

    if ((!M_LAUNCH)); then
        printf 'launch %s none (--no-launch)\n' "$name"
        printf 'in the config, not started (--no-launch): %s on bus %s\n' "$name" "$bus"
        return 0
    fi
    logdir=${DSMR_BRINGUP_LOG_ROOT:-${XDG_STATE_HOME:-$HOME/.local/state}/dsmr-mcp/bringup}/$name-$(date -u +%Y%m%dT%H%M%SZ)
    mkdir -p -- "$logdir"
    (cd -- "$REPO_DIR" && "$launcher" --no-scan --extra "$REPO_DIR" --no-stagger --session-log "$logdir" ${recall_arg:+"$recall_arg"}) ||
        fail "$name: the launcher failed; see $logdir"
    printf 'launch %s ok (log %s)\n' "$name" "$logdir"
    printf 'started, not announced: %s on bus %s; she is up when RESUMED %s arrives\n' "$name" "$bus" "$name"
}

# map_remove FILE NAME: delete NAME's row from the Members table. Sets
# MAP_RESULT to removed or absent.
map_remove() {
    local rc=0
    fc_lock "$1" || return 1
    _map_remove_locked "$@" || rc=$?
    fc_unlock
    return "$rc"
}

_map_remove_locked() {
    local file=$1 name=$2 i n drop=' '
    local -a lines kept=()
    map_scan "$file" || {
        printf '%s: %s: no table under a "* Members" heading\n' "$PROG" "$file" >&2
        return 1
    }
    for i in "${!MAP_NAMES[@]}"; do
        [[ ${MAP_NAMES[i]} == "$name" ]] && drop+="${MAP_NAME_LINES[i]} "
    done
    if [[ $drop == ' ' ]]; then
        MAP_RESULT=absent
        return 0
    fi
    mapfile -t lines <"$file"
    fc_mktmp "$file" || return 1
    for i in "${!lines[@]}"; do
        n=$((i + 1))
        [[ $drop == *" $n "* ]] && continue
        kept+=("${lines[i]}")
    done
    if ! fc_write_lines "$FC_TMP" ${kept[@]+"${kept[@]}"}; then
        printf '%s: %s: cannot write the edited copy; the file is unchanged\n' "$PROG" "$file" >&2
        rm -f -- "$FC_TMP"
        return 1
    fi
    fc_replace "$file" "$FC_TMP" _map_validate "$((${#lines[@]} - ${#kept[@]}))" || return 1
    MAP_RESULT=removed
}

# The bus watcher. Its answers, recorded from the real binary, are one line
# per bus for park and reap ("parked bus=B", "reaped pid=N bus=B signal=S",
# "none bus=*", "survived ...", "foreign ...") and one line for check-live
# ("live ... parked=1", "dead ...").
WATCH=${DSMR_BUS_WATCH:-dsmr-bus-watch}

# envrc_allowed: fail unless REPO_DIR has no .envrc, or direnv's status text
# reports its "Found RC allowed N" as 0 (1 is not allowed, 2 denied), as
# preflight.sh reads it. Only the Found RC block is read: "Loaded RC" is the
# caller's own.
envrc_allowed() {
    local status n raw
    [[ -e $REPO_DIR/.envrc ]] || return 0
    status=$(cd -- "$REPO_DIR" && direnv status 2>/dev/null) ||
        fail "direnv status failed in $REPO_DIR, so her bus identity is unknown and nothing was changed"
    n=$(awk '/^Found RC allowed / { print $4; exit }' <<<"$status")
    case $n in
        0) return 0 ;;
        2) fail "direnv reports the .envrc of $REPO_DIR as denied, so her bus identity is unknown and nothing was changed; run direnv allow $REPO_DIR, then retry" ;;
        1) fail "direnv reports the .envrc of $REPO_DIR as not allowed, so her bus identity is unknown and nothing was changed; run direnv allow $REPO_DIR, then retry" ;;
    esac
    raw=$(grep -m1 '^Found RC' <<<"$status" || true)
    [[ -n $raw ]] || raw=$(tail -n 1 <<<"$status")
    fail "direnv status for $REPO_DIR names no allowed state (${raw:-no output}), so her bus identity is unknown and nothing was changed"
}

# resolve_identity: set AGENT and NAMESPACE to the identity her watcher runs
# under: the DSMR_BUS_AGENT her repository's environment gives (her directory
# name when it gives none) and her absolute directory.
AGENT='' NAMESPACE=''
resolve_identity() {
    local a='' errf rc=0 err line esc
    command -v direnv >/dev/null 2>&1 || fail "direnv not found; her bus identity cannot be read, so nothing was changed"
    errf=$(mktemp "${TMPDIR:-/tmp}/fleet-member-direnv.XXXXXX") || fail "cannot create a temporary file"
    fc_track "$errf"
    a=$(direnv exec "$REPO_DIR" printenv DSMR_BUS_AGENT 2>"$errf") || rc=$?
    esc=$(printf '\033')
    err=$(sed "s/${esc}\[[0-9;]*m//g" -- "$errf")
    # An allowed .envrc prints "direnv: loading ..." on stderr, and printenv
    # exits 1 with no output when the variable is unset: that is the directory
    # name. A blocked .envrc prints "direnv: error ..." and also exits 1, and
    # so does a failed load, whose error line comes last: read all of stderr.
    while IFS= read -r line; do
        # Anywhere in the line: direnv adds no newline before its error line.
        if [[ $line == *"direnv: error"* ]]; then
            fail "direnv could not load the environment of $REPO_DIR, so her bus identity is unknown and nothing was changed: ${line}; if the .envrc is blocked, run direnv allow $REPO_DIR, then retry"
        fi
    done <<<"$err"
    if ((rc != 0 && rc != 1)); then
        fail "direnv exited $rc reading the environment of $REPO_DIR, so her bus identity is unknown and nothing was changed${err:+: ${err##*$'\n'}}"
    fi
    # A denied .envrc exits 1 with nothing on stderr, the same as an unset
    # variable: only direnv's status tells them apart.
    envrc_allowed
    a=${a%%$'\n'*}
    [[ -n $a ]] || a=$REPO_NAME
    AGENT=$a
    NAMESPACE=$REPO_DIR/
}

# by_hand VERB: the command that does VERB for her identity by hand.
by_hand() {
    printf '%s %s --all-buses --agent %s --namespace %s' "$WATCH" "$1" "$AGENT" "$NAMESPACE"
}

# has_field LINE FIELD: succeed when a space-separated field of LINE equals
# FIELD. The watcher appends fields after parked=1, so position is not used.
has_field() {
    local f fields
    read -ra fields <<<"$1"
    for f in "${fields[@]}"; do
        [[ $f == "$2" ]] && return 0
    done
    return 1
}

cmd_remove() {
    parse_args remove "$@"
    load_fleet "$M_LEADER"
    resolve_repo "$M_REPO"
    local name=$REPO_NAME entry park_out live_out live line rc=0 buses='' none=0 how in_map=0
    entry=$(config_entry)
    fc_member_state "$FLEET_CONFIG" "$WORKSPACE" "$entry"
    scan_state
    if [[ -n $FC_MAP ]]; then
        [[ -f $FC_MAP ]] || fail "map file missing: $FC_MAP"
        map_scan "$FC_MAP" || fail "$FC_MAP: no table under a \"* Members\" heading"
        ! map_has_row "$name" || in_map=1
    fi
    # Members: a config line (active, or the disabled form a rerun finds), a
    # map row, or a repository the scan starts. An exclude line alone is not.
    if [[ $FC_STATE == absent && $SCAN_KIND != member ]] && ((!in_map)); then
        fail "$name is not a member of $M_LEADER (the config names no line for her, the map has no row for her, and the scan does not start her)"
    fi
    resolve_identity

    # Excluded and disabled: she was removed already, and nothing is written.
    local removed=0
    [[ $FC_STATE == disabled && $SCAN_KIND == excluded ]] && removed=1

    if ((M_DRY)); then
        if ((removed)); then
            printf 'would config %s already removed in %s\n' "$name" "$FLEET_CONFIG"
        else
            case $FC_STATE in
                active) printf 'would config %s disabled in %s\n' "$name" "$FLEET_CONFIG" ;;
                disabled) printf 'would config %s already disabled in %s\n' "$name" "$FLEET_CONFIG" ;;
            esac
            [[ $SCAN_KIND != member ]] || printf 'would config %s excluded from the scan of %s in %s\n' "$name" "$FC_DIR" "$FLEET_CONFIG"
        fi
        printf 'would park %s: %s --all-buses --agent %s --namespace %s\n' "$name" "$WATCH --park" "$AGENT" "$NAMESPACE"
        printf 'would check %s: %s --check-live --bus %s\n' "$name" "$WATCH" "$FC_BUS"
        return 0
    fi

    how='config line commented'
    if ((removed)); then
        printf 'config %s already removed\n' "$name"
        how='already removed'
    else
        if [[ $FC_STATE != absent ]]; then
            fc_set_member_state "$FLEET_CONFIG" "$WORKSPACE" "$entry" disabled || exit 1
            printf 'config %s %s\n' "$name" "$FC_RESULT"
        fi
        exclude_from_scan "$name" "$entry"
        if [[ $FC_STATE == absent ]]; then
            if [[ $SCAN_KIND == none ]]; then how='no config line to comment'; else how='excluded from the scan'; fi
        elif [[ $SCAN_KIND == member ]]; then
            how='excluded from the scan'
        fi
    fi

    park_out=$("$WATCH" --park --all-buses --agent "$AGENT" --namespace "$NAMESPACE" 2>&1) || rc=$?
    while IFS= read -r line; do
        case $line in
            "parked bus="*) buses+=${buses:+,}${line#parked bus=} ;;
            "none bus=*") none=1 ;;
        esac
        [[ -z $line ]] || printf 'park %s %s\n' "$name" "$line"
    done <<<"$park_out"
    live_out=$("$WATCH" --check-live --bus "$FC_BUS" --agent "$AGENT" --namespace "$NAMESPACE" 2>&1) || true
    live=${live_out%%$'\n'*}
    printf 'check %s %s\n' "$name" "$live"

    if [[ $live == "live "* ]] && has_field "$live" parked=1; then
        printf 'removed: %s (%s, watch parked on %s)\n' "$name" "$how" "${buses:-$FC_BUS}"
    elif ((none)) && [[ $live == "dead "* ]] && ! has_field "$live" parked=1; then
        printf 'removed: %s (%s, no watcher was running)\n' "$name" "$how"
    else
        printf '%s: %s: her config is changed (%s), but her watch is not parked: %s\n' "$PROG" "$name" "$how" "${live:-no answer from $WATCH}" >&2
        printf 'Run remove again to retry the park.\n' >&2
        printf 'Park it by hand, then check for parked=1: %s\n' "$(by_hand --park)" >&2
        exit 1
    fi
}

cmd_retire() {
    parse_args retire "$@"
    load_fleet "$M_LEADER"
    resolve_repo "$M_REPO"
    local name=$REPO_NAME entry reap_out line bad='' good=0 rc=0 in_map=0
    entry=$(config_entry)
    fc_member_state "$FLEET_CONFIG" "$WORKSPACE" "$entry"
    if [[ -n $FC_MAP ]]; then
        [[ -f $FC_MAP ]] || fail "map file missing: $FC_MAP"
        map_scan "$FC_MAP" || fail "$FC_MAP: no table under a \"* Members\" heading"
        ! map_has_row "$name" || in_map=1
    fi
    scan_state
    # An exclude line alone is not membership.
    if [[ $FC_STATE == absent && $SCAN_KIND != member ]] && ((!in_map)); then
        fail "$name is not a member of $M_LEADER (in neither $FLEET_CONFIG nor its map, and the scan does not start her); nothing retired"
    fi
    resolve_identity

    if ((M_DRY)); then
        printf 'would reap %s: %s --all-buses --agent %s --namespace %s\n' "$name" "$WATCH --reap" "$AGENT" "$NAMESPACE"
        printf 'would config %s absent (now %s) in %s\n' "$name" "$FC_STATE" "$FLEET_CONFIG"
        [[ $SCAN_KIND != member ]] || printf 'would config %s excluded from the scan of %s in %s\n' "$name" "$FC_DIR" "$FLEET_CONFIG"
        printf 'would map %s row removed from %s\n' "$name" "${FC_MAP:-no map}"
        return 0
    fi

    # The watcher goes first: a failed reap leaves the config and map as they
    # were, so running retire again repeats it.
    reap_out=$("$WATCH" --reap --all-buses --agent "$AGENT" --namespace "$NAMESPACE" 2>&1) || rc=$?
    while IFS= read -r line; do
        [[ -n $line ]] || continue
        printf 'reap %s %s\n' "$name" "$line"
        case $line in
            "reaped "*|"none "*) good=1 ;;
            *) bad=$line ;;
        esac
    done <<<"$reap_out"
    if [[ -n $bad ]] || ((!good || rc != 0)); then
        printf '%s: %s: her watch was not reaped (%s); her config line and map row are unchanged\n' "$PROG" "$name" "${bad:-${reap_out:-no answer from $WATCH}}" >&2
        printf 'Find what still runs for her and reap it by hand, or run retire again: %s\n' "$(by_hand --reap)" >&2
        exit 1
    fi

    if [[ $FC_STATE != absent ]]; then
        fc_set_member_state "$FLEET_CONFIG" "$WORKSPACE" "$entry" absent || exit 1
        printf 'config %s %s\n' "$name" "$FC_RESULT"
    fi
    exclude_from_scan "$name"
    if [[ -n $FC_MAP ]]; then
        map_remove "$FC_MAP" "$name" || exit 1
        if [[ $MAP_RESULT == removed ]]; then
            printf 'map %s row removed from %s\n' "$name" "$FC_MAP"
        else
            printf 'map %s not in %s\n' "$name" "$FC_MAP"
        fi
    else
        printf 'map %s none (the config has no map line)\n' "$name"
    fi
    printf 'retired: %s; disenroll her on bus %s (bus-roster, MCP) and close her tab\n' "$name" "$FC_BUS"
}

# collect_members: from the loaded config, set MEM_NAMES (names in the order
# config entries, disabled entries, scanned repositories), MEM_STATE (active,
# disabled, or scanned), MEM_PATH, and EXCL_NAMES and EXCL_PATH for the
# repositories of a scan that are excluded.
MEM_NAMES=() EXCL_NAMES=()
declare -A MEM_STATE=() MEM_PATH=() EXCL_PATH=() MEM_WORKTREE=()
UNRESOLVED=()
collect_members() {
    local i r d name x
    local -A excluded=()
    UNRESOLVED=()
    MEM_NAMES=()
    EXCL_NAMES=()
    MEM_WORKTREE=()
    MEM_STATE=()
    MEM_PATH=()
    EXCL_PATH=()
    for x in "${FC_EXCLUDES[@]}"; do excluded[$x]=1; done
    for i in "${!FC_ENTRIES[@]}"; do
        r=$(fc_resolve_entry "${FC_ENTRIES[i]}" "$WORKSPACE") || {
            printf '%s: %s:%s: %s\n' "$PROG" "$FLEET_CONFIG" "${FC_ENTRY_LINES[i]}" "$r" >&2
            exit 2
        }
        r=$(readlink -m -- "$r")
        name=${r##*/}
        MEM_NAMES+=("$name")
        MEM_STATE[$name]=active
        MEM_PATH[$name]=$r
        # A linked worktree has .git as a file; worktree-sister.sh adds its path
        # to the config and gives it no map row.
        if [[ ${FC_ENTRIES[i]} == /* && -f $r/.git ]]; then MEM_WORKTREE[$name]=1; fi
    done
    for i in "${!FC_DISABLED[@]}"; do
        r=$(fc_resolve_entry "${FC_DISABLED[i]}" "$WORKSPACE") || {
            printf '%s: %s:%s: %s\n' "$PROG" "$FLEET_CONFIG" "${FC_DISABLED_LINES[i]}" "$r" >&2
            exit 2
        }
        r=$(readlink -m -- "$r")
        name=${r##*/}
        [[ -z ${MEM_STATE[$name]-} ]] || continue
        # A one-token comment (#TODO) reads as a disabled member of a directory
        # that does not exist; it is reported apart, never as a member.
        if [[ ! -d $r ]]; then
            UNRESOLVED+=("${FC_DISABLED[i]}")
            continue
        fi
        MEM_NAMES+=("$name")
        MEM_STATE[$name]=disabled
        MEM_PATH[$name]=$r
    done
    if ((FC_SCAN)) && [[ -d $FC_DIR ]]; then
        for d in "$FC_DIR"/*/; do
            d=${d%/}
            is_sister_dir "$d" || continue
            name=${d##*/}
            if [[ -n ${excluded[$name]-} ]]; then
                # Excluded with a disabled-member line: listed once, as disabled.
                [[ -z ${MEM_STATE[$name]-} ]] || continue
                EXCL_NAMES+=("$name")
                EXCL_PATH[$name]=$d
            elif [[ -z ${MEM_STATE[$name]-} ]]; then
                MEM_NAMES+=("$name")
                MEM_STATE[$name]=scanned
                MEM_PATH[$name]=$d
            fi
        done
    fi
}

cmd_list() {
    parse_args list "$@"
    load_fleet "$M_LEADER"
    collect_members
    local n
    printf 'fleet %s from %s\n' "$M_LEADER" "$FLEET_CONFIG"
    printf 'dir %s\n' "$FC_DIR"
    printf 'scan %s\n' "$( ((FC_SCAN)) && echo yes || echo no )"
    for n in "${FC_EXCLUDES[@]}"; do printf 'exclude %s\n' "$n"; done
    printf 'stagger %s\n' "${FC_STAGGER:-default}"
    printf 'bus %s\n' "$FC_BUS"
    printf 'map %s\n' "${FC_MAP:-none}"
    printf 'owner %s\n' "${FC_OWNER:-none}"
    for n in "${MEM_NAMES[@]}"; do
        printf '%-9s %-24s %s\n' "${MEM_STATE[$n]}" "$n" "${MEM_PATH[$n]}"
    done
    for n in "${EXCL_NAMES[@]}"; do
        printf '%-9s %-24s %s\n' excluded "$n" "${EXCL_PATH[$n]}"
    done
    for n in "${UNRESOLVED[@]}"; do
        printf 'unresolvable-disabled %s\n' "$n"
    done
}

# cmd_check: compare the repositories named by the config, by the map's
# Members table, and by the host's registrations on the fleet's bus. Exit 1
# when they disagree or a map row cannot be read; not-registered is a note.
cmd_check() {
    parse_args check "$@"
    load_fleet "$M_LEADER"
    collect_members
    local n line id bus ns host_out compared=0 drift=0 have_map=0 row
    local -A in_map=() registered=()
    local -a lines_out=()

    if [[ -n $FC_MAP ]]; then
        [[ -f $FC_MAP ]] || { printf '%s: map file missing: %s\n' "$PROG" "$FC_MAP" >&2; exit 2; }
        map_scan "$FC_MAP" || { printf '%s: %s: no table under a "* Members" heading\n' "$PROG" "$FC_MAP" >&2; exit 2; }
        have_map=1
        for n in "${MAP_NAMES[@]}"; do in_map[$n]=1; done
    else
        printf 'note: %s has no map line; comparing the config with the host only\n' "$FLEET_CONFIG"
    fi

    host_out=$("$WATCH" --host-status 2>/dev/null) || true
    if [[ $host_out != *"service "* ]]; then
        printf 'note: no host status from %s; registrations not compared\n' "$WATCH"
    elif [[ $host_out == *"state=not-installed"* ]]; then
        printf 'note: the host service is not installed; registrations not compared\n'
    else
        compared=1
        while IFS= read -r line; do
            if [[ $line =~ ^registration[[:space:]]+id=([^[:space:]]+)[[:space:]]+bus=([^[:space:]]+) ]]; then
                id=${BASH_REMATCH[1]}
                bus=${BASH_REMATCH[2]}
                [[ $bus == "$FC_BUS" ]] || continue
                ns=${id%/*}
                registered[${ns##*/}]=1
            fi
        done <<<"$host_out"
    fi

    if ((have_map)); then
        for n in "${MEM_NAMES[@]}"; do
            [[ -n ${in_map[$n]-} || -n ${MEM_WORKTREE[$n]-} ]] || lines_out+=("only-config $n")
        done
        for n in "${MAP_NAMES[@]}"; do
            [[ -n ${MEM_STATE[$n]-} ]] || lines_out+=("only-map $n")
        done
    fi
    if ((compared)); then
        for n in "${!registered[@]}"; do
            [[ -z ${MEM_STATE[$n]-} && -z ${in_map[$n]-} ]] && lines_out+=("unlisted-registration $n")
        done
    fi
    for row in "${MAP_BAD[@]}"; do lines_out+=("unreadable-map-row $row"); done
    if ((${#lines_out[@]} > 0)); then
        drift=1
        printf '%s\n' "${lines_out[@]}" | LC_ALL=C sort -u
    fi
    if ((compared)); then
        for n in "${MEM_NAMES[@]}"; do
            [[ ${MEM_STATE[$n]} == active && -z ${registered[$n]-} ]] && printf 'not-registered %s\n' "$n"
        done
    fi
    for n in "${UNRESOLVED[@]}"; do printf 'unresolvable-disabled %s\n' "$n"; done
    if ((!drift)); then
        printf 'ok: no drift in fleet %s\n' "$M_LEADER"
    fi
    return "$drift"
}

sub=${1-}
case $sub in
    '') usage_error "name a subcommand" ;;
    -h|--help) usage; exit 0 ;;
    add) shift; cmd_add "$@" ;;
    remove) shift; cmd_remove "$@" ;;
    retire) shift; cmd_retire "$@" ;;
    list) shift; cmd_list "$@" ;;
    check) shift; cmd_check "$@" ;;
    *) usage_error "unknown subcommand: $sub" ;;
esac
