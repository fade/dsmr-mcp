# Arming and listening: the leader

Text moved verbatim from SKILL.md. Read it when a step there points here.

## From SKILL.md: Step 0 — Arm your watch NOW, before anything else in this file

⛔ **Go to Step 4, launch one detached watcher per bus (your own fleet's and `leaders`) and the background `--wake` with the
lines given there, confirm each bus prints `live`, a `bus=` naming the bus you meant, and
`readers=1` or more, and come back. Do not read Step 1 first.**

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

Arm the standing listener in two steps. This is the arm. Use it verbatim; do not
compose one from memory.

Once per session **per bus (your own fleet's and `leaders`, each with its own `--bus`)**, launch (or adopt)
the detached watcher. It runs in its own session, survives the session, a park and
a fleet restart, and re-arms itself at every idle recycle. If one is already up for
you it answers `running` and is yours again:

Where the host bus service is installed, that line registers you with the
service rather than starting a watcher, and names the service's pid. Everything
below works the same; *The host bus service*, later in this step, says what the
service adds for a leader.

Then the standing listener: **one background Bash command** (`run_in_background:
true`), NOT the Monitor tool. It exits on the next `bus:`/`error:` line from any of
your detached logs, and that exit is the wake:

Launch it with `timeout: 7200000`; the 30-minute default kills it first.
A routine wake (a re-arm, an idle tick, an INFO line, another fleet's traffic) gets no text to
the operator: drain, re-arm, end the turn. Report only an error, real work, or a dispatch to or
from a fleet.
On wake, an `idle wake-seconds=<N>` line included: drain **every** bus you armed with
`bus-receive`, then re-arm the same line, then one catch-up `bus-receive`. On
`nowatcher bus=<b>` (exit 1): re-run `--detach`, then re-arm. ⛔ **The watch is
permanent** (operator, 2026-10-01): a quiet bus is normal, and a runner kill at the
time limit is a wake too, so drain and re-arm whatever its note says. Use the
literal `~/.local/bin/dsmr-bus-watch` path and a literal name: the path is what the
narrow `Bash(~/.local/bin/dsmr-bus-watch:*)` allow rule matches, and a matched rule
resolves BEFORE the classifier in auto mode.

⭐ **When the session Stop hook is installed, keep a waiting background `--wake`
beside it.** The hook is installed when
`grep -c -- '--wake --hook' ~/.claude/settings.json` prints 1 or more. It arms
`--wake --hook` at the end of every turn and wakes you as "Stop hook feedback"
naming what arrived; drain every joined bus, act, end the turn, and do not re-arm
for it: that turn end arms the next listener. An interrupted turn runs no Stop
hook, so with the hook installed run the background line above as
`~/.local/bin/dsmr-bus-watch --wake --wait-for-arm --wake-seconds 3300 --all-buses --agent <your-name> --namespace <absolute-project-root>/`,
keep exactly one armed at all times, and re-arm it after each time it fires
(drain, re-arm). It waits silently while the hook's listener holds your identity
and takes over when that listener has fired; `already-armed` is no longer an
answer it gives. `stop_hook_active` is true on every hook-started turn and is no
loop guard. The **bus-watch** skill has the full rules.

⚠ **Why not the Monitor: the re-arm was the point of failure, twice.** Until
2026-09-29 every 30-minute Monitor expiry meant a fresh watcher-launch command, which
the permission classifier could refuse or leave with no verdict, and the agent went
deaf: six sightings across five sessions on 2026-09-29. Moving the re-arm to a
read-only Monitor tail did not fix it, because **Monitor allow rules are dropped in
auto mode** (Monitor runs through the shell; established 2026-09-30 from the Claude
Code permission-modes docs), so every tail re-arm still faced the classifier, every
30 minutes, busy or idle, and an outage still made agents deaf with their watcher
live. ⛔ The Monitor is retired as the standing listener. See the **bus-watch** skill.

⛔ **THE RECYCLE IS REQUIRED, AND `--detach` NOW CARRIES IT.**
A bare `~/.local/bin/dsmr-bus-watch --stream` goes deaf at the first idle mark while still
believing it is listening. The idle recycle-EXIT is what re-arms a silently-deaf
watch; without it, a watcher that goes deaf for any reason STAYS deaf for the
rest of the session. Do not remove it to make the watcher "keep running". The
detached watcher re-arms itself in place at each recycle, so you no longer supply
the loop or `--recycle-seconds`. The old `while true … --stream --recycle-seconds 1800`
Monitor loop is valid only as a last-resort fallback when `--wake`/`--detach` are
unavailable (`--help` lacks them: run `make deploy REF=<sha>` first), and in that form
BOTH flags remain required.

⚠ **This has already cost a fleet an entire episode, and the leader is the one
exposed.** On 2026-08-01 the leader armed a bare `--stream` and lost 38 messages
across the most active hour on the bus while every sister self-healed inside
thirty minutes. Nine agents carried both flags; the leader carried neither. The
reason was this file: every other skill hands you the arm line, this one told
you to arm a watcher without saying how, so the leader improvised. **A quiet bus
hides this completely — the exposure is permanent and only becomes visible when
absence starts costing something.**

Then **confirm your own ears** on each of them before you assert control:

⛔ **`--check-live` CANNOT DETECT A WRONG ARM SHAPE** — a bare `--stream`, or a
fallback loop missing `--recycle-seconds`. It answers `live` for a bare watcher
exactly as it does for a correct one, so it will
confirm your improvisation rather than catch it. It proves the watcher PROCESS
is running; it says nothing about whether the arm line is right. Its `readers=`
count says only that something holds the log open, which your `--wake` does.

⛔ **It must print `live`, a `bus=` field naming the bus you armed, AND `readers=1`
or more.** A `dead`/`stale` result means the leader itself is deaf. A `bus=` naming
a different bus means the same thing while looking healthy, which is worse.
**`deaf=<epoch>` means mail sat unread for ten minutes: you are deaf, drain and arm
a listener.** `readers=0` at bring-up, before the background `--wake` is up, means
arm it; mid-turn under the session hook it is normal. No `bus=` field (or no `readers=` field) means the PATH binary
predates named buses (or `--wake`): run `make deploy REF=<sha>`, then re-arm. A leader
that missed its own re-arm and lost inbound mail is exactly the failure this guards.
On `dead`/`stale`, run `--detach` again and re-arm the `--wake`.

## From SKILL.md: The host bus service: restore order, then keep a fleet-log listener

Where the operator has installed the host bus service (`dsmr-bus-host`, a
systemd user unit), one process on this host runs every bus's broker and watches
every registered agent, yours and your sisters'. What it cannot heal it writes
to the host's fleet error log (`~/.local/state/dsmr-mcp/host/fleet-error.log`),
and a bus whose broker a client elected while the service was away is a
degradation that you put right. Check it at every bring-up, after your own ears:

- `service state=not-installed` as the only line: there is no service on this
  host. Skip the rest of this subsection.
- `service state=alive pid=<p> beat-age=<n> status-age=<n>`: the service is up.
  Read each `bus <name> owner=...` line; `owner=host` is in order.
- `memory state=<s> hibernated=<n> resident=<n> since=<t> some=<x> available=<y> last-action=<t>`:
  how the host's memory stands. `state=ok` is in order. `state=reclaim` is in
  order too; memory is stalling while at least a quarter of it is available
  (page-cache reclaim, usually heavy file I/O), nothing is relieved, and it stays
  out of the footer. `state=pressure` means
  the service is asking session pools to stop fresh idle hermetic workers and
  hibernate stateful idle ones; put it in your footer with `since` and
  `available`. A hibernated worker resumes with its world on its session's next
  call, so nothing is asked of the sister who owns it. The line never changes
  the exit status, and a service that predates memory relief prints none.
- ⛔ **`owner=client` on any bus: restore order.** A client elected that bus's
  broker while the service was not serving it, so some agent's own MCP server is
  carrying a broker, which is the overhead the service exists to remove. Hand
  every such bus back:


  and report the lines it prints. `restored` and `vacated` are done and `clean`
  was never degraded. `signalled ... service-took=no` and any `refused ...
  reason=<r>` go in your footer for the operator (`service-not-alive` means there
  is no service to hand the bus to). It only ever signals the broker the service
  recorded, while it is still that process, and the bus's log does not rotate.
  Run `--host-status` again and expect `owner=host`.
- `service state=stale` or `stopped`: the service is not watching anyone, so
  every agent on this host hears the bus only through a watcher of its own, or
  not at all. systemd should already be restarting it. Put it in your footer
  with the last fleet log lines; starting or restarting the service is the
  operator's call, not yours.
- `finding kind=... bus=... id=...` lines are gaps between the bus roster and
  the registrations. They are information, never a gate.

Then keep **one background fleet-log listener** armed beside your bus listener:
a background Bash command (`run_in_background: true`, `timeout: 7200000`), never
the Monitor tool:

It exits on the next WARN or ERROR line written to the fleet error log and
prints every such line found in one read of the log, one per line, as
`<time> FLEET <ERROR|WARN|INFO> code=<code> bus=<b> id=<id> msg=<text>`. A fleet
line whose level cannot be read wakes it too. INFO
lines, such as the `recovered` notes, never wake it; `--min-level INFO` makes
them wake it. Treat that exit as a wake: read what it printed, run `--host-status`, act on it
(`--host-restore` for a degraded bus) or carry it to the operator, then re-arm
the same line. `idle wake-seconds=<N>` is a wake with nothing in it: re-arm.
`noservice` (exit 1) means this host has never had the service; do not re-arm.
It resumes where the last one stopped reading, so a WARN or ERROR line written
between two arms is still reported, even across a rollover of the log, and it
never blocks your bus listener. Arm exactly one:
a second for your identity answers `already-armed`.
`FLEET ERROR code=service-failed` means the service failed and systemd is
restarting it; the operator also gets a desktop notification for it. It stays in
your footer until `--host-status` reads `alive` again.
Memory relief writes three codes a leader acts on.
`FLEET WARN code=memory-pressure` says the host entered pressure and relief
began: note it in your footer until `--host-status` stops reading `state=pressure`.
`FLEET ERROR code=memory-pressure-unrelieved`, or `code=breaker-tripped` whose
message names memory-pressure, says relief has run out or is running hot:
carry it to the operator at once, who decides what to park or stop.
`FLEET ERROR code=worker-resume-failed id=<session>` says a hibernated world
could not be resumed: tell the sister whose session it was that her in-image
state is gone (she has already had a reset notice), and report it if it repeats.

## From SKILL.md: Can each sister hear you? The reader check, at bring-up and before dispatching

A dispatch to a deaf sister is not delivered to anyone who will act on it: it waits
on her cursor while she works, idles or sits at a prompt. So at bring-up, and again
before dispatching to a sister, check her ears from here. The heartbeat and the log
are host-local files, so the probe works for any agent on this host:

`<sister-root>/` is her absolute project root, trailing separator included.

- `live … bus=<TAG> readers=1`+: she can hear you. Dispatch.
- ⛔ **`deaf=<epoch>` (or `deaf=unknown`): DEAF SISTER.** Mail has sat unread on
  her log for ten minutes with nothing in her session listening, so she cannot
  hear a dispatch. **Surface it to the operator**: he must type in her terminal
  (have her drain and arm a listener, or `/worker`). Do not dispatch into it and
  wait; do not publish a "please re-arm" she cannot hear.
- `parked=1`: she marked a park. Silence is intended and no alarm fires; check
  the park record, and do not dispatch work into a park.
- `readers=0` with no `deaf=`: not a finding by itself. Under the session hook
  nothing reads her log during a turn her own wake started, and a background
  `--wake` leaves a gap before its re-arm. If it lasts with mail waiting, the
  watcher raises `deaf=` within ten minutes; that field is the finding.
- `dead`/`stale`: she has no watcher. Same disposition: surface it; she needs a
  bring-up, not a message.
- `readers=unknown` or no `readers=` field: unproven; say so rather than scoring it
  as heard.
- `verbs=absent`, last on the line: her MCP server never wrote its hello, so her
  session has no bus verbs and cannot publish, enroll or answer. With `parked=1`
  beside it she found this herself at bring-up and wrote `BLOCKED.md`. **Surface
  it to the operator**: he runs `/mcp` in her tab or restarts her session. It is
  expected for a session whose server started before the release that writes the
  hello was deployed: if her session predates that deploy, say so. Once she has
  restarted on that release, `verbs=absent` is a finding.

⚠ A wrong `<sister-root>` answers `dead`, which reads as a finding about her rather
than about your probe. Take the root from `docs/CONSTELLATION.org` or the repo on
disk, never from memory.

⛔ **PARK DOES NOT REAP (operator ruling, 2026-09-30).** When the leader parks (see
**fleet-restart**), mark it first with
`~/.local/bin/dsmr-bus-watch --park --all-buses --agent <your-name> --namespace <absolute-project-root>/`,
then leave the detached watcher running; at the next bring-up `--detach` answers
`running`, adopts it and clears the mark, and you arm only the listener.
`--reap` is for leaving the fleet or retiring a host:
`~/.local/bin/dsmr-bus-watch --reap --all-buses --agent <your-name> --namespace <absolute-project-root>/`,
exit 0 or say what survived.
With the host bus service installed, a parked session's registration ends with
the session; the marker stays, mail waits at the cursor, and the next
`--detach` registers you again. `--reap` deregisters you from the service and
signals nothing.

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
