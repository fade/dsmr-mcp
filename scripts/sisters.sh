#!/usr/bin/env bash
#
# Start a fleet, named by the leader that holds it.
#
# The point of this wrapper is that each fleet's invocation lives in one place
# instead of being retyped from memory. Getting it wrong does not fail cleanly:
# the wrong --dir or a mistyped --extra brings up a partial fleet that looks
# like a whole one, and the missing sister is only noticed later by its silence.
#
#   sisters.sh <leader>          start that fleet
#   sisters.sh <leader> <any>    show what that would do, and do nothing
#   sisters.sh -h | --help       print usage
#   sisters.sh                   list the configured fleets, and do nothing
#
# Any argument after the leader means show-me. That is deliberate: this is the
# safety hatch, so it should never depend on spelling a particular flag
# correctly.
#
# Each fleet's members and settings (directory, scanning, exclusions, stagger, recall)
# come from its config file, LEADER.conf. scripts/fleet-config.sh holds the
# grammar, shared with the fleet membership scripts.
#
# The leader is required, never defaulted: picking a fleet by habit is the
# mistake a required leader rules out. A bare run lists the configured fleets
# and starts nothing.

set -euo pipefail

# This file is deployed onto PATH, so it cannot find the launcher by sitting
# next to it. The default names the checkout this script is maintained in;
# override it when running against a clone somewhere else.
LAUNCHER=${DSMR_START_SISTERS:-~/SourceCode/lisp/dsmr-mcp/scripts/start-sisters.sh}

# The host check runs before anything starts. A fleet brought up on a host that
# was never provisioned does not fail: it comes up healthy-looking and unable to
# act, and it took four agents measuring separately to notice. Set
# DSMR_SKIP_PREFLIGHT=1 to launch anyway; the hatch is here because a check that
# can block the only entry point must be one you can get past.
PREFLIGHT=${DSMR_PREFLIGHT:-~/SourceCode/lisp/dsmr-mcp/scripts/preflight.sh}

# Where each fleet's config is read from: one LEADER.conf per fleet.
WORKSPACE=${LISP_WORKSPACE:-$HOME/SourceCode/lisp}
WORKSPACE=${WORKSPACE%/}
FLEET_CONFIG_DIR=${DSMR_FLEET_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/dsmr-mcp/fleet}

# list_fleets: print the fleets that have a config file, one per line.
list_fleets() {
    local f found=0
    for f in "$FLEET_CONFIG_DIR"/*.conf; do
        [[ -f $f ]] || continue
        f=${f##*/}
        printf '  %s\n' "${f%.conf}"
        found=1
    done
    ((found)) || printf '  none yet\n'
}

usage() {
    cat <<USAGE_EOF
sisters.sh: name the fleet to start, by its leader.

  sisters.sh LEADER          start the fleet that LEADER.conf describes
  sisters.sh LEADER show     show what a run would do, and start nothing
  sisters.sh -h | --help     this text

Any second argument means show. Fleets configured in $FLEET_CONFIG_DIR:
$(list_fleets)

LEADER.conf holds one setting or one repository per line. A line of one field
is a member: a name under $WORKSPACE, an absolute path, or a ~/ path. A line of
two fields is a setting:

  dir PATH          the fleet directory (default $WORKSPACE)
  scan yes|no       also start every repository in dir (default no; needs dir)
  exclude NAME      leave NAME out of the scan (one line per name)
  stagger MIN-MAX   seconds between session starts
  bus TAG           the fleet's bus, for the membership scripts
  map PATH          the fleet's map file, for the membership scripts
  recall on|off     start each session with DSMR_RECALL=1 (default off)
  owner NAME        the GitHub account or organization for new repositories

A # starts a comment. A line "# member NAME" is a disabled member: it is left
out of the start, and stays a member of record. An older line holding only
#NAME is read the same way.
USAGE_EOF
}

leader=${1-}

case $leader in
    -h|--help)
        usage
        exit 0
        ;;
    '')
        usage >&2
        exit 1
        ;;
esac

if [[ ! $leader =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
    printf 'sisters.sh: not a fleet name: %s\n\n' "$leader" >&2
    usage >&2
    exit 1
fi

[[ $WORKSPACE == /* ]] || {
    printf 'sisters.sh: LISP_WORKSPACE must be an absolute path: %s\n' "$WORKSPACE" >&2
    exit 1
}

# The config grammar sits beside this script in a checkout and under
# ../lib/dsmr-mcp once installed.
self=$(readlink -f -- "${BASH_SOURCE[0]}")
selfdir=${self%/*}
fc_lib=
for cand in "$selfdir/fleet-config.sh" "$selfdir/../lib/dsmr-mcp/fleet-config.sh"; do
    if [[ -r $cand ]]; then fc_lib=$cand; break; fi
done
if [[ -z $fc_lib ]]; then
    printf 'sisters.sh: fleet-config.sh not found at %s or %s\n' "$selfdir/fleet-config.sh" "$selfdir/../lib/dsmr-mcp/fleet-config.sh" >&2
    printf 'Run make install-sisters to deploy it with this script.\n' >&2
    exit 1
fi
# shellcheck source=scripts/fleet-config.sh
source "$fc_lib"

# A directory the launcher accepts as a sister: .git, and .planning or a
# symlink at its name (a broken planning link still counts).
is_sister_dir() {
    [[ -e $1/.git ]] && [[ -e $1/.planning || -L $1/.planning ]]
}

# Read the fleet's config file as data (never sourced). Validation stops the run
# before the log directory, the host check, or the launcher.
FLEET_CONFIG=$FLEET_CONFIG_DIR/$leader.conf
if [[ ! -f $FLEET_CONFIG || ! -r $FLEET_CONFIG ]]; then
    printf 'sisters.sh: no config for fleet %s: %s is missing or unreadable\n' "$leader" "$FLEET_CONFIG" >&2
    printf 'Run make install-sisters to create it from the shipped example; sisters.sh --help shows the format.\n' >&2
    exit 1
fi

config_fail() {
    printf 'sisters.sh: %s:%s: %s\n' "$FLEET_CONFIG" "$1" "$2" >&2
    exit 1
}

# shellcheck disable=SC2034  # read by fc_read
FC_PROG=sisters.sh
fc_read "$FLEET_CONFIG" "$WORKSPACE" || exit 1

FLEET_DIR=$FC_DIR
SCAN_MEMBERS=$FC_SCAN
declare -A excluded=()
for x in "${FC_EXCLUDES[@]}"; do excluded[$x]=1; done

# Launcher arguments from the fleet's settings. Without a stagger line the
# launcher's own default applies.
args=()
((SCAN_MEMBERS)) || args+=(--no-scan)
if ((${#FC_EXCLUDES[@]} > 0)); then
    args+=(--exclude "$(IFS=,; printf '%s' "${FC_EXCLUDES[*]}")")
fi
[[ -z $FC_STAGGER ]] || args+=(--stagger "$FC_STAGGER")
[[ $FC_RECALL != on ]] || args+=(--recall)

# A scanning fleet's members are whatever sits in its directory, less the
# excluded names. They join the host-check list as absolute directories, so a
# scanned name is never resolved against the caller's working directory. The
# scan runs before the members are checked so an entry can be checked against it.
SCANNED_PATHS=()
declare -A scanned_name=()
if ((SCAN_MEMBERS)) && [[ -d $FLEET_DIR ]]; then
    for d in "$FLEET_DIR"/*/; do
        d=${d%/}
        [[ -z ${excluded[${d##*/}]-} ]] || continue
        is_sister_dir "$d" || continue
        SCANNED_PATHS+=("$d")
        scanned_name[${d##*/}]=1
    done
fi

MEMBERS=()
CONFIG_PATHS=()
CONFIG_NAMES=()
declare -A seen_line=()
for i in "${!FC_ENTRIES[@]}"; do
    entry=${FC_ENTRIES[i]}
    lineno=${FC_ENTRY_LINES[i]}
    resolved=$(fc_resolve_entry "$entry" "$WORKSPACE") || config_fail "$lineno" "$resolved"
    [[ -d $resolved ]] || config_fail "$lineno" "$entry: no such directory: $resolved"
    resolved=$(cd -- "$resolved" && pwd)
    [[ $resolved != *,* ]] || config_fail "$lineno" "$entry: contains a comma"
    name=${resolved##*/}
    [[ -n $name ]] || config_fail "$lineno" "$entry: resolves to $resolved, which names no sister"
    is_sister_dir "$resolved" || config_fail "$lineno" "$entry: not a sister: $resolved lacks .git or .planning"
    if [[ -n ${excluded[$name]-} ]]; then
        config_fail "$lineno" "$entry: $name is excluded from fleet $leader"
    fi
    [[ -z ${scanned_name[$name]-} ]] || config_fail "$lineno" "$entry: same sister as the scan of $FLEET_DIR ($name)"
    if [[ -n ${seen_line[$name]-} ]]; then
        config_fail "$lineno" "$entry: same sister as line ${seen_line[$name]} ($name)"
    fi
    seen_line[$name]=$lineno
    CONFIG_PATHS+=("$resolved")
    CONFIG_NAMES+=("$name")
done

if ((SCAN_MEMBERS == 0 && ${#CONFIG_PATHS[@]} == 0)); then
    printf 'sisters.sh: %s names no repositories, and fleet %s does not scan its directory\n' "$FLEET_CONFIG" "$leader" >&2
    exit 1
fi

if [[ -z ${seen_line[$leader]-} && -z ${scanned_name[$leader]-} ]]; then
    printf 'sisters.sh: %s does not name the leader %s, and the scan of %s does not find it\n' "$FLEET_CONFIG" "$leader" "$FLEET_DIR" >&2
    printf 'Add %s to the file; a fleet without its leader reads as quiet, not unheard.\n' "$leader" >&2
    # A config written before the settings moved into it holds members only,
    # and its fleet would start without its directory or its scan.
    if ((FC_DIRECTIVE_COUNT == 0)); then
        example=${LAUNCHER%/*}/../config/fleet/$leader.conf.example
        if [[ -f $example ]]; then
            example=$(cd -- "${example%/*}" && pwd)/$leader.conf.example
        else
            example="config/fleet/$leader.conf.example in the dsmr-mcp checkout"
        fi
        printf '%s holds no setting: if the leader lives in the fleet directory, the dir directive naming it is missing. Copy the settings from %s.\n' "$FLEET_CONFIG" "$example" >&2
    fi
    exit 1
fi

# The launcher's --extra and the host check's --repo list come from the same
# resolved paths, so the host check consents to the .envrc of exactly the
# repositories the launcher starts.
if ((${#CONFIG_PATHS[@]} > 0)); then
    extra_list=$(IFS=,; printf '%s' "${CONFIG_PATHS[*]}")
    args+=(--extra "$extra_list")
    MEMBERS=("${CONFIG_PATHS[@]}")
fi

# Naming the leader on the command line makes it an assertion, so a leader the
# filters exclude is an error rather than a note. A fleet coming up with no
# leader is the failure worth being loud about: every sister reports into
# nothing and reads as quiet rather than unheard.
args+=(--leader "$leader")

[[ -x $LAUNCHER ]] || { printf 'sisters.sh: launcher missing or not executable: %s\n' "$LAUNCHER" >&2; exit 1; }
[[ -d $FLEET_DIR ]] || { printf 'sisters.sh: fleet directory missing: %s\n' "$FLEET_DIR" >&2; exit 1; }

if (($# > 1)); then
    args+=(--dry-run)
    printf 'sisters.sh: DRY RUN of fleet %s, nothing will be started\n\n' "$leader"
fi

if ((${#SCANNED_PATHS[@]} > 0)); then MEMBERS+=("${SCANNED_PATHS[@]}"); fi

# A real start is recorded: this script's own output, host check included, goes
# to sisters.log, and each session's terminal is recorded beside it from its
# first byte. A session that prints an error and then clears the screen leaves
# nothing behind otherwise. A dry run starts nothing and records nothing.
#
# Each run gets its own directory and only the newest KEEP of them are kept per
# fleet, because a session is recorded for as long as it runs.
if (($# == 1)); then
    LOG_ROOT=${DSMR_BRINGUP_LOG_ROOT:-${XDG_STATE_HOME:-$HOME/.local/state}/dsmr-mcp/bringup}
    LOG_DIR=$LOG_ROOT/$leader-$(date -u +%Y%m%dT%H%M%SZ)
    mkdir -p -- "$LOG_DIR"
    KEEP=${DSMR_BRINGUP_LOG_KEEP:-10}
    find "$LOG_ROOT" -mindepth 1 -maxdepth 1 -type d -name "$leader-*" -print0 |
        sort -z -r | tail -z -n +"$((KEEP + 1))" | xargs -0 -r rm -rf --
    exec > >(tee -a "$LOG_DIR/sisters.log") 2>&1
    printf 'sisters.sh: recording this bring-up in %s\n\n' "$LOG_DIR"
    args+=(--session-log "$LOG_DIR")
fi

printf 'sisters.sh: members of fleet %s from %s\n' "$leader" "$FLEET_CONFIG"
for i in "${!CONFIG_PATHS[@]}"; do
    printf '  %-24s %s\n' "${CONFIG_NAMES[i]}" "${CONFIG_PATHS[i]}"
done
if ((SCAN_MEMBERS)); then
    if ((${#FC_EXCLUDES[@]} > 0)); then
        printf 'sisters.sh: and every repository in %s except %s\n' "$FLEET_DIR" "${FC_EXCLUDES[*]}"
    else
        printf 'sisters.sh: and every repository in %s\n' "$FLEET_DIR"
    fi
    for d in "${SCANNED_PATHS[@]}"; do
        printf '  %-24s %s\n' "${d##*/}" "$d"
    done
fi
printf '\n'

if [[ -x $PREFLIGHT && ${DSMR_SKIP_PREFLIGHT:-0} != 1 ]]; then
    preflight_args=(--fleet-dir "$FLEET_DIR")
    for n in "${MEMBERS[@]}"; do preflight_args+=(--repo "$n"); done
    # A dry run inspects and never changes anything, host included.
    (($# > 1)) && preflight_args+=(--check-only)
    if ! "$PREFLIGHT" "${preflight_args[@]}"; then
        printf '\nsisters.sh: host check failed, so fleet %s was NOT started.\n' "$leader" >&2
        printf 'Clear the items above, or set DSMR_SKIP_PREFLIGHT=1 to launch anyway.\n' >&2
        exit 1
    fi
    printf '\n'
elif [[ ${DSMR_SKIP_PREFLIGHT:-0} == 1 ]]; then
    printf 'sisters.sh: host check SKIPPED by DSMR_SKIP_PREFLIGHT=1\n\n' >&2
else
    printf 'sisters.sh: no host check at %s; starting unchecked\n\n' "$PREFLIGHT" >&2
fi

cd -- "$FLEET_DIR"
# The launcher exits 1 when it stops early; keep going so the reminder below
# still prints, then exit with its status.
launcher_rc=0
"$LAUNCHER" "${args[@]}" || launcher_rc=$?

# Reached on a real start, also after the launcher stopped early. The launcher
# reports skips in one line among many, and a skipped repository is a sister
# that did not start, so say it again here where it is the last thing on screen.
if (($# == 1)); then
    printf '\nRead the lines above for "skip": a skipped repository did NOT start.\n'
    printf 'Then confirm the fleet by rollcall, not by counting tabs.\n'
    printf '\nThis bring-up is recorded in %s\n' "$LOG_DIR"
    printf 'Replay a session with: scriptreplay -T NAME.timing NAME.typescript\n'
fi
exit "$launcher_rc"
