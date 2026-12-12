# BLOCKED - epsilon

**Open blocks: 0.** Item 3 discharged 2026-09-11 as CONTENTION, not a defect.

## 2. alpha was down in this tree - DISCHARGED 2026-09-11

BLOCKED: No bus channel and no Lisp tooling in this session. I can hear bus
         traffic (the watcher is a separate binary and arms fine) but cannot
         drain or answer it. Reaching beta goes cross-session meanwhile.
NEEDS:   op, on theta, three acts: register mcpServers; hand-run `make core`;
         install gh.
WHY:     alpha.core came over with the trip mirror and was built for the iota
         runtime. The manifest tests sbcl-version equality, both boxes are
         2.6.8, so a foreign core grades FRESH. The source-load fallback and
         the background rebuild share one else branch, so that core skips
         both. Restarting does not clear it.
SCOPE:   This authorises nothing here. Cause established by alpha and relayed
         by beta; it is recorded so a successor does not re-diagnose it or
         read the outage as a local misconfiguration. Full detail in PARK.md.
