---
name: posting-order
description: Each posting writes the ledger entry before the settlement record, so a crash between the two leaves a ledger line with no settlement, which the nightly check repairs.
---
The opposite order left records that pointed at nothing.
