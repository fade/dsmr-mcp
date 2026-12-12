export default {
  "query": "ledger",
  "store": "-home-op-ws-alpha",
  "capturedAt": "2026-12-12T20:48:10Z",
  "request": {
    "jsonrpc": "2.0",
    "id": 1,
    "method": "tools/call",
    "params": {
      "name": "memory-search",
      "arguments": {
        "query": "ledger",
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
          "text": "2 of 2 matching pages for \"ledger\" (scope all, 1 store searched, 7 pages scanned, 0 skipped).\n\n  [status: active] -home-op-ws-alpha/ledger-rounding.md  \"ledger-rounding\"  reason: confirmed against the report totals after the currency change\n      Ledger totals round half-even once, at the posting boundary, never per line; reports read the rounded total and never round again.\n\n  -home-op-ws-alpha/posting-order.md  \"posting-order\"\n      Each posting writes the ledger entry before the settlement record, so a crash between the two leaves a ledger line with no settlement, which the nightly check repairs.\n"
        }
      ],
      "structuredContent": {
        "results": [
          {
            "file": "/home/op/.claude/projects/-home-op-ws-alpha/memory/ledger-rounding.md",
            "store": "-home-op-ws-alpha",
            "name": "ledger-rounding",
            "description": "Ledger totals round half-even once, at the posting boundary, never per line; reports read the rounded total and never round again.",
            "retired": false,
            "lines": [],
            "status": [
              "active"
            ],
            "status_reason": "confirmed against the report totals after the currency change"
          },
          {
            "file": "/home/op/.claude/projects/-home-op-ws-alpha/memory/posting-order.md",
            "store": "-home-op-ws-alpha",
            "name": "posting-order",
            "description": "Each posting writes the ledger entry before the settlement record, so a crash between the two leaves a ledger line with no settlement, which the nightly check repairs.",
            "retired": false,
            "lines": []
          }
        ],
        "count": 2,
        "total_matches": 2,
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
          "file": "/home/op/.claude/projects/-home-op-ws-alpha/memory/ledger-rounding.md",
          "store": "-home-op-ws-alpha",
          "name": "ledger-rounding",
          "description": "Ledger totals round half-even once, at the posting boundary, never per line; reports read the rounded total and never round again.",
          "retired": false,
          "lines": [],
          "status": [
            "active"
          ],
          "status_reason": "confirmed against the report totals after the currency change"
        },
        {
          "file": "/home/op/.claude/projects/-home-op-ws-alpha/memory/posting-order.md",
          "store": "-home-op-ws-alpha",
          "name": "posting-order",
          "description": "Each posting writes the ledger entry before the settlement record, so a crash between the two leaves a ledger line with no settlement, which the nightly check repairs.",
          "retired": false,
          "lines": []
        }
      ],
      "count": 2,
      "total_matches": 2,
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
