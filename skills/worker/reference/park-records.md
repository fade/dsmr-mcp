# Park records: the worker

Text moved verbatim from SKILL.md. Read it when a step there points here.

## From SKILL.md: A worktree sister keeps her records in her own directory

A **worktree sister** runs in a git worktree under lisp-scratch that `worktree-sister.sh create`
made for one branch. Her `.envrc` sets `DSMR_WORKTREE_SISTER=<name>`, and her bus name is that same
`<name>`. Her `.planning` resolves to her **own view** of the bucket, `sisters/<name>` inside it:
a symlink to every shared top-level entry, plus her own real `PARK*`, `BLOCKED*`,
`CURRENT-CONTEXT*` and `LEFT` files. A park, block or context write at the top of `.planning` lands
in her view and never in the leader's copy.

Every snippet in this file that reads or writes a park, block or `LEFT` file starts with this line:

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

`REGISTRATION-MISMATCH` (including a missing `WORKTREE`) ⇒ **STOP.** The variable came from another
tree, or the registration is stale, and every path below would point at someone else's records.
Your own `BLOCKED.md` cannot be located, so the bus is the only channel, exactly as in
"When you cannot write your own `BLOCKED.md`" below:

⛔ **Mismatch ⇒ STOP. Report it and do no work.** That check is the only thing separating a correct
resume from a silent divergence.

⚠ **DIAGNOSE THE FIELD BEFORE COMPARING IT.** `git rev-parse HEAD` returns 40 characters. A parked
`sha` of any other length can never match, so a comparison alone reports a **FALSE DIVERGENCE** and
halts a repo that parked perfectly cleanly, inverting the one signal this protocol exists to provide.

⇒ **A short sha is a FORMAT DEFECT, not a divergence.** Say which one you found; they call for
opposite responses. Repair the field from `git rev-parse HEAD` and continue.

**Writing it, so there is nothing to remember:** derive the field with `git rev-parse HEAD` and read
it back from the file afterwards to confirm what landed. ⛔ Never expand or retype a short sha you
have seen quoted, and never copy one out of a merge confirmation. ⚠ **This has happened to an agent
whose park was otherwise exemplary** -- content-verified guard, cold gate with a proven red, archive
with a fired control. **Care did not prevent it and more emphasis here will not either**, which is
why the check above exists rather than another sentence telling you to be careful.

No `PARK.md`? Say so plainly — do not reconstruct one from memory and present it as state.

## From SKILL.md: ⛔ FIRST, CHECK ANY PR YOUR RECORD CALLS OPEN. Before you trust the rest of the file.

If `PARK.md` records an open PR, **query its real state now**, before believing anything else in the
file. If it merged or closed while you were down, `sha`, `branch` and `open_prs` are all false and so
is every sentence making a claim about them.

⚠ **This is nobody's lapse and you cannot prevent it from your side.** A PR is frequently merged
**from outside your session**, by a leader or by the operator, and nothing in your repo can know. The
rule that the mover updates the record in the same act is correct and does not apply, because the
mover is not you. Reconcile, then continue.

## From SKILL.md: ⛔ OPENING A PR: RECORD IT, THEN WATCH ITS FATE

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

## From SKILL.md: Leaving the fleet: a worktree sister answering LEAVE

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

After `LEFT` exists, the Stop hook may wake her with "no detached watcher is running". That wake is
expected. ⛔ **Do not run `--detach`:** a running watcher makes `LEFT` false and teardown refuses
it. End the turn.

⛔ **`LEFT` before the reap is a defect.** `LEFT` is her statement that she has gone; written while
her watcher still runs, it is false, and teardown reads it as evidence.

## From SKILL.md: Leaving the fleet: a full-repo sister answering LEAVE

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

## From SKILL.md: Parking on the leader's instruction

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
