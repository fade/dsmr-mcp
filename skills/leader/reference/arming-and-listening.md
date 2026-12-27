# Arming and listening: the leader

The reasons behind the listening rules in SKILL.md. A rule quoted from an earlier SKILL.md keeps its
first line as it was written; `bus-listen.sh` now does what each one asks for.

## From SKILL.md: Step 0 — Arm your watch NOW, before anything else in this file

⛔ **Go to Step 4, launch one detached watcher per bus (your own fleet's and `leaders`) and the background `--wake` with the
lines given there.** `up --leader` is that whole step now, and the listener line it prints is the rest.

Arming needs the bus name and your own name. It needs no roster, no phase, no repo record, and no
sister's files. Everything else in this file is slower, and Steps 2 and 3 are much slower: they walk
the fleet's repositories reading files.

⚠ **A deaf leader is worse than a deaf worker, because everything routes through you.** A sister
that cannot hear misses its own dispatches. A leader that cannot hear silently discards *the whole
fleet's* reports, and every sister reads as quiet rather than unheard — which is indistinguishable
from a fleet with nothing to say.

⚠ Measured 2026-08-15: with arming last, a leader completed a bring-up, held the correct identity,
and had no watcher at all while ten sisters reported to it. Nothing surfaced this. It was found by a
person reading a process list. The bus roster does not show it, `bus-status` does not show it, and
the sisters cannot tell.

⇒ **The ordering is the protection, not a preference.** If becoming reachable is the first act,
there is no interval in which the fleet can report into a leader that is not listening. If it is the
last act, every step above it is that interval.

⛔ **Do this before any analysis of anything.** Re-deriving a plan that already exists is the most
expensive mistake available and it is invisible while you make it.

## From SKILL.md: Step 4 — The bus, drained not surveyed

Drain forward in pages of 5–10 until `remaining_pending` is 0. **Never `skip_to_head`.** If a
receive errors, read the spill file first — the cursor advances on delivery.

⚠ `bus-status` is a **timestamp, not an inventory**: it counts your own publishes while delivery
filters them. Never reconcile a drain against it.

⭐ **When the session Stop hook is installed, keep a waiting background `--wake`
beside it.** `listen` is that wait. An interrupted turn runs no Stop hook, and `listen` outlives the
interrupt.

⚠ **Why not the Monitor: the re-arm was the point of failure, twice.** Until
2026-09-30 each 30-minute expiry needed a new command, auto mode drops Monitor allow rules, and a
classifier outage left agents deaf with their watcher live.

⛔ **THE RECYCLE IS REQUIRED, AND `--detach` NOW CARRIES IT.**
A bare `--stream` ends at its first idle mark and goes deaf there.

⚠ **This has already cost a fleet an entire episode, and the leader is the one
exposed.** On 2026-08-01 a leader wrote its own `--stream` line and lost 38 messages.

⛔ **`--check-live` CANNOT DETECT A WRONG ARM SHAPE** — a bare `--stream`, or a
loop without its recycle. It proves that a watcher runs, so the arm itself comes from `up` and from
nowhere else.

⛔ **It must print `live`, a `bus=` field naming the bus you armed, AND `readers=1`
or more.** `check` prints `hearing` only when all three hold. A watcher on another bus is deaf while
looking healthy.

## From SKILL.md: The host bus service: restore order, then keep a fleet-log listener

Where the operator has installed the host bus service (`dsmr-bus-host`, a
systemd user unit), one process on this host runs every bus's broker and watches
every registered agent, yours and your sisters'. What it cannot heal it writes
to the host's fleet error log (`~/.local/state/dsmr-mcp/host/fleet-error.log`),
which `listen --leader` reads.

- ⛔ **`owner=client` on any bus: restore order.** A client elected that bus's
  broker while the service was not serving it, so one agent's MCP server carries a broker for
  everyone. `up --leader` hands back the buses you joined. Another fleet's bus is its leader's to
  hand back.

A `recovered` line in the fleet log never wakes you, so read the log, or `--host-status`, before you
drop an item from the footer.

## From SKILL.md: Can each sister hear you? The reader check, at bring-up and before dispatching

A dispatch to a deaf sister is not delivered to anyone who will act on it: it waits
on her cursor while she works, idles or sits at a prompt. So at bring-up, and again
before dispatching to a sister, check her ears from here. The heartbeat and the log
are host-local files, so the probe works for any agent on this host:
`check` with her name and root.

- ⛔ **`deaf=<epoch>` (or `deaf=unknown`): DEAF SISTER.** Mail has sat unread on
  her log for ten minutes with nothing in her session listening. `check` calls this `deaf`. A
  "please re-arm" on the bus is one more message she cannot hear.

⚠ A wrong `<sister-root>` answers `dead`, which reads as a finding about her rather
than about your probe. Take the root from `docs/CONSTELLATION.org` or the repo on
disk, never from memory.

⛔ **PARK DOES NOT REAP (operator ruling, 2026-09-30).** When the leader parks (see
**fleet-restart**), `park` marks the silence as intended, and the next `up` clears the mark.

## From SKILL.md: Reachability, crossed

The reader check answers one question. When its answer surprises you, and after
any membership change, cross it with these; each establishes one thing and not
the next:

- `~/.local/bin/fleet-member.sh check <leader>`: where the fleet's config, the
  map's Members table and the host's registrations on the fleet's bus disagree
  (`only-config`, `only-map`, `unlisted-registration`, `unreadable-map-row`, each
  exiting 1; `not-registered` is a note). It does not establish that anyone is
  listening.
- `~/.local/bin/dsmr-bus-watch --host-status`: whether the host bus service is up
  and which buses it owns. It says nothing about any one sister's session.
- `bus-inspect`, its `watch_beat` row per identity: `armed_on_this_bus` `no` is a
  watcher beating here while it reads another bus's log, so she is deaf on this
  bus; `unknown` is a beat from an older watcher or the host service. `server`
  `absent` is the same fact as `verbs=absent`. Neither establishes that her
  session drains what arrives.
- Her announcement's sequence number: a `RESUMED` from her that arrives with a
  `seq` proves her session published on this bus, which is the outbound half. It
  does not establish that she hears you; the reader check does.
