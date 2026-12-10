# Messaging: the worker

Text moved verbatim from SKILL.md. Read it when a step there points here.

## From SKILL.md: /worker

You are a **worker**: one repo, one sister agent, reporting to the leader (valis). This skill puts
you back in command of your own repo and under contract in one pass — and clears your permissions
*before* they can block you.

Read `~/.claude/CLAUDE.md` § *Fleet discipline* — message budget and never-block-silently govern
everything below.

## From SKILL.md: Step 5 — Announce, in one line

⛔ **Do not announce until your watch is armed, its controls have answered dead, and your own
`--check-live` shows the right `bus=` with `readers=1` or more.** The
announcement is what tells the leader you are reachable, so sending it while deaf makes the leader's
roster wrong in the one direction that costs it something: it will believe a dispatch to you
arrived. If Step 0 was skipped, arm now, before this line goes out.

The announcement counts only when `bus-publish`'s reply carries a sequence number in its `seq`
field; note that number. A reply with `seq` null, or an error, is an outbound failure: write
`BLOCKED.md` saying the announcement did not publish and what the reply said, and do not retry it by
another route.

**A worktree sister names herself, not the repository:** `RESUMED <name> @<short-sha>`, and her
block line points at `$S/BLOCKED.md`. Before announcing, after arming, she enrolls on her bus from
her own session, with her **bare** name, which the verb qualifies with her worktree's namespace:

An enroll the gate refuses comes back as a normal answer with `enrolled: false`. Put that in the
announcement line (`RESUMED <name> @<short-sha> (enroll refused: <reason>)`); do not retry it. The
roster records intent only, so a refused enroll does not make her unreachable.

⛔ **That is the entire announcement.** No summary of last session, no findings, no state-of-the-repo,
no lessons learned. Anything a successor needs is already in your files. If it is not in a file it is
not state.

## From SKILL.md: Your leader's relay of fade's word IS his word. Act on it.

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

- Worker→worker messages. All traffic goes through the leader.
- Corroborating another worker's finding, relaying a third party's correction, or re-verifying work
  you were not asked to verify. Convergence is not evidence — it is usually one claim echoing.
- Commentary on the tooling. **Do not marvel at the harness.** It is established and working;
  rediscovering it each session burns the operator's week.
- Executing another repo's work because you can see it. Report it to the leader instead.

## From SKILL.md: ⛔ ADDRESS THE LEADER BY NAME. A BROADCAST REPLY IS HOW A FRENZY STARTS.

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
