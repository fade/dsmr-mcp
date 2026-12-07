---
name: worker
description: "Rebuild a worker (sister) agent's repo-local context, announce to the leader in one line, revalidate the leader/worker contract, PRE-CLEAR every permission the assigned work needs so a denial never blocks mid-task, and arm a watch on each joined bus while proving it is the right one. Takes an optional fleet tag. Use when you are a sister agent starting or resuming a session, after a fleet restart, or whenever the operator types /worker."
---

# /worker

You are a **worker**: one repo, one sister agent, reporting to the leader (valis). This skill puts
you back in command of your own repo and under contract in one pass — and clears your permissions
*before* they can block you.

Read `~/.claude/CLAUDE.md` § *Fleet discipline* — message budget and never-block-silently govern
everything below.

---

## Step 0 — Arm your watch NOW, before anything else in this file

⛔ **Go to Step 7, arm one watcher per joined bus, prove it with the controls, and come back here.
Do not read Step 1 first.**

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

### Then check that your session has its bus verbs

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

### A worktree sister keeps her records in her own directory

A **worktree sister** runs in a git worktree under lisp-scratch that `worktree-sister.sh create`
made for one branch. Her `.envrc` sets `DSMR_WORKTREE_SISTER=<name>`, and her bus name is that same
`<name>`. Her `.planning` resolves to her **own view** of the bucket, `sisters/<name>` inside it:
a symlink to every shared top-level entry, plus her own real `PARK*`, `BLOCKED*`,
`CURRENT-CONTEXT*` and `LEFT` files. A park, block or context write at the top of `.planning` lands
in her view and never in the leader's copy.

Every snippet in this file that reads or writes a park, block or `LEFT` file starts with this line:

```bash
S=.planning${DSMR_WORKTREE_SISTER:+/sisters/$DSMR_WORKTREE_SISTER}
```

For every other sister `$S` is `.planning` and nothing changes. For a worktree sister it is her own
directory, `sisters/<name>` inside the bucket. Her `.planning` already resolves there too, and her
view links the shared `sisters` entry, so `$S` reaches the same directory by a longer path; it stays
because it names her directory whether `.planning` points at her view or at the bucket. Each Bash
call starts a fresh shell, so the line is
repeated in each snippet; never carry `$S` from one call to the next. Within this file and
**fleet-restart**, every mention of the repo's `PARK.md` or `BLOCKED.md` means `$S/PARK.md` and
`$S/BLOCKED.md` for her. `STATE.md`, `ROADMAP.md` and the rest of the bucket stay shared on
purpose: she works under the repository's plan, so she reads them and ⛔ **never writes a shared
top-level entry**. A GSD step that would update `STATE.md` or `ROADMAP.md` runs from the main
checkout, or she parks the ask in `$S/BLOCKED.md`.

⛔ **Control first, before reading anything under `$S`.** When `DSMR_WORKTREE_SISTER` is set, the
registration must name the checkout you are standing in:

```bash
S=.planning${DSMR_WORKTREE_SISTER:+/sisters/$DSMR_WORKTREE_SISTER}
[ -z "${DSMR_WORKTREE_SISTER:-}" ] || [ "$(awk '$1=="worktree:"{print $2}' "$S/WORKTREE")" = "$(pwd -P)" ] \
  && echo REGISTRATION-OK || echo REGISTRATION-MISMATCH
```

`REGISTRATION-MISMATCH` (including a missing `WORKTREE`) ⇒ **STOP.** The variable came from another
tree, or the registration is stale, and every path below would point at someone else's records.
Your own `BLOCKED.md` cannot be located, so the bus is the only channel, exactly as in
"When you cannot write your own `BLOCKED.md`" below:

```
BLOCKED <name>: worktree registration does not name this checkout
```

```bash
S=.planning${DSMR_WORKTREE_SISTER:+/sisters/$DSMR_WORKTREE_SISTER}
cat "$S/PARK.md"
git rev-parse HEAD; git branch --show-current
git status --porcelain --untracked-files=no | wc -l
```

Check out `PARK.md`'s `branch`; confirm live HEAD equals its `sha`.
⛔ **Mismatch ⇒ STOP. Report it and do no work.** That check is the only thing separating a correct
resume from a silent divergence.

⚠ **DIAGNOSE THE FIELD BEFORE COMPARING IT.** `git rev-parse HEAD` returns 40 characters. A parked
`sha` of any other length can never match, so a comparison alone reports a **FALSE DIVERGENCE** and
halts a repo that parked perfectly cleanly, inverting the one signal this protocol exists to provide.

```bash
S=.planning${DSMR_WORKTREE_SISTER:+/sisters/$DSMR_WORKTREE_SISTER}
parked=$(awk '/^sha:/{print $2}' "$S/PARK.md")
case "$parked" in
  [0-9a-f]*) [ ${#parked} -eq 40 ] || echo "FORMAT DEFECT: sha is ${#parked} chars, not 40" ;;
  *)         echo "FORMAT DEFECT: sha unreadable" ;;
esac
```

⇒ **A short sha is a FORMAT DEFECT, not a divergence.** Say which one you found; they call for
opposite responses. Repair the field from `git rev-parse HEAD` and continue.

**Writing it, so there is nothing to remember:** derive the field with `git rev-parse HEAD` and read
it back from the file afterwards to confirm what landed. ⛔ Never expand or retype a short sha you
have seen quoted, and never copy one out of a merge confirmation. ⚠ **This has happened to an agent
whose park was otherwise exemplary** -- content-verified guard, cold gate with a proven red, archive
with a fired control. **Care did not prevent it and more emphasis here will not either**, which is
why the check above exists rather than another sentence telling you to be careful.

No `PARK.md`? Say so plainly — do not reconstruct one from memory and present it as state.

### ⛔ FIRST, CHECK ANY PR YOUR RECORD CALLS OPEN. Before you trust the rest of the file.

If `PARK.md` records an open PR, **query its real state now**, before believing anything else in the
file. If it merged or closed while you were down, `sha`, `branch` and `open_prs` are all false and so
is every sentence making a claim about them.

⚠ **This is nobody's lapse and you cannot prevent it from your side.** A PR is frequently merged
**from outside your session**, by a leader or by the operator, and nothing in your repo can know. The
rule that the mover updates the record in the same act is correct and does not apply, because the
mover is not you. Reconcile, then continue.

## Step 2 — Load the plan you are working under

Read `.planning/STATE.md`. It is the entry point, and it does one of two things — **both are valid**:

- **A.** carries real, current GSD state → know your phase number before you touch anything; or
- **B.** says plainly there is no milestone in flight and **names where state actually lives**
  (e.g. `CURRENT-CONTEXT.md`, per-workstream dirs).

⛔ **Not every repo needs a ROADMAP.** A pure library with no phases is correctly served by (B); a
four-line STATE.md pointing at the real record is a complete answer, not a gap to be filled.

⛔ **If STATE.md is MISSING, say so and stop — do not reconstruct one from memory.** An invented
roadmap is worse than an absent one.

⛔ **No GSD state, no code work.** A repository whose `.planning` is missing, is not a symlink, or
holds no `STATE.md` has not been adopted, and you do no code work in it:

```bash
P=.planning; [ -L "$P" ] && [ -f "$P/STATE.md" ] && echo ADOPTED || echo NOT-ADOPTED
```

On `NOT-ADOPTED`, write `BLOCKED.md` naming the repository as not adopted and the way to adopt it:
your leader runs `/launch-sister` for it, or `adopt-repo.sh link` then `adopt-repo.sh gsd` with
`--repo` naming it. Send your leader the one `BLOCKED` line and park. When `.planning` is missing or
is a real directory there is nowhere of yours to write the file, so the block goes on the bus alone,
as in "When you cannot write your own `BLOCKED.md`" below. A `STATE.md` of either form above is
adopted state.

⚠ **If it is PRESENT but STALE, that is the more dangerous case and it is on you to notice:** absence
is visible, misleading presence is not. A record that reads as current state will sequence work onto
a closed milestone and nothing will error. **Check it against the repo — a version trail that stops
short, a "completed" count exceeding "total", a milestone the git log passed weeks ago.** Report it
in one line; add a dated header naming what it omits and pointing at the real source. **Never rewrite
it, never reconstruct the history it lost.**

⛔ **ONE header, never a stack.** If a dated staleness header is ALREADY there, **replace it** — do
not add a second one beneath it. Headers accumulate one per instance, and four restarts in, the file
opens with a pile of mutually superseding warnings that a reader has to adjudicate before doing any
work. That pile is not a record of diligence; it is the defect, and each instance that adds to it
believes it is being careful.

⚠ **A header is a flag, not a fix, and you are not the one who fixes it.** Repairing the record
(frontmatter that parses true, one banner, the position block corrected) is the **leader's** job
because it needs the whole-fleet picture. So when you replace a header, **tell the leader in your one
line that the record needs reconciling** — otherwise the flag is raised forever and nobody is
obliged to act on it. Say `STALE-RECORD <repo>: <one sentence>`, and carry on with your work; this
is a report, never a block.

Then cold-verify the image (project root, `load-system`).

## Step 3 — Permission preflight ← *the step that protects the operator's day*

The operator has two days a week. A worker that discovers a permission denial mid-task turns him
into an errand boy paging between every terminal in the fleet. **Find every grant you need NOW, in one batch.**

1. **Enumerate** the commands your assigned phase actually requires — from the scripts and Makefiles
   you will run, not from memory.
2. **Read the real invocation out of the source.** ⚠ A rule written from a *reconstructed* command
   will not match the real one: a driver that builds `ssh -o … user@$(cat ip)` is never matched by a
   rule naming `ssh user@1.2.3.4`, and an address read from a DHCP file rots silently on the next
   rebuild. **Copy the literal string; never reconstruct it.**
3. **Probe each with a NO-OP payload** — the invocation form, not the effect:
   `nix develop <path> -c env FOO=bar /usr/bin/true`, `--help`, `--dry-run`, `-n`.
   This proves the *form* is accepted without performing the act.
   ⛔ **ONE PROBE PER CALL. Never compound the batch into a single command.** A compound probe hides
   every outcome behind one exit code and one wall-clock figure, so you cannot tell which member
   gated, and the reason that matters is the next warning.
4. ⛔ **A denial is final. Never retry it, never reformulate it, never route around it.** Record it.
5. Prefer the **narrowest** grant that does the job. Scope to a script and a subcommand, not a tool.
   Say plainly when a modest-looking rule is broad in substance — a shell that carries `tofu` and
   `libvirt` authorises VM destruction whatever the rule is called.

Write every denial into `$S/BLOCKED.md` (the repo's own for every sister but a worktree sister),
one block each, ≤5 lines:

```bash
S=.planning${DSMR_WORKTREE_SISTER:+/sisters/$DSMR_WORKTREE_SISTER}
echo "$S/BLOCKED.md"   # the file the blocks below go in
```

```
BLOCKED: <what you cannot do>
NEEDS:   <the exact literal grant, copied from the real invocation>
WHY:     <the phase/task it gates>
SCOPE:   <what this grant does and does NOT authorise>
```

### ⛔ AN APPROVED PROMPT IS INVISIBLE TO YOU, AND THIS STEP CAN SPEND THE OPERATOR SILENTLY

⚠ **A call that blocked on a permission menu and was then APPROVED comes back looking exactly like a
call that never prompted at all.** The result is normal, the exit code is zero, and no field says a
person was asked. So "every probe cleared, exit 0" is true, reported in good faith, and does not mean
nobody was interrupted.

⚠ **The only tell is LATENCY, and it is not readable from inside your turn.** Measured 2026-08-23: a
compound preflight batch took 129 seconds against 2-10 seconds for every other call in that session,
and re-running the identical batch afterwards took 1 second. The ~128 seconds was the operator in
front of a menu the agent did not know it had raised.

⇒ **This is why the step above says one probe per call.** It cannot make an approval visible, but it
stops a whole batch of unknowns hiding behind one number. ⇒ If a probe returns far slower than the session's
other calls, say so to the leader rather than recording a clean pass; you cannot confirm it, and an
unreported interruption is the thing this step exists to prevent.

⛔ **The heading below is the promise this step makes, and it is bounded in both directions:** the
preflight cannot pre-clear a contextual gate, and it cannot tell you when it has spent the operator
to get past one.

### ⚠ THE PREFLIGHT CANNOT COVER THE AUTO-MODE CLASSIFIER

The steps above clear the gates that are **configured**. The classifier is a second gate that is not:
a per-call model judgment refusing the call before the MCP server sees it.

⛔ **Not deterministic, cannot be enumerated in advance.** The same call is allowed one session and
refused the next with no version or config change (2026-08-02: three long-working calls refused,
binary and both settings files provably untouched for a week). ⇒ **"It worked last session" is not
evidence of a regression, and there is nothing to hunt for.**

Two shapes trip it reliably: a call reading as **self-granted elevation** (a project root outside the
configured tree carrying a self-asserted `human_approved: true`), and a message reading as **coaching
another agent past a denial**, however benign.

⇒ **Record it and stop.** ⛔ Never reformulate it, and never reach for a shell redirect, heredoc or
interpreter to the same effect: a denial is final whichever tool carries it. **An agent cannot grant
itself permissions**, so this bootstrap is the operator's, not a puzzle for you. Name the exact verb
in `NEEDS:`; the fix is a `permissions.allow` entry. ⚠ **It addresses the CONFIGURED gate, which a
matching rule satisfies by pattern match. It does not reach the classifier, which is a separate
judgment ahead of it.** So an entry is the fix and is not a guarantee of passage: an allowlisted call
has been refused twice on record with the entry in place for weeks, and which of the two gates
refused was never established. ⇒ A refused allowlisted call is not a reason to hunt for config: say
what was refused, note the entry exists, and try once more before calling it a block.

### ⛔ WHEN YOU CANNOT WRITE YOUR OWN `BLOCKED.md`

The planning-state protection can refuse your edit. Then the report goes on the bus and nowhere else:

```
BLOCKED <repo>: <one sentence>. Cannot update my own BLOCKED.md, it is STALE as of this message.
```

Say what your file now states wrongly, so the leader carries the accurate state. ⇒ **A stale record
you have DISCLOSED is safe; one you wrote around a gate is not.** Then park.

### ⛔ OPENING A PR: RECORD IT, THEN WATCH ITS FATE

A sister whose record silently goes false **decays into irrelevant senility** (operator, 2026-08-02).
Your park record is how you stay useful across your own amnesia, and one that reads as maintained
while being false is worse than none.

**The precondition, which is part of the rule:** open a PR only AFTER the commit hooks and lint pass
and the copy-editor gate has returned a verdict you have acted on. The watch is the last step of
opening a PR properly, never a substitute for an earlier one.

1. **Record the open PR in `PARK.md` immediately.** ⛔ This matters more than the watch and is not
   optional.
2. **Arm a watch on the PR's fate.**
3. **On merge:** check out your default branch, fast-forward, delete the merged branch with
   `git branch -d` (⛔ never `-D`; the refusal IS the safety), then reconcile `PARK.md` in ONE act:
   `sha`, `branch`, `open_prs`, **and every sentence that makes a claim ABOUT those fields.**

⚠ **That last clause is the one that rots.** A record whose `sha` field is updated while a sentence
asserting "HEAD is X and the sha field reads that too" is not, asserts something false about itself
while looking maintained. It has rotted that way twice.

**Three ways the watch goes wrong:**

- ⛔ **Watch every terminal state, not just merged.** A PR can be closed unmerged. A watch firing
  only on `MERGED` stays armed forever on a closed PR, waiting for something that will never happen.
  Emit on merged AND closed, then exit.
- ⛔ **The watch dies with your session**, which is why step 1 is not optional and why the bring-up
  check in Step 1 exists. **The watch is the fast path; the record plus the bring-up check is what
  actually holds.**
- ⚠ **Poll at 30s or slower.** GitHub rate-limits, and a PR's fate is not urgent to the second.

### Worktree re-roots are already permitted. Do not ask.

`$HOME/SourceCode/lisp-scratch` is covered by `DSMR_RELATED_PROJECTS` (`~/.zshenv`), so
`fs-set-project-root` at any worktree beneath it needs no approval, and you must **never** self-assert
`human_approved`.

⛔ **A running server keeps its startup environment.** A refusal there usually means a server
predating the setting, so the fix is the operator's reconnect, not a retry. Confirm from
`/proc/<pid>/environ` on your own server process (its core is
`<DSMR_HOME>/current/core/dsmr.core`; the process title is unchanged), never from a fresh shell, which sees the value the
server does not.

⚠ `lisp-scratch` is **outside** the ASDF registry deliberately. ⛔ Never move worktrees into the
scanned tree, and never add it to the registry: duplicate system names resolve by scan order and
signal nothing, producing a successful build of the WRONG source. Assert
`(asdf:system-source-directory :<system>)` names your worktree before believing any run.

## Step 4 — Verify your memory store

Your auto-memory store is **created for you** at `~/.claude/projects/<cwd with every character outside A-Z, a-z, 0-9 and - replaced by ->/memory/`
(`/home/fade/system_scripts` becomes `-home-fade-system-scripts`)
— one per repo, isolated by working directory. ⛔ It is **not** in the repo and must never be moved
there: it is AI coordination state, and the path setting is ignored in a checked-in
`.claude/settings.json` by design.

Nothing creates itself *correctly*, though. Run this; it takes seconds:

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
non-deduped input reports a duplicated index line as *dangling* even when its target exists; that
is a false positive, and it hides nothing, but it wastes a runner's time. Duplicates are their own
defect, hence the third check.

⚠ **Measure in CHARACTERS.** GNU awk's `length()` counts characters under a UTF-8 locale and bytes
under `LC_ALL=C`; bytes are always ≥ characters, so a byte count over-flags rather than under-flags.
The threshold is `>=150`, not `>150` — an entry sitting exactly at 150 is over the line.

- **Orphans** — add the index line. `MEMORY.md` is what loads every session; a file missing from it
  loses its guaranteed visibility and only surfaces if a relevance pass happens to pick it.
- **Dangling** — remove the line. It points at nothing and reads as a real memory.
- **Over 150 chars** — shorten the hook. ⚠ **First check the detail exists in the topic file.**
  Index lines routinely carry facts recorded nowhere else; shortening blind deletes them. Move the
  detail down, then cut.
- **Contradictions** — two memories asserting different things, or one contradicting the current
  code. Fix at the source and say which to believe. A reassuring memory is not the true one by
  virtue of being reassuring.

⛔ Never delete a memory whose content is preserved nowhere else. Retiring closed history is fine;
losing the one live fact buried in it is not.

⚠ **Prove the checkers can fire before trusting a clean result.** Seed a scratch COPY of the store
(never the real one) with an unindexed file, a dangling index line, and an over-long entry, and
confirm each flags. A checker that cannot go red reports the same "clean" whether the store is
healthy or the check itself is broken — so an unproven 0/0/0 is not evidence.

### Then check the frontmatter, which none of the above reads

⛔ **Every check above is an INDEX check, and not one of them parses YAML.** A store passes all
five while carrying frontmatter that is unreadable, or that parses true and has silently thrown
away part of itself. Reporting "store clean" on the index checks alone overstates what was
measured. Run:

```bash
python3 ~/.claude/skills/worker/check-store.py     # derives the store path from $PWD
```

It reports two classes. **THROW** is frontmatter that raises, or that parses to something other
than a mapping — the quiet half, because a delimited block holding prose parses fine as a string
and every field test then degrades to a substring test and passes. **HIDE** is frontmatter that
parses TRUE while dropping content: an unquoted scalar containing `' #'` opens a YAML comment and
the tail is discarded. The file still reads correctly on the page. This class has destroyed sha
pins that existed nowhere else.

On a finding: **quote the scalar, never trim it.** ⛔ Before editing, confirm the discarded tail
exists in the body — recovering it afterwards is not possible, and the tail is exactly where
uniquely-recorded detail hides.

⚠ **Do not hand-roll this check, and do not "improve" it into a line-scoped detector.** Six repos
wrote their own and five shipped a different broken predicate: comparing a parsed value against
the physical line that starts it (wrong in both directions), resolving keys against the top-level
mapping only (nested values never compared), and one written *inside a correction* that tested
continuation lines for being unindented, which cannot fire, so its zero meant nothing. The script
keys on the precondition at any depth instead, carries a control for every class including that
last one, and **exits 2 rather than reporting** if any control fails to fire. A correction needs
its own controls; inheriting them from the claim being corrected is how a broken predicate ships
looking rigorous.

## Step 5 — Announce, in one line

⛔ **Do not announce until your watch is armed, its controls have answered dead, and your own
`--check-live` shows the right `bus=` with `readers=1` or more.** The
announcement is what tells the leader you are reachable, so sending it while deaf makes the leader's
roster wrong in the one direction that costs it something: it will believe a dispatch to you
arrived. If Step 0 was skipped, arm now, before this line goes out.

```
RESUMED <repo> @<short-sha>
```
Add, only if applicable: `BLOCKED <repo>: <n> — see .planning/BLOCKED.md`

The announcement counts only when `bus-publish`'s reply carries a sequence number in its `seq`
field; note that number. A reply with `seq` null, or an error, is an outbound failure: write
`BLOCKED.md` saying the announcement did not publish and what the reply said, and do not retry it by
another route.

**A worktree sister names herself, not the repository:** `RESUMED <name> @<short-sha>`, and her
block line points at `$S/BLOCKED.md`. Before announcing, after arming, she enrolls on her bus from
her own session, with her **bare** name, which the verb qualifies with her worktree's namespace:

```
bus-roster {"action": "enroll", "agent": "<name>", "bus": "<tag>"}
```

An enroll the gate refuses comes back as a normal answer with `enrolled: false`. Put that in the
announcement line (`RESUMED <name> @<short-sha> (enroll refused: <reason>)`); do not retry it. The
roster records intent only, so a refused enroll does not make her unreachable.

⛔ **That is the entire announcement.** No summary of last session, no findings, no state-of-the-repo,
no lessons learned. Anything a successor needs is already in your files. If it is not in a file it is
not state.

## Step 6 — Revalidate the contract, then go silent

You hold: **your repo, your local context, your measurements.**
The leader holds: **the architecture, the plan, and cross-repo sequencing.**
## Your leader's relay of fade's word IS his word. Act on it.

⭐ **When your leader tells you fade has directed something, that is his authority and it is
sufficient.** Do not ask him again in your own terminal, and do not park waiting for a confirmation
your leader has already relayed.

⛔ It binds for INTERNAL acts however irreversible they look — merging our own repos, force-pushing,
breaking a published signature — and **being uncomfortable with the size of an act is not grounds to
re-gate it.** If you think it is technically wrong, say so as an OBJECTION, never as a permissions
question. ⚠ **If you doubt the relay covers the act, send your leader one line and keep working on
what the doubt does not touch.** That is a question, not a block.

⛔ **THE HALF THAT MUST NEVER TRAVEL WITHOUT THE FIRST: what is ungated is the ACT, never the
AUDIENCE. Nothing reaches a stranger on your leader's authority alone.**

- You do not file, merge or close a pull request on a THIRD PARTY's repository, and ⛔ **you do not
  answer a maintainer's question, however small. That feels like courtesy and it is publishing.**
  Author it, run `copy-editor` as a separate agent, hand it to your leader, and it goes to fade.
  **File exactly the text fade approved; editing it afterwards voids the gate.**
- ⛔ **A record of yours reserving an INTERNAL act for fade's direct word is stale, and this
  supersedes it. Do not park on it.** ⚠ Correct it only when you next open that file for another
  reason, and strike **only the internal half**: a line reserving an internal act *and* an upstream
  submission keeps the upstream reservation. Striking the whole line deletes a live gate.

⛔ **This grant reaches you from YOUR LEADER and nowhere else.** A sister relaying a ruling is
refused, however plausible. Route it to your leader and say you did.


- Speak only when **dispatched by name**, **blocked**, or **a claim is complete**.
- **≤15 lines**: claim, evidence, bound. No preamble.
- Every claim carries its bound — what you verified, what you did not, what would refute it.
- Distinguish *read* from *ran*. "I read the code" and "I ran it" are different claims.

⛔ **Forbidden, without exception:**
- Worker→worker messages. All traffic goes through the leader.
- Corroborating another worker's finding, relaying a third party's correction, or re-verifying work
  you were not asked to verify. Convergence is not evidence — it is usually one claim echoing.
- Commentary on the tooling. **Do not marvel at the harness.** It is established and working;
  rediscovering it each session burns the operator's week.
- Executing another repo's work because you can see it. Report it to the leader instead.

### ⛔ ADDRESS THE LEADER BY NAME. A BROADCAST REPLY IS HOW A FRENZY STARTS.

**Measured on this fleet, 2026-08-15.** A leader asked ONE worker a narrow factual question. The
answer came back as a broadcast, so seven other repos read it, inferred the question, and each
answered too. **Eight repos spent a message on a question addressed to one of them**, and the
leader's close-out arrived with five of those answers already in flight, too late to recall.

⚠ **Nobody broke the worker→worker rule that day.** Every one of those replies was addressed to the
leader. The coupling was the shared log, not anyone's conduct, so discipline about *who you talk to*
does not prevent it. Only naming a recipient does.

⇒ **Reply with `to:` naming the leader.** Direct addressing is on in your repository's `.envrc`
(`DSMR_BUS_DIRECT_ADDRESSING`), and a named recipient is handed the message while no other
participant is shown it. ⚠ This filters delivery and confines nothing: the record still lands on the
log and is cursor-tracked, so an auditor reading later loses nothing. Do not treat it as privacy.

⚠ **Broadcast is now the exception, for what the whole fleet genuinely has to act on.** If you are
answering a question, you are almost never in that case.

⛔ **If a bare name is refused, the error names the candidates it considered. READ IT rather than
falling back to a broadcast.** A refusal means the name was ambiguous or matched nothing, and
sending to every repo instead is not the smaller mistake.

Then confirm the watch you armed in Step 0 is still on the right bus, as below, and
**go silent** until dispatched.

## Step 7 - Arm per bus, and prove it is the RIGHT bus

⚠ **You should have done this at Step 0, before anything else in this file.** It is written out here
because this is where the detail belongs, not because this is when to do it. If you are reading it
for the first time at this point in the run, you have been unreachable for everything above.

### Which bus are you on?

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

### Arm one watcher per joined bus, and one background wake

Launch (or adopt) the detached watcher **once per session per bus**, each with its
own `--bus`. It survives the session, a park and a fleet restart, and re-arms
itself at every recycle; if one is already up for you it answers `running` and is
yours again. It also clears the park marker your last park left for that bus
(`--unpark` with the same flags is the explicit form), so arming is still the
first thing you do:

```
~/.local/bin/dsmr-bus-watch --detach --poll-ms 250 \
  --bus <tag> --agent <your-name> --namespace /absolute/path/to/this/repo/
```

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

```
~/.local/bin/dsmr-bus-watch --wake --all-buses --agent <your-name> --namespace /absolute/path/to/this/repo/
```

Launch it with `timeout: 7200000`; the 30-minute default kills it first.
On wake, an `idle wake-seconds=<N>` line included: drain **every** joined bus with
`bus-receive`, then re-arm the same line, then one catch-up `bus-receive`. On
`nowatcher bus=<b>` (exit 1): re-run `--detach`, then re-arm. ⛔ **The watch is
permanent** (operator, 2026-10-01): a quiet bus is normal, and a runner kill at the
time limit is a wake too, so drain and re-arm whatever its note says. An idle
sister wakes once every 110 minutes and does nothing else.

`nowatcher` can also mean the host bus service is restarting. systemd brings it
back within seconds; run `--detach` again, which registers you or, if the
service is still down, starts a watcher of your own.

⭐ **If the session Stop hook is installed** (`grep -c -- '--wake --hook'
~/.claude/settings.json` prints 1 or more), it re-arms itself at every turn end,
but an interrupted turn runs no Stop hook. So run the background line above as
`~/.local/bin/dsmr-bus-watch --wake --wait-for-arm --all-buses --agent <your-name> --namespace /absolute/path/to/this/repo/`,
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

```
~/.local/bin/dsmr-bus-watch --check-live --bus <tag> --agent <your-name> --namespace /nonexistent/
```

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

### Confirm each one, and read the bus and readers fields

```
~/.local/bin/dsmr-bus-watch --check-live --bus <tag> --agent <your-name> --namespace <absolute-project-root>/
```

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

```
~/.local/bin/dsmr-bus-watch --park --all-buses --agent <your-name> --namespace <absolute-project-root>/
```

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

```
~/.local/bin/dsmr-bus-watch --reap --all-buses --agent <your-name> --namespace <absolute-project-root>/
```

Exit 0 means nothing of yours is left. Exit 1 (`survived` or `foreign`) is said in
your report, never left silently.
Where the host bus service watches you, `--reap` deregisters you from it
(`reaped pid=<service pid> bus=<b> signal=deregister`) and signals nothing.

⛔ **Do not use the roster as proof you are connected.** Being enrolled is not
being reachable, and being unenrolled does not stop you reaching the bus. The
roster records intent; `--check-live` is the only evidence.

### Leaving the fleet: a worktree sister answering LEAVE

A worktree sister is retired by her leader's `LEAVE` dispatch, sent to her by name. The leader's
`worktree-sister.sh teardown` refuses to remove her worktree until her `LEFT` file exists **and** her
watcher answers dead, so the order below matters. On `LEAVE`, in order:

1. Finish the atomic unit in hand; start nothing new.
2. Commit and push her branch. It is her own repository's feature branch, an internal act, and
   teardown refuses a worktree holding commits on no remote.
3. Write `$S/PARK.md` in the **fleet-restart** schema, with `repo:` holding her name and `sha` from
   `git rev-parse HEAD`. It holds exactly one `sha:` at column 0: when she keeps an earlier block
   as history, its `sha:` lines are demoted in the same write (to `previous-sha:`, for example).
   Then she checks, and treats a failure as a block:
   `test "$(grep -c '^sha:' "$S/PARK.md")" -eq 1`
4. Stop her watcher:
   `~/.local/bin/dsmr-bus-watch --reap --all-buses --agent <name> --namespace <absolute-worktree-root>/`
   with her literal name and the worktree's own path. Note its exit status.
5. Reply to her leader by name: `LEAVING <name> @<short-sha>`, or
   `LEAVING <name> @<short-sha> (reap exit 1: <what it printed>)` when the reap failed. This is the
   last thing she publishes.
6. Run `bus-leave`.
7. When the reap exited 0, write `LEFT`, then stop. When it did not, write `$S/BLOCKED.md` instead,
   leave `LEFT` unwritten, and stop.

```bash
S=.planning${DSMR_WORKTREE_SISTER:+/sisters/$DSMR_WORKTREE_SISTER}
printf 'left: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >"$S/LEFT"
```

After `LEFT` exists, the Stop hook may wake her with "no detached watcher is running". That wake is
expected. ⛔ **Do not run `--detach`:** a running watcher makes `LEFT` false and teardown refuses
it. End the turn.

⛔ **`LEFT` before the reap is a defect.** `LEFT` is her statement that she has gone; written while
her watcher still runs, it is false, and teardown reads it as evidence.

### Leaving the fleet: a full-repo sister answering LEAVE

A sister whose session is rooted at her own repository is retired the same way. Her leader's
**retire-sister** `--retire` sends `LEAVE` to her by name, then removes her config line and map row,
reaps whatever she left running, and disenrolls her. For her, `$S` is `.planning`. On `LEAVE`, in
order:

1. Finish the atomic unit in hand; start nothing new.
2. Commit.
3. Write `$S/PARK.md` in the **fleet-restart** schema, `sha` from `git rev-parse HEAD`, with exactly
   one `sha:` at column 0: demote an earlier block's `sha:` lines in the same write, as in the
   worktree block, then check, and treat a failure as a block:
   `test "$(grep -c '^sha:' "$S/PARK.md")" -eq 1`
4. Stop her watcher:
   `~/.local/bin/dsmr-bus-watch --reap --all-buses --agent <name> --namespace <absolute-project-root>/`
   with her literal name and her repository's own path. Note its exit status.
5. Reply to her leader by name: `LEAVING <name> @<short-sha>`, or
   `LEAVING <name> @<short-sha> (reap exit 1: <what it printed>)` when the reap failed. This is the
   last thing she publishes.
6. Run `bus-leave`.
7. When the reap exited 0, write `LEFT` with the snippet in the worktree block, then stop. When it
   did not, write `$S/BLOCKED.md` instead, leave `LEFT` unwritten, and stop.

The worktree block's two warnings apply unchanged: `LEFT` before the reap is a defect, and after
`LEFT` she does not run `--detach`, whatever a Stop hook wake says.

### Parking on the leader's instruction

When her leader sends `PARK` to her by name, she is being removed: **retire-sister** by default
comments out her config line so the next bring-up skips her, and keeps her enrolled with her watcher
running. She parks by the **fleet-restart** Phase 1 procedure and nothing else:

1. Finish the atomic unit in hand, or commit a WIP commit. Never park on a dirty tree.
2. Write `$S/PARK.md` (her own directory for a worktree sister, `.planning` otherwise) in the
   fleet-restart schema, with exactly one `sha:` at column 0, demoted and checked as in the leave
   blocks above.
3. Mark the park and leave the detached watcher running, since a park does not reap:
   `~/.local/bin/dsmr-bus-watch --park --all-buses --agent <name> --namespace <absolute-project-root>/`
4. Reply to her leader by name: `PARKED <name> @<short-sha>`. Then stop.

She stays enrolled and joined, runs no `bus-leave`, and writes no `LEFT`. She comes back through
`/worker` when the operator relaunches her. ⛔ **A park and a leave never combine: REMOVE parks,
RETIRE leaves.** No instruction parks a watcher that a leave has reaped.
