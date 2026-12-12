BLOCKED: I cannot reach amilyn at all, so none of the four readings beta dispatched were taken.
NEEDS:   A working credential for `ssh -o BatchMode=yes op@amilyn.example.invalid` (the literal
         first pre-cleared invocation, copied from the 2026-07-25 section, not reconstructed).
WHY:     beta dispatched a read-only diagnostic to decide whether the next apply to amilyn takes
         four live zones dark. op is waiting on it.
SCOPE:   Read-only shell on amilyn as `op`. Authorises no write, no restart, no deploy, no zone
         touch, and nothing as root.
