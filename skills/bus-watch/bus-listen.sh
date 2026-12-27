#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# bus-listen.sh - keep an agent session reachable on its coordination buses.
#
# Usage: bus-listen.sh VERB [--bus B]... [--leader] [--agent NAME] [--namespace ROOT/]
#
#   up      Arm a watcher on each bus, prove each one, and record the buses
#           armed, then print the listen and check lines to run. Exit 0 when
#           every bus is right, else 1.
#   listen  Wait for something the session must act on, then print it with the
#           next command. Run it in the background. It checks every bus that
#           up recorded when it starts and after each quiet hour. A quiet
#           hour, a routine line in the host's log, and a watcher it could
#           restart or renew print nothing. Exit 0 with mail or a host line to
#           act on, when a bus was parked or left, when a newer listen, a park,
#           or a leave ends it, and when its session ends. Exit 1 on an answer
#           it cannot read, a bus it cannot hear, or a lock held by a process
#           other than the session's own Stop hook. A stale heartbeat, or a bus with
#           no watcher while another is watched, is said once. Exit 143 on a
#           signal.
#   check   Print one word per bus saying whether the agent can hear, and the
#           fix. Exit 0 when nothing needs doing, 1 on any other word.
#   park    Stop listen, mark the silence as intended, and keep the watchers.
#           Exit 1 when a mark was not written or nothing is watched.
#   leave   Stop listen and the watchers, on leaving the fleet or one bus. Exit
#           1 when a watcher survives. While a bus is still watched, print the
#           listen line.
#
# A usage error, a missing binary, or an identity that does not resolve exits
# 2 on any verb.
#
# The agent is the one whose tree the session runs in: the git top level of the
# session's directory, and the DSMR_BUS_AGENT its .envrc sets, else the
# directory's name. up and listen register the caller's own session whatever
# --agent says; check is the verb for another agent.
#
# Environment (all but the first in whole seconds, 1 or more):
#   DSMR_BUS_WATCH                  the watcher binary (~/.local/bin/dsmr-bus-watch)
#   DSMR_BUS_LISTEN_WAKE_SECONDS    how long one wait lasts before it is renewed (3300)
#   DSMR_BUS_LISTEN_SETTLE_SECONDS  how long a stopped watcher may take to come back (15)
#   DSMR_BUS_LISTEN_PROVE_SECONDS   how long a new watcher or listener may take to show (5)
#   DSMR_BUS_LISTEN_CALL_SECONDS    how long any other call of the watcher may take (60)
#   DSMR_BUS_LISTEN_REPAIR_SECONDS  the span in which a fourth repair of one bus is refused (3600)

set -uo pipefail
export LC_ALL=C

readonly BACKGROUND='run_in_background: true, timeout: 7200000'
readonly REDEPLOY='make deploy REF=<sha>'

die() { printf 'bus-listen.sh: %s\n' "$1" >&2; exit 2; }

usage() {
    cat <<'USAGE'
Usage: bus-listen.sh VERB [--bus B]... [--leader] [--agent NAME] [--namespace ROOT/]

  up      arm a watcher on each bus, prove it, and print the next two lines to run
  listen  wait for mail; run it in the background, as up prints it
  check   say in one word per bus whether the agent can hear, and the fix
  park    mark the silence as intended; the watchers keep running
  leave   stop the watchers, on leaving the fleet

  --bus B          a bus to use (up, check, leave); `default` is the shared bus
  --leader         also the `leaders` bus and the host checks (up, listen, check)
  --agent NAME     the agent, when it is not the one this tree names
  --namespace ROOT/  its repository root
USAGE
}

if ((BASH_VERSINFO[0] * 100 + BASH_VERSINFO[1] < 501)); then
    die "bash 5.1 or later is required; this is $BASH_VERSION"
fi

# ----------------------------------------------------------------- arguments

VERB=${1:-}
case $VERB in
    up | listen | check | park | leave) shift ;;
    -h | --help) usage; exit 0 ;;
    '') usage >&2; exit 2 ;;
    *) die "unknown verb: $VERB; see --help" ;;
esac

LEADER=0
FLAG_AGENT=''
FLAG_NAMESPACE=''
FLAG_BUSES=()
while (($#)); do
    case $1 in
        --leader) LEADER=1; shift ;;
        --bus | --agent | --namespace)
            [[ -n ${2:-} ]] || die "$1 needs a value"
            case $1 in
                --bus) FLAG_BUSES+=("$2") ;;
                --agent) FLAG_AGENT=$2 ;;
                --namespace) FLAG_NAMESPACE=$2 ;;
            esac
            shift 2
            ;;
        -h | --help) usage; exit 0 ;;
        *) die "unknown argument: $1; see --help" ;;
    esac
done
if ((${#FLAG_BUSES[@]})); then
    case $VERB in
        listen | park) die "$VERB takes no --bus: it covers every bus that up armed" ;;
    esac
fi
if [[ -n $FLAG_NAMESPACE && $FLAG_NAMESPACE != /* ]]; then
    die "--namespace needs an absolute path: $FLAG_NAMESPACE"
fi

WATCH=${DSMR_BUS_WATCH:-$HOME/.local/bin/dsmr-bus-watch}
[[ -x $WATCH ]] || die "$WATCH is not executable; the leader runs $REDEPLOY"

# seconds VARIABLE DEFAULT: its value, checked.
seconds() {
    local value=${!1:-$2}
    [[ $value =~ ^[1-9][0-9]{0,8}$ ]] || die "$1 must be a whole number of seconds, 1 or more: $value"
    printf '%s' "$value"
}
WAKE_SECONDS=$(seconds DSMR_BUS_LISTEN_WAKE_SECONDS 3300) || exit 2
SETTLE_SECONDS=$(seconds DSMR_BUS_LISTEN_SETTLE_SECONDS 15) || exit 2
PROVE_SECONDS=$(seconds DSMR_BUS_LISTEN_PROVE_SECONDS 5) || exit 2
CALL_SECONDS=$(seconds DSMR_BUS_LISTEN_CALL_SECONDS 60) || exit 2
REPAIR_SECONDS=$(seconds DSMR_BUS_LISTEN_REPAIR_SECONDS 3600) || exit 2
# A watcher that is still starting can hang on SIGTERM. timeout has to kill it
# before stop_children kills timeout, which would leave the watcher behind.
readonly KILL_AFTER=1
# Every call of the watcher runs under this limit; a hung one counts as failed.
LIMIT=(timeout --kill-after="$KILL_AFTER" "$CALL_SECONDS")

STATE=${XDG_STATE_HOME:-$HOME/.local/state}/dsmr-mcp
SESSION=''
if [[ ${CLAUDE_PID:-} =~ ^[1-9][0-9]*$ && -d /proc/$CLAUDE_PID ]]; then
    SESSION=$CLAUDE_PID
fi

# ------------------------------------------------------------------ identity

# tree_root DIR: the git top level holding DIR, else DIR itself resolved.
tree_root() {
    env -u GIT_DIR -u GIT_WORK_TREE git -C "$1" rev-parse --show-toplevel 2>/dev/null \
        || (cd "$1" && pwd -P)
}

# envrc_value ROOT VARIABLE: what the last assignment in ROOT/.envrc gives it,
# read as text and never run: a literal, or the default in ${...:-default}. A
# value the shell would have to compute prints nothing.
envrc_value() {
    local line value='' plain='^[[:space:]]*(export[[:space:]]+)?'"$2"'=(.*)$'
    # shellcheck disable=SC2016  # a pattern for the literal text ${NAME:-word}
    local fallback='^"?\$\{[A-Za-z_][A-Za-z0-9_]*:?-([^}$`]*)\}"?([[:space:];].*)?$'
    [[ -r $1/.envrc ]] || return 0
    while IFS= read -r line || [[ -n $line ]]; do
        if [[ $line =~ $plain ]]; then value=${BASH_REMATCH[2]}; fi
    done <"$1/.envrc"
    if [[ $value =~ $fallback ]]; then
        value=${BASH_REMATCH[1]}
    elif [[ $value == *['$`']* ]]; then
        return 0
    else
        case $value in
            \"*) value=${value#\"}; value=${value%%\"*} ;;
            \'*) value=${value#\'}; value=${value%%\'*} ;;
            *) value=${value%%[[:space:];]*} ;;
        esac
    fi
    printf '%s' "$value"
}

# tree_name ROOT: the agent name ROOT stands for.
tree_name() {
    local name
    name=$(envrc_value "$1" DSMR_BUS_AGENT)
    printf '%s' "${name:-${1##*/}}"
}

START_DIR=$PWD
if [[ -n $SESSION ]]; then
    session_dir=$(readlink "/proc/$SESSION/cwd" 2>/dev/null)
    if [[ -n $session_dir && -d $session_dir ]]; then START_DIR=$session_dir; fi
fi
TREE=$(tree_root "$START_DIR")
TREE_NAME=$(tree_name "$TREE")
ROOT=${TREE%/}/
if [[ -n $FLAG_NAMESPACE ]]; then ROOT=${FLAG_NAMESPACE%/}/; fi
NAME=${FLAG_AGENT:-$(tree_name "${ROOT%/}")}
if [[ -z $NAME ]]; then
    die "no identity: $ROOT names no agent; pass --agent and --namespace"
fi
OWN=0
if [[ $NAME == "$TREE_NAME" && $ROOT == "${TREE%/}/" ]]; then OWN=1; fi
ID=(--agent "$NAME" --namespace "$ROOT")

ENV_AGENT=${DSMR_BUS_AGENT:-}
if [[ $ENV_AGENT == "$NAME" && -n ${DSMR_BUS_SELECTOR+set} ]]; then
    OWN_BUS=$DSMR_BUS_SELECTOR
else
    OWN_BUS=$(envrc_value "${ROOT%/}" DSMR_BUS_SELECTOR)
fi
OWN_BUS=${OWN_BUS:-default}
# The binary falls back to this name when no --bus is given, and the shared bus
# can only be asked for by giving none.
unset DSMR_BUS_SELECTOR

# add_bus BUS: put BUS on the list once.
BUSES=()
add_bus() {
    local b
    for b in "${BUSES[@]}"; do [[ $b != "$1" ]] || return 0; done
    BUSES+=("$1")
}
if ((${#FLAG_BUSES[@]})); then
    for flagged in "${FLAG_BUSES[@]}"; do add_bus "$flagged"; done
else
    add_bus "$OWN_BUS"
fi
if ((LEADER)); then add_bus leaders; fi

# own_pid_files: print, for every pid file of this identity, its bus, a tab, and
# its path. The file holds the pid and then the full id; its name is
# <bus>--<agent>--<hash>.
name_token=${NAME//[[:space:],=]/_}
FULL_ID=$ROOT$NAME
while [[ $FULL_ID == *//* ]]; do FULL_ID=${FULL_ID//\/\//\/}; done
own_pid_files() {
    local file stem recorded
    for file in "$STATE"/watch/*.pid; do
        [[ -f $file ]] || continue
        recorded=$(sed -n 2p "$file" 2>/dev/null)
        while [[ $recorded == *//* ]]; do recorded=${recorded//\/\//\/}; done
        [[ $recorded == "$FULL_ID" ]] || continue
        stem=${file##*/}
        stem=${stem%.pid}
        if [[ $stem =~ ^(.*)--[0-9a-f]{8}$ ]]; then stem=${BASH_REMATCH[1]}; fi
        [[ $stem == *"--$name_token" ]] || continue
        printf '%s\t%s\n' "${stem%"--$name_token"}" "$file"
    done
}
# pid_files: every bus this identity has a pid file on, one per line.
pid_files() { own_pid_files | cut -f 1 | sort -u; }
has_pid_file() { [[ $'\n'$(pid_files)$'\n' == *$'\n'"$1"$'\n'* ]]; }
# pid_path BUS: the path of the pid file for BUS.
pid_path() {
    local bus path
    while IFS=$'\t' read -r bus path; do
        if [[ $bus == "$1" ]]; then printf '%s' "$path"; return 0; fi
    done < <(own_pid_files)
    return 1
}

# The record names the one listen that serves this identity, and the buses
# file beside it the buses that up armed, one per line.
RECORD_DIR=$STATE/listen
RECORD=$RECORD_DIR/$name_token--$(printf '%s' "$ROOT$NAME" | cksum | cut -d ' ' -f 1)
BUSES_FILE=$RECORD.buses

# read_armed: set ARMED to the buses up recorded; false when there is no record.
read_armed() {
    ARMED=()
    [[ -f $BUSES_FILE ]] || return 1
    local line
    while IFS= read -r line; do
        if [[ -n $line ]]; then ARMED+=("$line"); fi
    done <"$BUSES_FILE"
}
# write_armed BUS...: record BUS... as the buses up armed, or remove the record.
write_armed() {
    if (($# == 0)); then rm -f "$BUSES_FILE"; return 0; fi
    mkdir -p "$RECORD_DIR" && printf '%s\n' "$@" >"$BUSES_FILE.$$" && mv -f "$BUSES_FILE.$$" "$BUSES_FILE"
}

# ------------------------------------------------------------------- printing

# Printed commands name this script by the path it was started with, because
# that literal text is what a permission rule matches.
self_path=${BASH_SOURCE[0]}
if [[ $self_path != /* ]]; then self_path=$(cd "$(dirname "$self_path")" && pwd)/${self_path##*/}; fi
if [[ $self_path == "$HOME"/* ]]; then
    # shellcheck disable=SC2088  # printed text, for the reader's shell to expand
    printf -v SELF '%s%q' '~/' "${self_path#"$HOME"/}"
else
    printf -v SELF '%q' "$self_path"
fi
printf -v ID_TEXT -- '--agent %q --namespace %q' "$NAME" "$ROOT"
LEADER_TEXT=''
if ((LEADER)); then LEADER_TEXT=' --leader'; fi
LISTEN_LINE="$SELF listen$LEADER_TEXT $ID_TEXT"

# up_line [BUS]: the command that arms BUS, or every bus.
up_line() {
    local bus=''
    if (($#)); then printf -v bus -- ' --bus %q' "$1"; fi
    printf '%s up%s%s %s' "$SELF" "$LEADER_TEXT" "$bus" "$ID_TEXT"
}

# joined SEPARATOR ITEM...
joined() {
    local separator=$1 text=$2 item
    shift 2
    for item; do text+=$separator$item; done
    printf '%s' "$text"
}

# bus_words BUS: BUS as a drain instruction names it.
bus_words() {
    if [[ $1 == default ]]; then printf 'the shared bus (no bus argument)'; else printf 'bus "%s"' "$1"; fi
}

# plain: stdin with its control characters removed. Another agent or the host
# wrote the text, and it is about to be shown in a session.
plain() { tr -d '\000-\010\013-\037\177'; }

# ---------------------------------------------------------------- the watcher

TMP=$(mktemp -d "${TMPDIR:-/tmp}/bus-listen.XXXXXX") || die "cannot create a temporary directory"
trap 'rm -rf "$TMP"' EXIT

# ask ARGUMENT...: run the watcher and set ANSWER (its stdout), ANSWER_RC, and
# ANSWER_ERR (the first line of its stderr). It runs as a child that this
# shell waits for, so a signal is handled while it runs.
ask() {
    "${LIMIT[@]}" "$WATCH" "$@" >"$TMP/ask.out" 2>"$TMP/ask.err" </dev/null &
    wait "$!"
    ANSWER_RC=$?
    ANSWER=$(plain <"$TMP/ask.out")
    ANSWER_ERR=$(head -n 1 "$TMP/ask.err" | plain)
}

# failure VERB RC OUTPUT: say how a call of the watcher failed.
failure() {
    if (($2 == 124 || $2 == 137)); then
        printf -- '--%s did not answer within %s s' "$1" "$CALL_SECONDS"
    else
        printf -- '--%s exited %s: %s' "$1" "$2" "${3:-no message}"
    fi
}

# allow SECONDS sets a deadline, and time_is_up says whether it has passed.
allow() { DEADLINE=$((${EPOCHREALTIME/./} + $1 * 1000000)); }
time_is_up() { ((${EPOCHREALTIME/./} >= DEADLINE)); }

# on_bus BUS: set ON to the arguments that choose BUS.
on_bus() { if [[ $1 == default ]]; then ON=(); else ON=(--bus "$1"); fi; }

# probe BUS: ask for its liveness and set F_STATE (live, stale, or dead),
# F_BUS, F_READERS, F_PID, F_PARKED, F_DEAF, and F_VERBS_ABSENT from the
# answer, empty where a field is missing.
probe() {
    on_bus "$1"
    ask --check-live "${ON[@]}" "${ID[@]}"
    F_STATE='' F_BUS='' F_READERS='' F_PID='' F_PARKED='' F_DEAF='' F_VERBS_ABSENT=''
    case $ANSWER in
        'live '* | 'stale '* | 'dead '*) F_STATE=${ANSWER%% *} ;;
    esac
    local field
    for field in $ANSWER; do
        case $field in
            bus=*) F_BUS=${field#*=} ;;
            readers=*) F_READERS=${field#*=} ;;
            pid=*) F_PID=${field#*=} ;;
            parked=1) F_PARKED=1 ;;
            deaf=*) F_DEAF=${field#*=} ;;
            verbs=absent) F_VERBS_ABSENT=1 ;;
        esac
    done
}

# ------------------------------------------------------------------------- up

# armed_right BUS: true when the last probe shows a live, unmarked watch on BUS.
armed_right() {
    [[ $ANSWER == 'live '* && $F_BUS == "$1" && -n $F_READERS && -z $F_PARKED ]]
}

# prove BUS: set WHY to nothing when BUS is armed and the probe can also say no,
# else to the reason and the fix.
prove() {
    local bus=$1
    WHY=''
    allow "$PROVE_SECONDS"
    while probe "$bus"; ! armed_right "$bus"; do
        if time_is_up; then break; fi
        sleep 0.2
    done
    if ! armed_right "$bus"; then
        if [[ -z $F_BUS || -z $F_READERS ]]; then
            WHY="dsmr-bus-watch is too old to answer. The leader runs $REDEPLOY, then run: $(up_line "$bus")"
        elif [[ $F_BUS != "$bus" ]]; then
            WHY="the watch answers for $F_BUS. The leader runs $REDEPLOY, then run: $(up_line "$bus")"
        elif [[ -n $F_PARKED ]]; then
            WHY="the park mark is still set. Run once: $(up_line "$bus"). If it repeats, report it."
        else
            WHY="no live watcher after ${PROVE_SECONDS} s ($ANSWER). Run once: $(up_line "$bus"). If it repeats, report it."
        fi
        return
    fi
    local pid=$F_PID deaf=$F_DEAF verbs=$F_VERBS_ABSENT
    on_bus "$bus"
    ask --check-live "${ON[@]}" --agent "$NAME" --namespace /nonexistent/
    if [[ $ANSWER != 'dead '* ]]; then
        WHY="the probe for an agent that does not exist answered \"$ANSWER\", so it proves nothing. Report it."
    fi
    F_PID=$pid F_DEAF=$deaf F_VERBS_ABSENT=$verbs
}

# session_bus: the bus the session's own tools speak on, from its environment.
# No other variable is kept.
session_bus() {
    local entry
    [[ -r /proc/$SESSION/environ ]] || return 1
    while IFS= read -r -d '' entry; do
        case $entry in
            DSMR_BUS_SELECTOR=?*) printf '%s' "${entry#*=}"; return 0 ;;
        esac
    done 2>/dev/null <"/proc/$SESSION/environ"
    printf 'default'
}

cmd_up() {
    local bus right=() failed=() notes=() detach_failed line service='' service_pid='' memory='' old=0 no_verbs=0
    local -A why=() pid_of=() host_line=()

    if [[ -n $ENV_AGENT && $ENV_AGENT != "$NAME" ]]; then
        notes+=("the environment says $ENV_AGENT, this tree is $NAME: using $NAME. Start sessions from this directory.")
    fi
    if ((!OWN)); then
        notes+=("this registers your own session as $NAME at $ROOT. To look at another agent, use check.")
    fi

    for bus in "${BUSES[@]}"; do
        on_bus "$bus"
        ask --detach --poll-ms 250 "${ON[@]}" "${ID[@]}"
        detach_failed=''
        if ((ANSWER_RC == 64)); then
            detach_failed='the name is refused: at most 32 of A-Z a-z 0-9 - _ . and not a reserved name. Fix the name; do not shorten it to fit.'
        elif ((ANSWER_RC != 0)); then
            detach_failed="--detach exited $ANSWER_RC: ${ANSWER_ERR:-no message}. Report it."
        fi
        if [[ -n $detach_failed ]]; then why[$bus]=$detach_failed; fi
    done
    for bus in "${BUSES[@]}"; do
        if [[ -z ${why[$bus]:-} ]]; then
            prove "$bus"
            if [[ -n $WHY ]]; then why[$bus]=$WHY; fi
        fi
        if [[ -n ${why[$bus]:-} ]]; then
            failed+=("$bus: ${why[$bus]}")
            continue
        fi
        right+=("$bus")
        forget_gone "$bus"
        pid_of[$bus]=$F_PID
        if [[ -n $F_DEAF ]]; then notes+=("mail has waited on $bus: drain it first."); fi
        if [[ -n $F_VERBS_ABSENT ]]; then no_verbs=1; fi
    done
    if ((no_verbs)); then
        notes+=("no bus tools in this session: do not start listen. Write BLOCKED.md (the operator runs /mcp here or restarts the session), then run: $SELF park $ID_TEXT")
    fi

    if [[ -n $SESSION ]] && line=$(session_bus | plain) && [[ -n $line ]]; then
        local spoken=0
        for bus in "${BUSES[@]}"; do if [[ $bus == "$line" ]]; then spoken=1; fi; done
        if ((!spoken)); then
            notes+=("this session's bus tools speak on $line, not on $(joined ' or ' "${BUSES[@]}"): run direnv allow, then restart the session or run /mcp.")
        fi
    fi
    while IFS= read -r bus; do
        if [[ -z $bus || " ${BUSES[*]} " == *" $bus "* ]]; then continue; fi
        printf -v line '%q' "$bus"
        notes+=("also watched: $bus. If you did not join it, run: $SELF leave --bus $line $ID_TEXT")
    done < <(pid_files)

    ask --host-status
    while IFS= read -r line; do
        case $line in
            'service state='*)
                service=${line#service state=}; service=${service%% *}
                service_pid=${line#* pid=}; service_pid=${service_pid%% *}
                ;;
            'memory state='*) memory=${line#memory state=}; memory=${memory%% *} ;;
            'bus '*) bus=${line#bus }; host_line[${bus%% *}]=$line ;;
        esac
    done <<<"$ANSWER"
    if [[ $service == alive ]]; then
        for bus in "${right[@]}"; do
            if [[ ${pid_of[$bus]} != "$service_pid" ]]; then old=1; fi
        done
    fi
    if ((old)); then
        notes+=("an old dsmr-bus-watch armed this: the leader runs $REDEPLOY. You are heard meanwhile.")
    fi
    if ((LEADER)); then
        case $service in
            not-installed) notes+=("no host bus service here: listen hears mail only.") ;;
            stale | stopped) notes+=("the host bus service is $service: put it in the footer. Restarting it is the operator's call.") ;;
        esac
        if [[ $memory == pressure ]]; then
            notes+=("the host is short of memory: put it in the footer until --host-status stops saying so.")
        fi
        for bus in "${right[@]}"; do
            [[ ${host_line[$bus]:-} == *' owner=client '* ]] || continue
            on_bus "$bus"
            ask --host-restore "${ON[@]}"
            if ((ANSWER_RC != 0)); then
                failed+=("$bus: a client still serves it (${ANSWER:-$ANSWER_ERR}). Put it in the footer; you are heard meanwhile.")
                continue
            fi
            prove "$bus"
            if [[ -n $WHY ]]; then
                failed+=("$bus: $WHY")
            else
                notes+=("$bus was served by a client and is back with the host service.")
            fi
        done
    fi

    if ((${#right[@]})); then
        # listen checks these, and those of an earlier up that are still watched.
        local keep=("${right[@]}") path
        if read_armed; then
            for bus in "${ARMED[@]}"; do
                [[ " ${keep[*]} " != *" $bus "* ]] || continue
                # Only leave drops a bus: a watch that has gone must still be reported.
                keep+=("$bus")
                if [[ " ${BUSES[*]} " != *" $bus "* ]] && ! has_pid_file "$bus"; then
                    printf -v line '%q' "$bus"
                    notes+=("$bus is recorded but not watched: run $(up_line "$bus"), or $SELF leave --bus $line $ID_TEXT")
                fi
            done
        fi
        write_armed "${keep[@]}" || notes+=("could not record the buses in $BUSES_FILE: listen cannot check them. Report it.")
        # With no saved read place, the first wait on a bus starts at the end of
        # its log, and whatever came before is drained instead.
        for bus in "${right[@]}"; do
            if path=$(pid_path "$bus") && [[ ! -e ${path%.pid}.offset ]]; then
                notes+=("nothing has listened on $bus yet: after you start listen, drain $(bus_words "$bus") once.")
            fi
        done
        local check_buses=''
        for bus in "${BUSES[@]}"; do printf -v check_buses '%s --bus %q' "$check_buses" "$bus"; done
        printf 'armed %s on %s\n' "$NAME" "$(joined ', ' "${right[@]}")"
        if ((!no_verbs)); then
            printf 'START in the background now (%s):\n  %s\n' "$BACKGROUND" "$LISTEN_LINE"
            printf 'THEN check, until every bus reads hearing:\n  %s check%s%s %s\n' \
                "$SELF" "$LEADER_TEXT" "$check_buses" "$ID_TEXT"
        fi
    fi
    if ((${#notes[@]})); then printf 'note: %s\n' "${notes[@]}"; fi
    if ((${#failed[@]})); then printf 'FAILED %s\n' "${failed[@]}"; return 1; fi
    return 0
}

# ---------------------------------------------------------------------- check

# judge BUS: set WORD, and FIX to what to do about it, from a fresh probe.
judge() {
    local bus=$1 quoted waited theirs=$((!OWN))
    probe "$bus"
    printf -v quoted '%q' "$bus"
    FIX=''
    if ((ANSWER_RC == 64)); then
        WORD=bad-bus-name
        FIX='Refused: at most 32 of A-Z a-z 0-9 - _ . and not a reserved name. Fix the name; do not shorten it to fit.'
    elif [[ -z $F_BUS || -z $F_READERS ]]; then
        WORD=stale-binary
        FIX="dsmr-bus-watch is too old to answer. The leader runs $REDEPLOY, then "
        if ((theirs)); then FIX+='she runs up.'; else FIX+="run: $(up_line "$bus")"; fi
    elif [[ $F_BUS != "$bus" ]]; then
        WORD=wrong-bus
        if ((theirs)); then
            FIX="She listens on $F_BUS. Have her run up --bus $quoted."
        else
            FIX="It answers for $F_BUS. Run: $(up_line "$bus"), then: $SELF leave --bus $F_BUS $ID_TEXT"
        fi
    elif [[ -n $F_PARKED ]]; then
        WORD=parked
        if ((theirs)); then
            FIX='She marked a park: dispatch no work. If she has announced since, have her run up.'
        else
            FIX="Run: $(up_line "$bus")"
        fi
    elif [[ $ANSWER != 'live '* ]]; then
        WORD=dead
        if ((theirs)); then
            FIX="She needs a bring-up, not a message. First check that $ROOT is her root (the map or the disk): a wrong one also answers dead."
        else
            FIX="Run: $(up_line "$bus")"
        fi
    elif [[ -n $F_DEAF ]]; then
        WORD=deaf
        waited='for at least ten minutes'
        if [[ $F_DEAF =~ ^[0-9]+$ ]]; then waited="since $(date -d "@$F_DEAF" +%H:%M)"; fi
        if ((theirs)); then
            FIX="Mail has waited $waited and she cannot hear. Do not dispatch: the operator must type in her terminal. Footer it."
        else
            FIX="Mail has waited $waited. Drain every bus, then start in the background ($BACKGROUND): $LISTEN_LINE"
        fi
    elif [[ -n $F_VERBS_ABSENT ]]; then
        WORD=no-verbs
        if ((theirs)); then
            FIX='Her session has no bus tools and cannot answer: the operator runs /mcp in her tab or restarts it. Expected if it started before the release that added the server hello.'
        else
            FIX="This session has no bus tools. Write BLOCKED.md (the operator runs /mcp here or restarts the session), run: $SELF park $ID_TEXT, and stop."
        fi
    elif [[ $F_READERS == 0 ]]; then
        WORD=no-listener
        if ((theirs)); then
            FIX='Nothing reads her log this moment, which is normal in the middle of a turn. Dispatch.'
        else
            FIX="Start in the background ($BACKGROUND): $LISTEN_LINE"
        fi
    elif [[ $F_READERS == unknown ]]; then
        WORD=unproven
        FIX='/proc could not say. Run this again; report it if it repeats.'
    else
        WORD=hearing
    fi
}

cmd_check() {
    local bus status=0
    if ((!${#FLAG_BUSES[@]})); then
        while IFS= read -r bus; do
            if [[ -n $bus ]]; then add_bus "$bus"; fi
        done < <(pid_files)
        # A bus that up armed and whose watch has since gone reads dead.
        if read_armed; then for bus in "${ARMED[@]}"; do add_bus "$bus"; done; fi
    fi
    allow "$PROVE_SECONDS"
    for bus in "${BUSES[@]}"; do
        judge "$bus"
        # A listener started a moment ago may not have opened the log yet.
        while ((OWN)) && [[ $WORD == no-listener ]] && ! time_is_up; do
            sleep 0.2
            judge "$bus"
        done
        printf '%s: %s\n' "$bus" "$WORD"
        if [[ -n $FIX ]]; then printf '  %s\n' "$FIX"; fi
        case $WORD in
            hearing) ;;
            no-listener) if ((OWN)); then status=1; fi ;;
            *) status=1 ;;
        esac
    done
    return "$status"
}

# --------------------------------------------------------- the running listen

# start_time PID: when PID started, in clock ticks after boot. The fields are
# counted from the end of the command name, which may hold spaces.
start_time() {
    local stat fields
    { stat=$(<"/proc/$1/stat"); } 2>/dev/null || return 1
    read -ra fields <<<"${stat##*) }"
    printf '%s' "${fields[19]}"
}

# stop_listener SIGNAL: send SIGNAL to the recorded listen for this identity,
# when it is still that process, and give it five seconds to end.
stop_listener() {
    local pid started tries command=()
    if read -r pid started 2>/dev/null <"$RECORD" \
        && [[ $pid =~ ^[1-9][0-9]*$ && $pid != "$$" && $started == "$(start_time "$pid")" ]] \
        && mapfile -d '' -t command 2>/dev/null <"/proc/$pid/cmdline" \
        && [[ ${command[*]} == *bus-listen.sh* ]]; then
        kill "-$1" "$pid" 2>/dev/null
        for ((tries = 0; tries < 50; tries++)); do
            [[ $(start_time "$pid") == "$started" ]] || break
            sleep 0.1
        done
    fi
}

# ---------------------------------------------------------------- park, leave

# Both end the listen first, so that a repair it has under way cannot undo
# the park or the leave.

cmd_park() {
    local parked
    stop_listener USR2
    ask --park --all-buses "${ID[@]}"
    if [[ $ANSWER == 'none bus=*' ]]; then
        echo "Nothing is watched for $NAME at $ROOT, so there is nothing to mark."
        return 1
    fi
    if ((ANSWER_RC != 0)); then
        printf '%s\n' "$ANSWER" "$ANSWER_ERR" | sed '/^$/d'
        echo 'Say so in your park line.'
        return 1
    fi
    mapfile -t parked < <(sed -n 's/^parked bus=//p' <<<"$ANSWER")
    printf 'parked: %s\nStop here. The next up clears it.\n' "$(joined ', ' "${parked[@]}")"
}

# still_watched: print the listen line when any bus is still watched. leave has
# already ended the listen, so without it the agent hears nothing.
still_watched() {
    local bus leader=$LEADER remaining=() line
    mapfile -t remaining < <(pid_files)
    ((${#remaining[@]})) || return 0
    for bus in "${remaining[@]}"; do if [[ $bus == leaders ]]; then leader=1; fi; done
    line="$SELF listen"
    if ((leader)); then line+=' --leader'; fi
    printf 'Still watched: %s. Start in the background (%s):\n  %s %s\n' \
        "$(joined ', ' "${remaining[@]}")" "$BACKGROUND" "$line" "$ID_TEXT"
}

cmd_leave() {
    local bus lines='' status=0 watched left=() kept=() remaining=()
    stop_listener USR2
    watched=$'\n'$(pid_files)$'\n'
    if ((${#FLAG_BUSES[@]})); then
        for bus in "${BUSES[@]}"; do
            if [[ $watched == *$'\n'"$bus"$'\n'* ]]; then left+=("$bus"); fi
            on_bus "$bus"
            ask --reap "${ON[@]}" "${ID[@]}"
            lines+=${ANSWER:-$ANSWER_ERR}$'\n'
            if ((ANSWER_RC != 0)); then status=1; fi
        done
    else
        mapfile -t left < <(pid_files)
        ask --reap --all-buses "${ID[@]}"
        lines=${ANSWER:-$ANSWER_ERR}
        status=$((ANSWER_RC != 0))
    fi
    # A bus that was asked for leaves the record, unless the reap failed and it
    # is still watched.
    if read_armed; then
        for bus in "${ARMED[@]}"; do
            if { ((${#FLAG_BUSES[@]})) && [[ " ${BUSES[*]} " != *" $bus "* ]]; } \
                || { ((status)) && has_pid_file "$bus"; }; then
                kept+=("$bus")
            fi
        done
    fi
    write_armed "${kept[@]}"
    if ((status)); then
        sed -e '/^reaped /d' -e '/^none /d' -e '/^$/d' <<<"$lines"
        echo 'Report this; do not report yourself gone.'
        still_watched
        return 1
    fi
    mapfile -t remaining < <(pid_files)
    if ((${#left[@]})); then
        printf 'left: %s\n' "$(joined ', ' "${left[@]}")"
    elif ((${#remaining[@]})); then
        printf '%s was not watched.\n' "$(joined ', ' "${BUSES[@]}")"
    else
        echo "Nothing is watched for $NAME at $ROOT: you have left."
    fi
    still_watched
}

# --------------------------------------------------------------------- listen

# KIND, ABOUT, and BASE describe each running child by pid: what it is, what it
# is for, and the files that hold its output.
declare -A KIND=() ABOUT=() BASE=()
CHILDREN=0
# A child outlives a SIGKILL of this script unless the kernel ends it.
LEASH=()
if command -v setpriv >/dev/null 2>&1; then LEASH=(setpriv --pdeathsig TERM); fi

# start KIND ABOUT COMMAND...: run COMMAND as a child.
start() {
    local kind=$1 about=$2 base
    shift 2
    CHILDREN=$((CHILDREN + 1))
    base=$TMP/$CHILDREN
    "${LEASH[@]}" "$@" >"$base.out" 2>"$base.err" </dev/null &
    KIND[$!]=$kind ABOUT[$!]=$about BASE[$!]=$base
}

start_fleet_wait() {
    start fleet '' timeout --kill-after="$KILL_AFTER" $((WAKE_SECONDS + CALL_SECONDS)) \
        "$WATCH" --wake --wait-for-arm --wake-seconds "$WAKE_SECONDS" --fleet-log "${ID[@]}"
}
# start_bus_wait ABOUT SECONDS [BUS]: wait for mail on every bus, or on BUS
# alone. ABOUT is prime, full, or check for a wait on every bus, and one:BUS.
start_bus_wait() {
    local about=$1 seconds=$2 on=(--all-buses)
    if (($# > 2)); then on_bus "$3"; on=("${ON[@]}"); fi
    start bus "$about" timeout --kill-after="$KILL_AFTER" $((seconds + CALL_SECONDS)) \
        "$WATCH" --wake --wait-for-arm --wake-seconds "$seconds" "${on[@]}" "${ID[@]}"
}
# start_call KIND BUS ARGUMENT...: run the watcher on BUS for KIND (repair or
# renew), within the call limit.
start_call() {
    local kind=$1 bus=$2
    shift 2
    on_bus "$bus"
    start "$kind" "$bus" "${LIMIT[@]}" "$WATCH" "$@" "${ON[@]}" "${ID[@]}"
}

# stop_children: end every child and wait for it, by force after three seconds.
stop_children() {
    local pids deadline=$((SECONDS + 3))
    pids=$(jobs -p)
    [[ -n $pids ]] || return 0
    # shellcheck disable=SC2086  # one word per pid
    kill -TERM $pids 2>/dev/null
    while [[ -n $(jobs -pr) ]]; do
        if ((SECONDS >= deadline)); then
            # shellcheck disable=SC2086  # one word per pid
            kill -KILL $pids 2>/dev/null
            break
        fi
        sleep 0.05
    done
    wait
} 2>/dev/null # bash reports a child that had to be killed

MINE=''
listen_cleanup() {
    stop_children
    if [[ -n $MINE && $(cat "$RECORD" 2>/dev/null) == "$MINE" ]]; then rm -f "$RECORD"; fi
    rm -rf "$TMP"
}

# take_over: end an older listen for this identity, then record this one.
take_over() {
    stop_listener USR1
    MINE="$$ $(start_time "$$")"
    mkdir -p "$RECORD_DIR" && printf '%s\n' "$MINE" >"$RECORD.$$" && mv -f "$RECORD.$$" "$RECORD"
}

MAIL=()
HOST=()
STOPPED_WAIT=0
readonly MAX_HOST_LINES=20

# quiet_line LINE: true for a host log line that asks nothing of a leader. The
# code must match whole: memory-pressure-unrelieved is not memory-pressure.
quiet_line() {
    [[ $1 =~ ^[^\ ]+\ FLEET\ (INFO|WARN\ code=(memory-pressure|session-lapsed))(\ |$) ]]
}

# host_action LINE: what a leader does about a host log line.
host_action() {
    # shellcheck disable=SC2088  # printed text, for the reader's shell to expand
    local code='' bus='' status='~/.local/bin/dsmr-bus-watch --host-status'
    if [[ $1 =~ \ code=([^\ ]+) ]]; then code=${BASH_REMATCH[1]}; fi
    if [[ $1 =~ \ bus=([^\ ]+) ]]; then bus=${BASH_REMATCH[1]}; fi
    case $code in
        service-failed) echo "Footer it until $status reads state=alive. systemd is restarting it."; return ;;
        memory-pressure-unrelieved | breaker-tripped)
            echo 'Tell the operator now, to decide what to park or stop.'; return ;;
        worker-resume-failed) echo 'Tell the sister whose session it was that her image state is gone.'; return ;;
    esac
    # The shared bus, `default`, belongs to no fleet.
    if [[ -n $bus && $bus != - && $bus != default ]] && ! has_pid_file "$bus"; then
        echo "$bus is another fleet's: leave it to its leader."
    elif [[ $code == degraded && -n $bus && $bus != - ]]; then
        echo "Run: $(up_line)"
    else
        echo "Run $status. Act on it, or footer it until the log says recovered."
    fi
}

# gather KIND BASE: keep the lines of a finished wait that the session must see,
# once.
gather() {
    local line
    while IFS= read -r line; do
        case $1:$line in
            bus:bus:* | bus:error:*) MAIL+=("$line") ;;
            fleet:*' FLEET '*)
                if quiet_line "$line"; then continue; fi
                HOST+=("$line")
                ;;
        esac
    done <<<"$(plain <"$2.out")"
    : >"$2.out"
}

# collect: end every other child and keep what the waits among them found. A
# wait saves its read place before it prints, so one stopped in between has
# taken a line that nobody sees: STOPPED_WAIT says that one was stopped.
collect() {
    local pid
    trap '' TERM INT HUP USR1 USR2
    for pid in "${!KIND[@]}"; do
        if [[ ${KIND[$pid]} == bus ]] && kill -0 "$pid" 2>/dev/null; then STOPPED_WAIT=1; fi
    done
    stop_children
    for pid in "${!KIND[@]}"; do gather "${KIND[$pid]}" "${BASE[$pid]}"; done
}

# found: print what collect kept, then the drain line when there is mail or a
# wait was stopped. Sets OPENING for the line that follows.
found() {
    local line bus drain=() errors=0
    OPENING='Start this'
    for line in "${MAIL[@]}"; do
        printf 'MAIL %s\n' "$line"
        if [[ $line == error:* ]]; then errors=1; fi
    done
    for line in "${HOST[@]:0:MAX_HOST_LINES}"; do
        printf 'HOST %s\n  %s\n' "$line" "$(host_action "$line")"
    done
    if ((${#HOST[@]} > MAX_HOST_LINES)); then echo "and $((${#HOST[@]} - MAX_HOST_LINES)) more"; fi
    if ((errors)); then echo 'The watcher tries again by itself. Report this line if it repeats.'; fi
    if ((${#MAIL[@]} || STOPPED_WAIT)); then
        while IFS= read -r bus; do
            if [[ -n $bus ]]; then drain+=("$(bus_words "$bus")"); fi
        done < <(pid_files)
        printf 'Drain with bus-receive, agent_id "%s": %s. Repeat each until remaining_pending is 0.\n' \
            "$NAME" "$(joined ', then ' "${drain[@]:-every bus you joined}")"
        OPENING='Then start this'
    fi
}

# finish_renewals: wait for each renewal under way. Stopping one before it has
# written the registration leaves it lapsed, and a drain then drops it. The
# call limit bounds the wait.
finish_renewals() {
    local pid
    for pid in "${!KIND[@]}"; do
        # A failed renewal is tried again by the next listen.
        if [[ ${KIND[$pid]} == renew ]]; then wait "$pid" || :; fi
    done
}

# report [TEXT]: end every other child and print what the waits found, with
# what to do. tail_text, when given, is the outcome that ended the listen, and
# carries its own next command.
report() {
    local tail_text=${1:-}
    collect
    found
    if [[ -n $tail_text ]]; then
        printf '%s\n' "$tail_text"
    else
        printf '%s again in the background (%s), and only then act on it:\n  %s\n' \
            "$OPENING" "$BACKGROUND" "$LISTEN_LINE"
    fi
}

# unknown BASE STATUS: report an answer that has no meaning here.
unknown() {
    local shown
    shown=$( (cat "$1.out"; head -n 1 "$1.err") | plain | sed '/^$/d' | head -n 5)
    report "Unknown answer from dsmr-bus-watch (exit $2):${shown:+$'\n'$shown}
Report it and start this again once: $LISTEN_LINE. If it repeats, stop."
    exit 1
}

on_signal() {
    report "Stopped by a signal. Start this again in the background ($BACKGROUND): $LISTEN_LINE"
    exit 143
}

# ended_by TEXT: a newer listen, a park, or a leave ended this one. Lines that
# its waits had already taken are printed, with the drain line.
ended_by() {
    local rest='Nothing to do.'
    collect
    if ((${#MAIL[@]} || ${#HOST[@]})); then
        found
        rest='Then nothing else to do.'
    fi
    printf '%s %s\n' "$1" "$rest"
    exit 0
}
on_replaced() { ended_by "Replaced by a newer listener for $NAME."; }
on_stopped() { ended_by "Stopped for a park or a leave of $NAME."; }

# next_child: wait for a child to end and set ENDED to its pid and ENDED_RC to
# its status. A child that has already ended is taken first: a bash older than
# 5.3 hides one from wait -n once it has reported it.
next_child() {
    local pid
    for pid in "${!KIND[@]}"; do
        if ! kill -0 "$pid" 2>/dev/null; then
            ENDED=$pid
            wait "$pid"
            ENDED_RC=$?
            return
        fi
    done
    ENDED=''
    wait -n -p ENDED
    ENDED_RC=$?
}

# EXPECTED holds the buses that must stay watched: the ones up recorded, else
# those watched when listen started. RECORDED is 1 when up recorded them, and
# only then is each one probed.
EXPECTED=()
RECORDED=0
# DOWN holds, for each bus whose watcher stopped, when it was first missed or
# last repaired. REPAIRS holds the times of its repairs, REPAIRING marks a
# repair under way, and FAILED_REPAIR holds why the last one failed.
declare -A DOWN=() REPAIRS=() REPAIRING=() FAILED_REPAIR=()
readonly MAX_REPAIRS=3
# Longer than the five seconds in which --check-live counts a heartbeat live.
readonly LIVE_LAG_SECONDS=10
ROTATE=0
LAST_HOLDER=''
# The host service's pid, as audit last read it.
SERVICE_PID=''
SESSION_START=''

# A bus with no watcher is reported once while another bus is watched, so that
# the next listen goes on hearing that one. The file holds one bus a line.
REPORTED_GONE=$RECORD.gone
gone_reported() { grep -qxF -- "$1" "$REPORTED_GONE" 2>/dev/null; }
# forget_gone BUS: BUS is watched again, so losing it is news again.
forget_gone() {
    gone_reported "$1" || return 0
    grep -vxF -- "$1" "$REPORTED_GONE" >"$REPORTED_GONE.$$"
    mv -f "$REPORTED_GONE.$$" "$REPORTED_GONE"
}

# stopped_gone BUS: report a bus that is no longer watched. BUS is `*` when none is.
stopped_gone() {
    local quoted
    if [[ -n $(pid_files) ]]; then
        printf -v quoted '%q' "$1"
        mkdir -p "$RECORD_DIR" && printf '%s\n' "$1" >>"$REPORTED_GONE"
        report "$1 is no longer watched. If you left it, run: $SELF leave --bus $quoted $ID_TEXT. Otherwise run: $(up_line "$1"). Start this again in the background ($BACKGROUND): $LISTEN_LINE. It hears the other buses, and says no more about $1 while it stays unwatched."
    elif ((RECORDED)); then
        report "No bus is watched for $NAME. If you left the fleet, run: $SELF leave $ID_TEXT. Otherwise run: $(up_line)"
    else
        report "No bus is watched for $NAME. If you left the fleet, do nothing. Otherwise run: $(up_line)"
    fi
    exit 0
}
stopped_parked() {
    report "$1 is parked and its watcher has ended: not restarted. At your next bring-up run: $(up_line)"
    exit 0
}
stopped_failing() {
    local quoted why=${FAILED_REPAIR[bus:$1]:-} span='an hour'
    printf -v quoted '%q' "$1"
    if ((REPAIR_SECONDS != 3600)); then span="$REPAIR_SECONDS s"; fi
    report "The watcher for $1 keeps stopping ($MAX_REPAIRS repairs in $span${why:+; the last: $why}):you cannot hear $1. Run once: $(up_line "$1"). If it stops again, report it, then hear the others with: $SELF leave --bus $quoted $ID_TEXT, and start listen again."
    exit 1
}
# stopped_unchecked BUS: the probe of BUS failed, or said what no watch can.
stopped_unchecked() {
    report "The watch on $1 could not be checked ($(failure check-live "$ANSWER_RC" "${ANSWER:-$ANSWER_ERR}")). Report it and start this again once: $LISTEN_LINE. If it repeats, stop."
    exit 1
}
# A stale heartbeat is reported once per bus and process, so that the next
# listen goes on hearing the other buses. The file holds one line each.
REPORTED_STALE=$RECORD.stale
stale_key() { printf '%s %s %s' "$1" "$2" "$(start_time "$2")"; }
stale_reported() {
    local line key
    key=$(stale_key "$1" "$2")
    [[ -f $REPORTED_STALE ]] || return 1
    while IFS= read -r line; do
        if [[ $line == "$key" ]]; then return 0; fi
    done <"$REPORTED_STALE"
    return 1
}
remember_stale() { mkdir -p "$RECORD_DIR" && printf '%s\n' "$(stale_key "$1" "$2")" >>"$REPORTED_STALE"; }
# forget_stale BUS: BUS reads live again, so a later stall is a new one.
forget_stale() {
    local line kept=()
    [[ -f $REPORTED_STALE ]] || return 0
    while IFS= read -r line; do
        if [[ ${line%% *} != "$1" ]]; then kept+=("$line"); fi
    done <"$REPORTED_STALE"
    if ((${#kept[@]} == 0)); then rm -f "$REPORTED_STALE"; return 0; fi
    printf '%s\n' "${kept[@]}" >"$REPORTED_STALE.$$" && mv -f "$REPORTED_STALE.$$" "$REPORTED_STALE"
}
# stopped_wedged BUS: the last probe found BUS stale. Under the host service the
# pid is the service's, which every bus it serves shares.
stopped_wedged() {
    local bus=$1 pid=${F_PID:-?} answer=$ANSWER other what stalled=("$1")
    if [[ $pid == "$SERVICE_PID" ]]; then
        for other in "${EXPECTED[@]}"; do
            [[ $other != "$bus" ]] || continue
            probe "$other"
            if [[ $F_STATE == stale && -z $F_PARKED && $F_PID == "$pid" ]]; then stalled+=("$other"); fi
        done
        what="The host bus service (pid $pid) has stopped updating the heartbeat of $(joined ', ' "${stalled[@]}") ($answer): mail there may not reach you. Put it in the footer; restarting the service is the operator's call."
    else
        what="The watcher for $bus runs but has stopped working ($answer): you cannot hear $bus. Report it, with this line."
    fi
    for other in "${stalled[@]}"; do remember_stale "$other" "$pid"; done
    report "$what Start this again in the background ($BACKGROUND): $LISTEN_LINE. It hears the other buses, and says no more about pid $pid while it stays stale."
    exit 1
}
# stopped_unrenewed BUS BASE STATUS: renewing the watch on BUS failed.
stopped_unrenewed() {
    local why
    why=$(failure detach "$3" "$(head -n 1 "$2.err" | plain)")
    report "The watch on $1 could not be renewed ($why), so mail on it may not reach you. Run once: $(up_line "$1"). If it repeats, report it."
    exit 1
}
# stopped_behind PID: another process has held the listener lock throughout.
stopped_behind() {
    local command
    command=$(tr '\0' ' ' 2>/dev/null <"/proc/$1/cmdline" | plain | cut -c 1-200)
    report "Another process holds the listener lock for $NAME, so this listener hears nothing: pid $1 (${command:-gone}). If it is a background task of yours, stop it by its task id; otherwise report it. Then start this again in the background ($BACKGROUND): $LISTEN_LINE"
    exit 1
}

# lock_holder: print the pid that holds this identity's listener lock, when
# one does. /proc/locks names the holder by inode; the holder must also have
# the file open, which rules out an inode of another file system.
lock_holder() {
    local bus path hash='' file ino _ kind pid where fd
    while IFS=$'\t' read -r bus path; do
        if [[ $path =~ --([0-9a-f]{8})\.pid$ ]]; then hash=${BASH_REMATCH[1]}; break; fi
    done < <(own_pid_files)
    [[ -n $hash ]] || return 1
    file=$(readlink -f "$STATE/watch/$name_token--$hash.armed") || return 1
    ino=$(stat -c %i "$file" 2>/dev/null) || return 1
    while read -r _ kind _ _ pid where _; do
        [[ $kind != '->' && $where == *:"$ino" && $pid =~ ^[1-9][0-9]*$ ]] || continue
        for fd in /proc/"$pid"/fd/*; do
            if [[ $(readlink "$fd" 2>/dev/null) == "$file" ]]; then printf '%s' "$pid"; return 0; fi
        done
    done 2>/dev/null </proc/locks
    return 1
}

# own_hook PID: true when PID is a Stop hook listener of this session, which
# wakes it itself. With no known session, any hook listener of this identity is.
own_hook() {
    local pid=$1 command=() stat fields
    mapfile -d '' -t command 2>/dev/null <"/proc/$pid/cmdline" || return 1
    [[ " ${command[*]} " == *' --hook '* ]] || return 1
    [[ -n $SESSION ]] || return 0
    while ((pid > 1)); do
        [[ $pid != "$SESSION" ]] || return 0
        { stat=$(<"/proc/$pid/stat"); } 2>/dev/null || return 1
        read -ra fields <<<"${stat##*) }"
        pid=${fields[1]}
    done
    return 1
}

# sample_lock: after a wait on every bus returned idle, see who holds the
# lock. The same other process at two such returns in a row has kept this
# listener from hearing at all. The session's own hook is not one.
sample_lock() {
    local holder
    holder=$(lock_holder) || holder=''
    if [[ -n $holder ]] && own_hook "$holder"; then holder=''; fi
    if [[ -n $holder && $holder == "$LAST_HOLDER" ]]; then stopped_behind "$holder"; fi
    LAST_HOLDER=$holder
}

# expected_present: report a bus that must stay watched and has no pid file. A
# watcher ended by SIGTERM, or by its own stall exit, takes its pid file with
# it, and then no wait on every bus covers that bus. One already reported is
# passed over while any bus is watched.
expected_present() {
    local bus
    for bus in "${EXPECTED[@]}"; do
        if has_pid_file "$bus"; then
            forget_gone "$bus"
        elif ! gone_reported "$bus" || [[ -z $(pid_files) ]]; then
            stopped_gone "$bus"
        fi
    done
}

# audit WHEN: probe every bus that up recorded, at the start or after a quiet
# hour, and act on each answer. A dead watcher is left to the wait, which
# answers nowatcher for it. Under the host service the start renews each
# unparked registration, which takes it over for this session; after that,
# only a lapsed one is renewed.
audit() {
    local when=$1 bus line installed=0 lapsed=' '
    ask --host-status
    # An unknown state renews: --detach on a live watch changes nothing.
    if ((ANSWER_RC != 0)); then installed=1; fi
    while IFS= read -r line; do
        case $line in
            'service state=not-installed'*) ;;
            'service state='*)
                installed=1
                if [[ $line == *' pid='* ]]; then SERVICE_PID=${line#* pid=}; SERVICE_PID=${SERVICE_PID%% *}; fi
                ;;
            # --host-status writes these characters of an id as _.
            "registration id=${FULL_ID//[[:space:],=]/_} bus="*' state=lapsed '*)
                bus=${line#* bus=}
                lapsed+="${bus%% *} "
                ;;
        esac
    done <<<"$ANSWER"
    for bus in "${EXPECTED[@]}"; do
        probe "$bus"
        if [[ -z $F_STATE || $F_BUS != "$bus" || -z $F_READERS ]]; then stopped_unchecked "$bus"; fi
        [[ -z $F_PARKED ]] || continue
        case $F_STATE in
            live)
                forget_stale "$bus"
                if [[ $when == start && $installed == 1 || $lapsed == *" $bus "* ]]; then
                    start_call renew "$bus" --detach --poll-ms 250
                fi
                ;;
            stale) start recheck "$bus" sleep "$SETTLE_SECONDS" ;;
        esac
    done
}

# recheck BUS: a watcher that was stale SETTLE seconds ago and still is has
# stopped working. One being repaired is left to the repair.
recheck() {
    [[ -z ${DOWN[bus:$1]:-} ]] || return 0
    probe "$1"
    if [[ $F_STATE == live ]]; then forget_stale "$1"; return 0; fi
    if [[ $F_STATE == stale && -z $F_PARKED ]] && ! stale_reported "$1" "${F_PID:-?}"; then
        stopped_wedged "$1"
    fi
}

# settle_step: while a watcher is down, wait one second for mail on the next
# bus that is still watched, so that its mail is heard: a wait on every bus
# answers nowatcher before it reads any log. With none, wait one second.
settle_step() {
    local healthy=() bus
    if [[ -z ${DOWN[bus:*]:-} ]]; then
        while IFS= read -r bus; do
            if [[ -n $bus && -z ${DOWN[bus:$bus]:-} ]]; then healthy+=("$bus"); fi
        done < <(pid_files)
    fi
    if ((${#healthy[@]} == 0)); then
        start timer '' sleep 1
        return
    fi
    bus=${healthy[ROTATE % ${#healthy[@]}]}
    ROTATE=$((ROTATE + 1))
    start_bus_wait "one:$bus" 1 "$bus"
}

# watcher_missing BUS: give the watcher on BUS time to come back, then arm it
# again. BUS is `*` when nothing is watched. A pid file with no park mark is what
# a crash or a service restart leaves; a park or a leave is never undone, since
# --detach would clear the mark or register the agent again, and neither is a
# failed probe.
watcher_missing() {
    local bus=$1 now=$EPOCHSECONDS since time recent=()
    since=${DOWN[bus:$bus]:-$now}
    DOWN[bus:$bus]=$since
    if ((now - since < SETTLE_SECONDS)) || [[ -n ${REPAIRING[bus:$bus]:-} ]]; then
        settle_step
        return
    fi
    if [[ $bus == '*' ]]; then
        if [[ -z $(pid_files) ]]; then stopped_gone "$bus"; fi
        # Something was armed since that answer; the next wait covers it.
        unset 'DOWN[bus:*]'
        start_bus_wait check 1
        return
    fi
    probe "$bus"
    if [[ -n $F_PARKED ]]; then stopped_parked "$bus"; fi
    if ! has_pid_file "$bus"; then stopped_gone "$bus"; fi
    # The heartbeat of a watcher that has just died stays fresh for a few
    # seconds after its lock has gone; it goes stale, and is then repaired.
    if [[ $F_STATE:$F_BUS == "live:$bus" ]] && ((now - since < SETTLE_SECONDS + LIVE_LAG_SECONDS)); then
        settle_step
        return
    fi
    case $F_STATE:$F_BUS in
        "dead:$bus" | "stale:$bus") ;;
        *) stopped_unchecked "$bus" ;;
    esac
    for time in ${REPAIRS[bus:$bus]:-}; do
        if ((now - time < REPAIR_SECONDS)); then recent+=("$time"); fi
    done
    if ((${#recent[@]} >= MAX_REPAIRS)); then stopped_failing "$bus"; fi
    REPAIRS[bus:$bus]="${recent[*]} $now"
    REPAIRING[bus:$bus]=1
    start_call repair "$bus" --detach --poll-ms 250
    settle_step
}

# repair_ended BUS BASE STATUS: the bus gets its settle time again.
repair_ended() {
    unset "REPAIRING[bus:$1]"
    if [[ -n ${DOWN[bus:$1]:-} ]]; then DOWN[bus:$1]=$EPOCHSECONDS; fi
    if (($3 != 0)); then FAILED_REPAIR[bus:$1]=$(failure detach "$3" "$(head -n 1 "$2.err" | plain)"); fi
}

# watchers_back: a wait on every bus returned idle, so every watcher it covers
# runs. A bus that was missed and has no pid file was left out of it.
watchers_back() {
    local key bus
    for key in "${!DOWN[@]}"; do
        bus=${key#bus:}
        if [[ $bus != '*' ]] && ! has_pid_file "$bus"; then stopped_gone "$bus"; fi
    done
    DOWN=()
    expected_present
}

# bus_idle ABOUT: a wait ended with nothing to say.
bus_idle() {
    case $1 in
        one:*) start_bus_wait check 1 ;;
        check) watchers_back; start_bus_wait full "$WAKE_SECONDS" ;;
        prime) sample_lock; watchers_back; start_bus_wait full "$WAKE_SECONDS" ;;
        full)
            sample_lock
            watchers_back
            if ((RECORDED)); then audit idle; fi
            start_bus_wait full "$WAKE_SECONDS"
            ;;
    esac
}

# fleet_answer BASE STATUS: act on the end of the wait on the host's log.
fleet_answer() {
    local line
    line=$(head -n 1 "$1.out" | plain)
    case $2:$line in
        '0:idle '*) start_fleet_wait ;;
        1:noservice) ;;
        0:*' FLEET '*)
            gather fleet "$1"
            if ((${#HOST[@]})); then finish_renewals; report; exit 0; fi
            start_fleet_wait
            ;;
        *) unknown "$1" "$2" ;;
    esac
}

# bus_answer BASE STATUS ABOUT: act on the end of a wait for mail.
bus_answer() {
    local line
    line=$(head -n 1 "$1.out" | plain)
    case $2:$line in
        0:bus:* | 0:error:*) gather bus "$1"; finish_renewals; report; exit 0 ;;
        '0:idle '*) bus_idle "$3" ;;
        '1:nowatcher bus='*) watcher_missing "${line#nowatcher bus=}" ;;
        *) unknown "$1" "$2" ;;
    esac
}

# watch_session: a child that ends when the session does.
watch_session() {
    if [[ -n $SESSION ]]; then start session '' tail --pid="$SESSION" -s 5 -f /dev/null; fi
}
# session_ended: the session watch ended, so end too, unless the session is
# still the same process and only the watch was stopped.
session_ended() {
    if [[ -n $SESSION_START && $(start_time "$SESSION") == "$SESSION_START" ]]; then
        watch_session
        return
    fi
    exit 0
}

cmd_listen() {
    local kind base about
    trap listen_cleanup EXIT
    trap on_signal TERM INT HUP
    trap on_replaced USR1
    trap on_stopped USR2
    take_over
    if read_armed; then
        RECORDED=1
        EXPECTED=("${ARMED[@]}")
    else
        mapfile -t EXPECTED < <(pid_files)
    fi
    if [[ -n $SESSION ]]; then SESSION_START=$(start_time "$SESSION"); fi
    watch_session
    expected_present
    if ((LEADER)); then start_fleet_wait; fi
    # The first wait is short: its return saves the read place of every bus,
    # which a later wait on one bus alone then starts from.
    start_bus_wait prime 1
    if ((RECORDED)); then audit start; fi
    while :; do
        next_child
        if [[ -z $ENDED ]]; then
            report "Listening stopped: no wait is running. Report it and start this again once: $LISTEN_LINE. If it repeats, stop."
            exit 1
        fi
        [[ -n ${KIND[$ENDED]:-} ]] || continue
        kind=${KIND[$ENDED]} about=${ABOUT[$ENDED]} base=${BASE[$ENDED]}
        case $kind in
            session) session_ended ;;
            bus) bus_answer "$base" "$ENDED_RC" "$about" ;;
            fleet) fleet_answer "$base" "$ENDED_RC" ;;
            timer) start_bus_wait check 1 ;;
            repair) repair_ended "$about" "$base" "$ENDED_RC" ;;
            renew) if ((ENDED_RC != 0)); then stopped_unrenewed "$about" "$base" "$ENDED_RC"; fi ;;
            recheck) recheck "$about" ;;
        esac
        # Forgotten only now: a signal during the work above still finds its lines.
        unset "KIND[$ENDED]" "ABOUT[$ENDED]" "BASE[$ENDED]"
        rm -f "$base.out" "$base.err"
    done
}

"cmd_$VERB"
