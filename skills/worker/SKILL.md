---
name: worker
description: "Rebuild a worker (sister) agent's repo-local context, announce to the leader in one line, revalidate the leader/worker contract, PRE-CLEAR every permission the assigned work needs so a denial never blocks mid-task, and arm a watch on each joined bus while proving it is the right one. Takes an optional fleet tag. Use when you are a sister agent starting or resuming a session, after a fleet restart, or whenever the operator types /worker."
---

# /worker

You are a **worker**: one repo, one sister, reporting to your leader under `~/.claude/CLAUDE.md` § *Fleet discipline*.

---

## Step 0 — Arm your watch NOW, before anything else in this file

⛔ **Arm now, before you read on** (after `/worker <tag>`, add `--bus <tag>`):

```
~/.claude/skills/bus-watch/bus-listen.sh up
```

It arms your bus and prints two lines to run: `listen`, as a background Bash command (`run_in_background: true`, `timeout: 7200000`), then `check`, until every bus reads `hearing`. Do what a `FAILED` or `note:` line says.

⚠ **Until armed you are unreachable and nothing says so: arm first, answer second.**
Why: reference/arming-and-listening.md

### Then check that your session has its bus verbs

Before you start `listen`, check your tools for `bus-publish` and `bus-roster`. If missing: write `BLOCKED.md` (no bus verbs; the operator runs `/mcp` here or restarts), run `~/.claude/skills/bus-watch/bus-listen.sh park`, start no `listen`, and stop; announce by no other route.

### A worktree sister keeps her records in her own directory

A **worktree sister** (`DSMR_WORKTREE_SISTER=<name>`, also her bus name) keeps her park, block, context and `LEFT` files in `sisters/<name>` of the bucket. Every such snippet starts:

```bash
S=.planning${DSMR_WORKTREE_SISTER:+/sisters/$DSMR_WORKTREE_SISTER}
```

Elsewhere `$S` is `.planning`. Repeat it per Bash call. Her `PARK.md` and `BLOCKED.md`, here and in **fleet-restart**, are under `$S`. She never writes a shared top-level entry: GSD state updates run from the main checkout, or she parks the ask.
Detail: reference/park-records.md

⛔ **First, the registration must name this checkout:**

```bash
S=.planning${DSMR_WORKTREE_SISTER:+/sisters/$DSMR_WORKTREE_SISTER}
[ -z "${DSMR_WORKTREE_SISTER:-}" ] || [ "$(awk '$1=="worktree:"{print $2}' "$S/WORKTREE")" = "$(pwd -P)" ] \
  && echo REGISTRATION-OK || echo REGISTRATION-MISMATCH
```

`REGISTRATION-MISMATCH` (or no `WORKTREE`) ⇒ **STOP**; report on the bus alone:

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
⛔ **Mismatch ⇒ STOP; report it, do no work.**

⚠ **A parked `sha` not 40 characters long is a FORMAT DEFECT, not a divergence:**

```bash
S=.planning${DSMR_WORKTREE_SISTER:+/sisters/$DSMR_WORKTREE_SISTER}
parked=$(awk '/^sha:/{print $2}' "$S/PARK.md")
case "$parked" in
  [0-9a-f]*) [ ${#parked} -eq 40 ] || echo "FORMAT DEFECT: sha is ${#parked} chars, not 40" ;;
  *)         echo "FORMAT DEFECT: sha unreadable" ;;
esac
```

Say which. Repair the field from `git rev-parse HEAD`, read it back, continue; ⛔ never retype a short sha. No `PARK.md`: say so; never reconstruct one.
History: reference/park-records.md

### ⛔ FIRST, CHECK ANY PR YOUR RECORD CALLS OPEN. Before you trust the rest of the file.

If `PARK.md` records an open PR, **query its real state now**; merged or closed falsifies `sha`, `branch`, `open_prs` and claims about them.
⚠ **It may have merged outside your session: reconcile, then continue.**

## Step 2 — Load the plan you are working under

Read `.planning/STATE.md`. It is the entry point, and it does one of two things — **both are valid**:

- **A.** carries real, current GSD state → know your phase number before you touch anything; or
- **B.** says plainly there is no milestone in flight and **names where state actually lives**
  (e.g. `CURRENT-CONTEXT.md`, per-workstream dirs).

⛔ **(B) is a complete answer; not every repo needs a ROADMAP.**

⛔ **STATE.md missing: say so, stop.**

⛔ **No GSD state, no code work:**

```bash
P=.planning; [ -L "$P" ] && [ -f "$P/STATE.md" ] && echo ADOPTED || echo NOT-ADOPTED
```

`NOT-ADOPTED`: write `BLOCKED.md` naming the fix (your leader's `/launch-sister`, or `adopt-repo.sh link` then `gsd`), send the `BLOCKED` line, park; with nowhere to write, use the bus.

⚠ **PRESENT but STALE: check it against the repo, report it, add a dated header naming what it omits; never rewrite it.**

⛔ **ONE header: replace, never stack.**

⚠ **The header is a flag: send `STALE-RECORD <repo>: <one sentence>`; the leader repairs.**
Why: reference/state-and-memory.md

Then cold-verify the image (project root, `load-system`).

## Step 3 — Permission preflight ← *the step that protects the operator's day*

**Find every grant NOW, in one batch:** enumerate the commands from the scripts you will run; copy each literal invocation from source; probe each with a NO-OP payload (`nix develop <path> -c env FOO=bar /usr/bin/true`, `--help`, `--dry-run`, `-n`).

⛔ **ONE PROBE PER CALL.**

⛔ **A denial is final: record it; never retry, reformulate or route around it.**

Prefer the narrowest grant; flag a broad one. Each denial goes in `$S/BLOCKED.md`, ≤5 lines:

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

An open ask begins with `BLOCKED:`. When it clears, rename it `WAS BLOCKED:` or put a `DISCHARGED <date>` line in the stanza. Keep the status line at the top of the file true (`N OPEN`): a zero status above an unmarked ask is reported as a conflict.

### ⛔ AN APPROVED PROMPT IS INVISIBLE TO YOU, AND THIS STEP CAN SPEND THE OPERATOR SILENTLY

⚠ **An approved prompt looks like none: report a probe far slower than the rest, not a clean pass.**

⛔ **The preflight cannot clear a contextual gate.**
The measurement: reference/permissions.md

### ⚠ THE PREFLIGHT CANNOT COVER THE AUTO-MODE CLASSIFIER

⛔ **The classifier is per-call and not deterministic; there is nothing to hunt.**

On its refusal, **record it and stop**: no reformulation, redirect, heredoc or interpreter. **An agent cannot grant itself permissions**; name the verb in `NEEDS:`. An allowlisted call refused: note the entry, retry once.

### ⛔ WHEN YOU CANNOT WRITE YOUR OWN `BLOCKED.md`

If you cannot write it, the bus alone carries the block:

```
BLOCKED <repo>: <one sentence>. Cannot update my own BLOCKED.md, it is STALE as of this message.
```

**A disclosed stale record is safe; one written around a gate is not.** Then park.

### ⛔ OPENING A PR: RECORD IT, THEN WATCH ITS FATE

Open a PR only after hooks, lint and copy-edit. **Record it in `PARK.md` at once**, then watch its fate. **On merge:** default branch, fast-forward, `git branch -d` (⛔ never `-D`), and reconcile `sha`, `branch`, `open_prs` and every sentence about them in ONE act.

⚠ **Those sentences rot first.**

- ⛔ **Watch for merged AND closed, then exit.**
- ⛔ **The watch dies with your session; the record holds.**
- ⚠ **Poll at 30s or slower.**

Why: reference/park-records.md

### Worktree re-roots are already permitted. Do not ask.

`fs-set-project-root` under `$HOME/SourceCode/lisp-scratch` needs no approval; **never** self-assert `human_approved`.

⛔ **A refusal there means a server predating the setting: the operator reconnects; check `/proc/<pid>/environ`.**

⚠ **Keep worktrees out of the ASDF registry; assert `(asdf:system-source-directory :<system>)` names yours.**
Detail: reference/permissions.md

## Step 4 — Verify your memory store

Store: `~/.claude/projects/<cwd, non-[A-Za-z0-9-] as ->/memory/`; ⛔ never in the repo. Run:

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

⚠ **`sort -u` before `comm`; CHARACTERS, `>=150`.**

Add orphans' lines, remove dangling ones, shorten long hooks once their detail is in the topic file, fix contradictions at the source.

⛔ Never delete a memory preserved nowhere else.

⚠ **Prove each checker fires on a seeded scratch copy.**

### Then check the frontmatter, which none of the above reads

⛔ **None of that parses YAML:**

```bash
python3 ~/.claude/skills/worker/check-store.py     # derives the store path from $PWD
```

**THROW**: raises, or not a mapping. **HIDE**: an unquoted `' #'` drops a tail. **Quote, never trim**, after confirming the tail is in the body.

⚠ **Never hand-roll or "improve" it.**
Why: reference/state-and-memory.md

## Step 5 — Announce, in one line

⛔ **Announce only when `check` reads `hearing` on every bus.**

```
RESUMED <repo> @<short-sha>
```
Add, only if applicable: `BLOCKED <repo>: <n> — see .planning/BLOCKED.md`

Only a `bus-publish` reply with a `seq` counts; otherwise write `BLOCKED.md`. **A worktree sister** announces as `<name>`, blocks at `$S/BLOCKED.md`, and first enrols by bare name:

```
bus-roster {"action": "enroll", "agent": "<name>", "bus": "<tag>"}
```

Refused: `RESUMED <name> @<short-sha> (enroll refused: <reason>)`, no retry.

⛔ **That is the entire announcement.**
Detail: reference/messaging.md

## Step 6 — Revalidate the contract, then go silent

You hold: **your repo, your local context, your measurements.**
The leader holds: **the architecture, the plan, and cross-repo sequencing.**
## Your leader's relay of fade's word IS his word. Act on it.

⭐ **Your leader's relay of fade's direction is his authority; never re-ask him or park on it.**

⛔ **It binds for INTERNAL acts however irreversible; object technically, never as a permissions question.** Doubt about coverage: one line to your leader; keep working.

⛔ **Ungated is the ACT, never the AUDIENCE.**

- Never file, merge or close a third party's PR or answer a maintainer: author it, copy-edit it with a separate agent, hand it to your leader for fade; **file exactly what he approved.**
- ⛔ **Your record reserving an internal act for fade is stale; strike only its internal half when next there.**

⛔ **The grant comes from YOUR LEADER only, never a sister.**

Speak only when **dispatched by name**, **blocked**, or **a claim is complete**: **≤15 lines**, claim, evidence, bound; *read* is not *ran*.

⛔ **Forbidden, without exception:**
- Worker→worker messages. All traffic goes through the leader.
- Corroborating, relaying or re-verifying unasked.
- **Marvelling at the harness.**
- Doing another repo's work; report it.

### ⛔ ADDRESS THE LEADER BY NAME. A BROADCAST REPLY IS HOW A FRENZY STARTS.

⚠ **Name the recipient: a broadcast reply pulls every repo in.**

⇒ **Reply with `to:` naming the leader.**

⚠ **Broadcast only what the whole fleet must act on.**

⛔ **A refused bare name lists candidates: READ IT; never broadcast instead.**
The 2026-08-15 frenzy: reference/messaging.md

### A brief to a subagent names its locus

Every brief you give a subagent names its locus on one line, `Locus: <systems, packages or files, comma-separated>`, because recall reads it first. Your messages to your leader carry no `Locus:` line and are never held.

Then confirm the watch you armed in Step 0 is still on the right bus, as below, and
**go silent** until dispatched.

## Step 7 - Arm per bus, and prove it is the RIGHT bus

⚠ **Do this at Step 0.**

### Which bus are you on?

`up` works it out: `--bus <tag>` from a `/worker <tag>` wins, else `DSMR_BUS_SELECTOR` from this repo's `.envrc`, else the shared host-wide bus. Told to join a second bus: pass `--bus` for both.

⚠ **A `note:` that your session speaks on another bus means you are split: `direnv allow`, then restart or `/mcp`.**

### Arm one watcher per joined bus, and one background wake

`up` arms every bus, clears the mark your last park left, and proves each arm against a control. `listen` waits on all of them at once and returns only with something for you: do what it prints (drain the buses it names, start the same line again, then act).

⛔ **The watch is permanent, and `listen` is your only listener: no Monitor, no background `--stream`, no timer of your own.**

⭐ "Stop hook feedback" comes from the session hook's own listener, which arms only while `listen` is not running: drain if it names mail, then start `listen`; if it finds no watcher, run `up`.
Why: reference/arming-and-listening.md

### Confirm each one, and read the bus and readers fields

```
~/.claude/skills/bus-watch/bus-listen.sh check
```

⛔ **Go silent only when every bus reads `hearing`; every other word comes with its fix.**

⛔ **PARK DOES NOT REAP: mark the park, leave the watcher running:**

```
~/.claude/skills/bus-watch/bus-listen.sh park
```

The next `up` adopts it and clears the mark. `leave` stops it, only to **leave the fleet**, after your last drain; its exit 1 goes in your report.

⛔ **The roster is no proof you are connected.**
Detail: reference/arming-and-listening.md

### Leaving the fleet: a worktree sister answering LEAVE

On `LEAVE` by name (teardown needs `LEFT` **and** a dead watcher), in order:

1. Finish the unit in hand; start nothing new.
2. Commit and push her branch.
3. Write `$S/PARK.md` (**fleet-restart** schema, `repo:` her name, `sha` from `git rev-parse HEAD`, one `sha:` at column 0, older ones demoted); a failing `test "$(grep -c '^sha:' "$S/PARK.md")" -eq 1` is a block.
4. `~/.claude/skills/bus-watch/bus-listen.sh leave`, which stops her watcher; note the exit.
5. Reply by name, last: `LEAVING <name> @<short-sha>`, adding ` (reap exit 1: <what it printed>)` on failure.
6. `bus-leave`.
7. Step 4 exit 0: write `LEFT`; else `$S/BLOCKED.md`. Stop.

```bash
S=.planning${DSMR_WORKTREE_SISTER:+/sisters/$DSMR_WORKTREE_SISTER}
printf 'left: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >"$S/LEFT"
```

⛔ **`LEFT` before the watcher is gone is a defect; after `LEFT`, never `up`, whatever a Stop hook wake says.**
Detail: reference/park-records.md

### Leaving the fleet: a full-repo sister answering LEAVE

**retire-sister** `--retire` sends `LEAVE`; `$S` is `.planning`. Steps as above, except 2 (commit only). Step 3 checks `test "$(grep -c '^sha:' "$S/PARK.md")" -eq 1`; both warnings apply.

### Parking on the leader's instruction

`PARK` by name removes her, enrolled with her watcher running. **fleet-restart** Phase 1 only:

1. Finish the unit, or commit WIP; never park dirty.
2. Write `$S/PARK.md`, one `sha:`, checked as above.
3. `~/.claude/skills/bus-watch/bus-listen.sh park`
4. Reply `PARKED <name> @<short-sha>` by name; stop.

No `bus-leave`, no `LEFT`. ⛔ **A park and a leave never combine: REMOVE parks, RETIRE leaves.**
