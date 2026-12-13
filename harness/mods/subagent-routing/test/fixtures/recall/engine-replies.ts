// memory-search replies recorded through Claude Code's $.mcp.call over planted-store/; SOURCE says how.
export default {
  "engine": "2.1.341",
  "capturedAt": "2026-12-13T04:10:24.863Z",
  "server": "dsmr-mcp",
  "tool": "memory-search",
  "replies": {
    "ledger": {
      "args": {
        "query": "ledger",
        "scope": "all",
        "store": "-home-op-ws-alpha",
        "hide_retired": true,
        "limit": 5,
        "context": 0
      },
      "outcome": "resolved",
      "reply": {
        "content": [
          {
            "type": "text",
            "text": "{\"results\":[{\"file\":\"/home/op/.claude/projects/-home-op-ws-alpha/memory/ledger-rounding.md\",\"store\":\"-home-op-ws-alpha\",\"name\":\"ledger-rounding\",\"description\":\"Ledger totals round half-even once, at the posting boundary, never per line; reports read the rounded total and never round again.\",\"retired\":false,\"lines\":[],\"status\":[\"active\"],\"status_reason\":\"confirmed against the report totals after the currency change\"},{\"file\":\"/home/op/.claude/projects/-home-op-ws-alpha/memory/posting-order.md\",\"store\":\"-home-op-ws-alpha\",\"name\":\"posting-order\",\"description\":\"Each posting writes the ledger entry before the settlement record, so a crash between the two leaves a ledger line with no settlement, which the nightly check repairs.\",\"retired\":false,\"lines\":[]}],\"count\":2,\"total_matches\":2,\"limited\":false,\"coverage\":{\"scope\":\"all\",\"config_dir\":\"/home/op/.claude/\",\"projects_dir\":\"/home/op/.claude/projects/\",\"stores\":[{\"name\":\"-home-op-ws-alpha\",\"path\":\"/home/op/.claude/projects/-home-op-ws-alpha/memory/\",\"exists\":true}],\"pages_scanned\":7,\"pages_skipped\":{},\"pages_capped\":0,\"subdirectories_not_searched\":0,\"hidden_retired\":0,\"limit\":5,\"offset\":0,\"store\":{\"name\":\"-home-op-ws-alpha\",\"found\":true}}}"
          }
        ],
        "isError": false
      }
    },
    "settlement": {
      "args": {
        "query": "settlement",
        "scope": "all",
        "store": "-home-op-ws-alpha",
        "hide_retired": true,
        "limit": 5,
        "context": 0
      },
      "outcome": "resolved",
      "reply": {
        "content": [
          {
            "type": "text",
            "text": "{\"results\":[{\"file\":\"/home/op/.claude/projects/-home-op-ws-alpha/memory/settlement-batches.md\",\"store\":\"-home-op-ws-alpha\",\"name\":\"settlement-batches\",\"description\":\"Settlement batches close at 00:00 UTC; an entry that arrives after the close opens the next batch instead of reopening the old one.\",\"retired\":false,\"lines\":[{\"line\":5,\"text\":\"A reopened settlement batch changed a figure that had already been sent to the counterparty,\",\"match\":true},{\"line\":6,\"text\":\"so each settlement is final once its batch closes.\",\"match\":true}]},{\"file\":\"/home/op/.claude/projects/-home-op-ws-alpha/memory/posting-order.md\",\"store\":\"-home-op-ws-alpha\",\"name\":\"posting-order\",\"description\":\"Each posting writes the ledger entry before the settlement record, so a crash between the two leaves a ledger line with no settlement, which the nightly check repairs.\",\"retired\":false,\"lines\":[]}],\"count\":2,\"total_matches\":2,\"limited\":false,\"coverage\":{\"scope\":\"all\",\"config_dir\":\"/home/op/.claude/\",\"projects_dir\":\"/home/op/.claude/projects/\",\"stores\":[{\"name\":\"-home-op-ws-alpha\",\"path\":\"/home/op/.claude/projects/-home-op-ws-alpha/memory/\",\"exists\":true}],\"pages_scanned\":7,\"pages_skipped\":{},\"pages_capped\":0,\"subdirectories_not_searched\":0,\"hidden_retired\":0,\"limit\":5,\"offset\":0,\"store\":{\"name\":\"-home-op-ws-alpha\",\"found\":true}}}"
          }
        ],
        "isError": false
      }
    },
    "bus-broker": {
      "args": {
        "query": "bus broker",
        "scope": "all",
        "store": "-home-op-ws-alpha",
        "hide_retired": true,
        "limit": 5,
        "context": 0
      },
      "outcome": "resolved",
      "reply": {
        "content": [
          {
            "type": "text",
            "text": "{\"results\":[{\"file\":\"/home/op/.claude/projects/-home-op-ws-alpha/memory/broker-rollout-PLAN.md\",\"store\":\"-home-op-ws-alpha\",\"name\":\"broker-rollout\",\"description\":\"Rollout steps for the new bus broker build across the fleet, one host at a time.\",\"retired\":false,\"lines\":[]},{\"file\":\"/home/op/.claude/projects/-home-op-ws-alpha/memory/bus-broker-restart.md\",\"store\":\"-home-op-ws-alpha\",\"name\":\"bus-broker-restart\",\"description\":\"The bus broker is restarted only by retiring it and starting a fresh one on current code; a restart in place loses the cursor of every reader that was mid-read. The fresh broker replays the write-ahead log from the last checkpoint, and readers reconnect on their own within one poll interval. Never signal the broker with SIGKILL: it leaves the log lock held until the next host boot. When a restart is needed during a run, park the readers first, then retire, then start, then unpark, and confirm each reader reports its cursor before resuming work. A broker started from a stale build is the most common cause of messages that arrive twice, so check the build stamp in its first log line before trusting it. The retire step waits for the last reader to leave before it rotates the log, and a reader that never leaves holds the rotation back until the operator removes it from the roster by hand. Two brokers on one host are refused at start, because both would append to the same log and the second one would win every race for the lock.\",\"retired\":false,\"lines\":[],\"status\":[\"active\"],\"status_reason\":\"the procedure used for the last three restarts\"},{\"file\":\"/home/op/.claude/projects/-home-op-ws-alpha/memory/fleet-config-layout.md\",\"store\":\"-home-op-ws-alpha\",\"name\":\"fleet-config-layout\",\"description\":\"fleet-config holds one file per fleet, naming the leader, its members and the bus they share; the bus broker reads fleet-config once at start and again only on a reload request, never on a timer. Members absent from the file are not removed from the bus: they stay enrolled and parked, so a later launch brings them back without a new enrolment. The file is the record of who belongs; the bus roster is only who is connected now. Editing the file by hand is allowed, but run the checker afterwards, because a member listed twice makes the launcher start two sessions for one repository and both of them then answer every message. A fleet with no file falls back to the leader alone, which is safe but quiet: nothing is launched and nothing reports that members are missing. Comments in the file start with a hash and run to the end of the line, and blank lines are ignored, so the layout can be grouped by host without changing what it means.\",\"retired\":false,\"lines\":[]}],\"count\":3,\"total_matches\":3,\"limited\":false,\"coverage\":{\"scope\":\"all\",\"config_dir\":\"/home/op/.claude/\",\"projects_dir\":\"/home/op/.claude/projects/\",\"stores\":[{\"name\":\"-home-op-ws-alpha\",\"path\":\"/home/op/.claude/projects/-home-op-ws-alpha/memory/\",\"exists\":true}],\"pages_scanned\":7,\"pages_skipped\":{},\"pages_capped\":0,\"subdirectories_not_searched\":0,\"hidden_retired\":1,\"limit\":5,\"offset\":0,\"store\":{\"name\":\"-home-op-ws-alpha\",\"found\":true}}}"
          }
        ],
        "isError": false
      }
    },
    "fleet-config": {
      "args": {
        "query": "fleet-config",
        "scope": "all",
        "store": "-home-op-ws-alpha",
        "hide_retired": true,
        "limit": 5,
        "context": 0
      },
      "outcome": "resolved",
      "reply": {
        "content": [
          {
            "type": "text",
            "text": "{\"results\":[{\"file\":\"/home/op/.claude/projects/-home-op-ws-alpha/memory/fleet-config-layout.md\",\"store\":\"-home-op-ws-alpha\",\"name\":\"fleet-config-layout\",\"description\":\"fleet-config holds one file per fleet, naming the leader, its members and the bus they share; the bus broker reads fleet-config once at start and again only on a reload request, never on a timer. Members absent from the file are not removed from the bus: they stay enrolled and parked, so a later launch brings them back without a new enrolment. The file is the record of who belongs; the bus roster is only who is connected now. Editing the file by hand is allowed, but run the checker afterwards, because a member listed twice makes the launcher start two sessions for one repository and both of them then answer every message. A fleet with no file falls back to the leader alone, which is safe but quiet: nothing is launched and nothing reports that members are missing. Comments in the file start with a hash and run to the end of the line, and blank lines are ignored, so the layout can be grouped by host without changing what it means.\",\"retired\":false,\"lines\":[]}],\"count\":1,\"total_matches\":1,\"limited\":false,\"coverage\":{\"scope\":\"all\",\"config_dir\":\"/home/op/.claude/\",\"projects_dir\":\"/home/op/.claude/projects/\",\"stores\":[{\"name\":\"-home-op-ws-alpha\",\"path\":\"/home/op/.claude/projects/-home-op-ws-alpha/memory/\",\"exists\":true}],\"pages_scanned\":7,\"pages_skipped\":{},\"pages_capped\":0,\"subdirectories_not_searched\":0,\"hidden_retired\":0,\"limit\":5,\"offset\":0,\"store\":{\"name\":\"-home-op-ws-alpha\",\"found\":true}}}"
          }
        ],
        "isError": false
      }
    },
    "no-match": {
      "args": {
        "query": "quokka",
        "scope": "all",
        "store": "-home-op-ws-alpha",
        "hide_retired": true,
        "limit": 5,
        "context": 0
      },
      "outcome": "resolved",
      "reply": {
        "content": [
          {
            "type": "text",
            "text": "{\"results\":[],\"count\":0,\"total_matches\":0,\"limited\":false,\"coverage\":{\"scope\":\"all\",\"config_dir\":\"/home/op/.claude/\",\"projects_dir\":\"/home/op/.claude/projects/\",\"stores\":[{\"name\":\"-home-op-ws-alpha\",\"path\":\"/home/op/.claude/projects/-home-op-ws-alpha/memory/\",\"exists\":true}],\"pages_scanned\":7,\"pages_skipped\":{},\"pages_capped\":0,\"subdirectories_not_searched\":0,\"hidden_retired\":0,\"limit\":5,\"offset\":0,\"store\":{\"name\":\"-home-op-ws-alpha\",\"found\":true}}}"
          }
        ],
        "isError": false
      }
    },
    "error": {
      "args": {
        "query": "",
        "scope": "all",
        "store": "-home-op-ws-alpha",
        "hide_retired": true,
        "limit": 5,
        "context": 0
      },
      "outcome": "resolved",
      "reply": {
        "content": [
          {
            "type": "text",
            "text": "memory-search: query must contain at least one term."
          }
        ],
        "isError": true
      }
    }
  }
}
