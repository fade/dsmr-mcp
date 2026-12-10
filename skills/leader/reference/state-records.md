# State records and the memory store: the leader

Text moved verbatim from SKILL.md. Read it when a step there points here.

## From SKILL.md: Step 0 — Arm your watch NOW, before anything else in this file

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

## From SKILL.md: ⛔ Winning the argument with the record is not the end of the job. REPAIR IT.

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

## From SKILL.md: Is this repo running through GSD? Check it at bring-up

**A repo can stop running through GSD for days with every record still reading as current.** The two
checks below catch that, and the one way the shared GSD install silently stops routing Lisp work to
the Lisp executor. Both are read-only. Run them now, before Step 2.

**(a) The subagent-routing mod.** gsd-core is installed unmodified; executor routing (shell plans to
`shell-developer`, Lisp and unhinted plans to the project executor where `planning.agents.specialized` is true,
specialists on their own model)
lives in the `subagent-routing` mod, source `harness/mods/subagent-routing/` in dsmr-mcp.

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

## From SKILL.md: Step 5 — Your own memory store

Every repo gets an auto-memory store at `~/.claude/projects/<cwd with every character outside A-Z, a-z, 0-9 and - replaced by ->/memory/`
(`/home/fade/system_scripts` becomes `-home-fade-system-scripts`),
created automatically and isolated by working directory. ⛔ It is AI coordination state: it is not
in the repo and must never be moved there.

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
