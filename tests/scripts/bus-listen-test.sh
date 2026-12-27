#!/usr/bin/env bash
#
# Out of band test of skills/bus-watch/bus-listen.sh, run by `make test-bus-listen`.
#
# dsmr-bus-watch is a stub that logs its arguments and replays answers recorded
# from the real binary (see tests/scripts/fixtures/bus-listen/SOURCE). Only the
# identity cases make a git repository, and git runs for real there. A sleep
# stands in for the session. The state home is a scratch directory, so nothing
# reaches a live bus or listener.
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

# The stub. KEY is the verb with its bus: wake (on every bus), wake.B (on B
# alone), fleet, detach.B, live.B, control.B, restore.B, reap.B, reap.all, park,
# host-status. B is default when no --bus is given. Answers wait in $CASE/q/KEY
# as N.out with N.err, N.rc, and N.before (shell text run first). The last
# answer of a key stays, so a probe can be repeated; a wait takes each answer
# once, unless N.sticky is there. With none left a wait on every bus blocks, so
# that a case decides when it ends, and a wait on one bus prints the recorded
# idle line with its own seconds when they have passed, as the real one does.
# N.late holds an answer that is printed only when the wait is ended by SIGTERM.
cat >"$WORK/bin/dsmr-bus-watch" <<'STUB'
#!/usr/bin/env bash
verb='' bus=default all='' namespace='' seconds=1 args="$*"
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
        --wake-seconds) seconds=$2; shift ;;
    esac
    shift
done
printf '%s\n' "$args" >>"$CASE/argv.log"
[[ -z ${DSMR_BUS_SELECTOR:-} ]] || echo "selector leaked: $args" >>"$CASE/argv.log"
if [[ $verb == live && $namespace == /nonexistent/ ]]; then verb=control; fi
case $verb in
    detach | live | control | restore) key=$verb.$bus ;;
    reap) key=reap.${all:+all}; if [[ -z $all ]]; then key=reap.$bus; fi ;;
    wake) key=wake; if [[ -z $all ]]; then key=wake.$bus; fi ;;
    *) key=$verb ;;
esac
queue=$CASE/q/$key
next() { find "$queue" -name '*.out' 2>/dev/null | sort | head -n 1; }
if [[ $verb == wake || $verb == fleet ]]; then
    echo "$$" >>"$CASE/pids"
    polls=0
    until item=$(next) && [[ -n $item ]]; do
        if [[ $key == wake.* ]] && ((polls++ >= seconds * 20)); then
            sed "s/=1$/=$seconds/" "$IDLE"
            exit 0
        fi
        sleep 0.05
    done
    base=${item%.out}
    if [[ -e $base.late ]]; then
        trap 'cat "$base.out"; exit 0' TERM
        # A case that ends this wait must not do so before the trap is set.
        : >"$CASE/late-ready"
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
export DSMR_BUS_WATCH=$WORK/bin/dsmr-bus-watch IDLE=$BL/idle.out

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
    CASE=$(mktemp -d "$WORK/case.XXXXXX") || exit 1
    export CASE TMPDIR=$CASE/tmp
    export XDG_STATE_HOME=$CASE/state
    WATCHES=$XDG_STATE_HOME/dsmr-mcp/watch
    REPO=$CASE/capture-probe
    mkdir -p "$WATCHES" "$REPO" "$CASE/q" "$TMPDIR"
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
# host_status SED FILE: replace the host's answer.
host_status() { rm -r "$CASE/q/host-status"; put host-status "${2:-$FIXTURES/host-status/live.out}" "$1"; }
# The real reap takes the pid files with the watchers.
# shellcheck disable=SC2016  # expanded in the stub
REAP_FILES='rm -f "$XDG_STATE_HOME"/dsmr-mcp/watch/*.pid'
session() {
    (cd "$REPO" && exec env "$@" sleep 300) &
    CLAUDE_PID=$!
    export CLAUDE_PID
    STARTED+=("$CLAUDE_PID")
    until_true 5 grep -qx sleep "/proc/$CLAUDE_PID/comm"
}

# Each case below that a guard protects is a function that succeeds when the
# script behaves, so that the same case can be run on a copy without the guard.

# edited FROM TO OLD NEW: write FROM to TO with its first OLD replaced by NEW;
# false when FROM has no OLD or the copy does not differ.
edited() {
    local text
    text=$(<"$1")
    [[ $text == *"$3"* ]] || return 1
    mkdir -p "$(dirname "$2")"
    printf '%s\n' "${text/"$3"/"$4"}" >"$2"
    chmod 755 "$2"
    ! cmp -s "$1" "$2"
}

# mutant LABEL OLD NEW CASE_FUNCTION: replace OLD in a copy of the script, and
# require CASE_FUNCTION to fail on the copy. Each copy runs in the background,
# a few at a time, in a subshell with cases of its own; the results are
# reported at the end.
MUTANTS=0
M_LABEL=()
RUNNING=()
mutant() {
    MUTANTS=$((MUTANTS + 1))
    M_LABEL[MUTANTS]=$1
    mkdir -p "$WORK/mutant.$MUTANTS"
    (STARTED=(); trap - EXIT; run_mutant "$MUTANTS" "$2" "$3" "$4") &
    RUNNING+=("$!")
    if ((${#RUNNING[@]} >= MUTANT_JOBS)); then wait -n "${RUNNING[@]}"; prune_running; fi
}
MUTANT_JOBS=6
# prune_running: drop the guard copies that have ended.
prune_running() {
    local pid kept=()
    for pid in "${RUNNING[@]}"; do if kill -0 "$pid" 2>/dev/null; then kept+=("$pid"); fi; done
    RUNNING=("${kept[@]}")
}
# run_mutant N OLD NEW CASE_FUNCTION: run guard copy N and leave its result in
# its directory.
run_mutant() {
    local dir=$WORK/mutant.$1 pid
    SCRIPT=$dir/bus-listen.sh
    if ! edited "$REAL_SCRIPT" "$SCRIPT" "$2" "$3"; then
        printf 'bad\tthe copy does not differ: %s\n' "$2" >"$dir/result"
    elif "$4" >"$dir/log" 2>&1; then
        printf 'bad\tthe case still passes: %s\n' "$OUT" >"$dir/result"
    else
        printf 'ok\t\n' >"$dir/result"
    fi
    for pid in "${STARTED[@]}" $(cat "$CASE/pids" 2>/dev/null); do kill -KILL "$pid" 2>/dev/null; done
}
run_mutants() {
    local n result detail
    note "each guard: its case on a copy of the script without it"
    wait "${RUNNING[@]}"
    for ((n = 1; n <= MUTANTS; n++)); do
        IFS=$'\t' read -r result detail <"$WORK/mutant.$n/result" 2>/dev/null || result=bad detail='no result'
        if [[ $result == ok ]]; then ok "${M_LABEL[n]}"; else bad "${M_LABEL[n]}" "$detail"; fi
    done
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
# shellcheck disable=SC2016  # expanded in the stub
put_with before 'until [[ -e $CASE/late-ready ]]; do sleep 0.05; done' fleet "$BL/fleet-error-service-failed.out"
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
# The wait for mail that it stopped may have taken a line, so it is drained too.
check_that "the stopped wait for mail is drained" has 'Drain with bus-receive, agent_id "capture-probe": bus "capture-probe".'
check_that "the closing line follows the drain" has "Then start this again in the background"
check_that "it starts again as a leader" has "listen --leader --agent capture-probe"
# shellcheck disable=SC2016  # the script's own text
mutant "without the quiet-line filter a routine line wakes" 'if quiet_line "$line"; then continue; fi' '' quiet_fleet_lines

fresh; watched capture-probe
cat "$BL/fleet-warn-memory-pressure.out" "$BL/fleet-error-memory-pressure-unrelieved.out" \
    "$BL/fleet-warn-session-lapsed.out" >"$CASE/mixed.out"
put fleet "$CASE/mixed.out"
listen --leader; returned 5
check_that "a mixed read prints the line that matters" has "HOST 2026-12-02T06:55:44Z FLEET ERROR code=memory-pressure-unrelieved"
check_that "unrelieved pressure goes to the operator" has "  Tell the operator now, to decide what to park or stop."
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
check_that "a bus that was left gives both next steps" has \
    "capture-probe is no longer watched. If you left it, run: $SCRIPT leave --bus capture-probe --agent capture-probe --namespace $REPO/. Otherwise run: $SCRIPT up --bus capture-probe"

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

note "listen: a watcher that stopped, while the others are heard"
# A recorded stale answer, without its park mark: the watcher that left it died.
STALE_EDIT='s/ parked=1//'

heard_while_repairing() {
    fresh; watched capture-probe; watched default
    put_with sticky 1 wake "$BL/nowatcher-named.out"
    put live.capture-probe "$BL/stale-parked.out" "$STALE_EDIT"
    put_with before 'sleep 20' detach.capture-probe "$BL/detach-new.out"
    DSMR_BUS_LISTEN_CALL_SECONDS=1 listen
    until_true 5 detaches 2 || { returned 0; return 1; }
    put wake.default "$BL/bus-line.out"
    returned 3 && exits 0 && has "MAIL bus:1833"
}
check_that "a hung repair is ended at the limit, and the other bus is still heard" heard_while_repairing
check_that "the other bus is heard on its own" called "--wake --wait-for-arm --wake-seconds 1 --agent capture-probe"
# shellcheck disable=SC2016  # the script's own text
mutant "without the call limit a hung repair is never ended" 'LIMIT=(timeout --kill-after="$KILL_AFTER" "$CALL_SECONDS")' \
    'LIMIT=()' heard_while_repairing
# shellcheck disable=SC2016  # the script's own text
mutant "without a wait on each watched bus, its mail waits for the repair" 'start_bus_wait "one:$bus" 1 "$bus"' \
    "start timer '' sleep 1" heard_while_repairing

probe_fails() {
    fresh; watched capture-probe
    put wake "$BL/nowatcher-named.out"; put_with sticky 1 wake "$BL/nowatcher-named.out"
    # No failing probe was recorded: no answer, and the stub's own status.
    RC_IS=70 put live.capture-probe /dev/null
    put detach.capture-probe "$BL/detach-new.out"
    listen
    returned 3 && exits 1 && detaches 0 && has "The watch on capture-probe could not be checked (--check-live exited 70"
}
check_that "a probe that fails is reported and arms nothing" probe_fails
# shellcheck disable=SC2016  # the script's own text
mutant "without the probe check a failed probe reads as not parked" 'case $F_STATE:$F_BUS in
        "dead:$bus" | "stale:$bus") ;;
        *) stopped_unchecked "$bus" ;;
    esac' '' probe_fails

lagging_heartbeat() {
    fresh; watched capture-probe
    put_with sticky 1 wake "$BL/nowatcher-named.out"
    # The heartbeat of a watcher that has just died still reads live, then stale.
    put live.capture-probe "$LIVE"; put live.capture-probe "$BL/stale-parked.out" "$STALE_EDIT"
    put_with before "rm -rf '$CASE/q/wake'; mkdir '$CASE/q/wake'
cp '$BL/idle.out' '$CASE/q/wake/1.out'; cp '$BL/idle.rc' '$CASE/q/wake/1.rc'" detach.capture-probe "$BL/detach-new.out"
    listen
    until_true 5 detaches 1 || { returned 0; return 1; }
    until_true 3 queue_empty wake || { returned 0; return 1; }
    sleep 0.3
    silent
}
check_that "a heartbeat that still reads live after its watcher died is waited out, then repaired" lagging_heartbeat
kill -TERM "$LISTEN"; returned 5
# shellcheck disable=SC2016  # the script's own text
mutant "without waiting out the heartbeat a dead watcher is reported" \
    'if [[ $F_STATE:$F_BUS == "live:$bus" ]] && ((now - since < SETTLE_SECONDS + LIVE_LAG_SECONDS)); then' \
    'if false; then' lagging_heartbeat

settles_after_repair() {
    local times=() gap
    fresh; watched capture-probe
    put_with sticky 1 wake "$BL/nowatcher-named.out"
    put live.capture-probe "$BL/stale-parked.out" "$STALE_EDIT"
    # The watcher never comes back. Each repair notes when it answered.
    put_with before "date +%s%N >>'$CASE/detach.times'" detach.capture-probe "$BL/detach-new.out"
    DSMR_BUS_LISTEN_SETTLE_SECONDS=5 listen
    until_true 20 detaches 2 || { returned 0; return 1; }
    # The second repair notes its time just after it is counted.
    sleep 0.3
    silent || return 1
    mapfile -t times <"$CASE/detach.times"
    # The second wait is at least four seconds with the reset, and about one
    # without it.
    gap=$(((times[1] - times[0]) / 1000000))
    OUT="the second repair came $gap ms after the first"
    ((gap >= 3500))
}
check_that "after a repair the watcher gets its settle time again" settles_after_repair
kill -TERM "$LISTEN"; returned 5
# shellcheck disable=SC2016  # the script's own text
mutant "without the settle reset a second repair follows at once" \
    'if [[ -n ${DOWN[bus:$1]:-} ]]; then DOWN[bus:$1]=$EPOCHSECONDS; fi' '' settles_after_repair

repairs_spread_out() {
    fresh; watched capture-probe
    put_with sticky 1 wake "$BL/nowatcher-named.out"
    put live.capture-probe "$BL/stale-parked.out" "$STALE_EDIT"
    put detach.capture-probe "$BL/detach-new.out"
    DSMR_BUS_LISTEN_REPAIR_SECONDS=2 listen
    until_true 10 detaches 4 || { returned 0; return 1; }
    silent
}
check_that "repairs spread wider than the span are all made" repairs_spread_out
kill -TERM "$LISTEN"; returned 5
# shellcheck disable=SC2016  # the script's own text
mutant "without the span every repair counts for ever" \
    'if ((now - time < REPAIR_SECONDS)); then recent+=("$time"); fi' 'recent+=("$time")' repairs_spread_out

note "listen: the buses that up recorded"
# armed BUS...: run up on each BUS, with a pid file for each, so that listen
# has a record; every probe then answers live, as up's did. The call log
# starts empty again.
armed() {
    local bus args=()
    for bus; do right_bus "$bus"; watched "$bus"; args+=(--bus "$bus"); done
    run up "${args[@]}"
    : >"$CASE/argv.log"
}

gone_at_start() {
    fresh; armed capture-probe default
    rm -f "$WATCHES"/default--*.pid
    listen
    returned 3 && exits 0 && has "default is no longer watched. If you left it, run: $SCRIPT leave --bus default" && detaches 0
}
check_that "a recorded bus whose watcher took its pid file is reported at the start" gone_at_start
# shellcheck disable=SC2016  # the script's own text
mutant "without the record up writes, that bus drops out unheard" 'write_armed "${keep[@]}" ||' ': ||' gone_at_start
mutant "without the check at the start, that bus drops out unheard" '    watch_session
    expected_present' '    watch_session' gone_at_start

gone_later() {
    fresh; armed capture-probe default
    put_with before "rm -f '$WATCHES'/default--*.pid" wake "$BL/idle.out"
    listen
    returned 3 && exits 0 && has "default is no longer watched."
}
check_that "a recorded bus whose pid file goes during a wait is reported at its return" gone_later
mutant "without the check at each return, that bus drops out unheard" '    DOWN=()
    expected_present' '    DOWN=()' gone_later

# failed_up: alpha was recorded, has lost its watcher, and fails the next up;
# the listen that up starts has reported it.
failed_up() {
    fresh; armed capture-probe alpha
    rm -f "$WATCHES"/alpha--*.pid
    rm -r "$CASE/q/live.alpha"; put live.alpha "$BL/control-dead.out" 's/bus=capture-probe/bus=alpha/'
    run up --bus capture-probe --bus alpha
    exits 1 && has "FAILED alpha:" && has "START in the background" || return 1
    listen
    returned 3 && exits 0 && has "alpha is no longer watched." \
        && has "): $SCRIPT listen --agent capture-probe --namespace $REPO/. It hears the other buses"
}
failed_bus_said_once() {
    failed_up || return 1
    listen; sleep 2.5
    silent || return 1
    mail
    returned 3 && exits 0 && has "MAIL bus:1833"
}
check_that "a bus that fails up is said once, and the next listen hears the other buses" failed_bus_said_once
# shellcheck disable=SC2016  # the script's own text
mutant "without remembering it every listen ends at the same unwatched bus" \
    'elif ! gone_reported "$bus" || [[ -z $(pid_files) ]]; then' 'else' failed_bus_said_once

reported_bus_alone() {
    failed_up || return 1
    # shellcheck disable=SC2016  # expanded in the stub
    put_with before 'rm -f "$XDG_STATE_HOME"/dsmr-mcp/watch/capture-probe--*.pid' reap.capture-probe \
        "$FIXTURES/bus-watch-park/reap.out"
    run leave --bus capture-probe
    listen
    returned 3 && exits 0 && has "No bus is watched for capture-probe." && has "Otherwise run: $SCRIPT up"
}
check_that "with no other bus watched, a reported bus ends listen again" reported_bus_alone
# shellcheck disable=SC2016  # the script's own text
mutant "without that test an agent with no watcher waits on nothing" \
    ' || [[ -z $(pid_files) ]]; then' '; then' reported_bus_alone

# lost_again: alpha reads watched at the start of one listen, then goes.
lost_again() {
    failed_up || return 1
    watched alpha
    listen; sleep 1
    kill -TERM "$LISTEN"; returned 5
    rm -f "$WATCHES"/alpha--*.pid
    listen
    returned 3 && exits 0 && has "alpha is no longer watched."
}
check_that "a bus that was watched again and then lost is said again" lost_again
# shellcheck disable=SC2016  # the script's own text
mutant "without forgetting it at listen the second loss goes unsaid" '            forget_gone "$bus"
        elif' '            :
        elif' lost_again

lost_after_up() {
    failed_up || return 1
    rm -r "$CASE/q/live.alpha"; right_bus alpha; watched alpha
    run up --bus alpha
    exits 0 || return 1
    rm -f "$WATCHES"/alpha--*.pid
    listen
    returned 3 && exits 0 && has "alpha is no longer watched."
}
check_that "a bus that up armed again and then lost is said again" lost_after_up
# shellcheck disable=SC2016  # the script's own text
mutant "without forgetting it at up a loss before listen goes unsaid" '        forget_gone "$bus"
        pid_of' '        pid_of' lost_after_up

fresh; armed capture-probe
listen
sleep 0.5
check_that "a recorded bus that answers live prints nothing" silent
check_that "and it is probed" called "--check-live --bus capture-probe --agent capture-probe"
check_that "without the host service nothing is renewed" detaches 0
kill -TERM "$LISTEN"; returned 5

renews_at_start() {
    fresh; armed capture-probe; host_status ''
    listen
    until_true 3 detaches 1 || { returned 0; return 1; }
    sleep 0.3
    silent && called "--detach --poll-ms 250 --bus capture-probe --agent capture-probe --namespace $REPO/"
}
check_that "under the host service the start renews each registration" renews_at_start
kill -TERM "$LISTEN"; returned 5
# shellcheck disable=SC2016  # the script's own text
mutant "without the renewal a lapsed registration stays deaf" '$when == start && $installed == 1' \
    '$when == never && $installed == 1' renews_at_start

fresh; armed capture-probe; host_status ''
rm -r "$CASE/q/live.capture-probe"; put live.capture-probe "$FIXTURES/bus-watch-park/check-live-parked.out"
listen; sleep 1
check_that "a parked registration is not renewed" detaches 0
check_that "a parked bus that still has its watcher prints nothing" silent
kill -TERM "$LISTEN"; returned 5

renews_lapsed() {
    fresh; armed capture-probe
    # No lapsed registration was recorded: one line added to the live answer.
    cp "$FIXTURES/host-status/live.out" "$CASE/lapsed.out"
    echo "registration id=$REPO/capture-probe bus=capture-probe state=lapsed session=-" >>"$CASE/lapsed.out"
    host_status '' "$CASE/lapsed.out"
    put wake "$BL/idle.out"; put wake "$BL/idle.out"
    listen
    until_true 3 detaches 2 || { returned 0; return 1; }
    sleep 0.3
    silent
}
check_that "a registration that lapsed is renewed after a quiet wait" renews_lapsed
kill -TERM "$LISTEN"; returned 5
mutant "without reading the lapse it is not renewed" "' state=lapsed '*)" "' state=never '*)" renews_lapsed

lapsed_odd_root() {
    fresh
    REPO="$CASE/a=b/capture-probe"
    mkdir -p "$REPO"
    armed capture-probe
    cp "$FIXTURES/host-status/live.out" "$CASE/lapsed.out"
    # --host-status writes the = of the root as _.
    echo "registration id=$CASE/a_b/capture-probe/capture-probe bus=capture-probe state=lapsed session=-" >>"$CASE/lapsed.out"
    host_status '' "$CASE/lapsed.out"
    put wake "$BL/idle.out"; put wake "$BL/idle.out"
    listen
    until_true 3 detaches 2 || { returned 0; return 1; }
    sleep 0.3
    silent
}
check_that "a lapsed registration is found under a root with = in it" lapsed_odd_root
kill -TERM "$LISTEN"; returned 5
# shellcheck disable=SC2016  # the script's own text
mutant "without writing the id as the host does that lapse is missed" '${FULL_ID//[[:space:],=]/_}' '$FULL_ID' \
    lapsed_odd_root

unknown_host() {
    fresh; armed capture-probe
    rm -r "$CASE/q/host-status"
    # No failing --host-status was recorded: no answer, and the stub's own status.
    RC_IS=70 put host-status /dev/null
    listen
    until_true 3 detaches 1 || { returned 0; return 1; }
    sleep 0.3
    silent
}
check_that "a host state that cannot be read renews all the same" unknown_host
kill -TERM "$LISTEN"; returned 5
mutant "without that, a failed --host-status skips the renewal" 'if ((ANSWER_RC != 0)); then installed=1; fi' '' \
    unknown_host

renewal_finishes() {
    fresh; armed capture-probe; host_status ''
    rm -r "$CASE/q/detach.capture-probe"
    put_with before "sleep 1; : >'$CASE/renewed'" detach.capture-probe "$BL/detach-new.out"
    put_with before 'sleep 0.3' wake "$BL/bus-line.out"
    listen
    returned 5 && exits 0 && has "MAIL bus:1833" && test -e "$CASE/renewed"
}
check_that "mail that is already waiting does not cut the renewal short" renewal_finishes
# shellcheck disable=SC2016  # the script's own text
mutant "without waiting for it the renewal is stopped" 'gather bus "$1"; finish_renewals;' 'gather bus "$1";' \
    renewal_finishes

wedged() {
    fresh; armed capture-probe
    rm -r "$CASE/q/live.capture-probe"
    # Stale with the watcher still running: the recording, without its park mark.
    put live.capture-probe "$BL/stale-parked.out" "$STALE_EDIT"
    listen
    returned 3 && exits 1 && detaches 0 \
        && has "The watcher for capture-probe runs but has stopped working (stale pid=939427 age_s=7"
}
check_that "a watcher that runs but has stopped working is reported" wedged
mutant "without the stale check a stopped watcher goes unnoticed" 'stale) start recheck' 'stale) : start recheck' wedged

fresh; armed capture-probe
rm -r "$CASE/q/live.capture-probe"
put live.capture-probe "$BL/stale-parked.out" "$STALE_EDIT"; put live.capture-probe "$LIVE"
listen; sleep 2
check_that "a watcher stale once and then live is not reported" silent
kill -TERM "$LISTEN"; returned 5

# stale_bus BUS: the probe of BUS answers stale from now on, with no park mark.
stale_bus() {
    rm -r "$CASE/q/live.$1"
    put "live.$1" "$BL/stale-parked.out" "$STALE_EDIT;s/bus=capture-probe/bus=$1/"
}
said_once() {
    fresh; armed capture-probe default; stale_bus capture-probe
    listen
    returned 3 && exits 1 && has "The watcher for capture-probe runs but has stopped working" \
        && has "): $SCRIPT listen --agent capture-probe --namespace $REPO/. It hears the other buses" || return 1
    listen; sleep 2.5
    silent || return 1
    mail
    returned 3 && exits 0 && has "MAIL bus:1833"
}
check_that "a stalled watcher is said once, and the next listen hears the other buses" said_once
# shellcheck disable=SC2016  # the script's own text
mutant "without remembering it every listen ends at the same stalled watcher" \
    ' && ! stale_reported "$1" "${F_PID:-?}"' '' said_once

stalled_again() {
    fresh; armed capture-probe; stale_bus capture-probe
    listen; returned 3 || return 1
    rm -r "$CASE/q/live.capture-probe"; put live.capture-probe "$LIVE"
    listen; sleep 1
    kill -TERM "$LISTEN"; returned 5
    stale_bus capture-probe
    listen
    returned 3 && exits 1 && has "has stopped working"
}
check_that "a watcher that stalls again after reading live is said again" stalled_again
# shellcheck disable=SC2016  # the script's own text
mutant "without forgetting it a later stall goes unsaid" 'forget_stale "$bus"' ':' stalled_again

stalled_service() {
    fresh; armed capture-probe default
    host_status 's/pid=1117/pid=939427/'
    stale_bus capture-probe; stale_bus default
    listen
    returned 3 && exits 1 && lacks "The watcher for" \
        && has "The host bus service (pid 939427) has stopped updating the heartbeat of capture-probe, default (stale" \
        || return 1
    listen; sleep 2.5
    silent
}
check_that "a stalled host service is named as such, once for every bus it serves" stalled_service
kill -TERM "$LISTEN"; returned 5
# shellcheck disable=SC2016  # the script's own text
mutant "without comparing the pid the service is called a wedged watcher" \
    'if [[ $pid == "$SERVICE_PID" ]]; then' 'if false; then' stalled_service

probe_hangs() {
    fresh; armed capture-probe
    rm -r "$CASE/q/live.capture-probe"
    put_with before 'sleep 20' live.capture-probe "$LIVE"
    DSMR_BUS_LISTEN_CALL_SECONDS=1 listen
    returned 3 && exits 1 && has "The watch on capture-probe could not be checked (--check-live did not answer within 1 s)"
}
check_that "a probe that hangs is ended at the limit and reported" probe_hangs
# shellcheck disable=SC2016  # the script's own text
mutant "without the call limit a hung probe stops listen" 'LIMIT=(timeout --kill-after="$KILL_AFTER" "$CALL_SECONDS")' \
    'LIMIT=()' probe_hangs

deaf_to_term() {
    local stuck
    fresh; armed capture-probe
    rm -r "$CASE/q/live.capture-probe"
    put_with before "echo \$\$ >'$CASE/stuck'; echo \$\$ >>'$CASE/pids'; trap '' TERM; while :; do sleep 0.05; done" \
        live.capture-probe "$LIVE"
    listen
    until_true 5 test -s "$CASE/stuck" || { returned 0; return 1; }
    stuck=$(<"$CASE/stuck")
    kill -TERM "$LISTEN"
    returned 6 && exits 143 && lacks Killed && until_true 1 gone "$stuck"
}
check_that "a watcher that does not end on SIGTERM is killed, not left behind" deaf_to_term
mutant "with timeout slower than the clean-up that watcher is left behind" 'readonly KILL_AFTER=1' \
    'readonly KILL_AFTER=5' deaf_to_term

primes() {
    fresh; watched capture-probe
    put wake "$BL/idle.out"
    DSMR_BUS_LISTEN_WAKE_SECONDS=30 listen
    until_true 5 called "--wake-seconds 30" || { returned 0; return 1; }
    kill -TERM "$LISTEN"; returned 5
    test "$(grep -m 1 -- '--wake --wait-for-arm' "$CASE/argv.log")" = \
        "--wake --wait-for-arm --wake-seconds 1 --all-buses --agent capture-probe --namespace $REPO/"
}
check_that "the first wait is short, to save every read place" primes
# shellcheck disable=SC2016  # the script's own text
mutant "without the short first wait, a wait on one bus starts at its end" 'start_bus_wait prime 1' \
    'start_bus_wait prime "$WAKE_SECONDS"' primes

if command -v flock >/dev/null 2>&1; then
    # hold_lock: a process of the test's own holds the listener lock.
    hold_lock() {
        local lock=$WATCHES/capture-probe--0991483e.armed
        : >"$lock"
        # -o keeps the lock out of the sleep, so ending it lets go.
        flock -o -x "$lock" sleep 300 >/dev/null 2>&1 &
        HOLDER=$!
        STARTED+=("$HOLDER")
        until_true 3 grep -q ":$(stat -c %i "$lock") " /proc/locks
    }
    release_lock() { pkill -P "$HOLDER"; wait "$HOLDER" 2>/dev/null; }
    # hook_session [HOOK_ARGUMENTS]: a stand-in session whose own child holds the
    # listener lock, with a command line as the Stop hook's.
    hook_session() {
        local lock=$WATCHES/capture-probe--0991483e.armed
        : >"$lock"
        # shellcheck disable=SC2016  # expanded by the stand-in
        (cd "$REPO" && exec bash -c 'flock -o -x "$1" bash -c "exec sleep 300" dsmr-bus-watch --wake --hook >/dev/null 2>&1 & echo $! >"$2"; wait' \
            session "$lock" "$CASE/hook.pid") &
        CLAUDE_PID=$!
        export CLAUDE_PID
        STARTED+=("$CLAUDE_PID")
        until_true 3 test -s "$CASE/hook.pid"
        HOLDER=$(<"$CASE/hook.pid")
        STARTED+=("$HOLDER")
        until_true 3 grep -q ":$(stat -c %i "$lock") " /proc/locks
    }
    end_hook_session() { pkill -P "$HOLDER"; kill "$CLAUDE_PID" 2>/dev/null; wait "$CLAUDE_PID" 2>/dev/null; unset CLAUDE_PID; }
    own_hook_holds() {
        local status=0
        fresh; watched capture-probe; hook_session
        put wake "$BL/idle.out"; put wake "$BL/idle.out"
        listen
        until_true 5 queue_empty wake || status=1
        sleep 0.5
        silent || status=1
        kill -TERM "$LISTEN"; until_true 5 gone "$LISTEN"
        end_hook_session
        return "$status"
    }
    check_that "the session's own Stop hook holding the lock is not reported" own_hook_holds
    # shellcheck disable=SC2016  # the script's own text
    mutant "without knowing the hook it is reported as a stranger" 'if [[ -n $holder ]] && own_hook "$holder"; then' \
        'if false; then' own_hook_holds

    # A hook's command line, in a process this session did not start.
    other_session_hook() {
        local status
        fresh; watched capture-probe; hook_session
        local hook=$HOLDER outer=$CLAUDE_PID
        session
        put wake "$BL/idle.out"; put wake "$BL/idle.out"
        listen
        returned 3 && exits 1 && has "Another process holds the listener lock for capture-probe, so this listener hears nothing: pid $hook ("
        status=$?
        kill "$CLAUDE_PID"; wait "$CLAUDE_PID" 2>/dev/null
        HOLDER=$hook CLAUDE_PID=$outer
        end_hook_session
        return "$status"
    }
    check_that "a hook listener of another session is still reported" other_session_hook
    behind_a_stranger() {
        local status
        fresh; watched capture-probe; hold_lock
        put wake "$BL/idle.out"; put wake "$BL/idle.out"
        listen
        returned 3 && exits 1 \
            && has "Another process holds the listener lock for capture-probe, so this listener hears nothing: pid $HOLDER (flock -o -x"
        status=$?
        release_lock
        return "$status"
    }
    check_that "a lock held by another process through two quiet waits is reported" behind_a_stranger
    # shellcheck disable=SC2016  # the script's own text
    mutant "without the lock check a listener behind another hears nothing, silently" \
        'if [[ -n $holder && $holder == "$LAST_HOLDER" ]]' 'if false' behind_a_stranger

    fresh; watched capture-probe; hold_lock
    put wake "$BL/idle.out"
    listen
    until_true 5 queue_empty wake; sleep 0.3
    release_lock
    put wake "$BL/idle.out"
    until_true 5 queue_empty wake; sleep 0.3
    check_that "a holder that lets go between waits is not reported" silent
    kill -TERM "$LISTEN"; returned 5
fi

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
check_that "SIGTERM says what to do" has "Stopped by a signal. Start this again in the background (run_in_background: true, timeout: 7200000): $SCRIPT listen --leader"
check_that "SIGTERM stopped a wait for mail, so it says to drain" has 'Drain with bus-receive, agent_id "capture-probe": bus "capture-probe".' 
all_gone() { local p; for p in $CHILD_PIDS; do gone "$p" || return 1; done; }
check_that "SIGTERM leaves no child" all_gone
check_that "SIGTERM leaves no file" no_traces

# With no setpriv on the PATH, nothing but the script itself ends its children.
BARE=$WORK/bare
mkdir -p "$BARE"
for tool in bash cat cksum cut date dirname env find git head mkdir mktemp mv readlink rm sed sleep sort stat tail timeout tr wc; do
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

session_end_leaves_nothing() {
    fresh; watched capture-probe; session
    listen; until_true 5 started 1
    kill "$CLAUDE_PID"; wait "$CLAUDE_PID" 2>/dev/null
    returned 8 && exits 0 && test -z "$OUT" && until_true 3 no_traces
}
check_that "the end of the session ends it, silently, and leaves nothing" session_end_leaves_nothing
mutant "without the EXIT trap the end of the session leaves its children" 'trap listen_cleanup EXIT' 'trap - EXIT' \
    session_end_leaves_nothing

if command -v setpriv >/dev/null 2>&1; then
    fresh; watched capture-probe; session
    listen --leader; until_true 5 started 2
    CHILD_PIDS=$(pgrep -P "$LISTEN" | tr '\n' ' ')
    kill -KILL "$LISTEN"; wait "$LISTEN" 2>/dev/null
    check_that "SIGKILL leaves no child" until_true 3 all_gone
fi

# A line that a wait took just as it was stopped is printed, with the drain.
signal_keeps_its_line() {
    fresh; watched capture-probe
    put_with late 1 wake "$BL/bus-line.out"
    listen; until_true 5 test -e "$CASE/late-ready" || { returned 0; return 1; }
    kill -TERM "$LISTEN"
    returned 5 && exits 143 && has "MAIL bus:1833"
}
check_that "a line taken as SIGTERM arrives is printed" signal_keeps_its_line
mutant "without the report on SIGTERM that line is lost" 'on_signal() {
    report "Stopped' 'on_signal() {
    echo "Stopped' signal_keeps_its_line

replaced_keeps_its_line() {
    local first status=0
    fresh; watched capture-probe
    put_with late 1 wake "$BL/bus-line.out"
    listen; first=$LISTEN
    until_true 5 test -e "$CASE/late-ready" || status=1
    mv "$CASE/listen.out" "$CASE/first.out"
    listen
    until_true 5 gone "$first" || status=1
    wait "$first"
    OUT=$(cat "$CASE/first.out")
    kill -TERM "$LISTEN"; until_true 5 gone "$LISTEN"
    ((status == 0)) && has "MAIL bus:1833" && has 'Drain with bus-receive, agent_id "capture-probe"' \
        && has "Replaced by a newer listener for capture-probe. Then nothing else to do." && lacks "Nothing to do"
}
check_that "a line taken as a newer listen takes over is printed by the older" replaced_keeps_its_line
# shellcheck disable=SC2016  # the script's own text
mutant "without collecting on replacement that line is lost" 'if ((${#MAIL[@]} || ${#HOST[@]})); then' \
    'if false; then' replaced_keeps_its_line

replaced_keeps_its_host_line() {
    # A bus with no live watcher and a long settle time: listen sits on a timer,
    # so no wait for mail is stopped and no drain line is printed.
    local first status=0
    local -x DSMR_BUS_LISTEN_SETTLE_SECONDS=30
    fresh; watched capture-probe
    put_with sticky 1 wake "$BL/nowatcher-named.out"
    put_with late 1 fleet "$BL/fleet-error-service-failed.out"
    listen --leader; first=$LISTEN
    until_true 5 test -e "$CASE/late-ready" || status=1
    until_true 5 pgrep -P "$first" -x sleep >/dev/null || status=1
    mv "$CASE/listen.out" "$CASE/first.out"
    listen --leader
    until_true 5 gone "$first" || status=1
    wait "$first"
    OUT=$(cat "$CASE/first.out")
    kill -TERM "$LISTEN"; until_true 5 gone "$LISTEN"
    ((status == 0)) && has "HOST " && lacks "Drain with" \
        && has "Replaced by a newer listener for capture-probe. Then nothing else to do." && lacks "Nothing to do"
}
check_that "a host line taken as a newer listen takes over is not followed by nothing to do" \
    replaced_keeps_its_host_line
mutant "without it that ending contradicts the host line's action" "rest='Then nothing else to do.'" ':' \
    replaced_keeps_its_host_line

# hidden_child: bash before 5.3 hides a child from wait -n once it has been
# reported. A copy that asks for the job table first behaves the same way.
hidden_child() {
    local status from=$SCRIPT
    SCRIPT=$WORK/hidden.$BASHPID/bus-listen.sh
    edited "$from" "$SCRIPT" 'next_child() {
    local pid' 'next_child() {
    local pid
    sleep 0.5; jobs >/dev/null' || { SCRIPT=$from; return 1; }
    fresh; watched capture-probe
    put_with before 'sleep 0.2' wake "$BL/bus-line.out"
    listen --leader
    returned 3 && exits 0 && has "MAIL bus:1833"
    status=$?
    SCRIPT=$from
    return "$status"
}
check_that "a child that ended while listen was busy is still taken" hidden_child
# shellcheck disable=SC2016  # the script's own text
mutant "without the check for an ended child it is missed" '    for pid in "${!KIND[@]}"; do
        if ! kill -0 "$pid" 2>/dev/null; then
            ENDED=$pid
            wait "$pid"
            ENDED_RC=$?
            return
        fi
    done' '' hidden_child

tail_restarted() {
    local before after status=0
    fresh; watched capture-probe; session
    listen
    until_true 5 pgrep -P "$LISTEN" -x tail >/dev/null || status=1
    before=$(pgrep -P "$LISTEN" -x tail)
    kill -TERM "$before"
    sleep 0.5
    after=$(pgrep -P "$LISTEN" -x tail)
    silent && [[ -n $after && $after != "$before" ]] || status=1
    kill -TERM "$LISTEN"; returned 5
    return "$status"
}
check_that "a session watch that ends while the session runs is started again" tail_restarted
mutant "without the session check the end of the watch ends listen" 'session) session_ended ;;' \
    'session) exit 0 ;;' tail_restarted

# ended_first VERB KEY FILE [BEFORE]: run VERB while listen runs, and require
# that listen had ended by the time the watcher was asked to act.
ended_first() {
    local probe
    fresh; watched capture-probe
    listen; until_true 5 started 1 || { returned 0; return 1; }
    probe="if [[ -n \$(tr -d '\\0' </proc/$LISTEN/cmdline 2>/dev/null) ]]; then echo running; else echo ended; fi >\"\$CASE/order\""
    put_with before "${4:-:}; $probe" "$2" "$3"
    run "$1"
    local verb_out=$OUT verb_rc=$RC
    returned 3 && exits 0 && has "Stopped for a park or a leave of capture-probe. Nothing to do." \
        && [[ $(cat "$CASE/order" 2>/dev/null) == ended && $verb_rc == 0 ]] || { OUT="$verb_out / $OUT"; return 1; }
    OUT=$verb_out
}
leave_ends_listen_first() { ended_first leave reap.all "$BL/reap-two.out" "$REAP_FILES"; }
park_ends_listen_first() { ended_first park park "$BL/park-two.out"; }
check_that "leave ends listen before it reaps" leave_ends_listen_first
check_that "and then says it has left" has "left: capture-probe"
# shellcheck disable=SC2016  # the script's own text
mutant "without ending listen first a repair can undo the leave" '    stop_listener USR2
    watched=' '    watched=' leave_ends_listen_first
check_that "park ends listen before it marks the park" park_ends_listen_first
mutant "without ending listen first a repair can undo the park" '    stop_listener USR2
    ask --park' '    ask --park' park_ends_listen_first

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
no_listener_without_tools() {
    fresh; right_bus capture-probe
    rm -r "$CASE/q/live.capture-probe"
    put live.capture-probe "$BL/live-deaf.out"
    run up --bus capture-probe
    lacks START && lacks THEN && has "armed capture-probe on capture-probe"
}
check_that "missing bus tools start no listener" no_listener_without_tools
mutant "without the tools check up prints a listener to start" 'if ((!no_verbs)); then' 'if true; then' \
    no_listener_without_tools

first_drain() {
    fresh; right_bus capture-probe; watched capture-probe
    run up --bus capture-probe
    has 'note: nothing has listened on capture-probe yet: after you start listen, drain bus "capture-probe" once.'
}
check_that "a bus nothing has listened on is drained once" first_drain
# shellcheck disable=SC2016  # the script's own text
mutant "without the read place check mail before listen goes unheard" '[[ ! -e ${path%.pid}.offset ]]' \
    '[[ ! -e / ]]' first_drain
fresh; right_bus capture-probe; watched capture-probe
: >"$WATCHES/capture-probe--capture-probe--0991483e.offset"
run up --bus capture-probe
check_that "a bus with a saved read place is not" lacks "nothing has listened"

fresh; right_bus capture-probe; watched capture-probe; right_bus beta; watched beta
run up --bus capture-probe
run up --bus beta
check_that "up records the buses it armed, and keeps the earlier ones still watched" \
    test "$(cat "$XDG_STATE_HOME"/dsmr-mcp/listen/*.buses)" = $'beta\ncapture-probe'
rm "$WATCHES"/capture-probe--*.pid
keeps_a_gone_bus() {
    run up --bus beta
    test "$(cat "$XDG_STATE_HOME"/dsmr-mcp/listen/*.buses)" = $'beta\ncapture-probe' \
        && has "note: capture-probe is recorded but not watched: run $SCRIPT up --bus capture-probe"
}
check_that "and keeps one whose watch has gone, and says so" keeps_a_gone_bus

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
recorded_bus_checked() {
    fresh; right_bus beta; watched beta
    run up --bus beta
    rm "$WATCHES"/beta--*.pid
    rm -r "$CASE/q/live.beta"
    put live.beta "$BL/control-dead.out" 's/bus=capture-probe/bus=beta/'
    run check
    has "beta: dead" && exits 1
}
check_that "a bus that up armed and that lost its watch reads dead" recorded_bus_checked
# shellcheck disable=SC2016  # the script's own text
mutant "without the record check reads only what it finds" \
    'if read_armed; then for bus in "${ARMED[@]}"; do add_bus "$bus"; done; fi' ':' recorded_bus_checked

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

fresh; watched capture-probe; watched default; put_with before "$REAP_FILES" reap.all "$BL/reap-two.out"
run leave
check_that "leave names the buses" test "$RC:$OUT" = "0:left: capture-probe, default"
fresh; watched capture-probe; put_with before "$REAP_FILES" reap.capture-probe "$FIXTURES/bus-watch-park/reap.out"
run leave --bus capture-probe
check_that "leave takes one bus" test "$RC:$OUT" = "0:left: capture-probe"
check_that "leave of one bus reaps no other" uncalled --all-buses
check_that "with none left, no listener is to be started" lacks "Still watched"

unwatched_bus_left() {
    fresh; watched default
    put reap.capture-probe "$FIXTURES/bus-watch-park/reap-none.out" 's/bus=\*/bus=capture-probe/'
    run leave --bus capture-probe
    exits 0 && has "capture-probe was not watched." && lacks "you have left" && has \
        $'Still watched: default. Start in the background (run_in_background: true, timeout: 7200000):\n'"  $SCRIPT listen --agent capture-probe"
}
check_that "leaving a bus that was not watched, with others watched, is not leaving" unwatched_bus_left
mutant "without the check it says you have left" "elif ((\${#remaining[@]})); then
        printf '%s was not watched" "elif false; then
        printf '%s was not watched" unwatched_bus_left

forgets_left_bus() {
    fresh; right_bus capture-probe; right_bus leaders; watched capture-probe; watched leaders
    run up --bus capture-probe --leader
    # shellcheck disable=SC2016  # expanded in the stub
    put_with before 'rm -f "$XDG_STATE_HOME"/dsmr-mcp/watch/capture-probe--*.pid' reap.capture-probe \
        "$FIXTURES/bus-watch-park/reap.out"
    run leave --bus capture-probe
    has "left: capture-probe" && has "  $SCRIPT listen --leader --agent capture-probe" \
        && test "$(cat "$XDG_STATE_HOME"/dsmr-mcp/listen/*.buses)" = leaders
}
check_that "leaving one bus forgets it, and a leader still listens as one" forgets_left_bus
# shellcheck disable=SC2016  # the script's own text
mutant "without forgetting it listen reports the bus it left" '    write_armed "${kept[@]}"
    if' '    if' forgets_left_bus
put reap.all "$FIXTURES/bus-watch-park/reap-none.out"
run leave
check_that "leaving every bus removes the record" test -z "$(find "$XDG_STATE_HOME/dsmr-mcp/listen" -name '*.buses')"
fresh; put reap.all "$FIXTURES/bus-watch-park/reap-none.out"
run leave
check_that "nothing to leave exits 0" test "$RC:$OUT" = "0:Nothing is watched for capture-probe at $REPO/: you have left."
fresh; watched capture-probe; watched default
# No survivor was recorded: an edit into the form the source prints.
RC_IS=1 put reap.all "$BL/reap-two.out" 's/^reaped \(pid=[0-9]*\) \(bus=default\) .*/survived \1 \2/'
run leave
check_that "a survivor exits 1" exits 1
check_that "a survivor is shown, with the listen line" test "$OUT" = \
    $'survived pid=939540 bus=default\nReport this; do not report yourself gone.\nStill watched: capture-probe, default. Start in the background (run_in_background: true, timeout: 7200000):\n'"  $SCRIPT listen --agent capture-probe --namespace $REPO/"

failed_leave_still_hears() {
    fresh; right_bus capture-probe; right_bus alpha; watched capture-probe; watched alpha
    run up --bus capture-probe --bus alpha --leader
    RC_IS=1 put reap.alpha "$BL/reap-two.out" 's/^reaped \(pid=[0-9]*\) bus=default .*/survived \1 bus=alpha/;/capture-probe/d'
    run leave --bus alpha
    exits 1 && has "survived pid=939540 bus=alpha" \
        && has $'Still watched: alpha, capture-probe. Start in the background (run_in_background: true, timeout: 7200000):\n'"  $SCRIPT listen --agent capture-probe" \
        && test "$(cat "$XDG_STATE_HOME"/dsmr-mcp/listen/*.buses)" = $'capture-probe\nalpha'
}
check_that "a leave that fails says how to go on listening, and forgets nothing" failed_leave_still_hears
mutant "without that line a failed leave leaves the agent deaf" "do not report yourself gone.'
        still_watched" "do not report yourself gone.'" failed_leave_still_hears

note "arguments"
run nonsense
check_that "an unknown verb exits 2" exits 2
run check --nonsense
check_that "an unknown argument exits 2" exits 2
run --help
check_that "--help exits 0" exits 0
DSMR_BUS_WATCH=$WORK/absent run check
check_that "a missing binary exits 2 and is named" has "$WORK/absent is not executable"

run_mutants

printf '\n%d passed, %d failed\n' "$PASSED" "$FAILED"
((FAILED == 0))
