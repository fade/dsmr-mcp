---
name: fleet
description: "Assemble a fleet on its own named bus from the leader's terminal: validate the names, declare the leader, enroll each sister, hand every repo its tag, and print the arm line each sister will use. Use when starting a new fleet, adding or removing a participant on a running one, closing enrollment, or when the operator types /fleet. Covers what the roster is (advisory) and what it is NOT (evidence anybody is connected)."
---

# /fleet

Assemble a fleet on **its own bus**, from the leader's terminal, in one pass.

```
/fleet <leader> <sister> <sister> ...
```

The first position is the leader, and **the leader names the bus**. Local practice
names an agent after its repository, so `/fleet valis fulcrum mercer hekate seven`
is a fleet led by `valis`, on the bus called `valis`, with four sisters joined.

## Read this first: the two failures this exists to prevent

**A watcher on the wrong bus reports healthy and never fires.** It has a live
heartbeat, `--check-live` says `live`, and no message ever reaches it. Nobody
learns until the operator notices that a dispatch went unanswered. That is why a
bus name that cannot be honoured is refused outright instead of quietly falling
back to the shared bus, and why every liveness answer now names the bus it
answered for.

⛔ **The roster is not a liveness check, and it is not a gate.** An agent absent
from the roster still reaches the bus, publishes on it, and receives from it.
Enrollment records intent; it enforces nothing and proves nothing about who is
connected. **Never conclude a sister is up because it is on the roster, and never
conclude it is unreachable because it is not.** Liveness is
`~/.local/bin/dsmr-bus-watch --check-live`, run per bus, and nothing else.

## What isolation actually is

Each named bus gets its **own state root**: its own write-ahead log, broker lock,
membership lock, cursors directory and its own pair of sockets. That separation,
plus the filesystem permissions on that directory, is the whole isolation
mechanism. There is no membership check inside the transport and no cryptographic
guard to look for, because the transport has no security surface that could back
one.

A declared leader plus a gate the leader can close is the entire answer to two
fleets on one machine. It is enough because each fleet names its own bus and
records its own leader, so nobody is guessing which fleet a message belongs to.

## Step 1 - Check every name before touching anything

A name becomes one directory segment inside the bus state root, so its cost is
charged against the socket path budget. Check each name in the line, the leader's
included:

- at most **32 characters**;
- **alphanumerics plus `-`, `_` and `.`** only. Any separator, any whitespace, and
  every other character is refused;
- **not reserved**: `default`, `cursors`, `watch`, `roster`, `members`, `bus.wal`,
  `broker.lock`, `submit.ipc`, `pub.ipc`, `.`, `..`.

`default` is reserved for its own reason: it is the word printed for the shared
unnamed bus, so a bus actually called `default` would be unreadable in exactly the
output an operator uses to tell buses apart.

⚠ **A refusal at this point is deliberate and is not a bug to work around.** An
over-long name, or one whose derived socket path would not fit the kernel's
unix-domain limit, is refused loudly and nothing is created. Nothing is ever
shortened to fit, because a truncated socket path is a silently different bus:
two agents would both report success and never hear each other.

## Step 2 - Declare the leader, then enroll each sister

Through the `bus-roster` verb, naming the bus explicitly:

```
bus-roster {"action": "declare-leader", "agent": "<leader>", "bus": "<tag>"}
bus-roster {"action": "enroll",         "agent": "<sister>", "bus": "<tag>"}
   ... once per sister ...
bus-roster {"action": "list",           "bus": "<tag>"}
```

- `agent` takes either a full `NAMESPACE/NAME` bus id, or the bare name, which is
  qualified with **this session's own project namespace**. A bare name can never
  reach into another project's namespace, which matters because two projects may
  both run an agent called `valis`.

⚠ **A bare name is qualified with YOUR namespace**, so naming a sister that way
enrolls an agent in your own project rather than the sister's. For a sister in
another repository, give the full id: its repository path, a separator, its name.

```
/home/fade/SourceCode/lisp/parachute/parachute
```

Write it the way it reads. The join normalizes, so a repository path with or
without its trailing separator gives the same id, and a doubled separator folds
onto the same entry as a single one. You cannot get this wrong by typing it
naturally.

⇒ **The way that avoids composing anything at all: enroll from the sister's own
session**, where a bare name is qualified with that session's namespace by
construction.

⇒ A mismatched entry breaks nothing, because the roster enforces nothing. That is
why it fails silently, and why reachability is always `--check-live` and never the
roster.
- `list` returns every entry with its status, role, enrollment time and departure
  time, plus whether the gate is open and who leads.
- `disenroll` marks an agent departed and stamps when. It is not a cutoff: see
  below.

⚠ **An enroll that the gate refuses comes back as a normal answer, not an error.**
It carries `enrolled: false` with a named reason. Nothing failed: the leader
declined to list an agent that remains free to use the bus. Do not retry it, and
do not treat it as a transport problem.

## Step 3 - Set each sister's tag. DO IT, do not describe it.

⛔ **Run this. Do not print the edit and ask the operator to make it.** The tag is
the one fact that differs per repo, and making a person carry it into nine files
by hand is clerical work this skill exists to remove.

```sh
~/.claude/skills/fleet/assign-bus.sh --tag <tag> --apply --yes <repo> [<repo> ...]
```

Give it the repository path of every sister in the line, and the leader's own. It
sets `DSMR_BUS_SELECTOR` in each `.envrc`, backs every file up first, refuses any
edit that would leave more or fewer than one declaration, runs `direnv allow`, and
reports per repo. It is idempotent: run it twice and the second run says "already
correct".

Drop `--yes` to be asked before each write. Drop `--apply` for a dry run with a
diff, which is worth doing the first time you point it at a fleet you care about.

**Resolve the paths before calling it.** The line gives you agent names, not
directories. Local practice names an agent after its repository, so a name usually
maps to a sibling directory of the leader's, but check rather than assume: a wrong
path is silently skipped with `SKIP no .envrc` rather than failing loudly. Read the
script's summary line and confirm the changed count equals the number of repos you
named.

⚠ **What it does not do, and must not:** it does not restart anything. A running
session keeps the environment it launched with, so every repo it changed needs its
session exited and started fresh from a shell in that directory. A `/mcp` reconnect
is not enough. Say so, per repo, in your report.

The variable is already declared in each `.envrc`, empty, because empty reads as
unset everywhere. Assigning a repo to a fleet is setting that value, never adding
a line. The script enforces that distinction; you do not have to.

## Step 4 - Print the arm line each sister will use

Show it with `--bus` spelled out, even though the environment would supply the
same value. The flag exists precisely so the line an operator reads names the bus
it arms on:

```
# once per session per bus: launch (or adopt) the detached watcher (idempotent)
~/.local/bin/dsmr-bus-watch --detach --poll-ms 250 \
  --bus <tag> --agent <sister-name> --namespace <absolute-project-root>/

# the standing listener: a BACKGROUND Bash command (run_in_background, timeout 7200000),
# re-armed after each wake, an `idle` line included
~/.local/bin/dsmr-bus-watch --wake --wake-seconds 3300 --all-buses --agent <sister-name> --namespace <absolute-project-root>/
```

⛔ **Print both steps, and never a bare `--stream` watcher or a Monitor tail.**
`--stream` exits 0 on its idle window deliberately, because that exit is the
self-heal that re-arms a watch which has gone silently deaf. `--detach` carries
that recycle itself: the detached watcher re-arms in place and outlives the
session. `--wake` is one-shot: it exits on the next message, the harness wakes
the sister on that exit, and she drains every bus and re-arms the same line
(`nowatcher`, exit 1, means re-run `--detach` first). Keep the literal
`~/.local/bin/...` path: it matches the narrow Bash allow rule, which resolves
before the classifier in auto mode. The Monitor tail this step used to print is
retired: Monitor allow rules are dropped in auto mode (it runs through the
shell) and it expires every 30 minutes, so each re-arm faced the classifier, and
during an outage agents went deaf with their watcher still live (six sightings
across five sessions on 2026-09-29, cause established 2026-09-30). A sister
handed a bare `~/.local/bin/dsmr-bus-watch --stream` still goes deaf at the
first idle mark while believing it is armed. The old `while true` loop around
`--stream` is a last-resort fallback only for a binary whose `--help` lacks
`--wake`; the fix for that is `make deploy REF=<sha>`, which you run. See the **bus-watch**
skill for the fallback form.

Each sister arms that in **its own session**; a background command wakes only
the session that started it. Then it confirms:

```
~/.local/bin/dsmr-bus-watch --check-live --bus <tag> --agent <sister-name> --namespace <absolute-project-root>/
```

and must see `live`, `bus=<tag>` **and** `readers=1` or more before going
silent: that is the positive proof she can hear right now. Deafness is a
different field: `deaf=<epoch>` means mail has waited unread on her log for ten
minutes with nothing following it, and `parked=1` means she marked a park, so
her silence is intended. `readers=0` alone is not deafness: between a wake and
the next listener arming, nothing reads the log for a moment by design. The
leader can run the same probe with the sister's name and root to check she can
hear before dispatching (see **leader**).

The detached watcher outlives the session, and **a park does not reap it**
(operator ruling, 2026-09-30): at the next bring-up `--detach` adopts it. A
participant **leaving the fleet** reaps it: `~/.local/bin/dsmr-bus-watch --reap
--all-buses --agent <sister-name> --namespace <absolute-project-root>/`, exit 0.
An unreaped watcher for an agent that has left is a listener nobody reads, and
it keeps answering `live`.

Where the host bus service is installed, the same arm line registers the sister
with the service instead: one process on the host runs every bus's broker and
watches every registered agent, writing the same lines to the same logs, so the
listener and the probe above are unchanged. `--detach` starts a watcher of her
own only while the service is down, and the service takes it over when it
returns. Her registration ends when a parked session ends (mail waits at her
cursor, and `--check-live` reads `dead ... parked=1`), and `--reap` deregisters
her. `nowatcher` can also mean the service is restarting: `--detach` again. A
`--detached-child` watcher for her while the service is up means an old binary
armed her; the service adopts it, and `make deploy REF=<sha>` stops it
recurring. The leader checks the service with `--host-status` (see **leader**).

## Step 5 - Close enrollment, and know what that means

```
bus-roster {"action": "close-enrollment", "bus": "<tag>"}
```

- **What it does:** stops the leader from listing new participants. Existing
  entries carry on unaffected.
- **What it does not do:** stop anybody from connecting, publishing or receiving.
  A refused agent uses the bus exactly as any other participant does.
- Reopen with `open-enrollment`. The gate is meant to be opened and shut as the
  operator sees fit; there is no ceremony to it.

Closing is worth doing anyway, because it makes an unexpected join visible in the
roster instead of invisible in the traffic.

## Adding a sister to a running fleet

Adding a sister to a fleet that is already running goes through **/launch-sister**
(`/launch-sister LEADER PATH`). It runs the doctor and the adoption steps her
disposition allows, writes her config line, sets her tag, enrolls her as Step 2
describes, starts her tab, and reports her done only when her announcement has
arrived and `--check-live` shows she can hear.

## Removing a participant

Removing or retiring a sister from a running fleet goes through
**/retire-sister** (`/retire-sister LEADER PATH [--retire]`). Without
`--retire` she parks and keeps her enrollment; with it she leaves, her watcher
is reaped, and the procedure runs the `disenroll` this section describes.

`disenroll` marks the entry departed with a time. The clean departure is the
agent's own act: it runs `bus-leave`, which reads out whatever is still waiting for
it, records the departure with its time, and disconnects. From then the bus's
busmaster holds that agent's cursor at the head of the log, so nothing it never
read can pin the log. A sister that returns later resumes at the current head and
receives no backlog for the period it was away, which is what having left means.

Leaving twice returns the same departure time, so a repeated leave is safe.

## An agent can join a bus it does not lead

This is why the design is shaped the way it is, not an edge case. An agent leads
one bus and joins another it cooperates with, for example to report operational
findings to a project it is not a member of.

- **Joining never confers leadership.** Leadership belongs to whoever assembled
  the bus and is recorded per bus.
- **A joined agent is a full member in every other respect**: it publishes,
  receives, appears in the roster, and can be enrolled and disenrolled like anyone
  else.
- **It reads that fleet's traffic**, which is a cost it chose by joining. That is
  the one thing segmentation buys, and joining spends it deliberately.
- **Every joined bus needs its own armed watcher**, with its own `--bus` and its
  own liveness answer. One watcher does not cover two buses.

## Quick reference

| Situation | Do |
|---|---|
| Assemble a fleet | validate names, `declare-leader`, `enroll` per sister, print the `.envrc` value and the arm line, `close-enrollment` |
| A name is refused | fix the name. Never shorten it to fit; a truncated socket path is a different bus |
| Add a sister to a running fleet | **/launch-sister**; by hand: `open-enrollment` if shut, `enroll`, hand it the tag, have it arm and confirm `bus=<tag>` |
| Remove one | **/retire-sister** (parks her) or `--retire`; by hand: the sister runs `bus-leave` and `--reap`s her watcher; the leader records it with `disenroll` |
| "Is this sister connected?" | `--check-live --bus <tag> --agent <sister> --namespace <sister-root>/`, wanting `live` and `readers=1`+ (`deaf=` = deaf: the operator types in her terminal; `parked=1` = parked). **Not** the roster |
| Enroll came back `enrolled: false` | the gate is shut. That agent still uses the bus; nothing failed |
| Sister says `live` with no `bus=` field | its `dsmr-bus-watch` binary predates named buses and armed on the shared bus. You run `make deploy REF=<sha>`; she re-arms |
| Two fleets on one machine | two tags, two declared leaders, two closed gates. There is no further guard and none is coming |

Companion skills: **bus-watch** (how a watch is armed and proved), **worker** (how
a sister brings itself up on its buses), **fleet-restart** (park and bring-up).
