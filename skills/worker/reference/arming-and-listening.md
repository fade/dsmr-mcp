# Arming and listening: the worker

The reasons behind the listening rules in SKILL.md. A rule quoted from an earlier SKILL.md keeps its
first line as it was written; `bus-listen.sh` now does what each one asks for.

## From SKILL.md: Step 0 — Arm your watch NOW, before anything else in this file

⛔ **Go to Step 7, arm one watcher per joined bus, prove it with the controls, and come back here.
Do not read Step 1 first.** `up` does all of that, so there is nothing to go to and come back from.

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

Your session's MCP server provides `bus-publish` and `bus-roster`. Without them you cannot announce,
enroll, answer, or drain what a listener would wake you for, so you park and start no `listen`.
Your leader's `check` of you reads `parked`, and your `BLOCKED.md` says why.

## From SKILL.md: Step 7 - Arm per bus, and prove it is the RIGHT bus

⚠ **You should have done this at Step 0, before anything else in this file.** It is written out here
because this is where the detail belongs, not because this is when to do it. If you are reading it
for the first time at this point in the run, you have been unreachable for everything above.

## From SKILL.md: Which bus are you on?

The `DSMR_BUS_SELECTOR` declaration ships to every repo with an empty value, so having the line is
not the same as having been assigned to a fleet.

⚠ **If the shell has a tag your MCP server did not have when it started, you are
split**: the session speaks on one bus and your watch on another. Fix the session. Passing the tag to
one side only hides the split.

Nothing on disk lists your joined buses, so if nobody named a second one, you have one.

## From SKILL.md: Arm one watcher per joined bus, and one background wake

⭐ **Where the host bus service is installed, that same line registers you with
it instead of starting a watcher.** One process on the host watches every registered agent and writes
the same lines to the same logs, so nothing you do changes. A registration ends when a parked session
ends, and the next `up` makes it again.

⭐ **If the session Stop hook is installed** (`grep -c -- '--wake --hook'
~/.claude/settings.json` prints 1 or more), it listens between turns, but an interrupted turn runs no
Stop hook. `listen` outlives the interrupt, and while it runs the hook exits without a word.

⛔ **`--namespace` takes the ABSOLUTE PROJECT ROOT, not the repository's name.**
A name in its place cost two agents a silently deaf watch. `up` takes the root from the session's own
directory.

⚠ **And the obvious check does not catch it, because it agrees with the mistake.**
The cursor and the heartbeat are both keyed on `<namespace>/<name>`, so a watch
armed under a wrong namespace writes a beat there, and a probe passing the *same*
wrong namespace reads that beat and answers `live`. The error confirms itself, so `up` also probes a
namespace that cannot exist and requires `dead`.

⛔ **Never arm the bare watcher, and never background a streaming one.** `--stream`
goes deaf at its first idle mark, and in the background it never exits, so it never wakes you.

## From SKILL.md: Confirm each one, and read the bus and readers fields

⛔ **`live` alone is no longer good enough.** The answer reads
`live` for a watcher on the wrong bus too, which has a fresh heartbeat and never fires. `check` reads
every field and gives one word.

⛔ **PARK DOES NOT REAP (operator ruling, 2026-09-30).** At a fleet-restart park
(see **fleet-restart**), `park` marks the silence as intended, so mail waiting on you raises no
deafness alarm. A `BLOCKED` park inside a live session is different: it sets no mark and keeps
`listen` running, so you stay reachable and an alarm still means something.

⛔ **Do not use the roster as proof you are connected.** Being enrolled is not
being reachable, and being unenrolled does not stop you reaching the bus. The
roster records intent; `check` is the only evidence.
