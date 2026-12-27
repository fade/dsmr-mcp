#!/usr/bin/env bash
#
# Out of band test of skills/bus-watch/bus-listen.sh, run by `make test-bus-listen`.
#
# dsmr-bus-watch is a stub that logs its arguments and replays answers recorded
# from the real binary (see tests/scripts/fixtures/bus-listen/SOURCE). git runs
# for real in scratch repositories, and a sleep stands in for the session. The
# state home is a scratch directory, so nothing reaches a live bus or listener.
#
# Usage: tests/scripts/bus-listen-test.sh

set -uo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
REAL_SCRIPT=$REPO_ROOT/skills/bus-watch/bus-listen.sh
SCRIPT=$REAL_SCRIPT
FIXTURES=$REPO_ROOT/tests/scripts/fixtures
BL=$FIXTURES/bus-listen
LIVE=$FIXTURES/bus-watch-park/check-live-live.out

for v in $(env | sed -n 's/^\(DSMR_[A-Za-z0-9_]*\)=.*/\1/p'); do unset "$v"; done
unset CLAUDE_PID GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
WORK=$(mktemp -d "${TMPDIR:-/tmp}/bus-listen-test.XXXXXX") || exit 1
WORK=$(cd "$WORK" && pwd -P)
export HOME=$WORK/home GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
export TMPDIR=$WORK/tmp
export DSMR_BUS_LISTEN_WAKE_SECONDS=1 DSMR_BUS_LISTEN_SETTLE_SECONDS=1 DSMR_BUS_LISTEN_PROVE_SECONDS=1
mkdir -p "$HOME" "$TMPDIR" "$WORK/bin"

PASSED=0
FAILED=0
ok()   { printf '  ok    %s\n' "$1"; PASSED=$((PASSED + 1)); return 0; }
bad()  { printf '  FAIL  %s\n        %s\n' "$1" "${2:-}"; FAILED=$((FAILED + 1)); return 0; }
note() { printf '\n%s\n' "$1"; }
# check_that LABEL COMMAND...: run COMMAND and report it with the last output.
check_that() {
    local label=$1
    shift
    if "$@"; then ok "$label"; else bad "$label" "exit ${RC:-?}: ${OUT:-<no output>}"; fi
}
has()   { [[ $OUT == *"$1"* ]]; }
lacks() { [[ $OUT != *"$1"* ]]; }
exits() { [[ $RC == "$1" ]]; }

# The stub. KEY is the verb with its bus: wake, fleet, detach.B, live.B,
# control.B, restore.B, reap.B, reap.all, park, host-status. B is default when
# no --bus is given. Answers wait in $CASE/q/KEY as N.out with N.err, N.rc, and
# N.before (shell text run first). The last answer of a key stays, so a probe can be
# repeated; a wait takes each answer once, unless N.sticky is there, and with
# none left it blocks, as the real one does. N.late holds an answer that is
# printed only when the wait is ended by SIGTERM.
cat >"$WORK/bin/dsmr-bus-watch" <<'STUB'
#!/usr/bin/env bash
verb='' bus=default all='' namespace='' args="$*"
while (($#)); do
    case $1 in
        --wake) verb=wake ;;
        --fleet-log) verb=fleet ;;
        --detach | --park | --reap | --host-status) verb=${1#--} ;;
        --check-live) verb=live ;;
        --host-restore) verb=restore ;;
        --all-buses) all=1 ;;
        --bus) bus=$2; shift ;;
        --namespace) namespace=$2; shift ;;
    esac
    shift
done
printf '%s\n' "$args" >>"$CASE/argv.log"
[[ -z ${DSMR_BUS_SELECTOR:-} ]] || echo "selector leaked: $args" >>"$CASE/argv.log"
if [[ $verb == live && $namespace == /nonexistent/ ]]; then verb=control; fi
case $verb in
    detach | live | control | restore) key=$verb.$bus ;;
    reap) key=reap.${all:+all}; if [[ -z $all ]]; then key=reap.$bus; fi ;;
    *) key=$verb ;;
esac
queue=$CASE/q/$key
next() { find "$queue" -name '*.out' 2>/dev/null | sort | head -n 1; }
if [[ $verb == wake || $verb == fleet ]]; then
    echo "$$" >>"$CASE/pids"
    until item=$(next) && [[ -n $item ]]; do sleep 0.05; done
    base=${item%.out}
    if [[ -e $base.late ]]; then
        trap 'cat "$base.out"; exit 0' TERM
        while :; do sleep 0.05; done
    fi
else
    item=$(next)
    if [[ -z $item ]]; then echo "stub: no answer for $key" >&2; exit 70; fi
    base=${item%.out}
    if (($(find "$queue" -name '*.out' | wc -l) == 1)); then : >"$base.sticky"; fi
fi
if [[ -e $base.before ]]; then source "$base.before"; fi
cat "$base.out"
if [[ -e $base.err ]]; then cat "$base.err" >&2; fi
rc=$(cat "$base.rc")
if [[ ! -e $base.sticky ]]; then rm -f "$base".*; fi
exit "$rc"
STUB
chmod 755 "$WORK/bin/dsmr-bus-watch"
export DSMR_BUS_WATCH=$WORK/bin/dsmr-bus-watch

STARTED=()
CASES=0
# The one place a process of a case can be left behind is a failing case.
cleanup() {
    local pid
    for pid in "${STARTED[@]}" $(cat "$WORK"/case.*/pids 2>/dev/null); do kill -KILL "$pid" 2>/dev/null; done
    rm -rf "$WORK"
}
trap cleanup EXIT

# fresh: a new case. Its repository and agent carry the names the answers were
# recorded with, so they replay byte for byte.
fresh() {
    CASES=$((CASES + 1))
    rm -rf "${TMPDIR:?}"/*
    export CASE=$WORK/case.$CASES
    export XDG_STATE_HOME=$CASE/state
    WATCHES=$XDG_STATE_HOME/dsmr-mcp/watch
    REPO=$CASE/capture-probe
    mkdir -p "$WATCHES" "$REPO" "$CASE/q"
    : >"$CASE/argv.log"
    : >"$CASE/pids"
    ANSWERS=100
    unset CLAUDE_PID DSMR_BUS_AGENT DSMR_BUS_SELECTOR
    put host-status "$FIXTURES/host-status/not-installed.out"
}

# put KEY FILE [SED]: queue the recorded answer FILE, edited by SED if given.
# RC_IS overrides the recorded exit status.
put() {
    local base file=$2
    ANSWERS=$((ANSWERS + 1))
    base=$CASE/q/$1/$ANSWERS
    mkdir -p "$CASE/q/$1"
    if [[ -e ${file%.out}.err ]]; then cp "${file%.out}.err" "$base.err"; fi
    if [[ -n ${RC_IS:-} ]]; then
        echo "$RC_IS" >"$base.rc"
    elif [[ -e ${file%.out}.rc ]]; then
        cp "${file%.out}.rc" "$base.rc"
    else
        echo 0 >"$base.rc"
    fi
    sed "${3:-}" "$file" >"$base.new"
    mv "$base.new" "$base.out"
}
# put_with WHAT CONTENT KEY FILE [SED]: the same with a .before, .late, or .sticky file
# beside the answer, written first so a waiting stub cannot miss it.
put_with() {
    local what=$1 content=$2
    shift 2
    mkdir -p "$CASE/q/$1"
    printf '%s\n' "$content" >"$CASE/q/$1/$((ANSWERS + 1)).$what"
    put "$@"
}
queue_empty() { [[ -z $(find "$CASE/q/$1" -name '*.out' 2>/dev/null) ]]; }

# watched BUS: a pid file for this case's agent on BUS.
watched() { printf '939427\n%s\n' "$REPO/capture-probe" >"$WATCHES/$1--capture-probe--0991483e.pid"; }
# right_bus BUS: the answers of a bus that arms and proves. Only capture-probe
# was recorded, so another BUS is an edit of its name.
right_bus() {
    put "detach.$1" "$BL/detach-new.out" "s/bus=capture-probe/bus=$1/"
    put "live.$1" "$LIVE" "s/bus=capture-probe/bus=$1/"
    put "control.$1" "$BL/control-dead.out" "s/bus=capture-probe/bus=$1/"
}

# run ARGUMENT...: run the script in the case's repository; sets OUT and RC.
run() {
    OUT=$(cd "$REPO" && "$SCRIPT" "$@" 2>&1)
    RC=$?
}
called()    { grep -qF -- "$1" "$CASE/argv.log"; }
uncalled()  { ! called "$1"; }
detaches()  { [[ $(grep -c -- --detach "$CASE/argv.log") == "$1" ]]; }

until_true() {
    local tries=$(($1 * 20))
    shift
    until "$@"; do
        if ((tries-- <= 0)); then return 1; fi
        sleep 0.05
    done
}
gone() { ! kill -0 "$1" 2>/dev/null; }

# listen ARGUMENT...: start the listener; its pid goes to LISTEN.
listen() {
    (cd "$REPO" && exec "$SCRIPT" listen "$@") >"$CASE/listen.out" 2>&1 &
    LISTEN=$!
    STARTED+=("$LISTEN")
}
# returned SECONDS: wait for the listener to end by itself; sets OUT and RC.
returned() {
    local late=0
    until_true "$1" gone "$LISTEN" || late=1
    if ((late)); then kill -TERM "$LISTEN" 2>/dev/null; until_true 3 gone "$LISTEN" || kill -KILL "$LISTEN" 2>/dev/null; fi
    wait "$LISTEN" 2>/dev/null
    RC=$?
    OUT=$(cat "$CASE/listen.out")
    if ((late)); then OUT="never returned: $OUT"; return 1; fi
}
silent() { OUT=$(cat "$CASE/listen.out"); RC=running; [[ -z $OUT ]] && kill -0 "$LISTEN" 2>/dev/null; }
children_gone() {
    local pid
    while read -r pid; do gone "$pid" || return 1; done <"$CASE/pids"
}
mail() { put wake "$BL/bus-line.out"; }
session() {
    (cd "$REPO" && exec env "$@" sleep 300) &
    CLAUDE_PID=$!
    export CLAUDE_PID
    STARTED+=("$CLAUDE_PID")
    until_true 5 grep -qx sleep "/proc/$CLAUDE_PID/comm"
}

# Each case below that a guard protects is a function that succeeds when the
# script behaves, so that the same case can be run on a copy without the guard.

# mutant LABEL OLD NEW CASE_FUNCTION: replace OLD in a copy of the script, and
# require CASE_FUNCTION to fail on the copy.
MUTANTS=0
mutant() {
    local text dir
    MUTANTS=$((MUTANTS + 1))
    dir=$WORK/mutant.$MUTANTS
    mkdir -p "$dir"
    text=$(<"$REAL_SCRIPT")
    if [[ $text != *"$2"* ]]; then bad "$1" "the text to remove is not in the script: $2"; return; fi
    printf '%s\n' "${text/"$2"/"$3"}" >"$dir/bus-listen.sh"
    chmod 755 "$dir/bus-listen.sh"
    if cmp -s "$dir/bus-listen.sh" "$REAL_SCRIPT"; then bad "$1" "the copy does not differ"; return; fi
    SCRIPT=$dir/bus-listen.sh
    if "$4"; then bad "$1" "the case still passes: $OUT"; else ok "$1"; fi
    SCRIPT=$REAL_SCRIPT
}

note "listen: mail"
fresh; watched capture-probe; watched default
put wake "$BL/idle.out"; put wake "$BL/idle.out"
listen
check_that "two idle returns are taken" until_true 5 queue_empty wake
sleep 0.3
check_that "two idle returns print nothing" silent
mail
check_that "mail ends it" returned 5
check_that "mail exits 0" exits 0
check_that "the mail line comes first" test "$(head -n 1 "$CASE/listen.out")" = "MAIL $(cat "$BL/bus-line.out")"
check_that "both buses are named to drain, the shared one in words" has \
    'agent_id "capture-probe": bus "capture-probe", then the shared bus (no bus argument). Repeat each'
check_that "no idle line is shown" lacks idle
check_that "the last line starts it again" test "$(tail -n 1 "$CASE/listen.out")" = \
    "  $SCRIPT listen --agent capture-probe --namespace $REPO/"
check_that "both waits resume from the saved place" called "--wake --wait-for-arm --wake-seconds 1 --all-buses"

fresh; watched capture-probe
put wake "$BL/error-line.out"
listen; returned 5
check_that "an error line is reported" has "MAIL error: detached watcher"
check_that "an error line says the watcher tries again" has "The watcher tries again by itself."
check_that "an error line exits 0" exits 0

fresh; watched capture-probe
# An answer no wake gives: the recorded liveness line.
put wake "$LIVE"
listen; returned 5
check_that "an unknown answer exits 1" exits 1
check_that "an unknown answer is shown with its exit" has $'(exit 0):\nlive pid='
check_that "an unknown answer is started again only once" has "If it repeats, stop."

fresh; watched capture-probe
put_with late 1 wake "$BL/bus-line.out"
put_with before 'sleep 0.3' fleet "$BL/fleet-error-service-failed.out"
listen --leader; returned 5
check_that "mail that arrives as the host line ends the wait is printed" has "MAIL bus:1833"
in_order() { [[ $OUT == *MAIL*HOST*Drain*'Then start this again'* ]]; }
check_that "mail, then the host line, then what to do" in_order

fresh; watched capture-probe
# Control characters in a line another agent wrote: an edit of the recording.
put wake "$BL/bus-line.out" $'s/to=delta/to=\033[2Jdelta/'
listen; returned 5
check_that "control characters are removed" has 'to=[2Jdelta'

note "listen: the host's fleet log"
quiet_fleet_lines() {
    fresh; watched capture-probe
    put fleet "$BL/fleet-warn-memory-pressure.out"
    put fleet "$BL/fleet-warn-session-lapsed.out"
    put fleet "$BL/fleet-info-degraded.out"
    put fleet "$BL/idle.out"
    listen --leader
    until_true 5 queue_empty fleet || { returned 0; return 1; }
    sleep 0.3
    silent
}
check_that "routine lines print nothing" quiet_fleet_lines
put fleet "$BL/fleet-error-service-failed.out"
check_that "a severe line ends it" returned 5
check_that "a severe line exits 0" exits 0
check_that "a severe line carries its action" has $'HOST 2026-12-26T09:55:33Z FLEET ERROR code=service-failed'
check_that "a failed service is footered" has '  Footer it until ~/.local/bin/dsmr-bus-watch --host-status reads state=alive.'
check_that "no mail, no drain" lacks Drain
check_that "the closing line opens with Start this" has "Start this again in the background"
check_that "it starts again as a leader" has "listen --leader --agent capture-probe"
# shellcheck disable=SC2016  # the script's own text
mutant "without the quiet-line filter a routine line wakes" 'if quiet_line "$line"; then continue; fi' '' quiet_fleet_lines

fresh; watched capture-probe
cat "$BL/fleet-warn-memory-pressure.out" "$BL/fleet-error-memory-pressure-unrelieved.out" \
    "$BL/fleet-warn-session-lapsed.out" >"$CASE/mixed.out"
put fleet "$CASE/mixed.out"
listen --leader; returned 5
check_that "a mixed read prints the line that matters" has "HOST 2026-12-02T06:55:44Z FLEET ERROR code=memory-pressure-unrelieved"
check_that "unrelieved pressure goes to the operator" has "  Tell the operator now: he decides what to park or stop."
check_that "a mixed read leaves the routine lines out" test "$(grep -c '^HOST' <<<"$OUT")" = 1

# fleet_case FILE SED: listen as a leader until this one line ends the wait.
fleet_case() {
    fresh; watched "${JOINED:-capture-probe}"
    put fleet "$1" "${2:-}"
    listen --leader; returned 5
}
# No unrelieved line is ever at WARN; the edit shows the code is matched whole.
fleet_case "$BL/fleet-error-memory-pressure-unrelieved.out" 's/FLEET ERROR/FLEET WARN/'
check_that "memory-pressure-unrelieved is not memory-pressure" has "Tell the operator now"
# No line with an unreadable level was recorded.
fleet_case "$BL/fleet-warn-session-lapsed.out" 's/FLEET WARN/FLEET WRN/'
check_that "a line with no readable level returns" has "HOST 2026-12-26T21:52:20Z FLEET WRN"
fleet_case "$BL/fleet-warn-session-lapsed.out" 's/code=session-lapsed bus=alpha //'
check_that "a line with no code returns with the general action" has "Act on it, or footer it until the log says recovered."
fleet_case "$BL/fleet-warn-unclean-restart.out"
check_that "any other code gets the general action" has "  Run ~/.local/bin/dsmr-bus-watch --host-status. Act on it"
fleet_case "$BL/fleet-warn-degraded.out"
check_that "a bus that is not joined belongs to its leader" has "  beta is another fleet's: leave it to its leader."
JOINED=beta fleet_case "$BL/fleet-warn-degraded.out"
check_that "a joined bus that is degraded is armed again" has "  Run: $SCRIPT up --leader --agent capture-probe"
# Neither code was ever recorded.
fleet_case "$BL/fleet-error-memory-pressure-unrelieved.out" 's/code=[a-z-]*/code=breaker-tripped/;s/bus=-/bus=beta/'
check_that "a tripped breaker goes to the operator, whatever the bus" has "Tell the operator now"
fleet_case "$BL/fleet-warn-session-lapsed.out" 's/code=[a-z-]*/code=worker-resume-failed/'
check_that "a worker that did not resume is told to its sister" has "Tell the sister whose session it was that her image state is gone."
fresh; watched capture-probe
for _ in {1..25}; do cat "$BL/fleet-error-service-failed.out"; done >"$CASE/many.out"
put fleet "$CASE/many.out"
listen --leader; returned 5
check_that "at most 20 host lines are printed" test "$(grep -c '^HOST' <<<"$OUT")" = 20
check_that "the rest are counted" has "and 5 more"

fresh; watched capture-probe
put fleet "$BL/noservice.out"
listen --leader
check_that "noservice is taken" until_true 5 queue_empty fleet
sleep 0.3
check_that "noservice prints nothing" silent
check_that "noservice is asked once" test "$(grep -c -- --fleet-log "$CASE/argv.log")" = 1
mail
check_that "mail is still heard without a service" returned 5
check_that "that mail is printed" has "MAIL bus:1833"

fresh; watched capture-probe
listen; sleep 0.3
check_that "without --leader the fleet log is not read" uncalled --fleet-log
kill "$LISTEN"; returned 5

note "listen: a watcher that stopped"
fresh; watched capture-probe
put wake "$BL/nowatcher-named.out"; put wake "$BL/idle.out"
listen
check_that "a watcher that comes back is taken" until_true 5 queue_empty wake
sleep 0.3
check_that "a watcher that comes back prints nothing" silent
check_that "a watcher that comes back is not armed again" detaches 0
mail; returned 5
check_that "mail after it is printed" has "MAIL bus:1833"

repaired() {
    fresh; watched capture-probe
    put wake "$BL/nowatcher-named.out"; put wake "$BL/nowatcher-named.out"; put wake "$BL/idle.out"
    # Dead without a park mark: the recording had one, so it is an edit.
    put live.capture-probe "$BL/stale-parked.out" "s/ parked=1//"
    put detach.capture-probe "$BL/detach-new.out"
    listen
    until_true 8 queue_empty wake || { returned 0; return 1; }
    sleep 0.3
    silent && detaches 1
}
check_that "a dead watcher is repaired once, in silence" repaired
check_that "the repair names the bus" called "--detach --poll-ms 250 --bus capture-probe --agent capture-probe --namespace $REPO/"
mail; returned 5
check_that "mail after a repair is printed" has "MAIL bus:1833"

parked_stays_parked() {
    fresh; watched capture-probe
    put wake "$BL/nowatcher-named.out"; put_with sticky 1 wake "$BL/nowatcher-named.out"
    put live.capture-probe "$BL/stale-parked.out"
    put detach.capture-probe "$BL/detach-new.out"
    listen
    returned 5 && detaches 0 && exits 0 && has "capture-probe is parked and its watcher has ended: not restarted."
}
check_that "a parked bus is reported and never armed" parked_stays_parked
check_that "a parked bus says how to come back" has "At your next bring-up run: $SCRIPT up --agent"
# shellcheck disable=SC2016  # the script's own text
mutant "without the park guard a park is undone" 'if [[ -n $F_PARKED ]]; then stopped_parked' \
    'if false; then stopped_parked' parked_stays_parked

fresh; watched capture-probe; watched default
put wake "$BL/nowatcher-named.out"
put_with before "rm -f '$WATCHES'/capture-probe--*.pid" wake "$BL/idle.out"
put detach.capture-probe "$BL/detach-new.out"
listen
check_that "a bus that was left ends the wait" returned 5
check_that "a bus that was left is not armed" detaches 0
check_that "a bus that was left exits 0" exits 0
check_that "a bus that was left gives both next steps" has "capture-probe is no longer watched. If you left it, start this again"

fresh; watched default
put wake "$BL/nowatcher-named.out"; put_with sticky 1 wake "$BL/nowatcher-named.out"
put live.capture-probe "$BL/stale-parked.out" "s/ parked=1//"
put detach.capture-probe "$BL/detach-new.out"
listen; returned 5
check_that "no pid file, no repair" detaches 0
check_that "no pid file is reported" has "capture-probe is no longer watched."

fresh
put_with sticky 1 wake "$BL/nowatcher-all.out"
listen
check_that "nothing watched ends the wait" returned 5
check_that "nothing watched exits 0" exits 0
check_that "nothing watched is said" has "No bus is watched for capture-probe. If you left the fleet, do nothing."
check_that "nothing watched arms nothing" detaches 0

fresh; watched capture-probe
put wake "$BL/nowatcher-all.out"; put wake "$BL/nowatcher-all.out"; put wake "$BL/idle.out"
listen
check_that "a bus armed since nothing was watched is taken" until_true 5 queue_empty wake
sleep 0.3
check_that "a bus armed since nothing was watched prints nothing" silent
kill -TERM "$LISTEN"; returned 5

keeps_failing() {
    fresh; watched capture-probe
    put_with sticky 1 wake "$BL/nowatcher-named.out"
    put live.capture-probe "$BL/stale-parked.out" "s/ parked=1//"
    put detach.capture-probe "$BL/detach-new.out"
    listen
    returned 14 && detaches 3 && exits 1 && has "The watcher for capture-probe keeps stopping (3 repairs in an hour)"
}
check_that "a repair that keeps failing stops after three" keeps_failing
check_that "it says how to hear the others" has "leave --bus capture-probe --agent capture-probe"
mutant "without the bound the repairs go on" 'readonly MAX_REPAIRS=3' 'readonly MAX_REPAIRS=99' keeps_failing

note "listen: how it ends"
started() { [[ $(wc -l <"$CASE/pids") -ge $1 ]]; }
no_traces() { children_gone && [[ -z $(find "$TMPDIR" "$XDG_STATE_HOME/dsmr-mcp/listen" -mindepth 1 2>/dev/null) ]]; }

fresh; watched capture-probe; session
listen --leader
until_true 5 started 2
CHILD_PIDS=$(pgrep -P "$LISTEN" | tr '\n' ' ')
check_that "two waits and the session watch are running" test "$(wc -w <<<"$CHILD_PIDS")" = 3
kill -TERM "$LISTEN"
check_that "SIGTERM ends it" returned 5
check_that "SIGTERM exits 143" exits 143
check_that "SIGTERM says what to do" has "Stopped by a signal. Drain every bus, then start this again in the background: $SCRIPT listen --leader"
all_gone() { local p; for p in $CHILD_PIDS; do gone "$p" || return 1; done; }
check_that "SIGTERM leaves no child" all_gone
check_that "SIGTERM leaves no file" no_traces

# With no setpriv on the PATH, nothing but the script itself ends its children.
BARE=$WORK/bare
mkdir -p "$BARE"
for tool in bash cat cksum cut date dirname env find git head mkdir mktemp mv readlink rm sed sleep sort tail tr wc; do
    ln -s "$(command -v "$tool")" "$BARE/$tool"
done
newest_wins() {
    local first second old_path=$PATH status=0
    fresh; watched capture-probe
    PATH=$BARE
    listen; first=$LISTEN
    PATH=$old_path
    until_true 5 started 1 || status=1
    CHILD_PIDS=$(cat "$CASE/pids")
    mv "$CASE/listen.out" "$CASE/first.out"
    listen; second=$LISTEN
    until_true 5 started 2 || status=1
    until_true 5 gone "$first" || status=1
    wait "$first"; RC=$?
    OUT=$(cat "$CASE/first.out")
    { all_gone && exits 0 && [[ $OUT == "Replaced by a newer listener for capture-probe. Nothing to do." ]]; } || status=1
    kill -0 "$second" 2>/dev/null || status=1
    # The second one's TERM goes through its own path; it is not what is judged.
    kill -TERM "$second" 2>/dev/null
    until_true 5 gone "$second"
    # shellcheck disable=SC2046  # one word per pid
    kill -KILL $(cat "$CASE/pids") 2>/dev/null
    return "$status"
}
check_that "a newer listen replaces the older, which leaves no child" newest_wins
mutant "without the EXIT trap the older one leaves its child" 'trap listen_cleanup EXIT' 'trap - EXIT' newest_wins

fresh; watched capture-probe
mkdir -p "$XDG_STATE_HOME/dsmr-mcp/listen"
sleep 300 & BYSTANDER=$!
STARTED+=("$BYSTANDER")
listen; until_true 5 started 1
RECORD=$(find "$XDG_STATE_HOME/dsmr-mcp/listen" -type f)
kill -TERM "$LISTEN"; returned 5
stat_line=$(<"/proc/$BYSTANDER/stat"); read -ra stat_fields <<<"${stat_line##*) }"
echo "$BYSTANDER ${stat_fields[19]}" >"$RECORD"
listen; until_true 5 started 2
check_that "a record naming another program signals nothing" kill -0 "$BYSTANDER"
kill -TERM "$LISTEN"; returned 5
kill "$BYSTANDER"

fresh; watched capture-probe; session
listen; until_true 5 started 1
kill "$CLAUDE_PID"; wait "$CLAUDE_PID" 2>/dev/null
check_that "the end of the session ends it" returned 8
check_that "the end of the session exits 0" exits 0
check_that "the end of the session prints nothing" test -z "$OUT"
check_that "the end of the session leaves nothing" no_traces

if command -v setpriv >/dev/null 2>&1; then
    fresh; watched capture-probe; session
    listen --leader; until_true 5 started 2
    CHILD_PIDS=$(pgrep -P "$LISTEN" | tr '\n' ' ')
    kill -KILL "$LISTEN"; wait "$LISTEN" 2>/dev/null
    check_that "SIGKILL leaves no child" until_true 3 all_gone
fi

fresh; watched capture-probe
listen --bus alpha; returned 5
check_that "listen takes no --bus" exits 2
DSMR_BUS_LISTEN_WAKE_SECONDS=0 run listen
check_that "a wait of 0 seconds is refused" exits 2

note "up: two buses"
fresh; right_bus capture-probe; right_bus leaders
run up --bus capture-probe --leader
check_that "both right exits 0" exits 0
check_that "both are named" has "armed capture-probe on capture-probe, leaders"
START_LINE=$(sed -n 2,3p <<<"$OUT")
check_that "the START line is the command to run" test "$START_LINE" = \
    "START in the background now (run_in_background: true, timeout: 7200000):
  $SCRIPT listen --leader --agent capture-probe --namespace $REPO/"
check_that "the check line names both buses" has \
    "  $SCRIPT check --leader --bus capture-probe --bus leaders --agent capture-probe --namespace $REPO/"
check_that "each bus has its control" test "$(grep -c -- '--namespace /nonexistent/' "$CASE/argv.log")" = 2
check_that "a leader without a service is told once" test "$(grep -c 'no host bus service here: listen hears mail only.' <<<"$OUT")" = 1

fresh; right_bus capture-probe
run up --bus capture-probe
check_that "a worker without a service is told nothing" lacks "note: no host"
mkdir -p "$HOME/skills dir"
cp "$REAL_SCRIPT" "$HOME/skills dir/bus-listen.sh"
SCRIPT="$HOME/skills dir/bus-listen.sh"
run up --bus capture-probe
check_that "a path under HOME is printed with ~" has "  ~/skills\\ dir/bus-listen.sh listen"
SCRIPT=$REAL_SCRIPT

fresh; right_bus default
DSMR_BUS_SELECTOR=elsewhere run up --bus default
check_that "the shared bus is armed" has "armed capture-probe on default"
check_that "the shared bus is asked for by no --bus" uncalled "--bus default"
check_that "and the inherited selector is out of the way" uncalled "selector leaked"

wrong_bus_fails() {
    fresh; right_bus capture-probe
    rm -r "$CASE/q/live.capture-probe"
    put live.capture-probe "$LIVE" 's/bus=capture-probe/bus=default/'
    run up --bus capture-probe
    exits 1 && has "FAILED capture-probe: the watch answers for default." && lacks START
}
check_that "a watch on another bus fails" wrong_bus_fails
# shellcheck disable=SC2016  # the script's own text
mutant "without the bus comparison a watch on another bus passes" '&& $F_BUS == "$1" ' '' wrong_bus_fails

fresh; right_bus capture-probe; right_bus alpha
rm -r "$CASE/q/live.alpha"
put live.alpha "$BL/control-dead.out" 's/bus=capture-probe/bus=alpha/'
run up --bus capture-probe --bus alpha
check_that "one dead bus exits 1" exits 1
check_that "the dead bus is not listed as armed" has $'armed capture-probe on capture-probe\n'
check_that "the dead bus has its command" has "FAILED alpha: no live watcher after 1 s (dead bus=alpha readers=0). Run once: $SCRIPT up --bus alpha"
check_that "the listener is still to be started" has START

fresh; right_bus capture-probe
rm -r "$CASE/q/live.capture-probe"
put live.capture-probe "$BL/control-dead.out"; put live.capture-probe "$LIVE"
run up --bus capture-probe
check_that "a watch that shows late is right" exits 0

fresh; right_bus capture-probe
rm -r "$CASE/q/control.capture-probe"
put control.capture-probe "$LIVE"
run up --bus capture-probe
check_that "a control that answers live fails" has "FAILED capture-probe: the probe for an agent that does not exist answered"
check_that "a control that answers live exits 1" exits 1

fresh; right_bus capture-probe
rm -r "$CASE/q/live.capture-probe"
put live.capture-probe "$FIXTURES/bus-watch-park/check-live-parked.out"
run up --bus capture-probe
check_that "a park mark that stays fails" has "FAILED capture-probe: the park mark is still set."

fresh; right_bus capture-probe
rm -r "$CASE/q/live.capture-probe"
put live.capture-probe "$BL/dead-old-binary.out"
run up --bus capture-probe
check_that "a binary without the reader count fails" has "FAILED capture-probe: dsmr-bus-watch is too old to answer. The leader runs make deploy REF=<sha>"

fresh
put detach.default "$BL/bad-bus-name.out"
run up --bus default
check_that "a refused name fails" has "FAILED default: the name is refused"
fresh
# No failed --detach was recorded: the refusal's text with the documented status.
RC_IS=1 put detach.alpha "$BL/bad-bus-name.out"
run up --bus alpha
check_that "a failed arm shows the first line of the reason" has "FAILED alpha: --detach exited 1: dsmr-bus-watch: dsmr-mcp bus: refusing"
check_that "with no bus right there is nothing to start" lacks START

note "up: the notes"
fresh; right_bus capture-probe
DSMR_BUS_AGENT=other DSMR_BUS_SELECTOR=elsewhere run up --bus capture-probe
check_that "an inherited name is replaced and said" has "note: the environment says other, this tree is capture-probe: using capture-probe."
check_that "a note alone exits 0" exits 0

fresh; right_bus capture-probe
run up --bus capture-probe --agent borrowed
check_that "another name is said" has "note: this registers your own session as borrowed at $REPO/. To look at another agent, use check."

fresh; right_bus capture-probe; session DSMR_BUS_SELECTOR=elsewhere SECRET=hidden-value
run up --bus capture-probe
check_that "tools on another bus are said" has \
    "note: this session's bus tools speak on elsewhere, not on capture-probe: run direnv allow"
check_that "nothing else of the environment is shown" lacks hidden-value
fresh; right_bus capture-probe; session DSMR_BUS_SELECTOR=capture-probe
run up --bus capture-probe
check_that "tools on the same bus are not mentioned" lacks "bus tools speak"

fresh; right_bus capture-probe; watched capture-probe; watched beta
run up --bus capture-probe
check_that "a bus that was not asked for is said" has \
    "note: also watched: beta. If you did not join it, run: $SCRIPT leave --bus beta --agent capture-probe"
check_that "a bus that was asked for is not" lacks "also watched: capture-probe"

fresh; right_bus capture-probe
rm -r "$CASE/q/live.capture-probe"
put live.capture-probe "$BL/live-deaf.out"
run up --bus capture-probe
check_that "waiting mail is said" has "note: mail has waited on capture-probe: drain it first."
check_that "missing bus tools are said" has "note: no bus tools in this session: do not start listen."
check_that "missing bus tools end in a park" has "then run: $SCRIPT park --agent capture-probe"

# host_status SED FILE: replace the host's answer.
host_status() { rm -r "$CASE/q/host-status"; put host-status "${2:-$FIXTURES/host-status/live.out}" "$1"; }
fresh; right_bus capture-probe; host_status ''
run up --bus capture-probe
check_that "a watcher beside the service is said" has "note: an old dsmr-bus-watch armed this: the leader runs make deploy REF=<sha>."
fresh; right_bus capture-probe; host_status 's/pid=1117/pid=304738/'
run up --bus capture-probe
check_that "the service's own watch is not" lacks "an old dsmr-bus-watch"
for state in stale stopped; do
    # Neither state was recorded: an edit of the alive line.
    fresh; right_bus capture-probe; right_bus leaders; host_status "s/state=alive/state=$state/"
    run up --bus capture-probe --leader
    check_that "a leader hears that the service is $state" has "note: the host bus service is $state: put it in the footer."
    run up --bus capture-probe
    check_that "a worker does not ($state)" lacks "host bus service"
done
fresh; right_bus capture-probe; right_bus leaders; host_status 's/memory state=ok/memory state=pressure/'
run up --bus capture-probe --leader
check_that "a leader hears of memory pressure" has "note: the host is short of memory: put it in the footer"

note "up: a bus that a client serves"
fresh; right_bus alpha; right_bus leaders; host_status '' "$BL/host-status-client.out"
# No restore was recorded: an edit into the form the source prints.
put restore.alpha "$BL/host-restore-clean.out" 's/clean bus=capture-probe/restored bus=alpha incumbent=61233 signal=term/'
run up --bus alpha --leader
check_that "a joined bus is handed back" has "note: alpha was served by a client and is back with the host service."
check_that "a joined bus is handed back by name" called "--host-restore --bus alpha"
check_that "never every bus on the host" uncalled "--host-restore --all-buses"
check_that "a bus handed back exits 0" exits 0
fresh; right_bus beta; right_bus leaders; host_status '' "$BL/host-status-client.out"
run up --bus beta --leader
check_that "a bus that is not joined is left alone" uncalled --host-restore
fresh; right_bus alpha; host_status '' "$BL/host-status-client.out"
run up --bus alpha
check_that "a worker hands nothing back" uncalled --host-restore
fresh; right_bus alpha; right_bus leaders; host_status '' "$BL/host-status-client.out"
RC_IS=1 put restore.alpha "$BL/host-restore-clean.out" 's/clean bus=capture-probe/refused bus=alpha reason=recycled-pid/'
run up --bus alpha --leader
check_that "a refused hand-back fails" exits 1
check_that "a refused hand-back is footered" has \
    "FAILED alpha: a client still serves it (refused bus=alpha reason=recycled-pid). Put it in the footer; you are heard meanwhile."
check_that "a refused hand-back still starts the listener" has "armed capture-probe on alpha, leaders"

note "identity"
# identity LABEL WANT_AGENT WANT_BUS: the agent and bus check asks about, with
# the .envrc text on stdin.
identity() {
    fresh
    cat >"$REPO/.envrc"
    if [[ ! -s $REPO/.envrc ]]; then rm "$REPO/.envrc"; fi
    run check
    local want="--agent $2 --namespace $REPO/"
    if [[ $3 != default ]]; then want="--bus $3 $want"; fi
    check_that "$1" test "$(sed -n 1p "$CASE/argv.log")" = "--check-live $want"
}
identity "no .envrc: the directory, the shared bus" capture-probe default </dev/null
identity "a name from basename" capture-probe tag <<'ENVRC'
export DSMR_BUS_AGENT="${DSMR_BUS_AGENT:-$(basename "$PWD")}"
export DSMR_BUS_SELECTOR="${DSMR_BUS_SELECTOR:-tag}"
ENVRC
identity "a literal default, and an empty bus" pure-tls default <<'ENVRC'
export DSMR_BUS_AGENT="${DSMR_BUS_AGENT:-pure-tls}"
export DSMR_BUS_SELECTOR="${DSMR_BUS_SELECTOR:-}"
ENVRC
identity "bare words" runciter tag <<'ENVRC'
export DSMR_BUS_AGENT=runciter
export DSMR_BUS_SELECTOR=tag
ENVRC
identity "a comment assigns nothing" capture-probe default <<'ENVRC'
# export DSMR_BUS_AGENT=commented
#export DSMR_BUS_SELECTOR=commented
ENVRC
identity "a worktree sister: the block at the end wins" sister tag <<'ENVRC'
export DSMR_BUS_AGENT="${DSMR_BUS_AGENT:-$(basename "$PWD")}"
export DSMR_BUS_SELECTOR="${DSMR_BUS_SELECTOR:-other}"

# >>> worktree sister >>>
export DSMR_WORKTREE_SISTER=sister
export DSMR_BUS_AGENT=sister
export DSMR_BUS_SELECTOR=tag
export DSMR_BUS_DIRECT_ADDRESSING=1
# <<< worktree sister <<<
ENVRC
# shellcheck disable=SC2016  # the substitutions must reach the file unexpanded
identity "a command substitution names the directory" capture-probe default \
    < <(printf 'export DSMR_BUS_AGENT=$(touch ran; echo evil)\nexport DSMR_BUS_SELECTOR="`touch ran`"\ntouch ran\n')
check_that "a .envrc is never run" test ! -e "$REPO/ran"

fresh
printf 'export DSMR_BUS_SELECTOR=tag\n' >"$REPO/.envrc"
DSMR_BUS_AGENT=other DSMR_BUS_SELECTOR=elsewhere run check
check_that "an inherited name brings neither its name nor its bus" called "--check-live --bus tag --agent capture-probe"
DSMR_BUS_AGENT=capture-probe DSMR_BUS_SELECTOR=mine run check
check_that "this agent's own environment gives the bus" called "--check-live --bus mine --agent capture-probe"
run check --agent sister --namespace /srv/ws/sister
check_that "--agent and --namespace are used, with the slash added" called "--agent sister --namespace /srv/ws/sister/"
run check --namespace relative/path
check_that "a relative root is refused" exits 2
git -C "$REPO" init -q
mkdir -p "$REPO/src/deep" "$CASE/elsewhere"
: >"$CASE/argv.log"
OUT=$(cd "$REPO/src/deep" && "$SCRIPT" check 2>&1)
check_that "a subdirectory belongs to its repository" called "--agent capture-probe --namespace $REPO/"
session
: >"$CASE/argv.log"
OUT=$(cd "$CASE/elsewhere" && "$SCRIPT" check 2>&1)
check_that "the session's directory wins over the shell's" called "--agent capture-probe --namespace $REPO/"

note "check"
# word WORD OWN_EXIT OWN_FIX HER_EXIT HER_FIX FILE [SED]: the answer in FILE, read
# for this agent and for another.
word() {
    local file=$6 edit=${7:-}
    fresh; put live.capture-probe "$file" "$edit"
    run check --bus capture-probe
    check_that "$1, for yourself" test "$RC:${OUT%%$'\n'*}" = "$2:capture-probe: $1"
    check_that "$1, what to do" has "$3"
    run check --bus capture-probe --agent sister --namespace /srv/ws/sister/
    check_that "$1, for her" test "$RC:${OUT%%$'\n'*}" = "$4:capture-probe: $1"
    check_that "$1, what to do about her" has "$5"
}
word hearing 0 '' 0 '' "$LIVE" 's/readers=0/readers=1/'
check_that "hearing says nothing more" test "$OUT" = "capture-probe: hearing"
word no-listener 1 "Start in the background (run_in_background: true, timeout: 7200000): $REAL_SCRIPT listen --agent" \
    0 'normal in the middle of a turn. Dispatch.' "$LIVE"
NOON=$(date -d @1798392000 +%H:%M)
word deaf 1 "Mail has waited since $NOON. Drain every bus" 1 "Mail has waited since $NOON and she cannot hear. Do not dispatch" \
    "$BL/live-deaf.out"
# An unreadable deafness marker was not recorded.
word deaf 1 'Mail has waited for at least ten minutes.' 1 'for at least ten minutes and she cannot hear' \
    "$BL/live-deaf.out" 's/deaf=[0-9]*/deaf=unknown/'
word parked 1 "Run: $REAL_SCRIPT up --bus capture-probe" 1 'dispatch no work' "$FIXTURES/bus-watch-park/check-live-parked.out"
word parked 1 "Run: $REAL_SCRIPT up --bus capture-probe" 1 'dispatch no work' "$BL/stale-parked.out"
word dead 1 "Run: $REAL_SCRIPT up --bus capture-probe" 1 'First check that /srv/ws/sister/ is her root' "$BL/control-dead.out"
word dead 1 "Run: $REAL_SCRIPT up --bus capture-probe" 1 'needs a bring-up' "$BL/stale-parked.out" 's/ parked=1//'
word no-verbs 1 "run: $REAL_SCRIPT park" 1 'the operator runs /mcp in her tab' "$BL/live-no-verbs.out"
# No answer for another bus was recorded.
word wrong-bus 1 "It answers for default. Run: $REAL_SCRIPT up --bus capture-probe" 1 \
    'She listens on default. Have her run up --bus capture-probe.' "$LIVE" 's/bus=capture-probe/bus=default/'
word stale-binary 1 "make deploy REF=<sha>, then run: $REAL_SCRIPT up" 1 'then she runs up.' "$BL/dead-old-binary.out"
# readers=unknown was not recorded.
word unproven 1 '/proc could not say.' 1 '/proc could not say.' "$LIVE" 's/readers=0/readers=unknown/'
word bad-bus-name 1 'Fix the name; do not shorten it to fit.' 1 'Fix the name' "$BL/bad-bus-name.out"

fresh
put live.capture-probe "$LIVE"; put live.capture-probe "$LIVE" 's/readers=0/readers=1/'
run check --bus capture-probe
check_that "a listener that has just started is given time" test "$OUT" = "capture-probe: hearing"
fresh; watched capture-probe
put live.default "$LIVE" 's/bus=capture-probe/bus=default/;s/readers=0/readers=1/'
put live.leaders "$LIVE" 's/bus=capture-probe/bus=leaders/;s/readers=0/readers=1/'
put live.capture-probe "$BL/control-dead.out"
run check --leader
check_that "with no --bus: the own bus, leaders, and every watched one" test \
    "$(grep -c '^[a-z-]*: ' <<<"$OUT")" = 3
check_that "one bad bus exits 1" exits 1

note "park and leave"
fresh; put park "$BL/park-two.out"
run park
check_that "park names the buses" test "$RC:$OUT" = $'0:parked: capture-probe, default\nStop here. The next up clears it.'
check_that "park covers every bus" called "--park --all-buses --agent capture-probe"
fresh; put park "$FIXTURES/bus-watch-park/park-no-watcher.out"
run park
check_that "nothing to park exits 1" test "$RC:$OUT" = \
    "1:Nothing is watched for capture-probe at $REPO/, so there is nothing to mark."
fresh
# No failed mark was recorded: the first line of the pair, and status 1.
RC_IS=1 put park "$BL/park-two.out" 2d
run park
check_that "a mark that was not written exits 1" exits 1
check_that "a mark that was not written is said" has $'parked bus=capture-probe\nSay so in your park line.'

fresh; watched capture-probe; watched default; put reap.all "$BL/reap-two.out"
run leave
check_that "leave names the buses" test "$RC:$OUT" = "0:left: capture-probe, default"
fresh; watched capture-probe; put reap.capture-probe "$FIXTURES/bus-watch-park/reap.out"
run leave --bus capture-probe
check_that "leave takes one bus" test "$RC:$OUT" = "0:left: capture-probe"
check_that "leave of one bus reaps no other" uncalled --all-buses
fresh; put reap.all "$FIXTURES/bus-watch-park/reap-none.out"
run leave
check_that "nothing to leave exits 0" test "$RC:$OUT" = "0:Nothing is watched for capture-probe at $REPO/: you have left."
fresh; watched capture-probe; watched default
# No survivor was recorded: an edit into the form the source prints.
RC_IS=1 put reap.all "$BL/reap-two.out" 's/^reaped \(pid=[0-9]*\) \(bus=default\) .*/survived \1 \2/'
run leave
check_that "a survivor exits 1" exits 1
check_that "a survivor is shown, and nothing else" test "$OUT" = \
    $'survived pid=939540 bus=default\nReport this; do not report yourself gone.'

note "arguments"
run nonsense
check_that "an unknown verb exits 2" exits 2
run check --nonsense
check_that "an unknown argument exits 2" exits 2
run --help
check_that "--help exits 0" exits 0
DSMR_BUS_WATCH=$WORK/absent run check
check_that "a missing binary exits 2 and is named" has "$WORK/absent is not executable"

printf '\n%d passed, %d failed\n' "$PASSED" "$FAILED"
((FAILED == 0))
