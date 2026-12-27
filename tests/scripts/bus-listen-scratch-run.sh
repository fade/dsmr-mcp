#!/usr/bin/env bash
#
# Out of band run of skills/bus-watch/bus-listen.sh with the real watcher binary,
# run by `make test-bus-listen-scratch`.
#
# Everything runs on a scratch state home with a probe repository, a probe bus,
# and a stand-in session process, so no live bus, watcher, or listener is read
# or touched. Every process the run starts carries that state home in its
# environment, which is how the run finds what is left of them.
#
# Usage: tests/scripts/bus-listen-scratch-run.sh
#   DSMR_BUS_WATCH  the binary (default ~/.local/bin/dsmr-bus-watch)

set -uo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
SCRIPT=$REPO_ROOT/skills/bus-watch/bus-listen.sh
FIXTURES=$REPO_ROOT/tests/scripts/fixtures/bus-listen
WATCH=${DSMR_BUS_WATCH:-$HOME/.local/bin/dsmr-bus-watch}
if [[ ! -x $WATCH ]]; then
    echo "bus-listen-scratch-run: $WATCH is not executable; set DSMR_BUS_WATCH" >&2
    exit 1
fi

for v in $(env | sed -n 's/^\(DSMR_[A-Za-z0-9_]*\)=.*/\1/p'); do unset "$v"; done
unset CLAUDE_PID GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
# Short names: a bus refuses a socket path over 107 characters.
WORK=$(mktemp -d "${TMPDIR:-/tmp}/bls.XXXXXX") || exit 1
WORK=$(cd "$WORK" && pwd -P)
export XDG_STATE_HOME=$WORK/s GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export DSMR_BUS_WATCH=$WATCH DSMR_BUS_LISTEN_WAKE_SECONDS=2 DSMR_BUS_LISTEN_SETTLE_SECONDS=2

PASSED=0
FAILED=0
ok()   { printf '  ok    %s\n' "$1"; PASSED=$((PASSED + 1)); return 0; }
bad()  { printf '  FAIL  %s\n        %s\n' "$1" "${2:-}"; FAILED=$((FAILED + 1)); return 0; }
note() { printf '\n%s\n' "$1"; }
try() {
    local label=$1 detail=$2
    shift 2
    if "$@"; then ok "$label"; else bad "$label" "$detail"; fi
}
same() { [[ $1 == "$2" ]]; }
contains() { [[ $1 == *"$2"* ]]; }

# until_true SECONDS COMMAND...: poll COMMAND until it succeeds or time is up.
until_true() {
    local deadline=$((SECONDS + $1))
    shift
    until "$@"; do
        if ((SECONDS >= deadline)); then return 1; fi
        sleep 0.1
    done
}

# started_here: the pids of every live process whose environment names the
# scratch state home, this script's own shells left out.
started_here() {
    local file pid
    for file in /proc/[0-9]*/environ; do
        pid=${file#/proc/}
        pid=${pid%/environ}
        if grep -qzxF "XDG_STATE_HOME=$XDG_STATE_HOME" "$file" 2>/dev/null; then echo "$pid"; fi
    done
}
gone() { ! kill -0 "$1" 2>/dev/null; }

SESSION=''
finish() {
    local pid left=0
    "$WATCH" --reap --all-buses "${ID[@]}" >/dev/null 2>&1
    if [[ -n $SESSION ]]; then kill "$SESSION" 2>/dev/null; fi
    for pid in $(started_here); do kill "$pid" 2>/dev/null; done
    sleep 0.5
    for pid in $(started_here); do
        echo "left running: $pid $(tr '\0' ' ' <"/proc/$pid/cmdline" 2>/dev/null)"
        left=1
    done
    rm -rf "$WORK"
    if ((left)); then exit 1; fi
}

PROBE=$WORK/bus-listen-probe
ID=(--agent bus-listen-probe --namespace "$PROBE/")
trap finish EXIT
mkdir -p "$PROBE" "$XDG_STATE_HOME"
git -C "$PROBE" init -q
cat >"$PROBE/.envrc" <<'ENVRC'
export DSMR_BUS_AGENT="${DSMR_BUS_AGENT:-$(basename "$PWD")}"
export DSMR_BUS_SELECTOR="${DSMR_BUS_SELECTOR:-probe}"
ENVRC
if [[ $XDG_STATE_HOME != "$WORK/s" || $WORK == "$HOME/.local/state"* ]]; then
    echo "bus-listen-scratch-run: the state home is not the scratch directory" >&2
    exit 1
fi

# new_session: a stand-in for the agent's session, in the probe repository, with
# the record its MCP server would leave. The record's form is the one the binary
# reads (:PID and :START-TIME of a live process); no server runs here.
new_session() {
    local stat fields hello=$XDG_STATE_HOME/dsmr-mcp/hello encoded
    (cd "$PROBE" && DSMR_BUS_SELECTOR=probe exec sleep 600) &
    SESSION=$!
    export CLAUDE_PID=$SESSION
    until_true 5 grep -qx sleep "/proc/$SESSION/comm"
    stat=$(<"/proc/$SESSION/stat")
    read -ra fields <<<"${stat##*) }"
    encoded=${PROBE//\//%2F}%2Fbus-listen-probe
    mkdir -p "$hello"
    printf '(:PID %s :START-TIME %s :BUS "probe" :AGENT "bus-listen-probe" :WRITTEN 4007315596)' \
        "$SESSION" "${fields[19]}" >"$hello/$encoded.$SESSION.hello"
}

# printed FILE VERB: the command line that up printed for VERB.
printed() { sed -n "s/^  \(.*bus-listen\.sh $2 .*\)/\1/p" "$1" | head -n 1; }

# listen_as LINE: run LINE in the background, output in $WORK/listen.out.
listen_as() {
    : >"$WORK/listen.out"
    bash -c "$1" >"$WORK/listen.out" 2>&1 &
    LISTEN=$!
}
listening() { [[ $("$WATCH" --check-live --bus "${1:-probe}" "${ID[@]}" 2>/dev/null) == *' readers='[1-9]* ]]; }
only_watchers_and_session() {
    local pid
    for pid in $(started_here); do
        [[ $pid != "$SESSION" ]] || continue
        tr '\0' ' ' 2>/dev/null <"/proc/$pid/cmdline" | grep -F -- --detached-child >/dev/null || return 1
    done
}
watch_log() { echo "$XDG_STATE_HOME"/dsmr-mcp/watch/"${1:-probe}"--bus-listen-probe--*.log; }
watcher_pid() { head -n 1 "$XDG_STATE_HOME"/dsmr-mcp/watch/"${1:-probe}"--bus-listen-probe--*.pid 2>/dev/null; }
no_pid_file() { [[ -z $(watcher_pid "$1") ]]; }

note "one session armed, listening, and woken by mail"
new_session
"$SCRIPT" up >"$WORK/up.out" 2>&1
try "up exits 0" "$(cat "$WORK/up.out")" same "$?" 0
try "up arms the bus the .envrc names" "$(cat "$WORK/up.out")" \
    contains "$(cat "$WORK/up.out")" "armed bus-listen-probe on probe"
LISTEN_LINE=$(printed "$WORK/up.out" listen)
CHECK_LINE=$(printed "$WORK/up.out" check)
try "up prints a listen and a check line" "$(cat "$WORK/up.out")" test -n "$LISTEN_LINE" -a -n "$CHECK_LINE"

listen_as "$LISTEN_LINE"
try "the listener opens the watch log" "$(cat "$WORK/listen.out")" until_true 10 listening
bash -c "$CHECK_LINE" >"$WORK/check.out" 2>&1
try "check exits 0" "$(cat "$WORK/check.out")" same "$?" 0
try "check reads hearing" "$(cat "$WORK/check.out")" same "$(cat "$WORK/check.out")" "probe: hearing"
sleep 5
try "two idle windows leave it running" "$(cat "$WORK/listen.out")" kill -0 "$LISTEN"
try "two idle windows print nothing" "$(cat "$WORK/listen.out")" test ! -s "$WORK/listen.out"
cat "$FIXTURES/bus-line.out" >>"$(watch_log)"
try "mail ends it" "still running" until_true 10 gone "$LISTEN"
wait "$LISTEN"
try "mail ends it with exit 0" "$(cat "$WORK/listen.out")" same "$?" 0
OUT=$(cat "$WORK/listen.out")
try "it prints the line" "$OUT" contains "$OUT" "MAIL $(cat "$FIXTURES/bus-line.out")"
try "it says which bus to drain" "$OUT" contains "$OUT" \
    'Drain with bus-receive, agent_id "bus-listen-probe": bus "probe". Repeat'
try "it prints its own line again" "$OUT" same "$(printed "$WORK/listen.out" listen)" "$LISTEN_LINE"
try "no child of it is left" "$(started_here | tr '\n' ' ')" until_true 3 only_watchers_and_session

note "the end of the session"
listen_as "$LISTEN_LINE"
try "a fresh listener opens the log" "$(cat "$WORK/listen.out")" until_true 10 listening
kill "$SESSION"
wait "$SESSION" 2>/dev/null
try "it ends with its session" "still running" until_true 15 gone "$LISTEN"
wait "$LISTEN"
try "it exits 0" "$(cat "$WORK/listen.out")" same "$?" 0
try "it prints nothing" "$(cat "$WORK/listen.out")" test ! -s "$WORK/listen.out"
try "no child of it is left" "$(started_here | tr '\n' ' ')" until_true 3 only_watchers_and_session

note "a watcher that dies"
new_session
FIRST_PID=$(watcher_pid)
listen_as "$LISTEN_LINE --leader"
try "a leader's listener opens the log" "$(cat "$WORK/listen.out")" until_true 10 listening
kill -KILL "$FIRST_PID"
new_watcher() {
    local pid
    pid=$(watcher_pid)
    [[ -n $pid && $pid != "$FIRST_PID" ]] && kill -0 "$pid" 2>/dev/null && listening
}
try "a new watcher is live and read" "$(cat "$WORK/listen.out")" until_true 20 new_watcher
sleep 3
try "with no host service and a repair, it still runs" "$(cat "$WORK/listen.out")" kill -0 "$LISTEN"
try "with no host service and a repair, it prints nothing" "$(cat "$WORK/listen.out")" test ! -s "$WORK/listen.out"

note "a park is not undone"
"$SCRIPT" park >"$WORK/park.out" 2>&1
try "park names the bus" "$(cat "$WORK/park.out")" same "$(head -n 1 "$WORK/park.out")" "parked: probe"
try "park ends the listener first" "still running" until_true 10 gone "$LISTEN"
wait "$LISTEN"
try "that listener exits 0" "$(cat "$WORK/listen.out")" same "$?" 0
try "that listener says why" "$(cat "$WORK/listen.out")" same "$(cat "$WORK/listen.out")" \
    "Stopped for a park or a leave of bus-listen-probe. Nothing to do."
listen_as "$LISTEN_LINE"
try "a listener on the parked bus opens the log" "$(cat "$WORK/listen.out")" until_true 10 listening
sleep 1
try "while its watcher runs, the parked bus prints nothing" "$(cat "$WORK/listen.out")" test ! -s "$WORK/listen.out"
PARKED_PID=$(watcher_pid)
kill -KILL "$PARKED_PID"
try "the listener ends" "still running" until_true 20 gone "$LISTEN"
wait "$LISTEN"
try "it exits 0" "$(cat "$WORK/listen.out")" same "$?" 0
try "it says the bus is parked" "$(cat "$WORK/listen.out")" \
    contains "$(cat "$WORK/listen.out")" "probe is parked and its watcher has ended: not restarted."
sleep 1
try "no watcher was started" "$(started_here | tr '\n' ' ')" same "$(started_here)" "$SESSION"
"$SCRIPT" check >"$WORK/check.out" 2>&1
try "check reads parked" "$(cat "$WORK/check.out")" same "$(head -n 1 "$WORK/check.out")" "probe: parked"

note "a leave is not undone"
"$SCRIPT" up >"$WORK/up.out" 2>&1
try "up ends the park" "$(cat "$WORK/up.out")" same "$?" 0
listen_as "$LISTEN_LINE"
try "a fresh listener opens the log" "$(cat "$WORK/listen.out")" until_true 10 listening
"$SCRIPT" leave >"$WORK/leave.out" 2>&1
try "leave names the bus" "$(cat "$WORK/leave.out")" same "$(cat "$WORK/leave.out")" "left: probe"
try "leave ended the listener first" "still running" until_true 10 gone "$LISTEN"
wait "$LISTEN"
try "it exits 0" "$(cat "$WORK/listen.out")" same "$?" 0
try "it says why" "$(cat "$WORK/listen.out")" same "$(cat "$WORK/listen.out")" \
    "Stopped for a park or a leave of bus-listen-probe. Nothing to do."
sleep 1
try "no watcher was started" "$(started_here | tr '\n' ' ')" same "$(started_here)" "$SESSION"

note "a watch reaped under a running listener"
"$SCRIPT" up >"$WORK/up.out" 2>&1
try "up arms it again" "$(cat "$WORK/up.out")" same "$?" 0
listen_as "$LISTEN_LINE"
try "a fresh listener opens the log" "$(cat "$WORK/listen.out")" until_true 10 listening
"$WATCH" --reap --all-buses "${ID[@]}" >/dev/null 2>&1
try "the listener ends" "still running" until_true 20 gone "$LISTEN"
wait "$LISTEN"
try "it exits 0" "$(cat "$WORK/listen.out")" same "$?" 0
try "it says that nothing is watched, and how to forget the buses" "$(cat "$WORK/listen.out")" \
    contains "$(cat "$WORK/listen.out")" "No bus is watched for bus-listen-probe. If you left the fleet, run: "
sleep 1
try "no watcher was started" "$(started_here | tr '\n' ' ')" same "$(started_here)" "$SESSION"

note "two buses: one whose watcher took its pid file, and mail while one is repaired"
"$SCRIPT" up --bus probe --bus probe2 >"$WORK/up.out" 2>&1
try "up arms both" "$(cat "$WORK/up.out")" contains "$(cat "$WORK/up.out")" "armed bus-listen-probe on probe, probe2"
kill -TERM "$(watcher_pid probe2)"
try "a watcher ended by SIGTERM removes its pid file" "$(watcher_pid probe2)" until_true 10 no_pid_file probe2
listen_as "$LISTEN_LINE"
try "a listener started after that ends" "still running" until_true 15 gone "$LISTEN"
wait "$LISTEN"
OUT=$(cat "$WORK/listen.out")
try "it says that probe2 is no longer watched" "$OUT" contains "$OUT" "probe2 is no longer watched. If you left it, run: "
"$SCRIPT" up --bus probe2 >"$WORK/up.out" 2>&1
try "up arms probe2 again" "$(cat "$WORK/up.out")" same "$?" 0
listen_as "$LISTEN_LINE"
try "the listener opens both logs" "$(cat "$WORK/listen.out")" until_true 10 listening probe2
sleep 2
kill -KILL "$(watcher_pid probe2)"
sleep 1
cat "$FIXTURES/bus-line.out" >>"$(watch_log probe)"
try "mail on probe is heard while probe2 is down" "still running" until_true 15 gone "$LISTEN"
wait "$LISTEN"
OUT=$(cat "$WORK/listen.out")
try "it prints the line" "$OUT" contains "$OUT" "MAIL $(cat "$FIXTURES/bus-line.out")"
try "it names both buses to drain" "$OUT" contains "$OUT" 'agent_id "bus-listen-probe": bus "probe", then bus "probe2".'

printf '\n%d passed, %d failed\n' "$PASSED" "$FAILED"
((FAILED == 0))
