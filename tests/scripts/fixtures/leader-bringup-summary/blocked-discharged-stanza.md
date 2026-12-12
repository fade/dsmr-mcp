BLOCKED: Cannot publish to the coordination bus. No announce, no reply to a dispatch.
NEEDS:   the alpha MCP server configured for this session (bus-publish verb).
         Measured: `mcpServers` is EMPTY in ~/.claude.json (global and the delta
         project entry), ~/.claude/settings.json, ~/.claude/settings.local.json, and
         there is no .mcp.json in the repo. No alpha.core process is running.
WHY:     gates Step 5 of /worker and every future dispatch from leader alpha.
SCOPE:   config, not a permission grant; an agent cannot configure its own MCP server.
         The WATCH is unaffected and is armed: ~/.local/bin/dsmr-bus-watch is a
         standalone binary, live on bus=alpha, wrong-namespace control answers dead.
DISCHARGED 2026-09-11 23:23Z on theta, re-confirmed on iota 2026-09-13. See CLEARED item 1.
