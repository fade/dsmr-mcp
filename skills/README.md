# Harness skills

This project is the record of the agentic harness it is developed with, not only an MCP
server. The skills here are the generalisable parts of that harness. They were written
directly into one machine's agent configuration while the fleet was being brought up, which
left the only copy on a single host and outside version control. This directory is where
they live now.

## What is here

| Skill | Purpose |
|---|---|
| `fleet` | Assemble a fleet on a bus of its own and hand each repo its tag |
| `launch-sister` | Add one repository to a running fleet, done only when she has announced and can hear |
| `retire-sister` | Take a sister out of a running fleet: park her by default, or retire her identity |
| `leader` | Rebuild a leader's repo and whole-fleet context, then assert control |
| `worker` | Rebuild a sister's repo context, pre-clear permissions, arm its watch, go quiet |
| `bus-watch` | Stay reachable on the coordination bus without polling |
| `fleet-restart` | Coordinated park and bring-up across a fleet |
| `broker-rotate` | Retire a running broker and start a fresh one without losing messages |
| `rotate-context-window` | Snapshot in-flight state so the next instance resumes cleanly |
| `scaffold-project` | Generate a new Common Lisp project from this project's skeleton |
| `executor-routing` | Tells the planner which plans the shell executor takes |
| `restart-session-in-place` | Restart a running session in its own kitty tab so a configuration change reaches it |

## Deploying, and the direction that matters

An agent loads skills from its own configuration directory, not from this tree, so tracking
a skill here does nothing on its own.

```sh
make check-skills      # report drift between this tree and the deployed copies
make deploy REF=<sha>  # copy a release's skills to $SKILLDIR (default ~/.claude/skills)
```

Skills reach a host only from a deployed release: `make deploy` and `make rollback` copy the
release's `skills/` into `$SKILLDIR`. `make install-skills` is retired and refuses.

⛔ **The migration direction is from the deployed copy into this tree.** A skill edited in
place while a fleet was running is the newer one. A deploy refuses to replace it unless
`FORCE=1` is given. Run `check-skills` first, and commit changes here before deploying.

⚠ **A skill tracked here but never deployed is worse than one that was never tracked.** It
reads as version controlled while an agent loads something else, and nothing reports the
divergence. The `scaffold-project` entry rotted nineteen lines behind exactly that way. Port
and deploy together.

Command names are deliberately unchanged. A fleet's bring-up path invokes `worker` and
`leader` by name across every participating repository, so renaming them is a coordinated
change to make when no bring-up depends on the old names.

## What is deliberately NOT here

Not everything in an agent's skills directory belongs to this project, and adopting a
third-party skill would fork an artifact whose own installer will later overwrite the fork.

- **The `gsd-*` planning system** (72 skills) is the `@opengsd/gsd-core` package, installed
  with `--config-dir ~/.claude` and upgraded by its own tooling, which tracks it in its own file
  manifest. It is installed unmodified, so an upgrade has nothing of ours to drop. I moved
  executor routing out of its workflows and into the `subagent-routing` Claude Code mod at
  `harness/mods/subagent-routing/`, which sends shell plans to `shell-developer`, Lisp and
  unhinted plans to the project executor in a project that sets `planning.agents.specialized`,
  and runs each specialist on the model its definition
  names.
- **`graphify`** is ours, and that is exactly why it is not here. We carry a substantial
  Common Lisp patch set on a fork at `SourceCode/python/graphify` (`origin` is the fork,
  `upstream` is tracked with its push URL disabled, and the fork's version is deliberately set
  above upstream's so a package upgrade cannot quietly revert it). The tool ships its own
  skill from that tree, so a second copy here would be a fork of a fork, and the older one.
  Changes to it belong in that repository.
- **Skills shipped with the agent itself** are the vendor's to maintain.

The distinction that matters is not who wrote a thing but where its single copy lives. A tool
we have patched heavily still maintains its own skill; duplicating it here would create the
divergence this directory exists to end.
