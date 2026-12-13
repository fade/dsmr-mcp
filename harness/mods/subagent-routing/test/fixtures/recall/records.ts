// Record files written for the recall tests: an architecture document whose
// headings the record search reads, and two agent definitions, one carrying a
// work-product standards section and one without. None is copied from a real
// repository.

/** An architecture document in org form. */
export const ARCHITECTURE = `#+TITLE: alpha architecture

* Coordination bus
The readers and the broker share one write-ahead log.

** The bus broker and fleet-config
The broker reads the fleet file at start.

* Busy ports
A port another process holds reads as an absent service.

* Ledger
#+begin_src sh
* not a heading inside a source block
#+end_src
`

/** The lines of the standards section in DEFINITION, exactly. */
export const STANDARDS = `## Work-product standards

- Commit messages name the change and its reason, never the tool that wrote it.
- Shipped text carries no planning index and no long dash.`

/** An agent definition carrying the standards section between two other headings. */
export const DEFINITION = `---
name: lisp-developer
description: Common Lisp specialist.
---
# Lisp Developer

## Approach
- Read before writing.

${STANDARDS}

## Role
Specialized agent for Common Lisp development.
`

/** An agent definition with no standards section. */
export const DEFINITION_WITHOUT = `---
name: gsd-planner
description: Plans a phase.
---
# Planner

## Approach
- Plan before acting.

## Role
Writes plans.
`
