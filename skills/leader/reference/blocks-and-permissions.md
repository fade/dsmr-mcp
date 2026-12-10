# Blocks and permissions: the leader

Text moved verbatim from SKILL.md. Read it when a step there points here.

## From SKILL.md: Step 3 — Every block in the fleet, batched

⚠ `while read`, not `for … in $VAR` — same zsh word-splitting trap as Step 2. The inner loop prints
each worktree sister's non-empty `sisters/*/BLOCKED.md`; `find` stands in for a glob because zsh
aborts a command whose glob matches nothing.

**Carry all of these into your first reply to the operator, as a standing footer — always, even when
the reply is about something else.** The operator must never discover a block by getting impatient.
Consolidate: one list, each with the exact literal grant needed. Never send the operator round the fleet
terminal by terminal.

## From SKILL.md: ⛔ A `BLOCKED.md` YOU READ MAY BE STALE BECAUSE THE WORKER COULD NOT WRITE IT

The planning-state protection can refuse a worker's edit to its own record. A worker that hits this
reports on the bus and discloses the staleness rather than writing around the gate. **Then the bus
line is the authority and the file is not**, inverting the usual rule that files beat messages.

## From SKILL.md: ⛔ THE PERMISSION BOOTSTRAP IS THE OPERATOR'S, AND YOU WILL BE BLOCKED TOO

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

## From SKILL.md: Step 6 — Assert control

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
