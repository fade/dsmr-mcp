# gamma blocks: 0 OPEN, as of 2026-11-24 (after #14 landed)

### THE ORIGINAL BLOCK, STRUCK. Read it for the diagnosis, never for current state.

BLOCKED: Publishing to the coordination bus, cold-verifying the image, and every Lisp edit.
NEEDS:   The alpha MCP server attached to a gamma session. Measured, not inferred:
         `~/.claude.json` has `projects["/home/op/ws/gamma"].mcpServers == {}`
         and top-level `mcpServers == []`; there is no `.mcp.json` in the repo; a tool search for
         the `dsmr` verbs returns nothing. So no `bus-publish`, no `fs-set-project-root`, no
         `load-system`, no `run-tests`.
WHY:     Bring-up on 2026-09-11. It gates the `/worker` announcement, the Step 2 cold verify, and
         any dispatch that touches `.lisp` -- `lisp-developer` drives the same server.
