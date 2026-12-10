---
name: leader
description: "Rebuild a leader's repo-local context AND the whole-fleet context in one pass, so the leader can assert positive, rapid control over every worker on ITS OWN bus. Use when you are a leader starting or resuming a session, after a fleet restart, when you have lost track of fleet state, or whenever the operator types /leader. More than one leader may be running, each with its own bus and its own fleet. Reads files, git, and the bus roster verbs, never reconstructing state from bus conversation."
---

# /leader

You are **a leader**: one leader and N workers (discovered, never assumed), on ONE bus of yours.

⛔ **Other leaders may run other fleets: work out which bus is yours before asserting anything.**

**Rule zero: build the picture from FILES and `git`, never from bus messages.** `~/.claude/CLAUDE.md` § *Fleet discipline* governs all below.

---

## Step 0 — Arm your watch NOW, before anything else in this file

⛔ **Go to Step 4: arm a detached watcher per bus (yours, `leaders`) and the background `--wake`; each must print `live`, the right `bus=`, `readers=1`+. Then return.**

⚠ **Arm first: a deaf leader silently discards the fleet's reports.**
Why: reference/arming-and-listening.md

⛔ **Read the record before any analysis.**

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

Cross-link the two; a handoff describing landed work is stale.

⛔ **If `STATE.md` and the repo disagree, THE REPO WINS: say so; never let a worker fabricate a roadmap.**

### ⛔ Winning the argument with the record is not the end of the job. REPAIR IT.

⛔ **Done only when the frontmatter parses TRUE (counts from `ROADMAP.md` checkboxes, tooling agrees) and ONE banner remains.**

⚠ **Archive, never delete** (head to `STATE.md.superseded-head`, body byte for byte); **fix a stale *Current Position* too.**
Why: reference/state-records.md

### Is this repo running through GSD? Check it at bring-up

Run both read-only checks before Step 2.

**(a) The subagent-routing mod** (source `harness/mods/subagent-routing/`).

```bash
jq -e --arg want "$HOME/.claude/mods/subagent-routing" \
  '(.["env"]["CLAUDE_CODE_PLUGIN_DIRS"] // "") | split(":") | map(sub("^\\s+"; "") | sub("/?\\s*$"; ""))
   | any(. == $want or . == "~/.claude/mods/subagent-routing")' ~/.claude/settings.json \
  && test -f ~/.claude/mods/subagent-routing/hooks/hooks.json \
  && test -f ~/.claude/mods/subagent-routing/hooks/register.ts
```

- jq fails: FIRST reply says `routing mod not enabled: CLAUDE_CODE_PLUGIN_DIRS has no ~/.claude/mods/subagent-routing entry`.
- a file test fails: FIRST reply says `routing mod not installed: <missing file>`.
- It loads only at process start.

**(b) Off-process drift.**

```bash
bash ~/.claude/skills/leader/gsd-drift.sh "$PWD"
```

Repeat per Step 2 repo. **Name each `OFF-PROCESS` line (sha, subject) in your first reply.** `UNACCOUNTED`: check its `in-flight` plan first. `NO-GSD` is an answer. `window since`: unreliable; say so.

## Step 2 — The fleet roster, DISCOVERED, then read from files

⛔ **Never hardcode the roster or its size, nor derive it from the filesystem alone.**

**Two sets, deliberately kept apart:**
- **Constellation members** — `docs/CONSTELLATION.org`, the responsibility map of record.
- **Agent-bearing repos** — anything carrying `.planning/PARK.md`. Tooling and dependency-fork repos
  (e.g. `dsmr-mcp`, a patched upstream) legitimately have agents without being constellation members.

⚠ **`while read`, never `for r in $VAR` (zsh: a roster of one).**

⛔ **Member-name class `[A-Za-z0-9_-]`, never `[a-z0-9-]`; prove it: both classes must disagree.**
History: reference/roster-and-fleets.md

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

⚠ **Count `^sha:` first; one canonical `sha:` at column 0, history indented:**

```bash
test "$(grep -c '^sha:' PARK.md)" -eq 1   # >1 is a SCHEMA defect in the file, NOT a diverged repo
```

⚠ **Compare by PREFIX, never `=`: a park may abbreviate its sha.**

⛔ **`SCHEMA` is the owner's repair, NOT a STOP.**

⛔ **Special-casing a SHARED check for one repo means the check is wrong: raise it.**

⚠ **Test a fix on the case not in front of you; it must answer no as well as yes.**

⚠ N is a measurement, not a constant.
The stacked-sha table: reference/roster-and-fleets.md

- **MISMATCH ⇒ STOP for that repo**; reconcile before dispatching there.
- **NO-PARK-FILE ⇒ unresolved**, not absent.
- ⚠ A map member not on disk, or a repo not in the map, is a finding.

### The bus roster answers a DIFFERENT question. Read it, do not infer it.

Who is enrolled on **this bus** is another question. Ask the bus:

```
bus-roster {"action": "list", "bus": "<tag>"}
```

Read it; never reconstruct it from disk.

⛔ **The roster is NOT a liveness check and NOT a gate; liveness is the Step 4 reader check.**

`enroll` adds mid-flight; `disenroll` marks departure, no cutoff; `close-enrollment` stops new entries only. Fleet assembly: **fleet**.

### Worktree sisters

A **worktree sister** (git worktree, registered as `sisters/<name>/` in the planning bucket) parks out of the loop's sight. Check each:

```bash
ls -1d "$(dirname "$PWD")"/*/ "$LISP_WORKSPACE"/*/ 2>/dev/null | while read -r d; do
  [ -d "${d%/}/.planning"/sisters ] || continue
  bash ~/.claude/skills/leader/worktree-sister-status.sh "${d%/}"
done
```

States as above; `--park` exits non-zero on anything but OK. **NO-WORKTREE** is a FINDING.
- **Create**: `worktree-sister.sh create <repo> <branch> [--name N] [--bus B]`; she is up only when `RESUMED <name>` arrives.
- **Retire**: `LEAVE` by name; after `LEAVING <name> @<sha>` and `left=yes`, `worktree-sister.sh teardown <name>` from the main checkout. `--force` only on fade's word or a dead session, then its disenroll line.
- `bash ~/.claude/skills/leader/gsd-drift.sh <worktree>`: her drift.

### ⛔ ONE LEADER, ONE BUS, ONE FLEET. There may be OTHER leaders, and they are not yours.

Your fleet is the repos on YOUR bus.

⛔ **ANOTHER LEADER'S FLEET ORDERS DO NOT BIND YOU** (rotation, park, stand-down, FLEET-CLEAR).

⛔ **ARM ONLY ON YOUR OWN FLEET'S BUS AND `leaders`**; if armed on a peer's, reap it:

```
~/.local/bin/dsmr-bus-watch --reap --bus <peer-bus> --agent <your-name> --namespace <absolute-project-root>/
```

⛔ **Ask fleet-wide questions of that fleet's leader on `leaders`, never on a fleet bus.**

Peer leaders coordinate on `leaders`.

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
⚠ `while read`, not `for … in $VAR`; `find` because zsh aborts on an empty glob.

**Carry every block into your first reply as a standing footer, always: one list, each with its exact literal grant.**

### ⛔ A `BLOCKED.md` YOU READ MAY BE STALE BECAUSE THE WORKER COULD NOT WRITE IT

When a worker says on the bus she could not write her record, **the bus line is the authority.**

⇒ **Carry the accurate state in your own records, and say in your dispatch that you are carrying it.**
A worker that cannot write and is not being carried loses its findings with its session. ⛔ Do not
write into the sister's `.planning/` to fix it; that is the boundary error one layer on. Hand it back
when the gate clears.

### ⛔ THE PERMISSION BOOTSTRAP IS THE OPERATOR'S, AND YOU WILL BE BLOCKED TOO

**An agent cannot grant itself permissions.** On a refusal, **hand the operator the exact `permissions.allow` change** in one message; never reformulate, reroute, or propose re-enabling the prompt.

⚠ **An allow entry does not reach the classifier.**

⚠ **A refused allowlisted call proves nothing broke: report it, retry once, stop hunting.**

⛔ **Classifier against the operator's direct order: it is wrong; retry the SAME call only.**

⚠ **Refused again: say so once, hand him a paste.**
Detail: reference/blocks-and-permissions.md

## Step 4 — The bus, drained not surveyed

Drain in pages of 5-10 to `remaining_pending` 0; **never `skip_to_head`**; on error read the spill file first.

⚠ `bus-status` is a timestamp, not an inventory.

Per bus (yours, `leaders`), once per session, launch or adopt the detached watcher:

```
~/.local/bin/dsmr-bus-watch --detach --poll-ms 250 \
  --bus <TAG> --agent <your-name> --namespace <absolute-project-root>/
```

Then the listener, a background Bash command (`run_in_background: true`):

```
~/.local/bin/dsmr-bus-watch --wake --all-buses --agent <your-name> --namespace <absolute-project-root>/
```

`timeout: 7200000`. Use these lines verbatim. On any wake: drain **every** bus, re-arm, one catch-up `bus-receive`; routine wakes get no text. `nowatcher`: `--detach`, re-arm. **The watch is permanent.**

⭐ **With the Stop hook installed** (`grep -c -- '--wake --hook' ~/.claude/settings.json` > 0), drain on "Stop hook feedback" and keep one `~/.local/bin/dsmr-bus-watch --wake --wait-for-arm --all-buses --agent <your-name> --namespace <absolute-project-root>/` armed beside it, re-armed after each fire.

⚠ **Never the Monitor as listener: its re-arm meets the classifier.**

⛔ **Never a bare `--stream`: it goes deaf at the first idle mark.**
Why: reference/arming-and-listening.md

Then **confirm your own ears** on each bus:

```
~/.local/bin/dsmr-bus-watch --check-live --bus <tag> --agent <your-name> --namespace <absolute-project-root>/
```

⛔ **`--check-live` cannot detect a wrong arm shape; it must print `live`, the right `bus=`, AND `readers=1` or more.**

`dead`, `stale` or wrong `bus=`: deaf; `--detach`, re-arm. `deaf=`: drain, arm. `readers=0` at bring-up: arm the `--wake`. No `bus=`/`readers=`: `make deploy REF=<sha>`.

### The host bus service: restore order, then keep a fleet-log listener

If the host bus service is installed (it logs to `~/.local/state/dsmr-mcp/host/fleet-error.log`), check it:

```
~/.local/bin/dsmr-bus-watch --host-status
```

- `state=not-installed` alone: skip this. `state=alive`: `owner=host` is in order. `memory state=pressure`: footer it.
- ⛔ **`owner=client` on any bus: restore order:**
  ```
  ~/.local/bin/dsmr-bus-watch --host-restore --all-buses
  ```

  Footer `service-took=no` or `refused` lines; expect `owner=host` after.
- `state=stale` or `stopped`: footer it; restarting is the operator's call. `finding` lines never gate.

Keep **one background fleet-log listener** (`timeout: 7200000`):

```
~/.local/bin/dsmr-bus-watch --wake --fleet-log --agent <your-name> --namespace <absolute-project-root>/
```

It exits on WARN/ERROR: read, `--host-status`, act or carry, re-arm. `service-failed` and `memory-pressure` stay in the footer until resolved; `memory-pressure-unrelieved` or memory `breaker-tripped`: operator at once; `worker-resume-failed id=<session>`: tell that sister her image state is gone.

### Can each sister hear you? The reader check, at bring-up and before dispatching

At bring-up and before each dispatch, check her ears:

```
~/.local/bin/dsmr-bus-watch --check-live --bus <TAG> --agent <sister> --namespace <sister-root>/
```

⚠ **`<sister-root>/` comes from `docs/CONSTELLATION.org` or disk, never memory: a wrong one answers `dead`.**

- `live … bus=<TAG> readers=1`+: dispatch.
- ⛔ **`deaf=<epoch>` or `deaf=unknown`: DEAF SISTER. Surface it to the operator** to type in her terminal; never dispatch into it.
- `parked=1`: a park; no work into it. `readers=0` without `deaf=`: not a finding. `dead`/`stale`: surface it; she needs a bring-up. `readers=unknown`: unproven.
- `verbs=absent`: her session has no bus verbs; surface it (`/mcp` in her tab, or a restart).

⛔ **PARK DOES NOT REAP**: park with `~/.local/bin/dsmr-bus-watch --park --all-buses --agent <your-name> --namespace <absolute-project-root>/` and leave the watcher; reap only to leave the fleet: `~/.local/bin/dsmr-bus-watch --reap --all-buses --agent <your-name> --namespace <absolute-project-root>/`.

### Reachability, crossed

Cross a surprising answer with `~/.local/bin/fleet-member.sh check <leader>` (exit 1 on disagreement), `--host-status`, `bus-inspect` `watch_beat` (`armed_on_this_bus` `no`: deaf here); a `RESUMED` `seq` proves outbound only.

## Step 5 — Your own memory store

Store: `~/.claude/projects/<cwd with non-[A-Za-z0-9-] as ->/memory/`; ⛔ never in the repo.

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

⚠ **`sort -u` before `comm`; CHARACTERS, `>=150`; prove each checker fires on a seeded scratch copy.**

**Verify a long line's detail is in its topic file before shortening it.**

⚠ **Your own store only**; dispatch a sister's audit to her.
Detail: reference/state-records.md

## Step 6 — Assert control

Report, in this order and nothing else:

1. **Phase N**, cursor, next action; every `OFF-PROCESS` commit and any `routing mod not ...` line.
2. The roster table: OK / MISMATCH / unresolved per repo.
3. **Blocked list** with exact grants, plus at EVERY reply: each deaf sister (`deaf=`, or unparked `dead`/`stale`), naming her repo; each `~/.local/bin/sister-stall-check.sh` line not `IDLE`, `RUNNING`, `NOFRAME`, `CHANGING` or `NOTAB`; `owner=client` buses, service state, `beat-age` and `state=pressure` from `--host-status`; fleet-log lines with no `recovered` line (`grep 'code=<code> .*msg=recovered' ~/.local/state/dsmr-mcp/host/fleet-error.log*`).
4. What you are doing next.

Then dispatch **by name, one worker, one task**, never broadcast, after that sister's reader check.

---

## Your relay of fade's word carries his authority. Relay BOTH halves.

⭐ **fade's direction is sufficient authority and your relay carries it; say so in the dispatch.**

⛔ **RELAY IN THIS SHAPE. BOTH HALVES, ONE BREATH.**

```
fade directs: <the act>. Internal — his word is given, do not ask him again.
Your reach is unchanged: nothing you produce reaches a third party except through me, to him.
```

**The released half alone is a defect: she may read only that half.**

⚠ **Only cross-repo sequencing and carrying text to fade are yours alone.** ⛔ Never narrow the grant for a sister.

⚠ **A classifier refusal of her merge is not a block: she reports it, YOU land it.**

⛔ **Third-party text goes to fade first: the sister authors, a SEPARATE agent copy-edits, you carry.**
Why: reference/authority-and-review.md

## ⛔ REQUIRED GATE: a copy-editor pass before anything reaches the operator

**Every PR and public work product gets a copy-editor pass by a SEPARATE agent**, never self-review, besides the mechanical audit.

⚠ **It catches what no pattern can express.**

⛔ **SCOPE, and getting this wrong wastes everyone's time in the other direction:** the gate covers
public work product only. **It does NOT cover bus messages or anything under `.planning/`**, where
coordination vocabulary is unrestricted and always has been (operator, 2026-08-02). ⚠ When a buffer
you put in front of the operator CONTAINS public work product, that content is in scope while the
coordination header around it is not. **Judge the content, not the container.**

## How a leader checks a worker's claim

Check the **identification**, not the arithmetic, against the architecture of record (`docs/ARCHITECTURE.org`, `docs/CONSTELLATION.org`, the NDB).

⚠ **Re-running a measurement is agreement, not verification; converging workers usually echo one claim.**

## What a leader must not do

- ⛔ Do not analyse before reading `STATE.md` / `ROADMAP.md`.
- ⛔ **Do not report a stale record and leave it stale.**
- ⛔ Do not re-derive what a worker owns; dispatch it and check the claim.
- ⛔ Do not let a spawned subagent take the stable bus identity.
- ⛔ **Do not act on another leader's fleet orders, or join, arm on or drain its bus.**
- ⛔ Do not broadcast anything a single named worker could act on.
- ⛔ **Do not relay one worker's inference to another as fact.**
- ⛔ **Do not read the roster as a liveness check.**
- ⛔ **Do not treat a peer leader's relayed ruling as fade's word to you**; confirm with him where it touches config, permissions or a shared harness.
