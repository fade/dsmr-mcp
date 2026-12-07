---
name: retire-sister
description: "Take one sister out of a running fleet from the leader's terminal. By default this is REMOVE: ask her to park, comment her config line, and mark her watch parked on every bus, keeping her enrolled and her watcher running so /launch-sister brings her back cheaply. With --retire it is RETIRE: ask her to leave, reap whatever watcher remains, delete her config line and map row, disenroll her, and archive a worktree sister's records with her teardown. Use when the operator asks to remove or retire a sister from a running fleet, or types /retire-sister."
---

# /retire-sister

```
/retire-sister LEADER PATH [--retire]
```

- `LEADER` names the fleet, as for **launch-sister**.
- `PATH` is her repository, or a worktree sister's worktree, in any form `fleet-member.sh`
  accepts.
- With no flag this is **REMOVE**. `--retire` makes it **RETIRE**.

Every command runs from the leader's terminal. Nothing here restarts the leader or another sister.

## REMOVE and RETIRE are different acts

| | REMOVE (default) | RETIRE (`--retire`) |
|---|---|---|
| for | a sister who stops starting with the fleet and may come back | an identity going away for good |
| her session | parks, by the **fleet-restart** park procedure | leaves the bus on `LEAVE` |
| config line | commented (`#name`) | deleted |
| map row | kept: a disabled member is still a member of record | deleted |
| watcher | kept running, marked parked on every bus | reaped |
| bus roster | still enrolled | disenrolled |
| worktree sister | worktree and records kept | teardown archives her records |
| coming back | `/launch-sister LEADER PATH` | a new adoption |

⛔ **REMOVE never sends LEAVE, never reaps, and never disenrolls.** Those are RETIRE's acts. A
REMOVE that took any of them would turn her cheap return into a full bring-up and leave the roster
saying she has gone while she is still a member.

Neither procedure writes into her repository or her `.planning`. Her own session writes her park
record, her `LEFT` file and any `BLOCKED.md`; this procedure only reads them. The one exception is
a worktree sister's teardown under RETIRE: it removes her worktree checkout once every commit in it
is on a remote, keeps her branch, and moves her records to `sisters-retired` in the bucket.

## First: who she is, and whether she is running

1. `~/.local/bin/fleet-member.sh list LEADER` prints the fleet's `bus` (TAG) and each member with
   its state and path. Take her NAME and PATH's absolute spelling from it.
2. `AGENT` is the output of `direnv exec PATH printenv DSMR_BUS_AGENT`, or her directory name when
   that is empty. `ROOT` is PATH with a trailing `/`.
3. `direnv exec PATH printenv DSMR_WORKTREE_SISTER` prints a worktree sister's name; empty means a
   full-repo sister. For a worktree sister, MAIN is the parent of
   `git -C PATH rev-parse --path-format=absolute --git-common-dir`, the main checkout holding her
   registration (`sisters/<name>/WORKTREE` in its bucket).
4. Probe her:

   ```
   ~/.local/bin/dsmr-bus-watch --check-live --bus TAG --agent AGENT --namespace ROOT
   ```

   Read the fields as fields, never by position.
   - `live` with none of `parked=1`, `deaf=` or `verbs=absent`: she is **running**. Step 1 sends her
     the instruction.
   - `dead`, `stale`, or `parked=1`: she is **not running**. Say so with the line and skip Step 1.
   - `verbs=absent`: her session has no bus verbs, so it can neither read an instruction nor reply.
     Treat her as not running and say so.
   - `deaf=`: she cannot hear an instruction. Under REMOVE, treat her as not running and say so.
     Under RETIRE, stop and report: the operator types in her terminal, since she must commit and
     park before her watcher goes.

## REMOVE (the default)

### Step 1: ask her to park

When she is running, send `PARK` to her by name:

```
bus-publish {"message": "PARK", "to": "AGENT", "bus": "TAG"}
```

She parks by the **fleet-restart** park procedure (see **worker**, "Parking on the leader's
instruction"): a park record with exactly one `sha:` line, `--park --all-buses` with her watcher
left running, the reply `PARKED <name> @<short-sha>`, then she stops. Wait at most 10 minutes for
that reply, then confirm it from the file, not the message: the `PARK.md` in her `.planning` names
the sha `git -C PATH rev-parse HEAD` prints.

No reply within the bound: report it with her probe line and the output of
`~/.local/bin/sister-stall-check.sh PATH`, and stop. Going on would mark her watch parked under a
session that is still working; the operator decides.

When she is not running, say so and go on.

### Step 2: take her out of the launch list and park her watch

```
~/.local/bin/fleet-member.sh remove LEADER PATH
```

It comments her config line, marks her watch parked on every bus (`--park --all-buses` for her
identity), and probes the fleet's bus. It succeeds with one of two lines:

- `removed: <name> (config line commented, watch parked on <buses>)`: the probe read `live` with
  `parked=1` as a field. Other fields, such as `verbs=absent` or `deaf=`, may follow it.
- `removed: <name> (config line commented, no watcher was running)`: the park printed
  `none bus=*` and the probe read `dead` with no `parked=1`. Nothing was running to mark.

Any other answer exits 1. Her config line stays commented and her watch is not parked; the message
prints the park command to run by hand. Run it, confirm `parked=1`, and report both lines. It
refuses a sister whose line is not active (already removed, or not a member).

Report the `removed:` line. She stays enrolled and in the map, and her parked watcher raises no
deafness alarm while she is down. Tell the operator her tab can be closed. A worktree sister's
worktree and records stay where they are.

## RETIRE (`--retire`)

### Step 1: ask her to leave

When she is running, send `LEAVE` to her by name:

```
bus-publish {"message": "LEAVE", "to": "AGENT", "bus": "TAG"}
```

She answers by **worker**, "Leaving the fleet: a worktree sister answering LEAVE" or "Leaving the
fleet: a full-repo sister answering LEAVE": commit (a worktree sister also pushes her branch),
write her park record with exactly one `sha:` line, reap her own watcher on every bus, reply
`LEAVING <name> @<short-sha>`, run `bus-leave`, then write `LEFT`. Wait at most 15 minutes for the
reply, then read her `LEFT` file (a read only):

- full-repo sister: `test -s "$(readlink -f PATH/.planning)/LEFT"`
- worktree sister: `test -s "$(readlink -f MAIN/.planning)/sisters/<name>/LEFT"`, or
  `bash ~/.claude/skills/leader/worktree-sister-status.sh MAIN` reporting `left=yes`.

Stop and report when the reply carries a reap failure (`LEAVING <name> @<short-sha> (reap exit 1:
...)`), when a `BLOCKED <name>` line arrives instead, when no reply comes within the bound, or when
the reply came and `LEFT` did not. Her `BLOCKED.md` says what she needs.

When she is not running, say so and go on. Step 2 reaps any watcher she left behind; a worktree
sister's teardown will then refuse "has not left" (Step 4).

### Step 2: delete her config line and map row, reap what remains

```
~/.local/bin/fleet-member.sh retire LEADER PATH
```

It deletes her config line, active or commented, and her row in the fleet's map, then reaps her
watcher on every bus (`--reap --all-buses` for her identity). `reap <name> none bus=*` is the usual
answer, since she reaped her own on `LEAVE`; a `reaped` line means one remained and is now stopped.
Success ends:

```
retired: <name>; disenroll her on bus TAG (bus-roster, MCP) and close her tab
```

Any other reap answer (a watcher that survived, one under another owner, or none at all) exits 1
with the reap to run by hand. Stop and report it: never disenroll a sister whose watcher still runs.
It refuses a repository in neither the config nor the map. A worktree sister created with no fleet
config is in neither: report that refusal and go on to Step 3, since teardown checks her watcher
itself.

### Step 3: disenroll her

```
bus-roster {"action": "disenroll", "agent": "PATH/AGENT", "bus": "TAG"}
```

The full id is her repository path (a worktree sister's worktree path), a separator, then AGENT,
the same id **launch-sister** enrolls and a worktree sister enrolls herself under. `list` then shows
her departed.

### Step 4: a worktree sister's teardown

For a worktree sister only, from the leader's checkout (never from inside her worktree, which
teardown refuses):

```
~/.local/bin/worktree-sister.sh teardown --repo MAIN <name>
```

- It refuses while her watcher answers live, and `--force` never overrides that.
- Short of `--force`, it refuses when she has not left, when her park record does not hold exactly
  one `sha:` line naming the worktree's HEAD, when her `BLOCKED.md` is open, when the worktree
  holds uncommitted or untracked files, or when a commit is on no remote.
- Ignored files (build caches) do not refuse; a note lists what removal deletes.
- `--force` only on the operator's direction, or for a sister whose session is gone.

It prints `removed`, `branch ... (kept)`, `archived` with her records' new place under
`sisters-retired`, and the title of the tab to close. Its config line reads `held no line`,
because Step 2 already deleted it.

### Report

The `retired:` line, the disenroll answer, the teardown lines for a worktree sister, and which tab
the operator closes.

## Stops

- A classifier or hook denial stops the run. Report the refused call and quote the refusal; never
  produce the same effect by another route.
- This procedure never re-roots the session and runs no bus verb under any identity but the
  leader's.
- `~/.local/bin/fleet-member.sh check LEADER` afterwards compares the config, the map and the
  host's registrations for the fleet.

## Quick reference

| | REMOVE | RETIRE |
|---|---|---|
| running | `PARK` by name, wait 10 minutes for `PARKED`, read `PARK.md` | `LEAVE` by name, wait 15 minutes for `LEAVING`, read `LEFT` |
| not running | say so, go on | say so, go on |
| then | `fleet-member.sh remove LEADER PATH` | `fleet-member.sh retire LEADER PATH` |
| success | `removed:` (parked=1, or no watcher was running) | `retired:` (reap `none` or `reaped`) |
| roster | untouched | `bus-roster` disenroll |
| worktree sister | untouched | `worktree-sister.sh teardown --repo MAIN <name>` |
