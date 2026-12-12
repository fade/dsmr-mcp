// Dispatch briefs written for the recall tests. Each is shaped like a real
// brief (a task in prose, then the files it touches), and none is a recorded
// prompt. Paths sit under the neutral home /home/op.

/** Names a file by its absolute path, and a second file relative to the repository. */
export const ABSOLUTE = `Fix the rounding in /home/op/ws/alpha/src/ledger.lisp so the monthly totals match the export.
The batch close lives in src/settlement.lisp; read it first and change nothing there.
Run the ledger tests when you are done and report the counts.`

/** Names a file in a linked worktree of the alpha repository. */
export const WORKTREE = `Work in the linked worktree at /home/op/scratch/alpha-wt (branch fix/ledger-rounding).
Change /home/op/scratch/alpha-wt/src/ledger.lisp only, and commit there.`

/** Names a file under the Claude configuration directory before the repository file. */
export const CONFIG_FIRST = `Read /home/op/.claude/agents/lisp-developer.md for the house rules first.
Then fix the rounding in /home/op/ws/alpha/src/ledger.lisp and report what changed.`

/** Opens with a Locus line, then names one more file. */
export const LOCUS = `Locus: bus broker, fleet-config
Review the restart sequence in /home/op/ws/alpha/src/broker.lisp and the member list it reads at start.
Report anything that would leave a reader without its cursor.`

/** Names only paths and designators made of stopwords and the repository's own name. */
export const STOPWORDS = `Run the suite in src/tests/main.lisp of the alpha repository (alpha/src holds the code)
and report the counts. Change nothing.`

/** Names no path, no designator and no Locus line. */
export const NO_LOCUS = `Summarize what changed since yesterday and say whether anything needs attention.
Keep it to five lines.`
