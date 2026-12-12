    BLOCKED: the acceptance gate for the declared-port-set work. Nothing is half-done.
    NEEDS:   (1) beta PR #35 LANDED. Not new work - the named set is built. This is also why the
             three shipped-doc changes must come off the old commit: the revised document describes
             that named set, which exists on no merged branch, so the document lands WITH #35.
             (2) a named instrument that can read the agent's socket map INSIDE the guest.
    WHY:     (1) without the named set the guest has no admit path for a declared port, so every
             scenario row about a two-port node still asserts a node shape no guest can be put into.
             (2) the inspection tool is ABSENT FROM THE GUEST BY DESIGN, and its absence is an
             asserted criterion in a sibling gate.
