#!/usr/bin/env bash
#
# Record the watcher's answers across a park cycle, for the fleet membership
# tests. Every call runs under a fresh scratch XDG_STATE_HOME with a probe
# identity (agent capture-probe, bus capture-probe, a scratch namespace), so no
# live agent is parked, reaped, or watched. The probe watcher is reaped on exit
# and its pid confirmed gone.
#
# Usage: capture.sh OUTDIR
#   Writes one <name>.out per answer into OUTDIR: the command's stdout only.
#   Prints `<name>.status <exit status>` per command, and progress notes, on
#   stdout; none of that is a fixture.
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

# No setting from the calling shell may resolve a real identity or bus.
for v in $(env | sed -n 's/^\(DSMR_[A-Za-z0-9_]*\)=.*/\1/p'); do unset "$v"; done
SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/bus-watch-park.XXXXXX") || exit 1
SCRATCH=$(cd "$SCRATCH" && pwd -P)
export XDG_STATE_HOME=$SCRATCH/state
mkdir -p "$XDG_STATE_HOME" "$SCRATCH/probe-repo"

PROBE=(--agent capture-probe --namespace "$SCRATCH/probe-repo/" --bus capture-probe)

echo "binary $(readlink -f "$WATCH") mtime $(stat -L -c %Y "$WATCH")"
echo "scratch $SCRATCH"

reap_probe() {
  local line pid left=0
  line=$("$WATCH" --reap --all-buses "${PROBE[@]}" 2>/dev/null)
  echo "exit-reap: ${line:-<empty>}"
  pid=$(printf '%s\n' "$line" | sed -n 's/^reaped pid=\([0-9]*\) .*/\1/p' | head -n 1)
  for p in $(printf '%s\n' "$pid" "${DETACHED_PID:-}" | sed '/^$/d' | sort -u); do
    if kill -0 "$p" 2>/dev/null; then
      echo "exit-reap: pid $p still running"
      left=1
    else
      echo "exit-reap: pid $p gone"
    fi
  done
  if [ "$left" -eq 0 ]; then
    rm -rf "$SCRATCH"
  else
    echo "exit-reap: scratch kept at $SCRATCH" >&2
  fi
}
trap reap_probe EXIT

# Run the watcher with the probe identity; keep stdout as NAME.out.
record() {
  local name=$1 rc
  shift
  "$WATCH" "$@" "${PROBE[@]}" >"$OUT/$name.out" 2>>"$SCRATCH/stderr.log"
  rc=$?
  echo "$name.status $rc"
  return 0
}

# A sister who is not running: park and check with no watcher.
record park-no-watcher --park --all-buses
record check-live-dead-parked --check-live
"$WATCH" --unpark --all-buses "${PROBE[@]}" >/dev/null 2>>"$SCRATCH/stderr.log"
echo "unpark-before-detach.status $?"

# A running sister.
DETACH_LINE=$("$WATCH" --detach "${PROBE[@]}" 2>>"$SCRATCH/stderr.log")
echo "detach.status $?"
printf 'detach: %s\n' "$DETACH_LINE"
DETACHED_PID=$(printf '%s\n' "$DETACH_LINE" | sed -n 's/^detached pid=\([0-9]*\) .*/\1/p' | head -n 1)

# Wait for the first heartbeat, then record one check.
for _ in $(seq 1 50); do
  "$WATCH" --check-live "${PROBE[@]}" >/dev/null 2>&1 && break
  sleep 0.2
done
record check-live-live --check-live
record park --park --all-buses
record check-live-parked --check-live

# Leave and retire: unpark, reap, and reap again with nothing left.
record unpark --unpark --all-buses
record reap --reap --all-buses
record reap-none --reap --all-buses
