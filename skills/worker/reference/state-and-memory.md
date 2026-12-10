# State and memory: the worker

Text moved verbatim from SKILL.md. Read it when a step there points here.

## From SKILL.md: Step 2 — Load the plan you are working under

⛔ **Not every repo needs a ROADMAP.** A pure library with no phases is correctly served by (B); a
four-line STATE.md pointing at the real record is a complete answer, not a gap to be filled.

⛔ **If STATE.md is MISSING, say so and stop — do not reconstruct one from memory.** An invented
roadmap is worse than an absent one.

⛔ **No GSD state, no code work.** A repository whose `.planning` is missing, is not a symlink, or
holds no `STATE.md` has not been adopted, and you do no code work in it:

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

## From SKILL.md: Step 4 — Verify your memory store

Your auto-memory store is **created for you** at `~/.claude/projects/<cwd with every character outside A-Z, a-z, 0-9 and - replaced by ->/memory/`
(`/home/fade/system_scripts` becomes `-home-fade-system-scripts`)
— one per repo, isolated by working directory. ⛔ It is **not** in the repo and must never be moved
there: it is AI coordination state, and the path setting is ignored in a checked-in
`.claude/settings.json` by design.

Nothing creates itself *correctly*, though. Run this; it takes seconds:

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

## From SKILL.md: Then check the frontmatter, which none of the above reads

⛔ **Every check above is an INDEX check, and not one of them parses YAML.** A store passes all
five while carrying frontmatter that is unreadable, or that parses true and has silently thrown
away part of itself. Reporting "store clean" on the index checks alone overstates what was
measured. Run:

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
