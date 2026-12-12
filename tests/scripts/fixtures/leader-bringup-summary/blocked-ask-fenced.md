```
BLOCKED: the full test gate cannot pass: host-cli-test's new memory case runs the repo's
         bin/ watcher binary, built Oct 13.
NEEDS:   op to run, in this session:  ! make -C /home/op/ws/alpha bus-watch bus-host
WHY:     the auto-mode classifier refused that build for the executor and again for the leader.
         It writes only bin/ in the repo (gitignored); the installed copies are separate files
         and the live service runs those. Nothing is installed.
UNBLOCKS: rebuilt bin/ -> re-run host-cli-test -> gate passes -> branch push.
```
