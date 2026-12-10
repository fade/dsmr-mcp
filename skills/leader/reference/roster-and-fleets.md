# Roster and fleets: the leader

Text moved verbatim from SKILL.md. Read it when a step there points here.

## From SKILL.md: Step 2 — The fleet roster, DISCOVERED, then read from files

⛔ **Never hardcode the roster or its size — and never derive it from the filesystem alone.**
A filesystem property (`has .git`, `has .planning`) identifies *a repo*, not *a fleet member*: it
sweeps in every vendored dependency and dependency fork. Membership is an architectural fact.


**The roster is the union; any repo in one set and not the other is a FINDING — surface it.**

⚠ **Iterate with `while read`, never `for r in $VAR`.** The default shell here is zsh, which does
**not** word-split unquoted variables the way bash does — `for r in $MAP` iterates ONCE over the
whole blob and silently yields a roster of one. A false roster is the exact failure this step exists
to prevent, so the loop form is load-bearing, not style.

⛔ **THE MEMBER-NAME CHARACTER CLASS MUST BE `[A-Za-z0-9_-]`, NEVER `[a-z0-9-]`, AND THE LOWERCASE
FORM DROPPED A DECLARED MEMBER FOR MONTHS.** One member is spelled with a capital (`Whistler`), so
the lowercase pattern returned nine of ten. `system_scripts` joined on 2026-10-10 and brought the
underscore, which `[A-Za-z0-9-]` drops in exactly the same silent way.
⚠ **Understand why the check built for exactly this did
not catch it:** the two-set diff reports "in `CONSTELLATION.org` but not agent-bearing" as a FINDING,
and it never fired, because the missing member was invisible to the grep feeding the diff. **A check
downstream of a lossy extraction inherits the loss and reports clean** — the net and the hole were
one grep. ⇒ Every other member is lowercase, so the pattern was right nine times in ten: **a pattern
right for the majority is the hardest to doubt.** Prove the extraction before trusting anything built
on it, by running both classes and confirming they disagree:

## From SKILL.md: ⛔ EXACTLY ONE `^sha:` AT COLUMN 0. More than one is a SCHEMA defect, never divergence.

⚠ **A `PARK.md` may stack park blocks, each with its own `^sha:` line, and this breaks the check in
three different ways — two of which read as a repository that has diverged.** Bare `awk '/^sha:/'`
prints every one of them, so `parked` becomes a concatenation that can never equal a single `HEAD`
(measured on ubik, 2026-08-21: two blocks, identical 40-char value, an 80-char comparison string, a
false MISMATCH at bring-up). Taking one sha fixes that and opens the next hole, because **which** one
is right depends on which end the repo appends to, and both orderings exist:

| the file stacks | read-FIRST gives | read-LAST gives |
|---|---|---|
| newest first | the live park ✓ | the oldest park ✗ |
| oldest first | the oldest park ✗ | the live park ✓ |

⇒ **This is why the rule is the schema and not the read.** Any position rule is right in half the
repositories and silently wrong in the other half, and it fails in the direction that looks exactly
like real divergence. ⚠ **It cannot fire while nothing has moved**, because every sha in a stacked
file is then the same and both rules pass; it fires on the first park taken after `HEAD` advances,
which is precisely when a bring-up is deciding whether to STOP.

**The rule: one canonical `sha:` at column 0, in the live header block at the top. Historical bands
are indented prose beneath, so appending one never stacks a second.** The loop above counts first
and reports `SCHEMA` rather than guessing, and the standalone check is one line:


⚠ **Compare by PREFIX, never with `=`, and this is a third way the same check goes wrong.** A
`PARK.md` may record the sha abbreviated (`4ac35aa`) while `git rev-parse HEAD` always returns the
full 40 characters, so string equality reports **MISMATCH on a repo that is exactly in sync**.
Measured on dsmr-mcp, 2026-08-23, against a park written the same evening. It stays invisible in any
fleet whose repos happen to record full shas — which is why the loop above was wrong for months
without anyone seeing it.

⛔ **`SCHEMA` is a repair task for that repo's owner, and it is NOT a STOP.** Do not reconcile a
repo against `HEAD` on a file the check could not read; fix the file, then re-run. Never reach into
another repo to do it — hand it to the owner.

⛔ **AND THE ONE THAT CATCHES A LEADER: when you find yourself special-casing a SHARED check so
that one repo passes, the check is wrong, not the repo.** The abbreviated-sha defect above was met
head-on by a peer leader the same day and routed around with a local prefix fallback in their own
copy of the loop, printing a soft `OK-short` for the offending repo. It read as a formatting quirk
of one file. ⚠ **The workaround is what stopped it being seen: a local fix removes the symptom and
the evidence together**, and the finding then has to be rediscovered by somebody without the clue.
⇒ A one-repo exception to a fleet-wide rule is a finding to raise, never a branch to add.

⚠ **The general lesson, which outlived all three wrong answers: the check's "diverged" and its "I
misparsed the file" are the same observation.** Each fix here passed the case in front of the person
who wrote it and shipped, and a half-correct fix propagates faster than a wrong one for exactly that
reason. ⇒ Construct the case that is NOT in front of you: append a simulated next park to a scratch
copy and confirm the check still answers correctly, and confirm it can answer no as well as yes.

⚠ N is whatever that prints. **It is a measurement, not a constant** — do not carry it forward.

- **MISMATCH ⇒ STOP for that repo.** It is the only signal distinguishing a correct resume from a
  silent divergence. Reconcile before dispatching work there.
- **NO-PARK-FILE ⇒ *unresolved*, not absent.** Conclude nothing about a worker from silence.
- ⚠ A repo in `CONSTELLATION.org` but not on disk, or on disk but not in the map, is a finding —
  surface it rather than quietly working with whichever set is convenient.

## From SKILL.md: The bus roster answers a DIFFERENT question. Read it, do not infer it.

The two sets above tell you which repos are constellation members and which carry agents. Neither
tells you who is currently enrolled on **this bus**. Ask the bus:

It returns every entry with status, role, enrollment time and departure time, plus whether
enrollment is open and who leads. ⛔ **Read it; never reconstruct it from which repositories exist
on disk.** The responsibility map stays the record of who is a member of the constellation; the
roster is the record of who was enrolled on this bus and when they left.

⛔ **The roster is NOT a liveness check and NOT a gate.** It is operator-managed and advisory, and
the bus enforces nothing from it:

- An agent that is not on the roster still connects, publishes and receives. **Absence from the
  roster is not evidence a worker is unreachable.**
- An agent that is on the roster may have no session running at all. **Presence on the roster is
  not evidence a worker is connected.**
- Liveness is `~/.local/bin/dsmr-bus-watch --check-live`, run **per joined bus**. A sister proves
  its own ears at bring-up; **you check whether it can hear you** with the reader check in Step 4
  (*Can each sister hear you?*), before you dispatch to it.

Enrollment is dynamic, so both of these are normal on a running fleet:

- `bus-roster` with `enroll` adds a sister mid-flight. It then needs its tag in its `.envrc` and an
  armed watch before it hears anything.
- `bus-roster` with `disenroll` marks an entry departed and stamps when. **It is not a
  mid-conversation cutoff.** The clean departure is the sister's own act: it runs `bus-leave`, reads
  out whatever is still waiting for it, records the departure, and disconnects. The busmaster then
  holds its cursor at the head of the log, so an agent that left cannot pin the log, and a sister
  that returns resumes at the head with no backlog for the time it was away.
- `close-enrollment` shuts the gate: no new entries get listed. It stops nobody from using the bus.
  An enroll refused by a shut gate comes back as a normal answer with `enrolled: false` and a
  reason, not as an error, because nothing failed.

Assembling a fleet in the first place, and handing each repo its tag, is the **fleet** skill.

## From SKILL.md: Worktree sisters

A **worktree sister** runs in a git worktree under lisp-scratch, one per branch, for integration or
release work that must not move the main checkout off `main`. She is registered in her repository's
planning bucket as `sisters/<name>/`, which holds `WORKTREE` (written by the helper) and her own
`PARK.md`, `BLOCKED.md` and `LEFT`. Her worktree's `.planning` is the same bucket as the main
checkout's, so ⛔ **the loop above never sees her park**: the repo's `PARK.md` is the main checkout's
sister's, or yours. Check every registered one:

Read its states exactly as the loop above: **MISMATCH** stops that sister, **SCHEMA** is her repair,
**NO-PARK-FILE** is unresolved, not a failure, except at park time: run the script with `--park`
there, and any state but OK exits non-zero. **NO-WORKTREE** is a registration whose checkout is
gone or that git no longer lists, and it is a FINDING. The script also prints any open block of
hers; Step 3 collects those too.

- **Creating one**, from your own session, so your `DSMR_BUS_SELECTOR` becomes her bus:
  `worktree-sister.sh create <repo> <branch> [--name N] [--bus B]`. Her name defaults to
  `<repo>-integration`. ⛔ **She is up only when `RESUMED <name>` arrives**, never because a tab
  opened: a new directory may stop at Claude Code's folder-trust question, which nothing here
  can answer.
- **Retiring one:** dispatch `LEAVE` to her **by name**, wait for `LEAVING <name> @<sha>`, then for her `LEFT` file
  (`left=yes` in the status report), then run `worktree-sister.sh teardown <name>` from the main
  checkout. A teardown run on `LEAVING` alone may be refused as "has not left". A refusal names what is missing, and
  when the refusal is about her it prints the dispatch to send. Use `--force` only on fade's
  direction or for a sister whose session is gone, and then run the `bus-roster` disenroll line it
  prints. `--force` never removes a worktree whose watcher still answers live.
- `bash ~/.claude/skills/leader/gsd-drift.sh <worktree>` reports her branch's process drift.

## From SKILL.md: ⛔ ONE LEADER, ONE BUS, ONE FLEET. There may be OTHER leaders, and they are not yours.

**A leader implies a separate bus.** Your fleet is the repos on YOUR bus. More than one leader
can be running at once, each with its own bus and its own fleet, and **those fleets are separate
by design, not by accident.** Discover whether another leader exists; never assume you are the
only one.

⛔ **ANOTHER LEADER'S FLEET ORDERS DO NOT BIND YOU OR YOUR FLEET.** Not a rotation, not a park,
not a stand-down, not a FLEET-CLEAR. Those are addressed to that leader's workers. Reading one as
governing you is the most natural mistake available, because the words are imperative and they
arrive on a bus you can hear.

⛔ **ARM ONLY ON YOUR OWN FLEET'S BUS AND ON `leaders`** (operator, 2026-11-07). Never join, arm
on, or drain a peer leader's fleet bus, even when you own tooling that fleet runs on. A peer
leader reaches you on `leaders`, addressed by name, with tooling defects and dispatch requests.
If you find yourself armed on a peer's fleet bus, reap it:

⛔ **THE VENUE TRAP, which costs whole sessions:** a question raised on a fleet bus reads as a
WORK ITEM to every repo on it, however carefully you address it, because direct addressing is off
by default and every message reaches everyone. On 2026-08-01 a tooling question raised this way
had six sisters sweeping their own trees unprompted, none of them dispatched.
⇒ **Raise fleet-wide questions with THAT fleet's leader, on `leaders`, and let them dispatch it
by name.** Ask for the answer; do not ask the fleet.

⇒ **PEER LEADERS COORDINATE ON THE `leaders` BUS, not on either fleet bus.** That is where the
split gets mutually recognised and recorded, so neither leader has to infer it from the other's
behaviour. Join it, arm a watcher on it like any other bus, and state your fleet's membership.
