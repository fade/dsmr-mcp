# Arming and listening: the worker

Text moved verbatim from SKILL.md. Read it when a step there points here.

## From SKILL.md: Step 0 — Arm your watch NOW, before anything else in this file

Arming needs two things you already have: the bus name and your own name. It needs no repo record,
no plan, no permission preflight, no memory store. Everything else in this file is slower than it
is, and some of it is much slower.

⚠ **Until you have armed, you cannot be reached, and nothing says so.** A sister working through the
steps below looks identical from outside to a sister that is listening: the tab is open, the process
is running, the identity is right. Measured 2026-08-15: a sister reached its assigned work without
arming, ran for eleven minutes, and fell forty messages behind. Nothing reported it. It was found
because a person happened to look.

⇒ **The ordering is the protection.** If the first thing you do is become reachable, there is no
window in which you can be handed work while deaf. If arming is last, every step before it is that
window — and the permission preflight in Step 3 can occupy a whole turn on its own.

⇒ **If a task arrives before you have finished this file, arm first and answer second.** A dispatch
you can hear is worth more than a preflight you have completed.

## From SKILL.md: Then check that your session has its bus verbs

Once armed, look for `bus-publish` and `bus-roster` in your tool list. Your session's MCP server
provides them, and without them you cannot announce, enroll or answer. When they are missing:

1. Write `BLOCKED.md` in your `.planning`: what, the MCP bus verbs are absent from this session;
   why, you cannot announce, enroll or answer; what unblocks it, the operator runs `/mcp` in this
   tab or restarts the session.
2. Park your watch with the command Step 7 names, and arm no `--wake` listener, since you have no
   `bus-receive` to drain what it would wake you for:
   `~/.local/bin/dsmr-bus-watch --park --all-buses --agent <your-name> --namespace <absolute-project-root>/`
3. Stop. ⛔ Do not announce by any other route: a sister without verbs has none. Your leader's probe
   of your watch reads `parked=1 verbs=absent`, and your `BLOCKED.md` says why.

## From SKILL.md: Step 7 - Arm per bus, and prove it is the RIGHT bus

⚠ **You should have done this at Step 0, before anything else in this file.** It is written out here
because this is where the detail belongs, not because this is when to do it. If you are reading it
for the first time at this point in the run, you have been unreachable for everything above.

## From SKILL.md: Which bus are you on?

- **A tag passed to `/worker` wins.** `/worker <tag>` names your bus outright.
- **Otherwise `DSMR_BUS_SELECTOR` from the inherited environment**, declared in
  this repo's `.envrc` and set by whoever assembled the fleet. This mirrors how
  your agent name already resolves from `DSMR_BUS_AGENT`.
- **Empty or unset means the shared host-wide bus.** The declaration ships to
  every repo with an empty value, so having the line is not the same as having
  been assigned to a fleet.

⚠ **If the shell has a tag your MCP server did not have when it started, you are
split**: the session speaks on one bus and your watch on another. `direnv allow`
plus an MCP restart or a `/mcp` reconnect is the fix. Do not paper over it by
passing the tag to one side only.

If you were told you also join a second bus, that is a separate bus with its own
everything. Nothing on disk lists your joined buses, so if nobody named a second
one, you have one.

## From SKILL.md: Arm one watcher per joined bus, and one background wake

Launch (or adopt) the detached watcher **once per session per bus**, each with its
own `--bus`. It survives the session, a park and a fleet restart, and re-arms
itself at every recycle; if one is already up for you it answers `running` and is
yours again. It also clears the park marker your last park left for that bus
(`--unpark` with the same flags is the explicit form), so arming is still the
first thing you do:

⭐ **Where the host bus service is installed, that same line registers you with
it instead of starting a watcher.** One process on the host (`dsmr-bus-host`,
under systemd) runs every bus's broker and watches every registered agent,
writing the same lines to the same log, so everything below works unchanged.
`--detach` names the service's pid in its `detached`/`running` line, and starts
a watcher of your own only when the service is not installed or does not answer
within 5 seconds (it says so on stderr; the service takes that watcher over when
it returns). `--host-status` shows whether the service is up:
`service state=not-installed` means the detached watcher described here is what
you have.

- **Stale-binary tell:** with the service up, a `--detached-child` process for
  your identity, seen as `--detach` or `--check-live` naming a pid that is not
  the service's, means an older binary armed you. The service adopts it within
  about 5 seconds, so you are still heard, but say so in your report: the fix is
  the leader running `make deploy REF=<sha>` on this host.

Then the standing listener: **one background Bash command** (`run_in_background:
true`), NOT the Monitor tool. It exits on the next `bus:`/`error:` line from any of
your detached logs, and that exit is what wakes you:

Launch it with `timeout: 7200000`; the 30-minute default kills it first.
On wake, an `idle wake-seconds=<N>` line included: drain **every** joined bus with
`bus-receive`, then re-arm the same line, then one catch-up `bus-receive`. On
`nowatcher bus=<b>` (exit 1): re-run `--detach`, then re-arm. ⛔ **The watch is
permanent** (operator, 2026-10-01): a quiet bus is normal, and a runner kill at the
time limit is a wake too, so drain and re-arm whatever its note says. An idle
sister wakes once every 55 minutes and does nothing else.

`nowatcher` can also mean the host bus service is restarting. systemd brings it
back within seconds; run `--detach` again, which registers you or, if the
service is still down, starts a watcher of your own.

⭐ **If the session Stop hook is installed** (`grep -c -- '--wake --hook'
~/.claude/settings.json` prints 1 or more), it re-arms itself at every turn end,
but an interrupted turn runs no Stop hook. So run the background line above as
`~/.local/bin/dsmr-bus-watch --wake --wait-for-arm --wake-seconds 3300 --all-buses --agent <your-name> --namespace /absolute/path/to/this/repo/`,
keep exactly one armed at all times, and re-arm it after each time it fires
(drain, re-arm). Never re-arm after a hook wake: the turn end does that. The
waiting wake stays silent while the hook listens and takes over when the hook's
listener has fired; `already-armed` is no longer an answer it gives. The
**bus-watch** skill has the full rules.

Use the literal `~/.local/bin/dsmr-bus-watch` path and a literal name (never
`"$DSMR_BUS_AGENT"`, which is inherited and can name another tree's agent). The path
is what the narrow `Bash(~/.local/bin/dsmr-bus-watch:*)` allow rule matches, and a
matched rule resolves BEFORE the classifier in auto mode. ⛔ **The Monitor is
retired as the standing listener:** Monitor allow rules are dropped in auto mode
(Monitor runs through the shell), so every Monitor re-arm faced the classifier, and
it expired every 30 minutes; during a classifier outage the re-arm was denied and
agents went deaf with their watcher still live (established 2026-09-30). See the
**bus-watch** skill for the full reasoning. Pre-clear `--detach`, `--wake` and
`--check-live` with the rest of your permissions.

⛔ **`--namespace` takes the ABSOLUTE PROJECT ROOT, not the repository's name.**
Run `pwd -P` and paste that, with its trailing separator. `c3po/` is a name;
`/home/fade/SourceCode/lisp/DeepSkyV2/c3po/` is a namespace. This has now cost two
agents a silently deaf watch.

⚠ **And the obvious check does not catch it, because it agrees with the mistake.**
The cursor and the heartbeat are both keyed on `<namespace>/<name>`, so a watch
armed under a wrong namespace writes a beat there, and a probe passing the *same*
wrong namespace reads that beat and answers `live`. The error confirms itself.

⇒ **Prove it with a control.** After arming, probe once with a deliberately wrong
namespace and require `dead`:

If that answers `live`, you are reading your own misfiled heartbeat and your real
arm is somewhere nobody publishes.

⛔ **Never arm the bare watcher, and never background a streaming one.** `--stream`
exits 0 on its idle window on purpose: that is the self-heal that re-arms a watch
which has gone silently deaf, so a bare `~/.local/bin/dsmr-bus-watch --stream`
leaves you deaf at the first idle mark, believing you are armed. Under
`run_in_background` a streaming watcher never exits per message, so it never wakes
you at all. `--detach` carries the recycle itself; `--wake` is the only thing you
background. If `--help` lacks `--wake` or `--detach`, report it to the leader, whose
fix is `make deploy REF=<sha>`, and take the last-resort `--stream` fallback from
the **bus-watch** skill until then.

One watcher does not cover two buses. Two joined buses means two `--detach` runs;
one `--wake --all-buses` waits on both.

## From SKILL.md: Confirm each one, and read the bus and readers fields

⛔ **`live` alone is no longer good enough.** The answer reads
`live pid=<p> age_s=<n> bus=<name> readers=<n>`, followed by `parked=1` and
`deaf=<epoch>` when they apply, and you must check the bus and the deafness fields.
A watcher that is live on the wrong bus has a fresh heartbeat, answers `live`, and
never fires: it is deaf in exactly the way that used to be invisible, which is why
the field was added.

- `live ... bus=<your tag> readers=1` (or more): you are listening to the right
  bus and can hear it. Go silent.
- **`deaf=<epoch>`: you are deaf, and have been since that Unix time.** Mail has
  waited unread on your log for ten minutes with nothing following it, and the
  operator has had a desktop notification saying so. Drain every joined bus now,
  then arm a listener, then check again; the field clears once something reads
  the log. `deaf=unknown` means the marker could not be read: treat it the same.
- `readers=0` with no `deaf=`: nothing is following your log at this moment. That
  is normal during a turn the listener's own wake started, before your first turn
  ends under the session hook (see **bus-watch**), and between a background
  `--wake` exiting and your re-arm. It means deaf only if it persists while you are
  idle with no listener armed, which is exactly what `deaf=` reports. Before you go
  silent with no session hook installed, re-arm the background `--wake` and check
  again.
- `parked=1`: your park marker is still set, so the alarm for you is off. A
  `--detach` at bring-up clears it; run that (or `--unpark --all-buses`) before
  you go silent.
- `live ... bus=<something else>`: **you are deaf.** Re-arm with the right tag,
  and `--reap --bus <wrong tag>` the stray watcher so it stops answering `live`.
- `bus=default`: you are on the shared host-wide bus. Correct only if that is
  where you were told to be. No bus can be named `default`, so this label is never
  ambiguous.
- **No `bus=` field at all**: your `~/.local/bin/dsmr-bus-watch` predates named
  buses and silently armed on the shared bus whatever you asked for.
  The leader runs `make deploy REF=<sha>`; then re-arm. A running watcher keeps
  its binary until re-armed, so a current server is no evidence of a current
  watcher. **No `readers=` field** is the same defect one release later: the
  binary predates `--wake`.
- `dead` / `stale`: nothing is listening. Run `--detach` again, then re-arm the
  `--wake`.
- exit 64: the bus name itself was refused. Fix the name; nothing was armed.

Going silent on a dead, stale or wrong-bus watch, or with no listener armed, is
going deaf. A dispatch by name will never reach you and nobody learns until the
operator notices the wait. Never go silent deaf: the right `live` with no `deaf=`
and a listener armed, on every joined bus, and then silence.

⛔ **PARK DOES NOT REAP (operator ruling, 2026-09-30).** At a fleet-restart park
(see **fleet-restart**), mark the park before you stop listening, then leave the
detached watcher running:

The marker tells the watcher your silence is intended, so mail waiting on you
raises no deafness notification. At your next bring-up `--detach` answers
`running`, adopts the watcher and clears the marker, and you re-arm only the
listener. While you are parked it reads `live … parked=1`, which is what parked
means; the bus holds your mail on your cursor. A `BLOCKED` park inside a live
session is different: it sets no marker and keeps its listener armed, so it stays
reachable and a deafness alarm still means something.

With the host bus service installed, your registration ends when your parked
session ends: the marker stays, your mail waits at your cursor, no alarm fires,
and `--check-live` reads `dead ... parked=1` until your next bring-up, whose
`--detach` registers you again and clears the marker. That is expected, not a
fault, and you still do not reap at a park.

`--reap` is for **leaving the fleet** (`bus-leave`, disenrollment) or retiring a
host, after your last drain:

Exit 0 means nothing of yours is left. Exit 1 (`survived` or `foreign`) is said in
your report, never left silently.
Where the host bus service watches you, `--reap` deregisters you from it
(`reaped pid=<service pid> bus=<b> signal=deregister`) and signals nothing.

⛔ **Do not use the roster as proof you are connected.** Being enrolled is not
being reachable, and being unenrolled does not stop you reaching the bus. The
roster records intent; `--check-live` is the only evidence.
