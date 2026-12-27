#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# bus-listen.sh - keep an agent session reachable on its coordination buses.
#
# Usage: bus-listen.sh VERB [--bus B]... [--leader] [--agent NAME] [--namespace ROOT/]
#
#   up      Arm a watcher on each bus and prove each one, then print the listen
#           and check lines to run. Exit 0 when every bus is right, else 1.
#   listen  Wait for something the session must act on, then print it with the
#           next command. Run it in the background. A quiet hour, a routine line
#           in the host's log, and a watcher it could restart print nothing.
#           Exit 0 with mail or when there is nothing left to hear, 1 on an
#           answer it cannot read, 143 on a signal.
#   check   Print one word per bus saying whether the agent can hear, and the
#           fix. Exit 0 when nothing needs doing, 1 on any other word, 2 when no
#           identity resolves.
#   park    Mark the silence as intended and keep the watchers. Exit 1 when a
#           mark was not written or nothing is watched.
#   leave   Stop the watchers, on leaving the fleet. Exit 1 when one is left.
#
# A usage error exits 2 on any verb.
#
# The agent is the one whose tree the session runs in: the git top level of the
# session's directory, and the DSMR_BUS_AGENT its .envrc sets, else the
# directory's name. up and listen register the caller's own session whatever
# --agent says; check is the verb for another agent.
#
# Environment (the last three in whole seconds, 1 or more):
#   DSMR_BUS_WATCH                  the watcher binary (~/.local/bin/dsmr-bus-watch)
#   DSMR_BUS_LISTEN_WAKE_SECONDS    how long one wait lasts before it is renewed (3300)
#   DSMR_BUS_LISTEN_SETTLE_SECONDS  how long a stopped watcher may take to come back (15)
#   DSMR_BUS_LISTEN_PROVE_SECONDS   how long a new watcher or listener may take to show (5)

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

# pid_files: print every bus this identity has a pid file on, one per line. The
# file holds the pid and then the full id; its name is <bus>--<agent>--<hash>.
name_token=${NAME//[[:space:],=]/_}
pid_files() {
    local file stem recorded id=$ROOT$NAME
    while [[ $id == *//* ]]; do id=${id//\/\//\/}; done
    for file in "$STATE"/watch/*.pid; do
        [[ -f $file ]] || continue
        recorded=$(sed -n 2p "$file" 2>/dev/null)
        while [[ $recorded == *//* ]]; do recorded=${recorded//\/\//\/}; done
        [[ $recorded == "$id" ]] || continue
        stem=${file##*/}
        stem=${stem%.pid}
        if [[ $stem =~ ^(.*)--[0-9a-f]{8}$ ]]; then stem=${BASH_REMATCH[1]}; fi
        [[ $stem == *"--$name_token" ]] || continue
        printf '%s\n' "${stem%"--$name_token"}"
    done | sort -u
}
has_pid_file() { [[ $'\n'$(pid_files)$'\n' == *$'\n'"$1"$'\n'* ]]; }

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

# plain: stdin with its control characters removed. Another agent or the host
# wrote the text, and it is about to be shown in a session.
plain() { tr -d '\000-\010\013-\037\177'; }

# ---------------------------------------------------------------- the watcher

TMP=$(mktemp -d "${TMPDIR:-/tmp}/bus-listen.XXXXXX") || die "cannot create a temporary directory"
trap 'rm -rf "$TMP"' EXIT

# ask ARGUMENT...: run the watcher and set ANSWER (its stdout), ANSWER_RC, and
# ANSWER_ERR (the first line of its stderr).
ask() {
    "$WATCH" "$@" >"$TMP/ask.out" 2>"$TMP/ask.err" </dev/null
    ANSWER_RC=$?
    ANSWER=$(plain <"$TMP/ask.out")
    ANSWER_ERR=$(head -n 1 "$TMP/ask.err" | plain)
}

# allow SECONDS sets a deadline, and time_is_up says whether it has passed.
allow() { DEADLINE=$((${EPOCHREALTIME/./} + $1 * 1000000)); }
time_is_up() { ((${EPOCHREALTIME/./} >= DEADLINE)); }

# on_bus BUS: set ON to the arguments that choose BUS.
on_bus() { if [[ $1 == default ]]; then ON=(); else ON=(--bus "$1"); fi; }

# probe BUS: ask for its liveness and set F_BUS, F_READERS, F_PID, F_PARKED,
# F_DEAF, and F_VERBS_ABSENT from the answer, empty where a field is missing.
probe() {
    on_bus "$1"
    ask --check-live "${ON[@]}" "${ID[@]}"
    F_BUS='' F_READERS='' F_PID='' F_PARKED='' F_DEAF='' F_VERBS_ABSENT=''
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
# No other variable is read or kept.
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
        local check_buses=''
        for bus in "${BUSES[@]}"; do printf -v check_buses '%s --bus %q' "$check_buses" "$bus"; done
        printf 'armed %s on %s\n' "$NAME" "$(joined ', ' "${right[@]}")"
        printf 'START in the background now (%s):\n  %s\n' "$BACKGROUND" "$LISTEN_LINE"
        printf 'THEN check, until every bus reads hearing:\n  %s check%s%s %s\n' \
            "$SELF" "$LEADER_TEXT" "$check_buses" "$ID_TEXT"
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

# ---------------------------------------------------------------- park, leave

cmd_park() {
    local parked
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

cmd_leave() {
    local bus lines='' status=0 watched left=()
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
    if ((status)); then
        sed -e '/^reaped /d' -e '/^none /d' -e '/^$/d' <<<"$lines"
        echo 'Report this; do not report yourself gone.'
        return 1
    fi
    if ((${#left[@]})); then
        printf 'left: %s\n' "$(joined ', ' "${left[@]}")"
    else
        echo "Nothing is watched for $NAME at $ROOT: you have left."
    fi
}

# --------------------------------------------------------------------- listen

# start_time PID: when PID started, in clock ticks after boot. The fields are
# counted from the end of the command name, which may hold spaces.
start_time() {
    local stat fields
    { stat=$(<"/proc/$1/stat"); } 2>/dev/null || return 1
    read -ra fields <<<"${stat##*) }"
    printf '%s' "${fields[19]}"
}

# KIND and BASE describe each running child by pid: what it waits for, and the
# files that hold its output.
declare -A KIND=() BASE=()
CHILDREN=0
# A child outlives a SIGKILL of this script unless the kernel ends it.
LEASH=()
if command -v setpriv >/dev/null 2>&1; then LEASH=(setpriv --pdeathsig TERM); fi

# start KIND COMMAND...: run COMMAND as a child.
start() {
    local kind=$1 base
    shift
    CHILDREN=$((CHILDREN + 1))
    base=$TMP/$CHILDREN
    "${LEASH[@]}" "$@" >"$base.out" 2>"$base.err" </dev/null &
    KIND[$!]=$kind
    BASE[$!]=$base
}

start_fleet_wait() { start fleet "$WATCH" --wake --wait-for-arm --wake-seconds "$WAKE_SECONDS" --fleet-log "${ID[@]}"; }
start_bus_wait() { start bus "$WATCH" --wake --wait-for-arm --wake-seconds "$1" --all-buses "${ID[@]}"; }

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
}

# The record names the one listen that serves this identity.
RECORD_DIR=$STATE/listen
RECORD=$RECORD_DIR/$name_token--$(printf '%s' "$ROOT$NAME" | cksum | cut -d ' ' -f 1)
MINE=''

listen_cleanup() {
    stop_children
    if [[ -n $MINE && $(cat "$RECORD" 2>/dev/null) == "$MINE" ]]; then rm -f "$RECORD"; fi
    rm -rf "$TMP"
}

# take_over: end an older listen for this identity, then record this one.
take_over() {
    local pid started tries command=()
    if read -r pid started 2>/dev/null <"$RECORD" \
        && [[ $pid =~ ^[1-9][0-9]*$ && $pid != "$$" && $started == "$(start_time "$pid")" ]] \
        && mapfile -d '' -t command 2>/dev/null <"/proc/$pid/cmdline" \
        && [[ ${command[*]} == *bus-listen.sh* ]]; then
        kill -USR1 "$pid" 2>/dev/null
        for ((tries = 0; tries < 50; tries++)); do
            [[ $(start_time "$pid") == "$started" ]] || break
            sleep 0.1
        done
    fi
    MINE="$$ $(start_time "$$")"
    mkdir -p "$RECORD_DIR" && printf '%s\n' "$MINE" >"$RECORD.$$" && mv -f "$RECORD.$$" "$RECORD"
}

MAIL=()
HOST=()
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
            echo 'Tell the operator now: he decides what to park or stop.'; return ;;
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

# report: end every other wait and print what they and this one found, with what
# to do. TAIL_TEXT, when set, is the outcome that ended the listen, and carries
# its own next command. A line that arrived as the wait was stopped has already
# been marked as read, so it is printed too.
report() {
    local tail_text=${1:-} pid bus drain=() errors=0 line opening='Start this'
    trap '' TERM INT HUP USR1
    stop_children
    for pid in "${!KIND[@]}"; do gather "${KIND[$pid]}" "${BASE[$pid]}"; done
    for line in "${MAIL[@]}"; do
        printf 'MAIL %s\n' "$line"
        if [[ $line == error:* ]]; then errors=1; fi
    done
    for line in "${HOST[@]:0:MAX_HOST_LINES}"; do
        printf 'HOST %s\n  %s\n' "$line" "$(host_action "$line")"
    done
    if ((${#HOST[@]} > MAX_HOST_LINES)); then echo "and $((${#HOST[@]} - MAX_HOST_LINES)) more"; fi
    if ((errors)); then echo 'The watcher tries again by itself. Report this line if it repeats.'; fi
    if ((${#MAIL[@]})); then
        while IFS= read -r bus; do
            case $bus in
                '') ;;
                default) drain+=('the shared bus (no bus argument)') ;;
                *) drain+=("bus \"$bus\"") ;;
            esac
        done < <(pid_files)
        printf 'Drain with bus-receive, agent_id "%s": %s. Repeat each until remaining_pending is 0.\n' \
            "$NAME" "$(joined ', then ' "${drain[@]:-every bus you joined}")"
        opening='Then start this'
    fi
    if [[ -n $tail_text ]]; then
        printf '%s\n' "$tail_text"
    else
        printf '%s again in the background (%s), and only then act on it:\n  %s\n' \
            "$opening" "$BACKGROUND" "$LISTEN_LINE"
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
    report "Stopped by a signal. Drain every bus, then start this again in the background: $LISTEN_LINE"
    exit 143
}

on_replaced() {
    trap '' TERM INT HUP USR1
    echo "Replaced by a newer listener for $NAME. Nothing to do."
    exit 0
}

# next_child: wait for a child to end and set ENDED to its pid and ENDED_RC to
# its status.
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

# DOWN holds, for each bus whose watcher stopped, when it was first missed or
# last repaired. REPAIRS holds the times of its repairs. REPAIRING is the bus a
# running --detach is for.
declare -A DOWN=() REPAIRS=()
REPAIRING=''
readonly MAX_REPAIRS=3
readonly REPAIR_WINDOW=3600

# stopped_parked, stopped_gone, stopped_failing BUS: report a bus that listen
# will not arm again.
stopped_parked() {
    report "$1 is parked and its watcher has ended: not restarted. At your next bring-up run: $(up_line)"
    exit 0
}
stopped_gone() {
    if [[ -z $(pid_files) ]]; then
        report "No bus is watched for $NAME. If you left the fleet, do nothing. Otherwise run: $(up_line)"
    else
        report "$1 is no longer watched. If you left it, start this again in the background: $LISTEN_LINE. Otherwise run: $(up_line "$1")"
    fi
    exit 0
}
stopped_failing() {
    local quoted
    printf -v quoted '%q' "$1"
    report "The watcher for $1 keeps stopping ($MAX_REPAIRS repairs in an hour): you cannot hear $1. Run once: $(up_line "$1"). If it stops again, report it, then hear the others with: $SELF leave --bus $quoted $ID_TEXT, and start listen again."
    exit 1
}

# start_short_wait: wait for mail while a stopped watcher settles, so that the
# other buses are still heard.
start_short_wait() { start_bus_wait 2; }

# watcher_missing BUS: give the watcher on BUS time to come back, then arm it
# again. BUS is `*` when nothing is watched. A pid file with no park mark is what
# a crash or a service restart leaves; a park or a leave is never undone, since
# --detach would clear the mark or register the agent again.
watcher_missing() {
    local bus=$1 now=$EPOCHSECONDS since time recent=()
    since=${DOWN[bus:$bus]:-$now}
    DOWN[bus:$bus]=$since
    if ((now - since < SETTLE_SECONDS)); then
        start timer sleep 1
        return
    fi
    if [[ $bus == '*' ]]; then
        if [[ -z $(pid_files) ]]; then stopped_gone "$bus"; fi
        # Something was armed since that answer; the next wait covers it.
        start_short_wait
        return
    fi
    probe "$bus"
    if [[ -n $F_PARKED ]]; then stopped_parked "$bus"; fi
    if ! has_pid_file "$bus"; then stopped_gone "$bus"; fi
    for time in ${REPAIRS[bus:$bus]:-}; do
        if ((now - time < REPAIR_WINDOW)); then recent+=("$time"); fi
    done
    if ((${#recent[@]} >= MAX_REPAIRS)); then stopped_failing "$bus"; fi
    REPAIRS[bus:$bus]="${recent[*]} $now"
    REPAIRING=$bus
    on_bus "$bus"
    start repair "$WATCH" --detach --poll-ms 250 "${ON[@]}" "${ID[@]}"
}

# watchers_back: every watcher was running for a whole wait, so a bus that was
# missed is back, unless its pid file went, which drops it from the wait.
watchers_back() {
    local key bus
    for key in "${!DOWN[@]}"; do
        bus=${key#bus:}
        if [[ $bus != '*' ]] && ! has_pid_file "$bus"; then stopped_gone "$bus"; fi
    done
    DOWN=()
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
            if ((${#HOST[@]})); then report; exit 0; fi
            start_fleet_wait
            ;;
        *) unknown "$1" "$2" ;;
    esac
}

# bus_answer BASE STATUS: act on the end of the wait for mail.
bus_answer() {
    local line
    line=$(head -n 1 "$1.out" | plain)
    case $2:$line in
        0:bus:* | 0:error:*) gather bus "$1"; report; exit 0 ;;
        '0:idle '*) watchers_back; start_bus_wait "$WAKE_SECONDS" ;;
        '1:nowatcher bus='*) watcher_missing "${line#nowatcher bus=}" ;;
        *) unknown "$1" "$2" ;;
    esac
}

cmd_listen() {
    local kind base
    trap listen_cleanup EXIT
    trap on_signal TERM INT HUP
    trap on_replaced USR1
    take_over
    if [[ -n $SESSION ]]; then start session tail --pid="$SESSION" -s 5 -f /dev/null; fi
    start_bus_wait "$WAKE_SECONDS"
    if ((LEADER)); then start_fleet_wait; fi
    while :; do
        next_child
        if [[ -z $ENDED ]]; then
            report "Listening stopped: no wait is running. Report it and start this again once: $LISTEN_LINE. If it repeats, stop."
            exit 1
        fi
        [[ -n ${KIND[$ENDED]:-} ]] || continue
        kind=${KIND[$ENDED]} base=${BASE[$ENDED]}
        case $kind in
            session) exit 0 ;;
            bus) bus_answer "$base" "$ENDED_RC" ;;
            fleet) fleet_answer "$base" "$ENDED_RC" ;;
            timer) start_short_wait ;;
            repair) DOWN[bus:$REPAIRING]=$EPOCHSECONDS; start_short_wait ;;
        esac
        # Forgotten only now: a signal during the work above still finds its lines.
        unset "KIND[$ENDED]" "BASE[$ENDED]"
        rm -f "$base.out" "$base.err"
    done
}

"cmd_$VERB"
