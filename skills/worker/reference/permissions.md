# Permissions: the worker

Text moved verbatim from SKILL.md. Read it when a step there points here.

## From SKILL.md: Step 3 — Permission preflight ← *the step that protects the operator's day*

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

## From SKILL.md: ⛔ AN APPROVED PROMPT IS INVISIBLE TO YOU, AND THIS STEP CAN SPEND THE OPERATOR SILENTLY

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

## From SKILL.md: ⚠ THE PREFLIGHT CANNOT COVER THE AUTO-MODE CLASSIFIER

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

## From SKILL.md: ⛔ WHEN YOU CANNOT WRITE YOUR OWN `BLOCKED.md`

The planning-state protection can refuse your edit. Then the report goes on the bus and nowhere else:

Say what your file now states wrongly, so the leader carries the accurate state. ⇒ **A stale record
you have DISCLOSED is safe; one you wrote around a gate is not.** Then park.

## From SKILL.md: Worktree re-roots are already permitted. Do not ask.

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
