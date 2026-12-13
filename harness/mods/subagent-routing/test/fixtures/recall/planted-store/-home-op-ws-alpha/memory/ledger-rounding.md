---
name: ledger-rounding
description: Ledger totals round half-even once, at the posting boundary, never per line; reports read the rounded total and never round again.
status: active
status_reason: confirmed against the report totals after the currency change
---
Rounding per line drifted the monthly total by a few cents. One rounding step at the
boundary keeps the report and the export equal.
