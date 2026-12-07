---
name: scaffold-project
description: Scaffold a new Common Lisp project from the dsmr-mcp skeleton when run in an empty directory. Generates a package-inferred ASDF system, packages, a zebra smoke test, and delivery-discipline files via the dsmr-mcp MCP server.
---

# Scaffold a Common Lisp project

Use this skill to generate a fresh, delivery-disciplined Common Lisp
project skeleton in the current directory. It drives the dsmr-mcp MCP
server's `project-scaffold` verb, which emits a package-inferred ASDF
system, a mode-dispatching executable, a zebra test suite, a build
recipe, a dev-boot script, dependency-preference docs, and a license with
per-file SPDX headers.

## Preconditions

- The current directory must be **empty or nearly empty**. The scaffold
  engine refuses to clobber an existing tree, so run this only when
  starting a new project.
- The dsmr-mcp MCP server must be connected (verbs `fs-set-project-root`,
  `project-scaffold` and `project-doctor` are available).
- `adopt-repo.sh` is installed in `~/.local/bin` (`make install-adopt-repo`
  in dsmr-mcp).

## Steps

1. Confirm the working directory is empty enough to scaffold into. If it
   already contains a project, stop and tell the user.

2. Anchor the dsmr-mcp write-jail to the current directory by calling the
   MCP verb **`fs-set-project-root`** with the absolute path of the
   current directory. The scaffold writes only under this root.

3. Call the MCP verb **`project-scaffold`** with the project options:
   - `name` (required): the project name in lisp-case, matching
     `^[a-z][a-z0-9-]*$` (for example `foo-lib`).
   - `license` (optional): an SPDX identifier; defaults to
     `AGPL-3.0-or-later`.
   - `author`, `copyright`, `description`, `year` (optional): metadata for
     the `.asd` file and the license header.
   - `destination` (optional): a relative parent directory under the root
     where `<name>/` is created; defaults to `scaffolds`. Pass `"."` to
     scaffold directly into the current directory.
   - `init_git`: pass `true`, so the project is a git repository that
     Step 4 can adopt. The verb creates one only when the new project
     would not sit inside an existing repository. When the reply's
     `git_initialised` is false, skip Step 4: the enclosing repository is
     adopted as a whole, not the project inside it.

4. **Adopt the new repository (always).** Let PROJ be the
   `absolute_path` the verb reports, and REL its `path`.
   - Call **`project-doctor`** with `{"path": "REL", "policy": "repair",
     "disposition": "ours"}`, unless the user names another disposition.
     The repair records the disposition in PROJ's `.envrc` and writes its
     local exclude. The scaffold records `ours` for a repository it
     creates, and the doctor refuses a disposition that differs from the
     recorded one: stop and report that refusal.
   - Then run the shared adoption steps:
     ```bash
     ~/.local/bin/adopt-repo.sh link --repo PROJ
     ~/.local/bin/adopt-repo.sh gsd --repo PROJ
     ~/.local/bin/adopt-repo.sh prove-load --repo PROJ
     ```
     `link` names the planning bucket by the SessionStart hook's own rule,
     so a later Claude Code session opened in PROJ finds the same bucket
     instead of orphaning this link; it refuses until git reports
     `.planning` and `.envrc` ignored. `gsd` writes the GSD state files and
     must end with `gsd healthy`. `prove-load` loads the system in a fresh
     SBCL and prints `loaded <name> from <PROJ>`; exit 4 means it loaded
     from another copy on the source registry. Any non-zero exit stops the
     run: report its message.

5. Report the manifest the verb returns: the created files, the project
   path, and its registration line as the verb words it (not registered,
   or found on the ASDF source registry). The proof that the system loads
   is `prove-load`'s `loaded` line from Step 4; report that line, and do
   not load the `.asd` into this server or any other running image.

## Notes

- Ask the user for the project name and license up front if they were not
  supplied.
- If `project-scaffold` reports that the target directory is not empty,
  surface that to the user rather than forcing an overwrite.
- The verb creates a `<name>/` subdirectory under `root/<destination>`
  even when `destination` is `"."` (so root `foo` + `"."` yields
  `foo/foo/`). Pass the `absolute_path` the verb reports as `--repo` to
  `adopt-repo.sh`. If you wanted the project *at* the root, flatten the
  one-level nesting up before Step 4 and adopt the root instead.
