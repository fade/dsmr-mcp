#!/usr/bin/env bash
#
# Record the watcher's answers that bus-listen.sh reads, for its stub test. Every
# call runs under a fresh scratch XDG_STATE_HOME with a probe identity (agent
# capture-probe, buses capture-probe and default, a scratch namespace) and a
# stand-in session process, so no live agent is watched, parked, or reaped. The
# probe watchers are reaped on exit and their pids confirmed gone.
#
# Usage: capture.sh OUTDIR
#   Writes NAME.out (stdout), NAME.err (the first line of stderr, when there is
#   one), and NAME.rc (the exit status) per answer into OUTDIR, with the scratch
#   directory written as /home/op/scratch. Prints progress on stdout; that is
#   not a fixture. A state that was not produced is named on a `missing` line.
#
# Environment: DSMR_BUS_WATCH names the binary (default
# ~/.local/bin/dsmr-bus-watch). Every other DSMR_ variable is dropped.

set -u

if [ $# -ne 1 ] || [ -z "$1" ]; then
  echo "usage: capture.sh OUTDIR" >&2
  exit 64
fi
OUT=$1
mkdir -p "$OUT" || { echo "capture.sh: cannot create $OUT; check the path" >&2; exit 1; }
OUT=$(cd "$OUT" && pwd -P)

WATCH=${DSMR_BUS_WATCH:-$HOME/.local/bin/dsmr-bus-watch}
if [ ! -x "$WATCH" ]; then
  echo "capture.sh: $WATCH is not executable; set DSMR_BUS_WATCH" >&2
  exit 1
fi

# No setting from the calling shell may resolve a real identity, bus, or session.
for v in $(env | sed -n 's/^\(DSMR_[A-Za-z0-9_]*\)=.*/\1/p'); do unset "$v"; done
# Short names: a bus refuses a socket path over 107 characters.
SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/blc.XXXXXX") || exit 1
SCRATCH=$(cd "$SCRATCH" && pwd -P)
export XDG_STATE_HOME=$SCRATCH/s
mkdir -p "$XDG_STATE_HOME" "$SCRATCH/capture-probe"
sleep 600 &
CLAUDE_PID=$!
export CLAUDE_PID

ID=(--agent capture-probe --namespace "$SCRATCH/capture-probe/")
WATCHES=$XDG_STATE_HOME/dsmr-mcp/watch

echo "binary $(readlink -f "$WATCH") mtime $(stat -L -c %Y "$WATCH")"
echo "scratch $SCRATCH"

STARTED=()
finish() {
  local p left=0
  "$WATCH" --reap --all-buses "${ID[@]}" 2>/dev/null
  kill "$CLAUDE_PID" 2>/dev/null
  for p in "${STARTED[@]}"; do
    if kill -0 "$p" 2>/dev/null; then echo "pid $p still running"; left=1; else echo "pid $p gone"; fi
  done
  if [ "$left" -eq 0 ]; then rm -rf "$SCRATCH"; else echo "scratch kept at $SCRATCH" >&2; fi
}
trap finish EXIT

# record NAME ARGUMENT...: run the watcher and keep its answer.
record() {
  local name=$1 rc
  shift
  "$WATCH" "$@" >"$SCRATCH/out" 2>"$SCRATCH/err" </dev/null
  rc=$?
  sed "s|$SCRATCH|/home/op/scratch|g" "$SCRATCH/out" >"$OUT/$name.out"
  sed -n "1s|$SCRATCH|/home/op/scratch|gp;1!d" "$SCRATCH/err" >"$OUT/$name.err"
  if [ ! -s "$OUT/$name.err" ]; then
    head -n 1 "$SCRATCH/err" >"$OUT/$name.err"
    [ -s "$OUT/$name.err" ] || rm -f "$OUT/$name.err"
  fi
  echo "$rc" >"$OUT/$name.rc"
  echo "$name: exit $rc: $(head -n 1 "$OUT/$name.out")"
}

# watcher_pid BUS: the pid of the probe's watcher on BUS.
watcher_pid() { head -n 1 "$(find "$WATCHES" -name "$1--capture-probe--*.pid")"; }

# expect NAME TEXT: drop a recording that does not hold TEXT, and say so.
expect() {
  if ! grep -qF -- "$2" "$OUT/$1.out"; then
    echo "missing $1: no \"$2\" in: $(head -n 1 "$OUT/$1.out")"
    rm -f "$OUT/$1.out" "$OUT/$1.err" "$OUT/$1.rc"
  fi
}

record nowatcher-all --wake --wait-for-arm --wake-seconds 1 --all-buses "${ID[@]}"
record noservice --wake --fleet-log --wait-for-arm --wake-seconds 1 "${ID[@]}"
record bad-bus-name --check-live --bus default "${ID[@]}"
record detach-new --detach --poll-ms 250 --bus capture-probe "${ID[@]}"
STARTED+=("$(watcher_pid capture-probe)")
record detach-running --detach --poll-ms 250 --bus capture-probe "${ID[@]}"
record detach-default --detach --poll-ms 250 "${ID[@]}"
STARTED+=("$(watcher_pid default)")

for _ in $(seq 1 50); do
  "$WATCH" --check-live --bus capture-probe "${ID[@]}" >/dev/null 2>&1 && break
  sleep 0.2
done
record live-no-verbs --check-live --bus capture-probe "${ID[@]}"
expect live-no-verbs ' verbs=absent'
record control-dead --check-live --bus capture-probe --agent capture-probe --namespace /nonexistent/
record idle --wake --wait-for-arm --wake-seconds 1 --all-buses "${ID[@]}"
record host-restore-clean --host-restore --bus capture-probe
record park-two --park --all-buses "${ID[@]}"
"$WATCH" --unpark --all-buses "${ID[@]}" >/dev/null 2>&1

# The deafness marker in the form the watcher writes, with a time of our own.
DEAF=$(find "$WATCHES" -name 'capture-probe--capture-probe--*.pid')
DEAF=${DEAF%.pid}.deaf
echo "since=1798392000 agent=capture-probe bus=capture-probe" >"$DEAF"
record live-deaf --check-live --bus capture-probe "${ID[@]}"
expect live-deaf ' deaf=1798392000'
rm -f "$DEAF"

# A fault of the watcher's own: its bus log cannot be read.
WAL=$(find "$XDG_STATE_HOME/dsmr-mcp/bus" -path '*capture-probe*' -name 'bus.wal' | head -n 1)
if [ -z "$WAL" ]; then
  WAL=$XDG_STATE_HOME/dsmr-mcp/bus/capture-probe/bus.wal
  mkdir -p "$(dirname "$WAL")"
  echo x >"$WAL"
fi
chmod 000 "$WAL"
record error-line --wake --wait-for-arm --wake-seconds 30 --bus capture-probe "${ID[@]}"
expect error-line 'error:'
chmod 600 "$WAL"

# A watcher that died and left its pid file.
kill -9 "$(watcher_pid capture-probe)"
sleep 0.5
record nowatcher-named --wake --wait-for-arm --wake-seconds 1 --all-buses "${ID[@]}"
"$WATCH" --park --all-buses "${ID[@]}" >/dev/null 2>&1
sleep 6
record stale-parked --check-live --bus capture-probe "${ID[@]}"
expect stale-parked 'stale '
record reap-two --reap --all-buses "${ID[@]}"
