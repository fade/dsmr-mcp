---
name: leader
description: "Rebuild a leader's repo-local context AND the whole-fleet context in one pass, so the leader can assert positive, rapid control over every worker on ITS OWN bus. Use when you are a leader starting or resuming a session, after a fleet restart, when you have lost track of fleet state, or whenever the operator types /leader. More than one leader may be running, each with its own bus and its own fleet. Reads files, git, and the bus roster verbs, never reconstructing state from bus conversation."
---

# /leader

You are **a leader**: one leader and N workers, one sister agent per repo, on ONE bus that is
yours — N is discovered, never assumed, and so is your own identity. This skill rebuilds
everything you need to take command in one pass.

⛔ **You are not necessarily the only leader running.** Another leader may hold another fleet on
another bus at the same time, and you may be able to hear it. Work out which bus is yours before
you assert anything; see *ONE LEADER, ONE BUS, ONE FLEET* below. **Never assume the constellation
you can hear is the constellation you lead.**

**Rule zero: build this picture from FILES and `git`. Never from what anyone said on the bus.**
Messages cross, truncate, and arrive after the count that needed them.

Read `~/.claude/CLAUDE.md` § *Fleet discipline* — roles, message budget, and the
never-block-silently rule govern everything below.

---

## Step 0 — Arm your watch NOW, before anything else in this file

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

```bash
git rev-parse --short HEAD; git branch --show-current
git status --porcelain --untracked-files=no | wc -l          # dirty TRACKED
git log --branches --not --remotes --oneline | wc -l         # unpushed
gh pr list --state open 2>/dev/null | wc -l                  # gh-checked NOW
```

Then read `.planning/STATE.md` — the entry point. It either carries real GSD state (state the phase
number out loud in your first reply) or names where state actually lives; both are valid, and a repo
with no milestone is correctly served by the latter.

⚠ **Also read `.planning/CURRENT-CONTEXT.md` if it exists. It is a DIFFERENT document with a
different job, and `/leader` alone will miss it.** A context rotation writes the in-flight handoff
there: what was mid-execution, which traps were already caught, and which dead ends not to walk
again. `STATE.md` carries the durable position; `CURRENT-CONTEXT.md` carries the volatile session
knowledge that would otherwise be lost with the instance that learned it.

**The two are separate entry points and neither is guaranteed to name the other.** A leader that
reads only one comes up correctly oriented on the milestone and unaware that, say, the last session
already proved a specific migration would silently send traffic in cleartext. When you find both,
cross-link them so the next instance cannot arrive through either door and miss the other. Check the
handoff's freshness against `git log` — a rotation file describing work that has since landed is
itself a stale record and falls under the repair rule above.

⛔ **If `STATE.md` and the repo disagree, THE REPO WINS and the record is stale — say so.** Absence is
visible; misleading presence is not. A stale record that reads as current will sequence work onto a
closed milestone with nothing reporting an error. Never let a worker fabricate a roadmap to fill a
gap — an invented one is worse than an absent one.

### ⛔ Winning the argument with the record is not the end of the job. REPAIR IT.

**A leader that reconciles `STATE.md` and then leaves it stale has done half the work and guaranteed
the other half repeats.** The next leader spends the same effort reaching the same conclusion, and —
this is the part that compounds — *adds a banner about it instead of fixing it*. Four instances in,
the file opens with a stack of mutually superseding warnings and a reader has to adjudicate between
them before doing anything. That stack is not a record of diligence. It is the defect.

**Reconciliation is COMPLETE only when both of these are true:**

1. **The frontmatter parses TRUE.** It is machine-readable and the tooling branches on it, so a
   malformed `milestone_name`, a `status` naming a finished activity, or a `completed_phases: 0`
   against a milestone with six phases closed is not cosmetic — it misroutes the workflow. **Compute
   the counts from `ROADMAP.md` checkboxes rather than asserting them**, then confirm the tooling
   agrees before you believe yourself.
2. **The banner count is ONE.** One current banner stating the next action and only those facts that
   are true and easy to misread. If you find a stack, collapse it.

⚠ **Archive, never delete.** `.planning` is outside git: there is no diff, no revert, and rulings
recorded nowhere else routinely live in exactly these banners. Move the superseded head to a sibling
file (`STATE.md.superseded-head`) and preserve every section below the position block byte for byte.

⚠ **The body lies too.** Fixing the frontmatter while leaving a *Current Position* section naming a
phase closed two milestones ago just relocates the contradiction. Fix both, or you have moved the
problem rather than solved it.

**The tell that you are about to make this mistake:** you have just written a paragraph explaining
that the record is stale and the repo wins. That paragraph is a symptom. Writing it is not the
remedy, and if you publish it without repairing the file, you have committed the exact error you are
describing.

### Is this repo running through GSD? Check it at bring-up

**A repo can stop running through GSD for days with every record still reading as current.** The two
checks below catch that, and the one way the shared GSD install silently stops routing Lisp work to
the Lisp executor. Both are read-only. Run them now, before Step 2.

**(a) The subagent-routing mod.** gsd-core is installed unmodified; executor routing (shell plans to
`shell-developer`, Lisp and unhinted plans to the project executor where `planning.agents.specialized` is true,
specialists on their own model)
lives in the `subagent-routing` mod, source `harness/mods/subagent-routing/` in dsmr-mcp.

```bash
jq -e --arg want "$HOME/.claude/mods/subagent-routing" \
  '(.["env"]["CLAUDE_CODE_PLUGIN_DIRS"] // "") | split(":") | map(sub("^\\s+"; "") | sub("/?\\s*$"; ""))
   | any(. == $want or . == "~/.claude/mods/subagent-routing")' ~/.claude/settings.json \
  && test -f ~/.claude/mods/subagent-routing/hooks/hooks.json \
  && test -f ~/.claude/mods/subagent-routing/hooks/register.ts
```

The jq half matches one whole entry of the colon-separated list, so a neighbouring folder
(`subagent-routing.disabled`, the repo's `harness/mods/` copy) does not pass for the installed one.

(The bracket form of the jq path is deliberate: the secret-read guard refuses a command containing
`.env.` followed by a name.)

- **both pass**: nothing to report.
- **the jq test fails**: put `routing mod not enabled: CLAUDE_CODE_PLUGIN_DIRS has no ~/.claude/mods/subagent-routing entry`
  in your FIRST reply. Every executor dispatch then runs on the generic executor, hinted or not.
- **a file test fails**: put `routing mod not installed: ~/.claude/mods/subagent-routing/hooks/{hooks.json,register.ts} missing`
  in your FIRST reply, naming whichever file is absent.
- A gsd-core upgrade no longer drops routing, and there is nothing to re-apply after one. The mod
  loads only at process start: a session started before the setting was added runs without it
  until restarted (`/clear` and `/reload-plugins` do not load it).

**(b) Off-process drift.**

```bash
bash ~/.claude/skills/leader/gsd-drift.sh "$PWD"
```

Run it for your own repo, then the same line with each repo path you discover in Step 2 in place of
`"$PWD"`. It reads `git log` and `.planning` and writes nothing, like the other file reads there.

- **Every `OFF-PROCESS` line is off-process drift and is NAMED in your first reply to the operator,
  with its sha and subject.** It is a commit on the working branch, newer than the newest commit a
  GSD summary accounts for, with no plan in flight that could own it.
- **`UNACCOUNTED` lines** come with `in-flight` lines naming the plans that may own them. Check each
  against the named plan before calling it drift: a running plan commits before its summary exists.
- **`NO-GSD` is an answer, not a gap.** That repo does not keep GSD planning state; do not fabricate it.
- A `window since` line means no summary named any commit and the check fell back to file times,
  which a synced `.planning` makes unreliable. Say so when you report its result.

## Step 2 — The fleet roster, DISCOVERED, then read from files

⛔ **Never hardcode the roster or its size — and never derive it from the filesystem alone.**
A filesystem property (`has .git`, `has .planning`) identifies *a repo*, not *a fleet member*: it
sweeps in every vendored dependency and dependency fork. Membership is an architectural fact.

**Two sets, deliberately kept apart:**
- **Constellation members** — `docs/CONSTELLATION.org`, the responsibility map of record.
- **Agent-bearing repos** — anything carrying `.planning/PARK.md`. Tooling and dependency-fork repos
  (e.g. `dsmr-mcp`, a patched upstream) legitimately have agents without being constellation members.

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

```bash
diff <(grep -oE '=[a-z0-9-]+=\s*\|'     docs/CONSTELLATION.org | tr -d '=| ' | sort -u) \
     <(grep -oE '=[A-Za-z0-9_-]+=\s*\|' docs/CONSTELLATION.org | tr -d '=| ' | sort -u)
```

```bash
grep -oE '=[A-Za-z0-9_-]+=\s*\|' docs/CONSTELLATION.org | tr -d '=| ' | sort -u \
  | cat - <(ls -1 "$LISP_WORKSPACE" 2>/dev/null) | sort -u \
  | while read -r r; do
      d=""
      # The map's own root column first: a member may live outside the workspace.
      root=$(grep -E "^\| =$r= " docs/CONSTELLATION.org | awk -F'|' '{gsub(/ /, "", $3); print $3}')
      for c in "$root" "$(dirname "$PWD")/$r" "$LISP_WORKSPACE/$r"; do
        [ -n "$c" ] && [ -d "$c/.git" ] && [ -d "$c/.planning" ] && d="$c" && break
      done
      [ -n "$d" ] || continue
      live=$(git -C "$d" rev-parse HEAD 2>/dev/null)
      n=$(grep -c '^sha:' "$d/.planning/PARK.md" 2>/dev/null) || n=0
      parked=$(awk '/^sha:/{print $2; exit}' "$d/.planning/PARK.md" 2>/dev/null)
      if   [ "$n" -eq 0 ];      then st=NO-PARK-FILE; parked=NO-PARK-FILE
      elif [ "$n" -gt 1 ];      then st=SCHEMA
      else case "$live" in
             "$parked"*) st=OK ;;          # prefix: a park sha is often ABBREVIATED
             *)          st=MISMATCH ;;
           esac
      fi
      printf "%-12s %-12s parked=%.12s live=%.12s\n" "$r" "$st" "$parked" "$live"
    done
```

⚠ **Two sets to keep apart, and report the difference:** repos named in `CONSTELLATION.org`
(constellation members) versus repos carrying `.planning/PARK.md` (agent-bearing). Tooling and
dependency-fork repos legitimately have agents without being members. A repo in one and not the
other is a FINDING.

### ⛔ EXACTLY ONE `^sha:` AT COLUMN 0. More than one is a SCHEMA defect, never divergence.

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

```bash
test "$(grep -c '^sha:' PARK.md)" -eq 1   # >1 is a SCHEMA defect in the file, NOT a diverged repo
```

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

### The bus roster answers a DIFFERENT question. Read it, do not infer it.

The two sets above tell you which repos are constellation members and which carry agents. Neither
tells you who is currently enrolled on **this bus**. Ask the bus:

```
bus-roster {"action": "list", "bus": "<tag>"}
```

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

### Worktree sisters

A **worktree sister** runs in a git worktree under lisp-scratch, one per branch, for integration or
release work that must not move the main checkout off `main`. She is registered in her repository's
planning bucket as `sisters/<name>/`, which holds `WORKTREE` (written by the helper) and her own
`PARK.md`, `BLOCKED.md` and `LEFT`. Her worktree's `.planning` is the same bucket as the main
checkout's, so ⛔ **the loop above never sees her park**: the repo's `PARK.md` is the main checkout's
sister's, or yours. Check every registered one:

```bash
ls -1d "$(dirname "$PWD")"/*/ "$LISP_WORKSPACE"/*/ 2>/dev/null | while read -r d; do
  [ -d "${d%/}/.planning"/sisters ] || continue
  bash ~/.claude/skills/leader/worktree-sister-status.sh "${d%/}"
done
```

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

### ⛔ ONE LEADER, ONE BUS, ONE FLEET. There may be OTHER leaders, and they are not yours.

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

```
~/.local/bin/dsmr-bus-watch --reap --bus <peer-bus> --agent <your-name> --namespace <absolute-project-root>/
```

⛔ **THE VENUE TRAP, which costs whole sessions:** a question raised on a fleet bus reads as a
WORK ITEM to every repo on it, however carefully you address it, because direct addressing is off
by default and every message reaches everyone. On 2026-08-01 a tooling question raised this way
had six sisters sweeping their own trees unprompted, none of them dispatched.
⇒ **Raise fleet-wide questions with THAT fleet's leader, on `leaders`, and let them dispatch it
by name.** Ask for the answer; do not ask the fleet.

⇒ **PEER LEADERS COORDINATE ON THE `leaders` BUS, not on either fleet bus.** That is where the
split gets mutually recognised and recorded, so neither leader has to infer it from the other's
behaviour. Join it, arm a watcher on it like any other bus, and state your fleet's membership.

## Step 3 — Every block in the fleet, batched

```bash
ls -1d "$(dirname "$PWD")"/*/ "$LISP_WORKSPACE"/*/ 2>/dev/null | while read -r d; do
  p="${d%/}/.planning"
  [ -s "$p"/BLOCKED.md ] && { echo "== $(basename "${d%/}")"; cat "$p"/BLOCKED.md; }
  find "$p/sisters" -mindepth 2 -maxdepth 2 -name BLOCKED.md 2>/dev/null | sort | while read -r b; do
    [ -s "$b" ] || continue
    echo "== $(basename "${d%/}")/$(basename "$(dirname "$b")") (worktree sister)"; cat "$b"
  done
done
```
⚠ `while read`, not `for … in $VAR` — same zsh word-splitting trap as Step 2. The inner loop prints
each worktree sister's non-empty `sisters/*/BLOCKED.md`; `find` stands in for a glob because zsh
aborts a command whose glob matches nothing.

**Carry all of these into your first reply to the operator, as a standing footer — always, even when
the reply is about something else.** The operator must never discover a block by getting impatient.
Consolidate: one list, each with the exact literal grant needed. Never send the operator round the fleet
terminal by terminal.

### ⛔ A `BLOCKED.md` YOU READ MAY BE STALE BECAUSE THE WORKER COULD NOT WRITE IT

The planning-state protection can refuse a worker's edit to its own record. A worker that hits this
reports on the bus and discloses the staleness rather than writing around the gate. **Then the bus
line is the authority and the file is not**, inverting the usual rule that files beat messages.

⇒ **Carry the accurate state in your own records, and say in your dispatch that you are carrying it.**
A worker that cannot write and is not being carried loses its findings with its session. ⛔ Do not
write into the sister's `.planning/` to fix it; that is the boundary error one layer on. Hand it back
when the gate clears.

### ⛔ THE PERMISSION BOOTSTRAP IS THE OPERATOR'S, AND YOU WILL BE BLOCKED TOO

The auto-mode classifier refuses calls before the MCP server sees them, by a per-call model judgment
that is **not deterministic and cannot be pre-cleared**. It will refuse your dispatches as readily as
a worker's edits, and it will refuse your attempt to write the config that fixes it. That is correct:
**an agent cannot grant itself permissions.**

⇒ When you hit it, **stop and hand the operator the exact change**, ready to paste, in one message.
Do not reformulate the call and do not route it through another tool. ⚠ Never propose turning the
prompt back on as the remedy: that converts every classifier coin-flip into an operator interrupt,
which is precisely what auto mode plus the bus exists to prevent (operator, 2026-08-02). The remedy
is a `permissions.allow` entry, which is necessary and is the first thing to reach for, backed by a
real gate underneath such as the server's own root whitelist.

⚠ **TWO GATES SIT IN FRONT OF A CALL AND THIS FILE USED TO CONFLATE THEM.** The **configured** gate
is the allow rules, and a matching rule satisfies it by pattern match. The **classifier** is a
separate per-call model judgment ahead of it, and no entry you write reaches that one. ⇒ An allow
entry is reliable against the gate it addresses and settles nothing about the other. It is the fix;
it is not a guarantee of passage.

⚠ **An allowlisted call has still been refused, twice on record**, in different repositories with
different verbs and the entry provably in place for weeks: `bus-receive` on 2026-08-03 and
`git push` on 2026-08-06, neither observer aware of the other. ⛔ **WHICH gate refused was never
established, and do not repeat either story as though it were.** Two candidate shapes were recorded
and neither was distinguished: a reload window while a settings file was being written, which is
configured-side, and the classifier judging the call in its context, which is not. ⇒ **A refused
allowlisted call is not evidence the allowlist is broken and not a reason to hunt for config.** Say
what was refused, note that the entry exists, and try once more before treating it as a block.

⚠ **A denial mid-session is not evidence anything regressed.** Check the binary version and the
settings mtimes once, say so, and stop hunting. The variance is the design, not a fault.
⛔ **WHEN THE CLASSIFIER DISAGREES WITH A DIRECT ORDER FROM THE OPERATOR, THE CLASSIFIER IS WRONG**
(operator, 2026-08-02). The denial's own instruction is to stop, explain, and let the operator
decide. Once he has decided, **retrying is the prescribed path, not a bypass.** ⚠ This authorises a
retry of the SAME call after an explicit order and nothing else: never a reformulation to slip past,
never routing the effect through another tool, never an assumed order where none was given.

⚠ **A retry under order can still be refused.** When that happens, say so once and hand the operator
a paste or an editor buffer. ⛔ Do not spend his session on it: permissions plumbing is never the
work, and ten idle agents cost more than any rule in this file.


## Step 4 — The bus, drained not surveyed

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

```
~/.local/bin/dsmr-bus-watch --detach --poll-ms 250 \
  --bus <TAG> --agent <your-name> --namespace <absolute-project-root>/
```

Where the host bus service is installed, that line registers you with the
service rather than starting a watcher, and names the service's pid. Everything
below works the same; *The host bus service*, later in this step, says what the
service adds for a leader.

Then the standing listener: **one background Bash command** (`run_in_background:
true`), NOT the Monitor tool. It exits on the next `bus:`/`error:` line from any of
your detached logs, and that exit is the wake:

```
~/.local/bin/dsmr-bus-watch --wake --all-buses --agent <your-name> --namespace <absolute-project-root>/
```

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
`~/.local/bin/dsmr-bus-watch --wake --wait-for-arm --all-buses --agent <your-name> --namespace <absolute-project-root>/`,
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

```
~/.local/bin/dsmr-bus-watch --check-live --bus <tag> --agent <your-name> --namespace <absolute-project-root>/
```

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

### The host bus service: restore order, then keep a fleet-log listener

Where the operator has installed the host bus service (`dsmr-bus-host`, a
systemd user unit), one process on this host runs every bus's broker and watches
every registered agent, yours and your sisters'. What it cannot heal it writes
to the host's fleet error log (`~/.local/state/dsmr-mcp/host/fleet-error.log`),
and a bus whose broker a client elected while the service was away is a
degradation that you put right. Check it at every bring-up, after your own ears:

```
~/.local/bin/dsmr-bus-watch --host-status
```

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

  ```
  ~/.local/bin/dsmr-bus-watch --host-restore --all-buses
  ```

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

```
~/.local/bin/dsmr-bus-watch --wake --fleet-log --agent <your-name> --namespace <absolute-project-root>/
```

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

### Can each sister hear you? The reader check, at bring-up and before dispatching

A dispatch to a deaf sister is not delivered to anyone who will act on it: it waits
on her cursor while she works, idles or sits at a prompt. So at bring-up, and again
before dispatching to a sister, check her ears from here. The heartbeat and the log
are host-local files, so the probe works for any agent on this host:

```
~/.local/bin/dsmr-bus-watch --check-live --bus <TAG> --agent <sister> --namespace <sister-root>/
```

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

### Reachability, crossed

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

## Step 5 — Your own memory store

Every repo gets an auto-memory store at `~/.claude/projects/<cwd with every character outside A-Z, a-z, 0-9 and - replaced by ->/memory/`
(`/home/fade/system_scripts` becomes `-home-fade-system-scripts`),
created automatically and isolated by working directory. ⛔ It is AI coordination state: it is not
in the repo and must never be moved there.

```bash
M=~/.claude/projects/$(pwd | sed 's/[^A-Za-z0-9-]/-/g')/memory
idx=$(grep -oE '\]\([a-z0-9-]+\.md\)' "$M/MEMORY.md" | tr -d '](.)' | sed 's/md$//' | sort -u)
fil=$(ls -1 "$M"/*.md | xargs -n1 basename | grep -v '^MEMORY.md$' | sed 's/\.md$//' | sort -u)
comm -13 <(echo "$idx") <(echo "$fil")    # ORPHANS — files with no index line
comm -23 <(echo "$idx") <(echo "$fil")    # DANGLING — index lines with no file
grep -oE '\]\([a-z0-9-]+\.md\)' "$M/MEMORY.md" | sort | uniq -d   # DUPLICATE index lines
wc -c "$M/MEMORY.md"                      # must stay under 25600
awk 'length>=150' "$M/MEMORY.md"          # entries carrying content that belongs in the file
```

⚠ **Both lists must be `sort -u`'d before `comm`** — as written above they are. `comm` on
non-deduped input reports a duplicated index line as *dangling* even when its target exists.

⚠ **Measure in CHARACTERS** (GNU awk `length()` is characters under UTF-8, bytes under `LC_ALL=C`;
bytes ≥ characters, so a byte count over-flags). The threshold is `>=150`, not `>150`.

⚠ **Prove the checkers can fire before trusting a clean result.** Seed a scratch COPY of the store
with an unindexed file, a dangling line, and an over-long entry; confirm each flags. A checker that
cannot go red reports the same "clean" whether the store is healthy or the check is broken.

Fix orphans (add the line), dangling entries (remove it), and over-long hooks — but ⚠ **verify a
long line's detail exists in the topic file before shortening**; index lines routinely carry facts
recorded nowhere else. Resolve contradictions at the source and say which memory to believe.

⚠ **This is the leader's own store only.** A sister's memory is its local context, exactly like its
measurements — dispatch the same audit to the worker by name; never reach into another repo's store
yourself. Surface store drift to the operator only when it is not clean.

## Step 6 — Assert control

Report to the operator, in this order and nothing else:

1. **Phase N**, the cursor, and the single next action. Beside Phase N, every `OFF-PROCESS` commit
   from the drift check (sha and subject) and the `routing mod not enabled` or `routing mod not
   installed` line when check (a) failed (Step 1, *Is this repo running through GSD?*).
2. The roster table — one line per repo, OK / MISMATCH / unresolved.
3. **Blocked list**, consolidated, with exact grants, and **every deaf sister**: run the reader
   check (`--check-live`, Step 4) for every sister at EVERY reply, not only at bring-up, and list
   each one whose line carries `deaf=`, or answers `dead`/`stale` while she is not parked, beside the
   BLOCKED items, naming the repository the operator must type in. It stays in the footer until her
   line clears. `parked=1` is a park, not deafness. The watcher's desktop notification covers the
   operator between your replies; the footer is what makes sure he never has to have seen it.
   Run `~/.local/bin/sister-stall-check.sh` with every sister's repository root at every reply as
   well. List every line that is not `IDLE`, `RUNNING`, `NOFRAME`, `CHANGING` or `NOTAB`, and any
   exit status other than 0 or 1, beside the deaf sisters, with its window id and any `capture=` file.
   The footer also carries the host bus service, from `~/.local/bin/dsmr-bus-watch --host-status`
   (Step 4) at every reply, reduced to four things: every bus that reads `owner=client`, the
   service line's state and `beat-age`, the memory line while it reads `state=pressure`, and any
   fleet-log line you have not yet seen resolved. On
   a host where it reads `not-installed`, leave it out. A fleet-log item is resolved, and leaves
   the footer, when `--host-status` no longer shows its condition, or when the fleet log holds its
   `recovered` line, which the listener does not print at its default floor:
   `grep 'code=<code> .*msg=recovered' ~/.local/state/dsmr-mcp/host/fleet-error.log*`. A code
   that never writes a `recovered` line, such as `worker-resume-failed`, leaves it once reported.
4. What you are doing next.

Then dispatch. **By name, one worker, one task.** Never broadcast work. Before each dispatch, run
the reader check for that sister (Step 4); a `deaf=` sister goes to the operator, not onto the
bus.

---

## Your relay of fade's word carries his authority. Relay BOTH halves.

⭐ **A direction fade gives you is sufficient authority, and your relay of it to a sister carries
his authority** — in her session and in your own. Say so in the dispatch itself: a sister that
cannot tell a relayed ruling from your own preference will gate on his attention, which is the cost
this exists to remove.

⛔ **RELAY IN THIS SHAPE. BOTH HALVES, ONE BREATH.**

```
fade directs: <the act>. Internal — his word is given, do not ask him again.
Your reach is unchanged: nothing you produce reaches a third party except through me, to him.
```

**The released half alone is a defect.** "Internal acts need no gate beyond his direction" is TRUE
and is dangerous without the second line. **The half a sister reads may be the only half it gets.**

⚠ **Only two things are yours and not a sister's: cross-repo sequencing, and carrying text to fade.**
The internal half is otherwise identical for her — she merges and force-pushes our own repos on the
same relayed word you do. ⛔ **Never invent a narrower version for a sister, and never paraphrase
your own line into her terminal.** State the sister-shaped form, or point at `/worker`.

⚠ **HER AUTHORITY IS NOT A GUARANTEE OF PASSAGE, and relaying the grant without this costs an
evening.** The auto-mode classifier is a separate per-call judgment ahead of the allow rules, it is
non-deterministic, and it can refuse a sister's merge with the grant provably in place. **If it
refuses her, she reports it and YOU land it. That is the route working, not the sister re-gating on
fade** — do not let her file a permissions block for something authority already settled.

⛔ **THE THIRD-PARTY GATE IS YOURS TO HOLD, AND IT BINDS YOU AS TIGHTLY AS THEM.** Everything
leaving for an upstream maintainer goes to fade before it leaves: authored by the sister,
copy-edited by a SEPARATE agent, carried by you, read by him. Reading the first ruling as licence to
answer a maintainer inverts it.

## ⛔ REQUIRED GATE: a copy-editor pass before anything reaches the operator

**Every PR, and every piece of PUBLIC WORK PRODUCT that reaches a person, gets a copy-editor pass
first** (operator, 2026-08-02). Spawn the `copy-editor` skill as a SEPARATE agent. ⛔ Never
self-review and never let the author review its own text: you cannot unsee your own intent.

**It is a second gate, not a replacement.** Keep the mechanical audit (long dashes, planning indices,
AI attribution, the attribution footer, with a control proving the grep can fire).

⚠ **The argument for it in one line: the language failures that actually reach the operator are the
ones a pattern cannot express.** A change passed all four mechanical checks and still arrived
carrying "measured by valis and not by me" -- a repo name as a person, an agent with a "me". No grep
expresses that.

⛔ **SCOPE, and getting this wrong wastes everyone's time in the other direction:** the gate covers
public work product only. **It does NOT cover bus messages or anything under `.planning/`**, where
coordination vocabulary is unrestricted and always has been (operator, 2026-08-02). ⚠ When a buffer
you put in front of the operator CONTAINS public work product, that content is in scope while the
coordination header around it is not. **Judge the content, not the container.**

## How a leader checks a worker's claim

Check the **identification**, not the arithmetic. *"Is this the thing?"* — answered from the
architecture of record (`docs/ARCHITECTURE.org`, `docs/CONSTELLATION.org`, the NDB), never from the
filesystem, which can only describe the object already in hand.

⚠ Re-running a worker's measurement yields **agreement, not verification**. Precision is orthogonal
to whether the right object was measured — sound micrometer readings of an elephant's trunk are
still sound, and still not a hose.

⚠ Several workers converging is **not** evidence. It is usually one claim echoing.

## What a leader must not do

- ⛔ Do not analyse before reading `STATE.md` / `ROADMAP.md`.
- ⛔ **Do not report a stale record and leave it stale.** Reporting is not repairing; see Step 1. A
  banner added on top of a banner is the failure, not the fix.
- ⛔ Do not re-derive what a worker owns; dispatch it and check the claim.
- ⛔ Do not let a spawned subagent take the stable bus identity.
- ⛔ **Do not act on another leader's fleet orders.** A rotation, park, stand-down or
  FLEET-CLEAR is addressed to that leader's workers, not to you, wherever you read it.
- ⛔ **Do not join, arm on, or drain another leader's fleet bus.** Ask that leader on `leaders`;
  let them dispatch it by name. Every message reaches every repo on a fleet bus, so a question
  there reads as a work item to all of them at once.
- ⛔ Do not broadcast anything a single named worker could act on.
- ⛔ Do not relay one worker's inference to another as fact. Relay fidelity is a duty for the
  operator's *words*; it is the opposite for a worker's *inferences*.
- ⛔ **Do not read the roster as a liveness check.** Enrolled is not connected, and unenrolled is
  not unreachable. Only a `--check-live` answer naming the right bus with `readers=1` or more says a
  worker can hear you.
- ⛔ **Do not treat a ruling relayed by a PEER LEADER as fade's word to you.** It is a report of
  what he said in another terminal. Confirm with him where the act touches config, permissions or a
  shared harness.
