---
name: bus-broker-restart
description: The bus broker is restarted only by retiring it and starting a fresh one on current code; a restart in place loses the cursor of every reader that was mid-read. The fresh broker replays the write-ahead log from the last checkpoint, and readers reconnect on their own within one poll interval. Never signal the broker with SIGKILL: it leaves the log lock held until the next host boot. When a restart is needed during a run, park the readers first, then retire, then start, then unpark, and confirm each reader reports its cursor before resuming work. A broker started from a stale build is the most common cause of messages that arrive twice, so check the build stamp in its first log line before trusting it. The retire step waits for the last reader to leave before it rotates the log, and a reader that never leaves holds the rotation back until the operator removes it from the roster by hand. Two brokers on one host are refused at start, because both would append to the same log and the second one would win every race for the lock.
status: active
status_reason: the procedure used for the last three restarts
---
Details of the retire and start sequence.
