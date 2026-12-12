export default {
  "query": "fleet-config",
  "store": "-home-op-ws-alpha",
  "capturedAt": "2026-12-12T20:48:48Z",
  "request": {
    "jsonrpc": "2.0",
    "id": 1,
    "method": "tools/call",
    "params": {
      "name": "memory-search",
      "arguments": {
        "query": "fleet-config",
        "scope": "all",
        "store": "-home-op-ws-alpha",
        "hide_retired": true,
        "limit": 5,
        "context": 0
      }
    }
  },
  "response": {
    "jsonrpc": "2.0",
    "id": 1,
    "result": {
      "content": [
        {
          "type": "text",
          "text": "1 of 1 matching page for \"fleet-config\" (scope all, 1 store searched, 7 pages scanned, 0 skipped).\n\n  -home-op-ws-alpha/fleet-config-layout.md  \"fleet-config-layout\"\n      fleet-config holds one file per fleet, naming the leader, its members and the bus they share; the bus broker reads fleet-config once at start and again only on a reload request, never on a timer. Members absent from the file are not removed from the bus: they stay enrolled and parked, so a later launch brings them back without a new enrolment. The file is the record of who belongs; the bus roster is only who is connected now. Editing the file by hand is allowed, but run the checker afterwards, because a member listed twice makes the launcher start two sessions for one repository and both of them then answer every message. A fleet with no file falls back to the leader alone, which is safe but quiet: nothing is launched and nothing reports that members are missing. Comments in the file start with a hash and run to the end of the line, and blank lines are ignored, so the layout can be grouped by host without changing what it means.\n"
        }
      ],
      "structuredContent": {
        "results": [
          {
            "file": "/home/op/.claude/projects/-home-op-ws-alpha/memory/fleet-config-layout.md",
            "store": "-home-op-ws-alpha",
            "name": "fleet-config-layout",
            "description": "fleet-config holds one file per fleet, naming the leader, its members and the bus they share; the bus broker reads fleet-config once at start and again only on a reload request, never on a timer. Members absent from the file are not removed from the bus: they stay enrolled and parked, so a later launch brings them back without a new enrolment. The file is the record of who belongs; the bus roster is only who is connected now. Editing the file by hand is allowed, but run the checker afterwards, because a member listed twice makes the launcher start two sessions for one repository and both of them then answer every message. A fleet with no file falls back to the leader alone, which is safe but quiet: nothing is launched and nothing reports that members are missing. Comments in the file start with a hash and run to the end of the line, and blank lines are ignored, so the layout can be grouped by host without changing what it means.",
            "retired": false,
            "lines": []
          }
        ],
        "count": 1,
        "total_matches": 1,
        "limited": false,
        "coverage": {
          "scope": "all",
          "config_dir": "/home/op/.claude/",
          "projects_dir": "/home/op/.claude/projects/",
          "stores": [
            {
              "name": "-home-op-ws-alpha",
              "path": "/home/op/.claude/projects/-home-op-ws-alpha/memory/",
              "exists": true
            }
          ],
          "pages_scanned": 7,
          "pages_skipped": {},
          "pages_capped": 0,
          "subdirectories_not_searched": 0,
          "hidden_retired": 0,
          "limit": 5,
          "offset": 0,
          "store": {
            "name": "-home-op-ws-alpha",
            "found": true
          }
        }
      },
      "results": [
        {
          "file": "/home/op/.claude/projects/-home-op-ws-alpha/memory/fleet-config-layout.md",
          "store": "-home-op-ws-alpha",
          "name": "fleet-config-layout",
          "description": "fleet-config holds one file per fleet, naming the leader, its members and the bus they share; the bus broker reads fleet-config once at start and again only on a reload request, never on a timer. Members absent from the file are not removed from the bus: they stay enrolled and parked, so a later launch brings them back without a new enrolment. The file is the record of who belongs; the bus roster is only who is connected now. Editing the file by hand is allowed, but run the checker afterwards, because a member listed twice makes the launcher start two sessions for one repository and both of them then answer every message. A fleet with no file falls back to the leader alone, which is safe but quiet: nothing is launched and nothing reports that members are missing. Comments in the file start with a hash and run to the end of the line, and blank lines are ignored, so the layout can be grouped by host without changing what it means.",
          "retired": false,
          "lines": []
        }
      ],
      "count": 1,
      "total_matches": 1,
      "limited": false,
      "coverage": {
        "scope": "all",
        "config_dir": "/home/op/.claude/",
        "projects_dir": "/home/op/.claude/projects/",
        "stores": [
          {
            "name": "-home-op-ws-alpha",
            "path": "/home/op/.claude/projects/-home-op-ws-alpha/memory/",
            "exists": true
          }
        ],
        "pages_scanned": 7,
        "pages_skipped": {},
        "pages_capped": 0,
        "subdirectories_not_searched": 0,
        "hidden_retired": 0,
        "limit": 5,
        "offset": 0,
        "store": {
          "name": "-home-op-ws-alpha",
          "found": true
        }
      }
    }
  }
}
