export default {
  "query": "bus broker",
  "store": "-home-op-ws-alpha",
  "capturedAt": "2026-12-12T20:48:36Z",
  "request": {
    "jsonrpc": "2.0",
    "id": 1,
    "method": "tools/call",
    "params": {
      "name": "memory-search",
      "arguments": {
        "query": "bus broker",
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
          "text": "3 of 3 matching pages for \"bus broker\" (scope all, 1 store searched, 7 pages scanned, 0 skipped).\n\n  -home-op-ws-alpha/broker-rollout-PLAN.md  \"broker-rollout\"\n      Rollout steps for the new bus broker build across the fleet, one host at a time.\n\n  [status: active] -home-op-ws-alpha/bus-broker-restart.md  \"bus-broker-restart\"  reason: the procedure used for the last three restarts\n      The bus broker is restarted only by retiring it and starting a fresh one on current code; a restart in place loses the cursor of every reader that was mid-read. The fresh broker replays the write-ahead log from the last checkpoint, and readers reconnect on their own within one poll interval. Never signal the broker with SIGKILL: it leaves the log lock held until the next host boot. When a restart is needed during a run, park the readers first, then retire, then start, then unpark, and confirm each reader reports its cursor before resuming work. A broker started from a stale build is the most common cause of messages that arrive twice, so check the build stamp in its first log line before trusting it. The retire step waits for the last reader to leave before it rotates the log, and a reader that never leaves holds the rotation back until the operator removes it from the roster by hand. Two brokers on one host are refused at start, because both would append to the same log and the second one would win every race for the lock.\n\n  -home-op-ws-alpha/fleet-config-layout.md  \"fleet-config-layout\"\n      fleet-config holds one file per fleet, naming the leader, its members and the bus they share; the bus broker reads fleet-config once at start and again only on a reload request, never on a timer. Members absent from the file are not removed from the bus: they stay enrolled and parked, so a later launch brings them back without a new enrolment. The file is the record of who belongs; the bus roster is only who is connected now. Editing the file by hand is allowed, but run the checker afterwards, because a member listed twice makes the launcher start two sessions for one repository and both of them then answer every message. A fleet with no file falls back to the leader alone, which is safe but quiet: nothing is launched and nothing reports that members are missing. Comments in the file start with a hash and run to the end of the line, and blank lines are ignored, so the layout can be grouped by host without changing what it means.\n1 retired page hidden because hide_retired is true.\n"
        }
      ],
      "structuredContent": {
        "results": [
          {
            "file": "/home/op/.claude/projects/-home-op-ws-alpha/memory/broker-rollout-PLAN.md",
            "store": "-home-op-ws-alpha",
            "name": "broker-rollout",
            "description": "Rollout steps for the new bus broker build across the fleet, one host at a time.",
            "retired": false,
            "lines": []
          },
          {
            "file": "/home/op/.claude/projects/-home-op-ws-alpha/memory/bus-broker-restart.md",
            "store": "-home-op-ws-alpha",
            "name": "bus-broker-restart",
            "description": "The bus broker is restarted only by retiring it and starting a fresh one on current code; a restart in place loses the cursor of every reader that was mid-read. The fresh broker replays the write-ahead log from the last checkpoint, and readers reconnect on their own within one poll interval. Never signal the broker with SIGKILL: it leaves the log lock held until the next host boot. When a restart is needed during a run, park the readers first, then retire, then start, then unpark, and confirm each reader reports its cursor before resuming work. A broker started from a stale build is the most common cause of messages that arrive twice, so check the build stamp in its first log line before trusting it. The retire step waits for the last reader to leave before it rotates the log, and a reader that never leaves holds the rotation back until the operator removes it from the roster by hand. Two brokers on one host are refused at start, because both would append to the same log and the second one would win every race for the lock.",
            "retired": false,
            "lines": [],
            "status": [
              "active"
            ],
            "status_reason": "the procedure used for the last three restarts"
          },
          {
            "file": "/home/op/.claude/projects/-home-op-ws-alpha/memory/fleet-config-layout.md",
            "store": "-home-op-ws-alpha",
            "name": "fleet-config-layout",
            "description": "fleet-config holds one file per fleet, naming the leader, its members and the bus they share; the bus broker reads fleet-config once at start and again only on a reload request, never on a timer. Members absent from the file are not removed from the bus: they stay enrolled and parked, so a later launch brings them back without a new enrolment. The file is the record of who belongs; the bus roster is only who is connected now. Editing the file by hand is allowed, but run the checker afterwards, because a member listed twice makes the launcher start two sessions for one repository and both of them then answer every message. A fleet with no file falls back to the leader alone, which is safe but quiet: nothing is launched and nothing reports that members are missing. Comments in the file start with a hash and run to the end of the line, and blank lines are ignored, so the layout can be grouped by host without changing what it means.",
            "retired": false,
            "lines": []
          }
        ],
        "count": 3,
        "total_matches": 3,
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
          "hidden_retired": 1,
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
          "file": "/home/op/.claude/projects/-home-op-ws-alpha/memory/broker-rollout-PLAN.md",
          "store": "-home-op-ws-alpha",
          "name": "broker-rollout",
          "description": "Rollout steps for the new bus broker build across the fleet, one host at a time.",
          "retired": false,
          "lines": []
        },
        {
          "file": "/home/op/.claude/projects/-home-op-ws-alpha/memory/bus-broker-restart.md",
          "store": "-home-op-ws-alpha",
          "name": "bus-broker-restart",
          "description": "The bus broker is restarted only by retiring it and starting a fresh one on current code; a restart in place loses the cursor of every reader that was mid-read. The fresh broker replays the write-ahead log from the last checkpoint, and readers reconnect on their own within one poll interval. Never signal the broker with SIGKILL: it leaves the log lock held until the next host boot. When a restart is needed during a run, park the readers first, then retire, then start, then unpark, and confirm each reader reports its cursor before resuming work. A broker started from a stale build is the most common cause of messages that arrive twice, so check the build stamp in its first log line before trusting it. The retire step waits for the last reader to leave before it rotates the log, and a reader that never leaves holds the rotation back until the operator removes it from the roster by hand. Two brokers on one host are refused at start, because both would append to the same log and the second one would win every race for the lock.",
          "retired": false,
          "lines": [],
          "status": [
            "active"
          ],
          "status_reason": "the procedure used for the last three restarts"
        },
        {
          "file": "/home/op/.claude/projects/-home-op-ws-alpha/memory/fleet-config-layout.md",
          "store": "-home-op-ws-alpha",
          "name": "fleet-config-layout",
          "description": "fleet-config holds one file per fleet, naming the leader, its members and the bus they share; the bus broker reads fleet-config once at start and again only on a reload request, never on a timer. Members absent from the file are not removed from the bus: they stay enrolled and parked, so a later launch brings them back without a new enrolment. The file is the record of who belongs; the bus roster is only who is connected now. Editing the file by hand is allowed, but run the checker afterwards, because a member listed twice makes the launcher start two sessions for one repository and both of them then answer every message. A fleet with no file falls back to the leader alone, which is safe but quiet: nothing is launched and nothing reports that members are missing. Comments in the file start with a hash and run to the end of the line, and blank lines are ignored, so the layout can be grouped by host without changing what it means.",
          "retired": false,
          "lines": []
        }
      ],
      "count": 3,
      "total_matches": 3,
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
        "hidden_retired": 1,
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
