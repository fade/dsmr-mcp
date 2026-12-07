;;;; tests/bus/watch-test.lisp
;;;; SPDX-License-Identifier: AGPL-3.0-or-later
;;;;
;;;; Zebra tests for the cross-agent bus wakeup watcher. The load-bearing
;;;; properties: the watcher fires on a seq strictly above its arm-time baseline
;;;; (so an agent's own just-published message, which is at-or-below the baseline
;;;; once it re-arms, never wakes it), it self-recycles to NIL when the idle
;;;; window passes with nothing new, it tolerates a missing/empty WAL, and the
;;;; streaming step emits exactly one signal per new message, and the streaming
;;;; LOOP coalesces each poll's batch into a single wake carrying the highest seq
;;;; it turned up. The watch loop is a named function exercised directly
;;;; in-process, with no subprocess and no real waiting.

;; Package evolution guard
(eval-when (:compile-toplevel :load-toplevel :execute)
  (let ((pkg (find-package '#:dsmr-mcp/tests/bus/watch-test)))
    (when pkg
      (sb-ext:without-package-locks (delete-package pkg)))))

(defpackage #:dsmr-mcp/tests/bus/watch-test
  (:use #:cl #:zebra)
  (:import-from #:dsmr-mcp/src/bus/wal
                #:scan
                #:append-record
                ;; the incremental-read machinery the poll path now rides on
                #:make-reader
                #:reader-offset
                ;; the record accessor, for the poll step that hands records
                ;; back rather than reducing them to their seqs
                #:record-seq)
  (:import-from #:dsmr-mcp/src/bus/envelope
                #:agent-id
                #:encode-id
                #:wrap-envelope)
  (:import-from #:dsmr-bus-watch/src/bus/watch
                #:watch-until-foreign
                #:watch-stream
                #:poll-new
                #:poll-new-records
                #:default-wal-path
                #:default-cursors-dir
                #:default-watch-dir
                ;; internal: argument parsing, identity resolution and baseline
                ;; arming are only observable through main otherwise, and each
                ;; carries behavior worth pinning on its own
                #:%parse-args
                ;; internal: the bounded poll step both loops now share. Its
                ;; restart verdict is the whole of the rotation defence and is
                ;; not observable through the loops' return values.
                #:%poll-forward
                ;; internal: the text of a wake line. The seq has to stay at
                ;; the front of it, since every armed watcher in the fleet
                ;; filters this stream on that prefix, and reading it back is
                ;; the only way to hold that shape without running a watcher.
                #:%signal-line
                #:%highest-foreign-seq
                #:%resolve-self-id
                #:%resolve-bus
                #:%resolve-baseline
                #:%cursor-path
                ;; internal: the line --check-live prints. Extracted from the
                ;; probe so the answer can be read as a value instead of being
                ;; inferred from a process that exits as it speaks.
                #:%liveness-line
                ;; internal: the line and exit status --check-live answers
                ;; with, computed without printing or exiting.
                #:%check-live-answer
                ;; internal: the paths a watch resolves and the beat its poll
                ;; loop writes, taken out of main so a beat can be written as
                ;; main writes it without starting a process.
                #:%watch-paths
                #:%poll-beat
                #:opt-wal
                #:opt-bus
                #:opt-after
                #:opt-agent
                #:opt-namespace
                #:opt-agent-id
                #:opt-cursors-dir
                #:opt-stream-p
                #:opt-poll-ms
                #:opt-recycle-seconds
                #:opt-check-p
                #:opt-live-window-seconds
                #:opt-help-p
                ;; internal: the detached-watcher and stall machinery. The
                ;; processes they govern are tested across the process boundary
                ;; in the integration suite; the decisions they make are pure
                ;; and pinned here.
                #:opt-detach-p
                #:opt-detached-child-p
                #:opt-reap-p
                #:opt-all-buses-p
                #:opt-stall-seconds
                #:%effective-stall-seconds
                #:%stalled-p
                #:%detach-stem
                #:%legacy-detach-stem
                #:%identity-hash
                #:%normalise-agent-id
                #:%child-args
                #:%shell-quote
                #:%monitor-command
                #:%pid-file-contents
                ;; internal: the log follower behind --wake and the reader
                ;; count behind --check-live. Both are decisions about files
                ;; that the test image can make and check directly; the
                ;; binary's use of them is covered in the integration suite.
                #:opt-wake-p
                #:opt-wake-seconds
                #:%wake-deadline-ms
                #:%idle-line
                #:make-follower
                #:fol-stream
                #:%follow-open
                #:%follow-lines
                #:%wake-wait
                #:%log-readers
                ;; internal: the rule that decides when unheard mail becomes a
                ;; deafness alarm. The watcher only feeds it samples, so the
                ;; rule itself is pure and its boundaries are pinned here.
                #:make-deaf-state
                #:deaf-state-unheard-since
                #:deaf-state-latched
                #:%deaf-step
                #:%notify-text
                #:%notify-environment
                #:%gdbus-notify-args
                #:opt-deaf-seconds
                #:opt-park-p
                #:opt-unpark-p
                ;; internal: the severity floor of the fleet-log wake.
                #:opt-min-level
                #:%parse-min-level
                #:%fleet-floor
                #:%fleet-line-qualifies-p
                #:%fleet-start
                #:%fleet-resume-position
                #:%fleet-wake-pass
                #:%read-offset
                #:%write-offset)
  (:import-from #:dsmr-mcp/src/bus/hostfiles
                #:fleet-line-level)
  (:import-from #:dsmr-mcp/tests/support/fleet-log-lines
                #:*recorded-info-roster-gap*
                #:*recorded-info-recovered*
                #:*recorded-warn-memory-pressure*
                #:*recorded-error-unrelieved*)
  ;; The heartbeat helpers moved to a shared leaf so the watcher (writer) and the
  ;; MCP core (reader) share one implementation of the beat filename and format.
  ;; The pure liveness decision and its file-backed classifier both carry behavior
  ;; a caller depends on but cannot observe through main alone.
  ;; The bus a watch arms on is derived and validated by the shared selector
  ;; leaf; the refusal is what stops a bad name arming on the shared bus.
  (:import-from #:dsmr-mcp/src/bus/selector
                #:invalid-bus-name)
  (:import-from #:dsmr-mcp/src/bus/heartbeat
                #:beat-path
                #:write-beat
                #:beat-status
                #:beat-liveness
                #:read-beat
                #:hello-path
                #:server-hello-path
                #:server-hello-files
                #:write-hello
                #:read-hello
                #:remove-hello
                #:remove-dead-server-hellos)
  ;; internal: the hello writer the MCP server calls at startup, so the server
  ;; side and the probe side are held to one identity.
  (:import-from #:dsmr-mcp/src/run
                #:%write-server-hello
                #:%remove-server-hello
                #:*server-hello-path*))

(in-package #:dsmr-mcp/tests/bus/watch-test)

;;; helpers (local copies of the wal-test fixtures; do not cross-import test pkgs)

(defun temp-wal ()
  (uiop:with-temporary-file (:pathname p :keep t :type "wal" :prefix "dsmr-bus-watch-")
    p))

(defmacro with-wal ((var) &body body)
  `(let ((,var (temp-wal)))
     (unwind-protect (progn ,@body)
       (ignore-errors (delete-file ,var)))))

(defun write-good-wal (path n &optional (body "x"))
  "Append N contiguous good records 1..N."
  (loop for s from 1 to n do (append-record path s body)))

;;; tests ---------------------------------------------------------------------

(define-test fires-when-record-already-above-baseline
  ;; Level-triggered: a qualifying record present at arm returns on the first poll.
  (with-wal (w)
    (write-good-wal w 3)
    (is = 3 (watch-until-foreign w 0 :poll-ms 5 :recycle-seconds 5))))

(define-test does-not-fire-when-nothing-exceeds-baseline
  ;; Baseline at the current max — the agent's own latest message — never wakes it.
  (with-wal (w)
    (write-good-wal w 3)
    (false (watch-until-foreign w 3 :poll-ms 5 :recycle-seconds 0.05))))

(define-test fires-when-record-appended-after-arm
  ;; Append then poll: the new seq is found on the next scan.
  (with-wal (w)
    (write-good-wal w 2)
    (append-record w 3 "x")
    (is = 3 (watch-until-foreign w 2 :poll-ms 5 :recycle-seconds 5))))

(define-test explicit-baseline-ignores-lower-and-equal
  ;; --after-style baseline: equal/lower seqs are ignored; the next higher fires.
  (with-wal (w)
    (write-good-wal w 3)
    (false (watch-until-foreign w 3 :poll-ms 5 :recycle-seconds 0.05))
    (append-record w 4 "x")
    (is = 4 (watch-until-foreign w 3 :poll-ms 5 :recycle-seconds 5))))

(define-test self-recycles-on-empty-wal
  ;; Missing/empty WAL: baseline 0, scan returns 0, recycles to NIL — no error.
  (with-wal (w)
    (ignore-errors (delete-file w))   ; ensure the file does not exist
    (false (watch-until-foreign w 0 :poll-ms 5 :recycle-seconds 0.05))))

(define-test streaming-emits-one-signal-per-new-seq
  ;; The streaming step emits exactly one signal per new message across appends.
  (with-wal (w)
    (let ((seen '()))
      (flet ((collect (s) (push s seen)))
        (let ((cursor 0))
          (append-record w 1 "x")
          (setf cursor (poll-new w cursor #'collect))
          (append-record w 2 "x")
          (setf cursor (poll-new w cursor #'collect))
          (is = 2 cursor)
          (is equal '(1 2) (nreverse seen)))))))

(defun call-capturing-stderr (thunk)
  "Run THUNK with *error-output* redirected, and return (values result text).
   The watcher's degradations are only observable as stderr diagnostics, so the
   text is as much part of the contract as the value."
  (let* ((stream (make-string-output-stream))
         (result (let ((*error-output* stream)) (funcall thunk))))
    (values result (get-output-stream-string stream))))

(defmacro capturing-stderr (&body body)
  `(call-capturing-stderr (lambda () ,@body)))

(defun call-capturing-stdout (thunk)
  "Run THUNK with *standard-output* redirected, and return (values result text).
   Stdout is the signal channel, so what a watch prints there is the contract a
   monitor actually reads: a test that only inspects the emit callback would
   pass on a watcher that printed something else entirely."
  (let* ((stream (make-string-output-stream))
         (result (let ((*standard-output* stream)) (funcall thunk))))
    (values result (get-output-stream-string stream))))

(defmacro capturing-stdout (&body body)
  `(call-capturing-stdout (lambda () ,@body)))

(defun call-with-env-agent (value thunk)
  "Run THUNK with DSMR_BUS_AGENT set to VALUE (a NIL VALUE unsets it), then put
   the inherited value back. Every one of these tests runs inside this, because
   the developer's own shell exports DSMR_BUS_AGENT and an unbound test would
   quietly resolve their identity instead of the fixture's."
  (let ((previous (uiop:getenv "DSMR_BUS_AGENT")))
    (flet ((apply-env (v)
             (if v
                 (sb-posix:setenv "DSMR_BUS_AGENT" v 1)
                 (ignore-errors (sb-posix:unsetenv "DSMR_BUS_AGENT")))))
      (unwind-protect
           (progn (apply-env value) (funcall thunk))
        (apply-env previous)))))

(defmacro with-env-agent ((value) &body body)
  `(call-with-env-agent ,value (lambda () ,@body)))

(defun call-with-env-selector (value thunk)
  "Run THUNK with DSMR_BUS_SELECTOR set to VALUE (a NIL VALUE unsets it), then
   put the inherited value back. Same reason as the agent-name fixture: a
   developer running these in a direnv shell already exports a selector, and an
   unbound test would resolve their fleet's bus instead of the fixture's."
  (let ((previous (uiop:getenv "DSMR_BUS_SELECTOR")))
    (flet ((apply-env (v)
             (if v
                 (sb-posix:setenv "DSMR_BUS_SELECTOR" v 1)
                 (ignore-errors (sb-posix:unsetenv "DSMR_BUS_SELECTOR")))))
      (unwind-protect
           (progn (apply-env value) (funcall thunk))
        (apply-env previous)))))

(defmacro with-env-selector ((value) &body body)
  `(call-with-env-selector ,value (lambda () ,@body)))

(defmacro with-cursors-dir ((var) &body body)
  "Bind VAR to a fresh empty cursor directory and remove it afterwards. The
   random suffix is seeded per call: SBCL's default random state repeats across
   fresh images, so an unseeded name would collide between runs and an
   absence assertion would flake on a leftover directory."
  `(let ((,var (ensure-directories-exist
                (merge-pathnames
                 (format nil "dsmr-bus-watch-cursors-~D-~D/"
                         (sb-posix:getpid)
                         (random 100000000 (make-random-state t)))
                 (uiop:temporary-directory)))))
     (unwind-protect (progn ,@body)
       (ignore-errors (uiop:delete-directory-tree ,var :validate t)))))

(defun write-cursor (cursors-dir self-id seq)
  "Seed SELF-ID's cursor under CURSORS-DIR at SEQ, in the same on-disk shape the
   owning consumer writes."
  (with-open-file (out (%cursor-path self-id cursors-dir)
                       :direction :output
                       :if-exists :supersede
                       :if-does-not-exist :create)
    (prin1 seq out))
  seq)

(defun append-from (path seq self-id &optional (text "x"))
  "Append record SEQ to PATH as published by SELF-ID. A NIL SELF-ID writes the
   raw text with no envelope at all — a legacy message from an old-core
   publisher."
  (append-record path seq (if self-id (wrap-envelope "c1" self-id text) text))
  seq)

(defun append-addressed (path seq self-id to &optional (text "x"))
  "Append record SEQ to PATH as published by SELF-ID and addressed to TO, using
   the shared envelope leaf rather than a hand-built body. Building the wire
   string here would let this file and the publisher disagree about the format
   the watcher is supposed to be reading."
  (append-record path seq (wrap-envelope "c1" self-id text :to to))
  seq)

(define-test unknown-flag-warns-and-parsing-continues
  ;; A mistyped flag must not deafen the agent: it is named on stderr, skipped,
  ;; and the flags around it still take effect.
  (multiple-value-bind (opts err)
      (capturing-stderr (%parse-args (list "--bogus" "--poll-ms" "250")))
    (is = 250 (opt-poll-ms opts))
    (is = 600 (opt-recycle-seconds opts))
    (false (opt-wal opts))
    (false (opt-after opts))
    (true (search "--bogus" err))))

(define-test unparseable-value-keeps-that-flags-default
  ;; A value that will not parse costs its own flag only, never the whole run.
  (multiple-value-bind (opts err)
      (capturing-stderr (%parse-args (list "--poll-ms" "banana"
                                           "--recycle-seconds" "30")))
    (is = 1000 (opt-poll-ms opts))
    (is = 30 (opt-recycle-seconds opts))
    (true (search "--poll-ms" err))))

(define-test dangling-value-flag-warns-and-resolves-nothing
  ;; A value-taking flag at the very end of argv has nothing to consume.
  (multiple-value-bind (opts err)
      (capturing-stderr (%parse-args (list "--agent")))
    (false (opt-agent opts))
    (true (search "--agent" err))))

(define-test identity-flags-parse
  (let ((opts (%parse-args (list "--agent" "runciter"
                                 "--namespace" "/p"
                                 "--agent-id" "/p/runciter"
                                 "--cursors-dir" "/tmp/cursors/"))))
    (is equal "runciter" (opt-agent opts))
    (is equal "/p" (opt-namespace opts))
    (is equal "/p/runciter" (opt-agent-id opts))
    (is equal "/tmp/cursors/" (opt-cursors-dir opts))))

(define-test previously-supported-flags-parse-unchanged
  ;; Every combination the arm wrapper passes today, plus the operator-facing
  ;; overrides, must land on the same values they did before the flags grew.
  (let ((opts (%parse-args (list "--wal" "/tmp/x.wal" "--after" "7" "--stream"))))
    (is equal "/tmp/x.wal" (opt-wal opts))
    (is = 7 (opt-after opts))
    (true (opt-stream-p opts)))
  (dolist (cadence '(("500" "60") ("1000" "120") ("1000" "300") ("1000" "600")))
    (destructuring-bind (poll recycle) cadence
      (let ((opts (%parse-args (list "--poll-ms" poll "--recycle-seconds" recycle))))
        (is = (parse-integer poll) (opt-poll-ms opts))
        (is = (parse-integer recycle) (opt-recycle-seconds opts))
        (false (opt-stream-p opts))
        (false (opt-wal opts))
        (false (opt-after opts)))))
  (true (opt-help-p (%parse-args (list "--help"))))
  (true (opt-help-p (%parse-args (list "-h")))))

(define-test bus-flag-parses
  ;; The flag exists so a generated arm line an operator reads says which bus it
  ;; arms on. Absent, the record carries nothing and the default bus is meant.
  (is equal "valis" (opt-bus (%parse-args (list "--bus" "valis"))))
  (false (opt-bus (%parse-args '())))
  ;; It sits beside the other identity flags and does not disturb them.
  (let ((opts (%parse-args (list "--bus" "valis"
                                 "--agent" "runciter"
                                 "--namespace" "/p"))))
    (is equal "valis" (opt-bus opts))
    (is equal "runciter" (opt-agent opts))
    (is equal "/p" (opt-namespace opts))))

(define-test dangling-bus-flag-warns-and-resolves-nothing
  ;; A dangling --bus degrades exactly as every other value-taking flag does:
  ;; named on stderr, then ignored, leaving the watcher on the default bus
  ;; rather than refusing to start.
  (with-env-selector (nil)
    (multiple-value-bind (opts err)
        (capturing-stderr (%parse-args (list "--bus")))
      (false (opt-bus opts))
      (true (search "--bus" err))
      (false (%resolve-bus opts)))))

(define-test bus-resolves-from-flag-then-environment
  ;; The same order the agent name resolves by, reading the same variable the
  ;; .envrc stanza declares and the MCP session resolves its bus from, so the
  ;; watcher and the session it serves cannot land on different buses.
  (with-env-selector (nil)
    (is equal "valis" (%resolve-bus (%parse-args (list "--bus" "valis"))))
    (false (%resolve-bus (%parse-args '()))))
  (with-env-selector ("fromenv")
    (is equal "fromenv" (%resolve-bus (%parse-args '())))
    (is equal "valis" (%resolve-bus (%parse-args (list "--bus" "valis")))))
  ;; An empty environment value reads as absent, not as a bus called "".
  (with-env-selector ("")
    (false (%resolve-bus (%parse-args '())))))

(define-test an-unusable-bus-name-is-refused-not-downgraded
  ;; The one refusal in a binary that otherwise favours availability. Falling
  ;; back to the shared bus here would arm a watch nobody is publishing to,
  ;; which reports healthy and never fires.
  (with-env-selector (nil)
    (fail (%resolve-bus (%parse-args (list "--bus" "nope-not-a/name")))
          'invalid-bus-name)
    (fail (%resolve-bus (%parse-args (list "--bus" "cursors")))
          'invalid-bus-name))
  (with-env-selector ("nope-not-a/name")
    (fail (%resolve-bus (%parse-args '())) 'invalid-bus-name)
    ;; And an explicit good name still wins over a bad environment value.
    (is equal "valis" (%resolve-bus (%parse-args (list "--bus" "valis"))))))

(define-test identity-name-resolves-from-flag-then-environment
  ;; The same order the MCP session uses: explicit name, then DSMR_BUS_AGENT,
  ;; with an empty environment value reading as absent.
  (with-env-agent (nil)
    (is equal (agent-id "/p" :name "flagged")
        (%resolve-self-id (%parse-args (list "--agent" "flagged"
                                             "--namespace" "/p"))))
    (false (%resolve-self-id (%parse-args (list "--namespace" "/p")))))
  (with-env-agent ("fromenv")
    (is equal (agent-id "/p" :name "fromenv")
        (%resolve-self-id (%parse-args (list "--namespace" "/p"))))
    (is equal (agent-id "/p" :name "flagged")
        (%resolve-self-id (%parse-args (list "--agent" "flagged"
                                             "--namespace" "/p")))))
  (with-env-agent ("")
    (false (%resolve-self-id (%parse-args (list "--namespace" "/p"))))))

(define-test full-agent-id-is-taken-verbatim
  ;; A caller that already knows the whole id skips construction entirely.
  (with-env-agent ("fromenv")
    (is equal "/other/name"
        (%resolve-self-id (%parse-args (list "--agent-id" "/other/name"
                                             "--agent" "flagged"
                                             "--namespace" "/p"))))))

(define-test namespace-inferred-from-working-directory-says-so
  ;; The last-resort namespace still works, but never silently: watching the
  ;; wrong cursor because the operator was standing somewhere else is the bug
  ;; this warning exists to make visible.
  (with-env-agent (nil)
    (multiple-value-bind (self-id err)
        (capturing-stderr (%resolve-self-id (%parse-args (list "--agent" "a"))))
      (is equal (agent-id (namestring (uiop:getcwd)) :name "a") self-id)
      (true (search "working directory" err)))))

(define-test baseline-comes-from-the-agents-durable-cursor
  ;; The arm-window fix: a record between the last drain and this arm sits above
  ;; the cursor, so it is still reachable.
  (with-wal (w)
    (write-good-wal w 9)
    (with-cursors-dir (dir)
      (with-env-agent (nil)
        (let* ((opts (%parse-args (list "--agent" "runciter" "--namespace" "/p")))
               (self-id (%resolve-self-id opts)))
          (write-cursor dir self-id 4)
          (is = 4 (%resolve-baseline opts self-id w dir)))))))

(define-test absent-cursor-arms-at-head-never-at-zero
  ;; The structural stop on the fire loop. A missing cursor read as 0 would make
  ;; the whole log pending, fire, and — with the agent draining its real cursor
  ;; elsewhere — fire again on every poll for as long as the watcher lives.
  (with-wal (w)
    (write-good-wal w 9)
    (with-cursors-dir (dir)
      (with-env-agent (nil)
        (let* ((opts (%parse-args (list "--agent" "runciter" "--namespace" "/p")))
               (self-id (%resolve-self-id opts)))
          (multiple-value-bind (baseline err)
              (capturing-stderr (%resolve-baseline opts self-id w dir))
            (is = 9 baseline)
            (isnt = 0 baseline)
            (true (search (namestring (%cursor-path self-id dir)) err))
            ;; Twice over an unchanged fixture: the second arm must not drift
            ;; toward 0 either, since that is how the loop would start.
            (is = 9 (capturing-stderr
                      (%resolve-baseline opts self-id w dir)))))))))

(define-test unreadable-cursor-arms-at-head-never-at-zero
  ;; A cursor file holding something that is not a sequence number is as
  ;; untrustworthy as a missing one, and must degrade the same way.
  (with-wal (w)
    (write-good-wal w 6)
    (with-cursors-dir (dir)
      (with-env-agent (nil)
        (let* ((opts (%parse-args (list "--agent" "runciter" "--namespace" "/p")))
               (self-id (%resolve-self-id opts)))
          (with-open-file (out (%cursor-path self-id dir)
                               :direction :output
                               :if-exists :supersede
                               :if-does-not-exist :create)
            (write-string "not-a-seq" out))
          (multiple-value-bind (baseline err)
              (capturing-stderr (%resolve-baseline opts self-id w dir))
            (is = 6 baseline)
            (isnt = 0 baseline)
            (true (search "cursor" err))))))))

(define-test no-identity-degrades-to-the-head-baseline-and-warns
  ;; The pre-identity behavior, preserved exactly, but no longer silent.
  (with-wal (w)
    (write-good-wal w 5)
    (with-cursors-dir (dir)
      (with-env-agent (nil)
        (let* ((opts (%parse-args '()))
               (self-id (%resolve-self-id opts)))
          (false self-id)
          (multiple-value-bind (baseline err)
              (capturing-stderr (%resolve-baseline opts self-id w dir))
            (is = 5 baseline)
            (true (search "no agent identity" err))))))))

(define-test explicit-after-outranks-the-cursor-baseline
  ;; The operator's manual override keeps the precedence it has always had.
  (with-wal (w)
    (write-good-wal w 9)
    (with-cursors-dir (dir)
      (with-env-agent (nil)
        (let* ((opts (%parse-args (list "--agent" "runciter"
                                        "--namespace" "/p"
                                        "--after" "2")))
               (self-id (%resolve-self-id opts)))
          (write-cursor dir self-id 4)
          (is = 2 (%resolve-baseline opts self-id w dir)))))))

(define-test our-own-publishes-never-fire-the-watch
  ;; The reason arming no longer depends on publishing first.
  (with-wal (w)
    (let ((me (agent-id "/p" :name "me")))
      (append-from w 1 me)
      (append-from w 2 me)
      (false (watch-until-foreign w 0 :poll-ms 5 :recycle-seconds 0.05
                                      :self-id me)))))

(define-test foreign-record-among-our-own-fires-with-its-own-seq
  ;; The fired seq is the foreign record's, not the log head's — the head here
  ;; belongs to this agent and is nothing to wake anyone for.
  (with-wal (w)
    (let ((me (agent-id "/p" :name "me"))
          (them (agent-id "/p" :name "them")))
      (append-from w 1 me)
      (append-from w 2 them)
      (append-from w 3 me)
      (is = 2 (watch-until-foreign w 0 :poll-ms 5 :recycle-seconds 5
                                       :self-id me)))))

(define-test legacy-unenveloped-record-fires
  ;; A body with no envelope carries no author. Reading that as "ours" would
  ;; drop real traffic every time a publisher lagged a core rebuild.
  (with-wal (w)
    (append-from w 1 nil "a plain body from an old-core publisher")
    (is = 1 (watch-until-foreign w 0 :poll-ms 5 :recycle-seconds 5
                                     :self-id (agent-id "/p" :name "me")))))

(define-test without-an-identity-every-record-fires
  ;; No self to recognize means no filter, byte for byte the old behavior.
  (with-wal (w)
    (append-from w 1 (agent-id "/p" :name "me"))
    (is = 1 (watch-until-foreign w 0 :poll-ms 5 :recycle-seconds 5))))

(define-test a-broadcast-still-fires-the-watch
  ;; The default case, pinned explicitly now that the filter asks a second
  ;; question: a record naming nobody is for everybody, and narrowing the filter
  ;; must not have narrowed it to nothing.
  (with-wal (w)
    (let ((me (agent-id "/p" :name "me"))
          (them (agent-id "/p" :name "them")))
      (append-from w 1 them)
      (is = 1 (watch-until-foreign w 0 :poll-ms 5 :recycle-seconds 5
                                       :self-id me)))))

(define-test mail-addressed-to-us-fires-the-watch
  ;; The point of the whole feature at this end: a message that names this
  ;; watcher's identity must wake it, exactly as a broadcast does.
  (with-wal (w)
    (let ((me (agent-id "/p" :name "me"))
          (them (agent-id "/p" :name "them")))
      (append-addressed w 1 them me)
      (is = 1 (watch-until-foreign w 0 :poll-ms 5 :recycle-seconds 5
                                       :self-id me)))))

(define-test mail-for-somebody-else-does-not-fire-the-watch
  ;; The reason the filter narrowed. Waking this agent for a message it will
  ;; never be shown burns a context window and returns nothing, so the watch
  ;; must sit through it and recycle on its own idle window instead.
  (with-wal (w)
    (let ((me (agent-id "/p" :name "me"))
          (them (agent-id "/p" :name "them"))
          (someone-else (agent-id "/p" :name "someone-else")))
      (append-addressed w 1 them someone-else)
      (false (watch-until-foreign w 0 :poll-ms 5 :recycle-seconds 0.05
                                      :self-id me)
             "other people's mail leaves the watch running to its recycle"))))

(define-test a-broadcast-fires-past-mail-for-somebody-else
  ;; Skipping someone else's mail must not skip what follows it, and the fired
  ;; seq is the broadcast's own rather than the head of the log.
  (with-wal (w)
    (let ((me (agent-id "/p" :name "me"))
          (them (agent-id "/p" :name "them"))
          (someone-else (agent-id "/p" :name "someone-else")))
      (append-addressed w 1 them someone-else)
      (append-from w 2 them)
      (append-addressed w 3 them someone-else)
      (is = 2 (watch-until-foreign w 0 :poll-ms 5 :recycle-seconds 5
                                       :self-id me)))))

(define-test without-an-identity-mail-for-somebody-else-still-fires
  ;; The no-identity branch is unchanged. With nothing resolved there is no self
  ;; to recognise and no addressee to compare, so everything counts, which is
  ;; the pre-identity behaviour and still the only safe reading: a watcher that
  ;; cannot tell whose mail it is must not decide it is not ours.
  (with-wal (w)
    (let ((them (agent-id "/p" :name "them"))
          (someone-else (agent-id "/p" :name "someone-else")))
      (append-addressed w 1 them someone-else)
      (is = 1 (watch-until-foreign w 0 :poll-ms 5 :recycle-seconds 5)))))

(define-test mail-addressed-to-us-before-the-arm-fires-on-the-first-poll
  ;; Level-triggered arming, over the narrowed filter. A message that landed
  ;; between the agent's last drain and this arm sits above the cursor, and it
  ;; must still be found on the first look rather than waiting for the next
  ;; record to come along.
  (with-wal (w)
    (let ((me (agent-id "/p" :name "me"))
          (them (agent-id "/p" :name "them")))
      (append-from w 1 me)
      (append-addressed w 2 them me)
      (is = 2 (watch-until-foreign w 0 :poll-ms 5 :recycle-seconds 5
                                       :self-id me)))))

(define-test streaming-skips-our-own-and-still-steps-over-them
  ;; One signal per foreign seq, and the cursor clears the skipped records so
  ;; the next poll does not re-examine them.
  (with-wal (w)
    (let ((me (agent-id "/p" :name "me"))
          (them (agent-id "/p" :name "them"))
          (seen '()))
      (flet ((collect (s) (push s seen)))
        (append-from w 1 me)
        (append-from w 2 them)
        (let ((cursor (poll-new w 0 #'collect me)))
          (is = 2 cursor)
          (is equal '(2) (reverse seen))
          (setf seen '())
          (append-from w 3 me)
          (append-from w 4 them)
          (setf cursor (poll-new w cursor #'collect me))
          (is = 4 cursor)
          (is equal '(4) (reverse seen)))))))

(define-test streaming-skips-mail-for-somebody-else-and-still-steps-over-it
  ;; The streaming step must ask the same question delivery asks. Emitting for
  ;; a third party's mail wakes a sister to read a bus that then shows it
  ;; nothing, and streaming is the mode a fleet actually arms. The cursor must
  ;; clear the withheld record all the same, or a quiet stretch of other
  ;; people's mail pins the log at the first one.
  (with-wal (w)
    (let ((me (agent-id "/p" :name "me"))
          (them (agent-id "/p" :name "them"))
          (someone-else (agent-id "/p" :name "someone-else"))
          (seen '()))
      (flet ((collect (s) (push s seen)))
        (append-addressed w 1 them someone-else)
        (append-from w 2 them)
        (let ((cursor (poll-new w 0 #'collect me)))
          (is = 2 cursor "the cursor clears the mail we were not shown")
          (is equal '(2) (reverse seen)
              "only the record we would be handed is emitted"))
        (setf seen '())
        ;; A step in which every record belongs to somebody else emits nothing
        ;; and still advances, which is what keeps the log from pinning.
        (append-addressed w 3 them someone-else)
        (append-addressed w 4 them someone-else)
        (let ((cursor (poll-new w 2 #'collect me)))
          (is = 4 cursor "a step holding nothing for us still advances")
          (is equal '() (reverse seen) "and emits nothing"))))))

(define-test watch-stream-emits-only-foreign-seqs
  ;; The whole streaming loop, not just one step of it.
  (with-wal (w)
    (let ((me (agent-id "/p" :name "me"))
          (them (agent-id "/p" :name "them"))
          (seen '()))
      (append-from w 1 me)
      (append-from w 2 them)
      (append-from w 3 me)
      (let ((final (watch-stream w 0 :poll-ms 5 :recycle-seconds 0.05
                                     :self-id me
                                     :emit (lambda (s &rest parties)
                                             (declare (ignore parties))
                                             (push s seen)))))
        (is = 3 final)
        (is equal '(2) (reverse seen))))))

(define-test streaming-wakes-once-per-poll-batch-carrying-the-highest-seq
  ;; The reader on the other end of the signal drains everything pending in one
  ;; call, so a burst that lands between two polls has to produce ONE wake and
  ;; not one per record. The extra wakes were never merely redundant: each one
  ;; costs the woken agent a whole turn to discover the work was already done.
  ;;
  ;; The burst is published from inside the poll thunk, on the second poll, so
  ;; it genuinely arrives between two reads rather than sitting there at arm.
  (with-wal (w)
    (let ((me (agent-id "/p" :name "me"))
          (them (agent-id "/p" :name "them"))
          (seen '())
          (polls 0))
      (flet ((publish-a-burst-on-the-second-poll ()
               (incf polls)
               (when (= polls 2)
                 (append-from w 1 them)
                 (append-from w 2 them)
                 (append-from w 3 them)
                 (append-from w 4 them))))
        (let ((final (watch-stream w 0 :poll-ms 5 :recycle-seconds 0.25
                                       :self-id me
                                       :emit (lambda (s &rest parties)
                                               (declare (ignore parties))
                                               (push s seen))
                                       :on-poll
                                       #'publish-a-burst-on-the-second-poll)))
          (is = 4 final)
          (is = 1 (length seen)
              "a four-record burst must wake the reader exactly once")
          (is equal '(4) seen
              "and that one wake must carry the highest seq of the batch"))))))

(define-test streaming-wakes-once-for-a-single-record
  ;; The degenerate batch, and most of the traffic on a quiet bus. Coalescing a
  ;; burst must not cost the ordinary case its wake, nor duplicate it.
  (with-wal (w)
    (let ((me (agent-id "/p" :name "me"))
          (them (agent-id "/p" :name "them"))
          (seen '())
          (polls 0))
      (flet ((publish-one-on-the-second-poll ()
               (incf polls)
               (when (= polls 2) (append-from w 1 them))))
        (let ((final (watch-stream w 0 :poll-ms 5 :recycle-seconds 0.25
                                       :self-id me
                                       :emit (lambda (s &rest parties)
                                               (declare (ignore parties))
                                               (push s seen))
                                       :on-poll #'publish-one-on-the-second-poll)))
          (is = 1 final)
          (is = 1 (length seen) "one record must produce exactly one wake")
          (is equal '(1) seen))))))

(define-test streaming-arm-coalesces-a-standing-backlog-into-one-wake
  ;; The same property on the first poll, which is the one that reads the whole
  ;; log. A backlog waiting at arm time is the largest batch a watch ever sees,
  ;; so it is also the worst case for one-wake-per-record: an agent coming back
  ;; up to a quiet stretch of mail would be woken once for every message in it.
  ;;
  ;; A recycle window of zero puts the deadline in the past, so the loop gets
  ;; exactly one poll and the count cannot be confused by a later one. The
  ;; trailing record is our own publish, which advances the cursor past the
  ;; wake it does not cause.
  (with-wal (w)
    (let ((me (agent-id "/p" :name "me"))
          (them (agent-id "/p" :name "them"))
          (seen '()))
      (append-from w 1 them)
      (append-from w 2 them)
      (append-from w 3 them)
      (append-from w 4 me)
      (let ((final (watch-stream w 0 :poll-ms 5 :recycle-seconds 0
                                     :self-id me
                                     :emit (lambda (s &rest parties)
                                             (declare (ignore parties))
                                             (push s seen)))))
        (is = 4 final "the cursor clears our own publish too")
        (is = 1 (length seen) "a standing backlog is one wake, not three")
        (is equal '(3) seen
            "carrying the highest seq we would actually be handed")))))

;;; heartbeat -----------------------------------------------------------------

(defmacro with-watch-dir ((var) &body body)
  "Bind VAR to a fresh empty heartbeat directory and remove it afterwards. The
   random suffix is seeded per call for the same reason WITH-CURSORS-DIR seeds
   its own: SBCL's default random state repeats across fresh images, so an
   unseeded name would collide between runs and a `dead`/absent assertion would
   flake on a leftover file."
  `(let ((,var (ensure-directories-exist
                (merge-pathnames
                 (format nil "dsmr-bus-watch-beats-~D-~D/"
                         (sb-posix:getpid)
                         (random 100000000 (make-random-state t)))
                 (uiop:temporary-directory)))))
     (unwind-protect (progn ,@body)
       (ignore-errors (uiop:delete-directory-tree ,var :validate t)))))

(define-test beat-liveness-is-dead-for-a-missing-file
  ;; No heartbeat at all is the `not running` case: an agent whose watch never
  ;; started, or one whose watch unwound cleanly and removed its beat.
  (with-watch-dir (dir)
    (let ((path (merge-pathnames "absent.beat" dir)))
      (is eq :dead (beat-liveness path 100)))))

(define-test beat-liveness-is-live-for-a-just-written-beat
  ;; A beat written this instant is well inside any sane window; a real live
  ;; watch rewrites it every poll, so its beat is never older than a poll.
  (with-watch-dir (dir)
    (let ((path (beat-path (agent-id "/p" :name "me") dir)))
      (write-beat path :mode :stream :baseline 3 :poll-ms 250)
      (multiple-value-bind (status age pid) (beat-liveness path 100)
        (is eq :live status)
        (true (integerp age))
        (is = (sb-posix:getpid) pid)))))

(define-test beat-status-threshold-is-inclusive-of-the-window
  ;; The pure age->status decision, tested straight across the boundary so the
  ;; threshold is pinned without any clock games: at-or-within is live, past is
  ;; stale.
  (is eq :live  (beat-status 0 5))
  (is eq :live  (beat-status 4 5))
  (is eq :live  (beat-status 5 5))
  (is eq :stale (beat-status 6 5))
  (is eq :stale (beat-status 100 5)))

(define-test beat-path-is-stable-for-a-given-identity
  ;; Write and check must name the same file byte for byte, so the path a self-id
  ;; maps to cannot depend on anything but the id and the directory.
  (with-watch-dir (dir)
    (let ((id (agent-id "/p" :name "runciter")))
      (is equal
          (namestring (beat-path id dir))
          (namestring (beat-path id dir))))))

(define-test every-liveness-answer-names-its-bus
  ;; D-05. The field is on every answer, the default bus included: a field that
  ;; appeared only for a named bus could not tell a watcher on the default bus
  ;; apart from a binary too old to know buses have names.
  (is equal "live pid=42 age_s=1 bus=valis" (%liveness-line :live 1 42 "valis"))
  (is equal "live pid=42 age_s=1 bus=default" (%liveness-line :live 1 42 nil))
  (is equal "stale pid=42 age_s=99 bus=valis" (%liveness-line :stale 99 42 "valis"))
  (is equal "stale pid=42 age_s=99 bus=default" (%liveness-line :stale 99 42 nil))
  (is equal "dead bus=valis" (%liveness-line :dead nil nil "valis"))
  (is equal "dead bus=default" (%liveness-line :dead nil nil nil))
  ;; An absent pid still renders as it always did; the bus field is appended,
  ;; never substituted for anything an agent already parses.
  (is equal "live pid=? age_s=1 bus=default" (%liveness-line :live 1 nil nil))
  ;; No line carries a newline: the probe owns the printing.
  (false (find #\Newline (%liveness-line :live 1 42 "valis"))))

(define-test the-unresolved-identity-answer-has-no-bus-to-name
  ;; The `unknown` line is deliberately not this function's business. No bus is
  ;; worth naming beside an identity that did not resolve: it would read as a
  ;; probe that found something. The probe prints that line itself, unchanged.
  (fail (%liveness-line :unknown nil nil "valis")))

(define-test a-named-bus-keeps-its-own-watcher-paths
  ;; D-19. One --check-live per joined bus only means something if the beat
  ;; files differ, and they differ because every path the watcher derives hangs
  ;; off the bus root. Two watchers for one identity on two buses can then not
  ;; overwrite each other's beat, or read each other's cursor.
  (let ((id (agent-id "/p" :name "runciter")))
    (isnt equal
          (beat-path id (default-watch-dir))
          (beat-path id (default-watch-dir "valis")))
    (isnt equal
          (beat-path id (default-watch-dir "valis"))
          (beat-path id (default-watch-dir "fulcrum")))
    (isnt equal (default-wal-path) (default-wal-path "valis"))
    (isnt equal (default-cursors-dir) (default-cursors-dir "valis"))
    ;; The named paths are the unnamed root plus one segment; the unnamed ones
    ;; carry no segment at all.
    (true (search "/valis/" (namestring (default-watch-dir "valis"))))
    (false (search "/valis/" (namestring (default-watch-dir))))
    ;; And nothing changes for a watcher with no bus: an absent name and an
    ;; explicit NIL both land on the paths the binary has always used.
    (is equal (namestring (default-wal-path)) (namestring (default-wal-path nil)))
    (is equal (namestring (default-cursors-dir))
        (namestring (default-cursors-dir nil)))
    (is equal (namestring (beat-path id (default-watch-dir)))
        (namestring (beat-path id (default-watch-dir nil))))))

(defun write-generation (path n &key (ts-base 1000) (body "xxxxxxxx"))
  "Empty PATH and write a fresh log of N contiguous records with deterministic
   timestamps. TS-BASE is what distinguishes one generation of the log from the
   next: two generations written with the same bodies put records of identical
   length carrying identical seqs at identical byte offsets, so the timestamp —
   and the CRC that covers it — is the only thing telling them apart. That is
   exactly the distinction a reader resuming from a remembered offset has to be
   able to make, so the fixture is built to remove every easier cue."
  (with-open-file (out path :direction :output :element-type '(unsigned-byte 8)
                            :if-exists :supersede :if-does-not-exist :create)
    (declare (ignore out)))
  (loop for s from 1 to n do (append-record path s body :ts (+ ts-base s)))
  path)

(defun run-poll-script (wal me &key reader)
  "Drive one fixed publish-and-poll script over WAL and return (values emitted
   cursors). With READER the polls are incremental; without one each poll builds
   its own throwaway reader and reads the whole log, which is what the watcher
   did before it carried a position. From out here the two must be
   indistinguishable, which is the point of driving them through one script."
  (let ((seen '())
        (cursors '())
        (cursor 0)
        (them (agent-id "/p" :name "them")))
    (labels ((collect (s) (push s seen))
             (advance (c)
               (let ((next (if reader
                               (poll-new wal c #'collect me reader)
                               (poll-new wal c #'collect me))))
                 (push next cursors)
                 next)))
      (append-from wal 1 me)
      (append-from wal 2 them)
      (append-from wal 3 them)
      (setf cursor (advance cursor))
      (append-from wal 4 me)
      (setf cursor (advance cursor))
      (setf cursor (advance cursor))       ; a quiet poll: nothing was published
      (append-from wal 5 them)
      (append-from wal 6 them)
      (advance cursor)
      (values (nreverse seen) (nreverse cursors)))))

(define-test incremental-polling-says-what-a-full-read-would-say
  ;; Differential: the same publish-and-poll script run twice, once reading only
  ;; what was appended since the last look and once reading the whole log every
  ;; time. Reading less must not mean seeing less — not the seqs emitted, and not
  ;; the cursor handed back at each step.
  (let (incremental-seen incremental-cursors full-seen full-cursors)
    (with-wal (w)
      (multiple-value-setq (incremental-seen incremental-cursors)
        (run-poll-script w (agent-id "/p" :name "me") :reader (make-reader))))
    (with-wal (w)
      (multiple-value-setq (full-seen full-cursors)
        (run-poll-script w (agent-id "/p" :name "me"))))
    (is equal '(2 3 5 6) full-seen)
    (is equal '(3 4 4 6) full-cursors)
    (is equal full-seen incremental-seen)
    (is equal full-cursors incremental-cursors)))

(define-test a-log-replaced-under-the-watch-is-reread-from-its-new-head
  ;; The trap a remembered byte offset walks into. A rotation empties the log and
  ;; the next broker numbers from 1 again, so a record of the same shape carrying
  ;; the very same seq lands at the very same offset, and the file can be longer
  ;; than before so its length gives nothing away either. A reader that asked only
  ;; "is there a good record where I stopped?" would pass that check, resume in
  ;; the middle of a log it has never read, and never mention anything below it —
  ;; a watch gone silently deaf while every integrity check it makes still passes.
  ;;
  ;; Both generations here are written with identical bodies and identical seqs,
  ;; so the timestamps, and the CRC covering them, are the only evidence the log
  ;; changed. Emitting all eight is what says that evidence was actually used;
  ;; emitting 6, 7 and 8 is precisely the failure being ruled out.
  (with-wal (w)
    (let ((reader (make-reader))
          (seen '()))
      (write-generation w 5 :ts-base 1000)
      (is = 5 (poll-new w 0 (lambda (s) (push s seen)) nil reader))
      (is equal '(1 2 3 4 5) (reverse seen))
      (setf seen '())
      (write-generation w 8 :ts-base 9000)
      (multiple-value-bind (cursor restarted)
          (poll-new w 5 (lambda (s) (push s seen)) nil reader)
        (true restarted "a replaced log must be reported as a restart, not read as growth")
        (is = 8 cursor)
        (is equal '(1 2 3 4 5 6 7 8) (reverse seen))))))

(define-test a-shorter-log-drags-the-cursor-back-instead-of-going-deaf
  ;; The other half of the same problem, and the one a cursor that only ever
  ;; climbs gets wrong. When the replacement log is SHORTER than the seq the watch
  ;; was holding, keeping the larger of the two leaves the watch parked above
  ;; every seq the new log will ever produce: it polls forever, reports itself
  ;; healthy, and can never fire again. The cursor has to come back down with the
  ;; log, because the two numbers count different logs.
  (with-wal (w)
    (let ((reader (make-reader))
          (seen '()))
      (write-generation w 6 :ts-base 1000)
      (is = 6 (poll-new w 0 (lambda (s) (push s seen)) nil reader))
      (setf seen '())
      (write-generation w 2 :ts-base 5000)
      (multiple-value-bind (cursor restarted)
          (poll-new w 6 (lambda (s) (push s seen)) nil reader)
        (true restarted "a truncated log must be reported as a restart")
        (is = 2 cursor)
        (is equal '(1 2) (reverse seen))))))

(define-test a-message-that-landed-before-the-arm-fires-on-the-first-poll
  ;; The window between an agent draining the bus and its watch coming back up.
  ;; A message that lands in there is already on disk before anything is
  ;; watching, so a watch waiting for the log to MOVE would never see it. Arming
  ;; a reader must not quietly turn the check edge-triggered.
  ;;
  ;; A recycle window of zero puts the deadline in the past, so the loop gets
  ;; exactly one poll before it gives up. Firing inside that budget is what pins
  ;; the property; a watch that needed a second poll would return NIL here.
  (with-wal (w)
    (let ((me (agent-id "/p" :name "me"))
          (them (agent-id "/p" :name "them")))
      (append-from w 1 me)
      (append-from w 2 them)
      (is = 2 (watch-until-foreign w 1 :poll-ms 5 :recycle-seconds 0
                                       :self-id me)))))

(define-test streaming-arm-emits-a-message-that-landed-before-it
  ;; The same arm-time property for the streaming mode, which is the one the
  ;; fleet actually arms. Its first poll reads the whole log precisely so that
  ;; what is already sitting above the baseline is emitted rather than skipped
  ;; past on the way to establishing where the log ends.
  (with-wal (w)
    (let ((me (agent-id "/p" :name "me"))
          (them (agent-id "/p" :name "them"))
          (seen '()))
      (append-from w 1 me)
      (append-from w 2 them)
      (let ((final (watch-stream w 1 :poll-ms 5 :recycle-seconds 0
                                     :self-id me
                                     :emit (lambda (s &rest parties)
                                             (declare (ignore parties))
                                             (push s seen)))))
        (is = 2 final)
        (is equal '(2) (reverse seen))))))

(define-test a-wake-line-keeps-the-seq-first-and-adds-its-fields-after-it
  ;; Watchers armed across the fleet filter this stream through ^(bus|error):
  ;; and read the number after the colon. They are long-lived processes and are
  ;; not restarted when this binary changes, so a field placed in front of the
  ;; seq, or a changed prefix, deafens every one of them at once. Whatever else
  ;; a line carries, it opens `bus:<SEQ>`.
  (is string= "bus:7" (%signal-line 7 nil nil))
  (is string= "bus:7 from=them" (%signal-line 7 '("them") nil))
  (is string= "bus:9 from=them,other" (%signal-line 9 '("them" "other") nil))
  (is string= "bus:9 from=them to=me" (%signal-line 9 '("them") '("me")))
  ;; An absent recipient is absent. An empty `to=` reads as a name that failed
  ;; to render, and nothing downstream could tell that from a broadcast.
  (false (search "to=" (%signal-line 9 '("them") nil)))
  (dolist (line (list (%signal-line 7 nil nil)
                      (%signal-line 9 '("them") '("me"))))
    (is = 0 (search "bus:" line)
        "~S must still open with the prefix every armed monitor filters on"
        line)))

(define-test a-wake-names-the-agent-it-came-from
  ;; The property the whole streaming line exists for, taken on the PRINTED
  ;; line rather than through the emit callback, because the printed line is
  ;; what a monitor reads.
  ;;
  ;; The watch decodes the publisher's id on the way to deciding the record is
  ;; not its own, so the name is already in hand when the line is written. A
  ;; line that omits it costs the woken agent a turn and a bus fetch to recover
  ;; something that was never lost, only discarded.
  (with-wal (w)
    (let ((me (agent-id "/p" :name "me"))
          (them (agent-id "/p" :name "them")))
      (append-from w 1 me)
      (append-from w 2 them)
      (multiple-value-bind (final out)
          (capturing-stdout
            (watch-stream w 0 :poll-ms 5 :recycle-seconds 0 :self-id me))
        (is = 2 final)
        (is string= (format nil "bus:2 from=them~%") out)))))

(define-test a-batch-from-several-agents-names-every-one-of-them
  ;; One line per poll means a line stands for a batch, so its authorship is
  ;; plural whenever the batch is. Naming one publisher and leaving the reader
  ;; to assume it was the only one is the misattribution an author field exists
  ;; to remove, and it would be a new one: the reader has no way to tell a
  ;; single-author batch from a truncated list.
  ;;
  ;; Each agent is named once, in the order the batch first mentions it, so a
  ;; talkative sister does not fill the line with repetitions of itself.
  (with-wal (w)
    (let ((me (agent-id "/p" :name "me"))
          (them (agent-id "/p" :name "them"))
          (other (agent-id "/p" :name "other")))
      (append-from w 1 them)
      (append-from w 2 other)
      (append-from w 3 them)
      (multiple-value-bind (final out)
          (capturing-stdout
            (watch-stream w 0 :poll-ms 5 :recycle-seconds 0 :self-id me))
        (is = 3 final)
        (is string= (format nil "bus:3 from=them,other~%") out)))))

(define-test an-addressed-record-names-its-recipient-and-a-broadcast-names-nobody
  ;; Addressing is off by default, so the ordinary line carries no recipient at
  ;; all. The two cases have to be told apart on sight: present means somebody
  ;; was named, and absent means the field is not there, never an empty one.
  (with-wal (w)
    (let ((me (agent-id "/p" :name "me"))
          (them (agent-id "/p" :name "them")))
      (append-addressed w 1 them me)
      (multiple-value-bind (final out)
          (capturing-stdout
            (watch-stream w 0 :poll-ms 5 :recycle-seconds 0 :self-id me))
        (is = 1 final)
        (is string= (format nil "bus:1 from=them to=me~%") out))))
  (with-wal (w)
    (let ((me (agent-id "/p" :name "me"))
          (them (agent-id "/p" :name "them")))
      (append-from w 1 them)
      (multiple-value-bind (final out)
          (capturing-stdout
            (watch-stream w 0 :poll-ms 5 :recycle-seconds 0 :self-id me))
        (is = 1 final)
        (is string= (format nil "bus:1 from=them~%") out)
        (false (search "to=" out)
               "a broadcast must carry no recipient field at all")))))

(define-test a-sender-is-named-the-way-the-bus-itself-names-one
  ;; The rendering is the delivery path's, not a second one invented here: a
  ;; sister in this agent's own project by its bare name, one from another
  ;; project with the project it is in, and a publisher whose id is missing or
  ;; will not decode as `unknown`. Two renderings of one identity would be two
  ;; names for one agent, which is the ambiguity the field exists to close.
  ;;
  ;; Being unable to name a publisher must never withhold the wake: a legacy
  ;; un-enveloped record from an older core still has to wake its reader.
  (with-wal (w)
    (let ((me (agent-id "/p" :name "me"))
          (elsewhere (agent-id "/other-project" :name "sister")))
      (append-from w 1 nil)                 ; no envelope at all
      (append-from w 2 elsewhere)
      (multiple-value-bind (final out)
          (capturing-stdout
            (watch-stream w 0 :poll-ms 5 :recycle-seconds 0 :self-id me))
        (is = 2 final)
        (is string= (format nil "bus:2 from=unknown,sister@/other-project~%")
            out)))))

(define-test the-poll-step-hands-back-the-records-it-was-shown
  ;; The step the streaming loop reads identities out of. It answers the same
  ;; question the seq-only view answers and has to agree with it record for
  ;; record: the ones this agent would be handed, oldest first, with the cursor
  ;; clearing the ones it was not shown so a stretch of other people's mail
  ;; cannot pin the log.
  (with-wal (w)
    (let ((me (agent-id "/p" :name "me"))
          (them (agent-id "/p" :name "them"))
          (someone-else (agent-id "/p" :name "someone-else")))
      (append-from w 1 me)
      (append-addressed w 2 them someone-else)
      (append-from w 3 them)
      (multiple-value-bind (records cursor restarted)
          (poll-new-records w 0 me)
        (false restarted)
        (is = 3 cursor "the cursor clears the records we were not shown")
        (is equal '(3) (mapcar #'record-seq records))))))

(define-test a-held-reader-still-finds-a-foreign-record-after-quiet-polls
  ;; A reader hands each record over exactly once, so the exit-on-event filter
  ;; sees any given record on one poll only. That is sound here — a poll that
  ;; found nothing foreign has already established there was nothing foreign
  ;; among the records it consumed — but it is sound for a reason rather than by
  ;; construction, so it is worth holding a reader across several barren polls and
  ;; checking the message that eventually arrives is still found.
  (with-wal (w)
    (let* ((me (agent-id "/p" :name "me"))
           (them (agent-id "/p" :name "them"))
           (own (encode-id me))
           (reader (make-reader)))
      (append-from w 1 me)
      (false (%highest-foreign-seq w 0 own reader))
      (false (%highest-foreign-seq w 0 own reader))   ; nothing published since
      (append-from w 2 me)
      (false (%highest-foreign-seq w 0 own reader))
      (append-from w 3 them)
      (is = 3 (%highest-foreign-seq w 0 own reader)))))

(define-test a-quiet-poll-does-not-reread-the-whole-log
  ;; The defect all of the above exists to make safe to fix. Every poll used to
  ;; read the entire history, so an idle watcher's cost tracked how much traffic
  ;; the bus had EVER carried rather than how much it was carrying now. At the
  ;; quarter-second cadence the fleet arms, across every repo at once, that was
  ;; tens of megabytes a second per watcher and a real fraction of the machine
  ;; spent on logs nobody was reading.
  ;;
  ;; Nothing about which seqs come out can catch a regression here, so this
  ;; measures instead. Allocation is the proxy: a whole-log read has to
  ;; materialise the log, so eight quiet polls consing less than ONE file's worth
  ;; is only possible if the reads are bounded. The real ratio is far wider than
  ;; the bound asserted; the bound is loose on purpose so the test measures the
  ;; defect and not the allocator.
  (with-wal (w)
    (let ((reader (make-reader))
          (body (make-string 1024 :initial-element #\z)))
      (loop for s from 1 to 400 do (append-record w s body))
      (let ((size (with-open-file (in w :element-type '(unsigned-byte 8))
                    (file-length in))))
        (poll-new w 0 nil nil reader)            ; arm: this one does read it all
        (is = size (reader-offset reader)
            "the arming read must leave the reader at the end of the log")
        (let ((before (sb-ext:get-bytes-consed)))
          (dotimes (i 8) (poll-new w 400 nil nil reader))
          (let ((consed (- (sb-ext:get-bytes-consed) before)))
            (true (< consed size)
                  "8 quiet polls consed ~:D bytes against a ~:D byte log; ~
                   re-reading the log every poll would cost at least ~:D"
                  consed size (* 8 size))))))))

(define-test lifecycle-flags-parse
  (let ((opts (%parse-args '("--detach" "--reap" "--all-buses"
                             "--stall-seconds" "30"))))
    (true (opt-detach-p opts))
    (true (opt-reap-p opts))
    (true (opt-all-buses-p opts))
    (is = 30 (opt-stall-seconds opts))
    (false (opt-detached-child-p opts)))
  ;; The detached child always streams: it has no monitor to exit to.
  (let ((opts (%parse-args '("--detached-child"))))
    (true (opt-detached-child-p opts))
    (true (opt-stream-p opts)))
  (is = 120 (opt-stall-seconds (%parse-args '()))))

(define-test a-slow-cadence-never-reads-as-a-stall
  ;; A watch polling once a minute is not wedged after two minutes of quiet, so
  ;; the stall window never drops below ten poll intervals.
  (is = 120 (%effective-stall-seconds 120 250))
  (is = 600 (%effective-stall-seconds 120 60000))
  (is = 0 (%effective-stall-seconds 0 250) "0 must switch the watchdog off")
  (let ((unit internal-time-units-per-second))
    (false (%stalled-p (* 10 unit) (* 9 unit) 2))
    (true (%stalled-p (* 10 unit) (* 7 unit) 2))))

(define-test detached-files-are-named-for-bus-agent-and-identity
  ;; The name stays readable at the front so a log can be found by eye; the
  ;; identity hash at the end keeps two agents of one name apart.
  (is string= (format nil "valis--dsmr-mcp--~A" (%identity-hash "/p/dsmr-mcp"))
      (%detach-stem "valis" "/p/dsmr-mcp"))
  (is string= (format nil "default--dsmr-mcp--~A" (%identity-hash "/p/dsmr-mcp"))
      (%detach-stem nil "/p/dsmr-mcp")))

(define-test doubled-separators-name-the-same-agent
  ;; A doubled separator is a typing accident, not a second agent.
  (is equal "/ns/name" (%normalise-agent-id "/ns//name"))
  (is equal "/a/b/name" (%normalise-agent-id "/a//b///name"))
  (is equal "/ns/name" (%normalise-agent-id "/ns/name//"))
  (is equal "/other/name" (%normalise-agent-id "/other/name"))
  (is equal "name" (%normalise-agent-id "name"))
  (false (%normalise-agent-id nil)))

(define-test agent-id-flag-collapses-doubled-separators
  (with-env-agent (nil)
    (is equal "/p/x" (%resolve-self-id (%parse-args (list "--agent-id" "/p//x"))))
    (is equal "/p/x" (%resolve-self-id (%parse-args (list "--namespace" "/p//"
                                                          "--agent" "x"))))
    (is equal "/p/x" (%resolve-self-id (%parse-args (list "--namespace" "/p"
                                                          "--agent" "x"))))))

(define-test identity-hash-is-pinned-across-builds
  ;; The hash names files that outlive the binary that wrote them, so it must
  ;; come out the same from every build. The pinned value is FNV-1a 32 computed
  ;; outside Lisp.
  (let ((hash (%identity-hash "/home/fade/SourceCode/lisp/dsmr-mcp/mallet")))
    (is = 8 (length hash))
    (true (every (lambda (ch) (find ch "0123456789abcdef")) hash))
    (is string= "8b77de7a" hash)))

(define-test stem-differs-per-namespace-and-keeps-the-name
  (let ((a (%detach-stem "dt" "/a/x"))
        (b (%detach-stem "dt" "/b/x")))
    (false (string= a b))
    (is eql 0 (search "dt--x--" a))
    (is eql 0 (search "dt--x--" b))
    (is eql 0 (search "default--x--" (%detach-stem nil "/a/x")))
    (is string= a (%detach-stem "dt" "/a//x"))))

(define-test stem-stays-short-for-deep-namespaces
  (let ((id (concatenate 'string "/" (make-string 399 :initial-element #\n) "/x")))
    (true (< (length (%detach-stem "dt" id)) 120))))

(define-test legacy-stem-is-the-old-format
  ;; Watchers started by earlier builds named their files this way, and are
  ;; found under it until they are restarted.
  (is string= "dt--x" (%legacy-detach-stem "dt" "/a/x"))
  (is string= "default--x" (%legacy-detach-stem nil "/a/x"))
  (is string= "valis--dsmr-mcp" (%legacy-detach-stem "valis" "/p/dsmr-mcp")))

(define-test the-detached-child-is-told-who-it-is
  ;; The child runs from / after its parent's shell is gone, so it must not
  ;; infer the namespace or the bus from where it happens to be.
  (let ((args (%child-args '("--detach" "--agent" "a" "--poll-ms" "250")
                           "valis" "/p/a")))
    (false (member "--detach" args :test #'string=))
    (true (member "--detached-child" args :test #'string=))
    (is equal '("--agent-id" "/p/a" "--bus" "valis")
        (last args 4))
    (true (member "--poll-ms" args :test #'string=)))
  (false (member "--bus" (%child-args '() nil "/p/a") :test #'string=)))

(define-test the-monitor-command-survives-an-awkward-path
  (is string= "'it'\\''s'" (%shell-quote "it's"))
  (let ((line (%monitor-command #p"/tmp/a b/x--y.log")))
    (true (search "tail -q -n0 -F '/tmp/a b/x--y.log'" line))
    (true (search "grep --line-buffered -E '^(bus|error):'" line))))

(define-test a-bare-pid-file-still-names-its-pid
  ;; A watcher loop started by hand writes only a pid; --detach and --reap must
  ;; still find it, or they start a second watcher beside it or miss it at park.
  (uiop:with-temporary-file (:pathname p :type "pid" :prefix "dsmr-bus-watch-")
    (with-open-file (out p :direction :output :if-exists :supersede)
      (format out "4242~%"))
    (multiple-value-bind (pid id) (%pid-file-contents p)
      (is = 4242 pid)
      (false id))
    (with-open-file (out p :direction :output :if-exists :supersede)
      (format out "4243~%/p/a~%"))
    (multiple-value-bind (pid id) (%pid-file-contents p)
      (is = 4243 pid)
      (is string= "/p/a" id))))

;;; waking on a detached log ------------------------------------------------------

(defun append-log-line (path text)
  "Append TEXT and a newline to the log at PATH, creating it when absent."
  (with-open-file (out path :direction :output :if-exists :append
                            :if-does-not-exist :create)
    (write-line text out)))

(defun call-with-temp-logs (count thunk)
  "Call THUNK with COUNT fresh, empty log paths, and remove them afterwards."
  (let ((paths (loop repeat count
                     collect (uiop:with-temporary-file
                                 (:pathname p :keep t :type "log"
                                  :prefix "dsmr-bus-watch-wake-")
                               p))))
    (unwind-protect (apply thunk paths)
      (dolist (p paths) (ignore-errors (delete-file p))))))

(defun append-later (path text &optional (delay 0.3))
  "Append TEXT to the log at PATH from another thread after DELAY seconds."
  (sb-thread:make-thread (lambda () (sleep delay) (append-log-line path text))
                         :name "wake test writer"))

(define-test a-wake-returns-the-next-line-and-never-an-old-one
  ;; The agent re-arms after every drain, so a line it has already acted on
  ;; must never wake it a second time.
  (call-with-temp-logs
   1 (lambda (log)
       (append-log-line log "bus:1 from=old")
       (append-log-line log "error: an old fault")
       (append-later log "bus:2 from=new")
       (multiple-value-bind (outcome line bus)
           (%wake-wait (list (list "dt" log nil)) 20
                       :watcher-alive-p (constantly t) :deadline-ms 5000)
         (is eq :event outcome)
         (is equal "bus:2 from=new" line)
         (is equal "dt" bus)))))

(define-test a-wake-skips-lines-that-are-not-events
  ;; The watcher's stderr lands in the same log; its diagnostics must not wake.
  (call-with-temp-logs
   1 (lambda (log)
       (append-log-line log "bus:1")
       (append-later log "dsmr-bus-watch: recycle: idle window elapsed" 0.1)
       (append-later log "error: detached watcher: fault" 0.4)
       (multiple-value-bind (outcome line)
           (%wake-wait (list (list nil log nil)) 20
                       :watcher-alive-p (constantly t) :deadline-ms 5000)
         (is eq :event outcome)
         (is equal "error: detached watcher: fault" line)))))

(define-test a-wake-with-no-watcher-says-so-instead-of-waiting
  ;; A log nothing writes to would hold the wait for ever. The deadline here is
  ;; only a backstop for the test: the answer must come before it.
  (call-with-temp-logs
   2 (lambda (a b)
       (let ((started (get-internal-real-time)))
         (multiple-value-bind (outcome line bus)
             (%wake-wait (list (list "one" a "a.pid") (list "two" b "b.pid")) 20
                         :watcher-alive-p (lambda (pid-path)
                                            (string= pid-path "a.pid"))
                         :deadline-ms 3000)
           (is eq :no-watcher outcome)
           (false line)
           (is equal "two" bus "the answer must name the bus with no watcher"))
         (true (< (- (get-internal-real-time) started)
                  internal-time-units-per-second)
               "a missing watcher was not reported at once")))))

(define-test a-wake-notices-its-watcher-stopping-while-it-waits
  (call-with-temp-logs
   1 (lambda (log)
       (let ((alive t))
         (sb-thread:make-thread (lambda () (sleep 0.3) (setf alive nil)))
         (multiple-value-bind (outcome line bus)
             (%wake-wait (list (list "dt" log nil)) 20
                         :watcher-alive-p (lambda (pid-path)
                                            (declare (ignore pid-path))
                                            alive)
                         :deadline-ms 3000)
           (declare (ignore line))
           (is eq :no-watcher outcome)
           (is equal "dt" bus))))))

(define-test a-wake-over-several-logs-returns-from-whichever-gets-a-line
  (call-with-temp-logs
   3 (lambda (a b c)
       (dolist (log (list a b c)) (append-log-line log "bus:1 from=old"))
       (append-later b "bus:7 from=sister")
       (multiple-value-bind (outcome line bus)
           (%wake-wait (list (list "one" a nil) (list "two" b nil)
                             (list nil c nil))
                       20 :watcher-alive-p (constantly t) :deadline-ms 5000)
         (is eq :event outcome)
         (is equal "bus:7 from=sister" line)
         (is equal "two" bus)))))

(define-test a-quiet-wake-returns-idle-at-its-deadline
  ;; A background runner kills a wait that outlives its ceiling and the agent
  ;; is then deaf, so a wait with nothing arriving has to end on its own and
  ;; say so, rather than run on until something kills it.
  (call-with-temp-logs
   1 (lambda (log)
       (append-log-line log "bus:1 from=old")
       (let ((started (get-internal-real-time)))
         (multiple-value-bind (outcome line bus)
             (%wake-wait (list (list "dt" log nil)) 20
                         :watcher-alive-p (constantly t)
                         :deadline-ms (%wake-deadline-ms 1))
           (is eq :timeout outcome)
           (false line)
           (false bus))
         (true (< (- (get-internal-real-time) started)
                  (* 3 internal-time-units-per-second))
               "a one-second wake did not return near its deadline"))))
  (is string= "idle wake-seconds=1" (%idle-line 1))
  (is string= "idle wake-seconds=6600" (%idle-line 6600)))

(define-test wake-seconds-parses-with-a-default-under-the-runner-ceiling
  ;; The default has to sit under the two-hour ceiling of a background command,
  ;; and 0 is the way back to a wait with no limit.
  (is = 6600 (opt-wake-seconds (%parse-args '("--wake"))))
  (is = 30 (opt-wake-seconds (%parse-args '("--wake" "--wake-seconds" "30"))))
  (is = 0 (opt-wake-seconds (%parse-args '("--wake" "--wake-seconds" "0"))))
  (is = 6600000 (%wake-deadline-ms 6600))
  (is = 30000 (%wake-deadline-ms 30))
  (false (%wake-deadline-ms 0) "0 must disable the limit, not end the wait at once")
  (is = 6600
      (opt-wake-seconds
       (capturing-stderr (%parse-args '("--wake-seconds" "soon"))))
      "an unparseable value must keep the default"))

;;; the fleet-log wake's severity floor ------------------------------------------

;; The fleet lines below are recorded ones, from tests/support/fleet-log-lines.

(defun floor-predicate (floor)
  "The event test the fleet-log wake builds for FLOOR."
  (lambda (line) (%fleet-line-qualifies-p line floor)))

(define-test a-fleet-line-level-is-read-from-its-level-word
  (is eq :info (fleet-line-level *recorded-info-roster-gap*))
  (is eq :info (fleet-line-level *recorded-info-recovered*))
  (is eq :warn (fleet-line-level *recorded-warn-memory-pressure*))
  (is eq :error (fleet-line-level *recorded-error-unrelieved*))
  (false (fleet-line-level "bus:1 from=old") "a line that is not a fleet line has no level"))

(define-test min-level-parses-the-three-levels-in-any-case
  (is eq :error (%parse-min-level "ERROR"))
  (is eq :warn (%parse-min-level "warn"))
  (is eq :info (%parse-min-level "Info")))

(define-test an-unknown-min-level-parses-to-nil
  (false (%parse-min-level "DEBUG"))
  (false (%parse-min-level "WARNING"))
  (false (%parse-min-level ""))
  (false (%parse-min-level nil)))

(define-test min-level-flag-parses-and-a-dangling-one-is-recorded-as-missing
  (is string= "ERROR" (opt-min-level (%parse-args '("--wake" "--fleet-log" "--min-level" "ERROR"))))
  (false (opt-min-level (%parse-args '("--wake" "--fleet-log"))))
  (is eq :missing (opt-min-level (%parse-args '("--wake" "--fleet-log" "--min-level"))))
  (false (%parse-min-level :missing) "a missing level is not a level"))

(define-test the-fleet-floor-defaults-to-warn
  (is eq :warn (%fleet-floor (%parse-args '("--wake" "--fleet-log"))))
  (is eq :info (%fleet-floor (%parse-args '("--wake" "--fleet-log" "--min-level" "info")))))

(define-test a-fleet-line-qualifies-at-or-above-the-floor
  (false (%fleet-line-qualifies-p *recorded-info-roster-gap* :warn))
  (false (%fleet-line-qualifies-p *recorded-info-recovered* :warn))
  (true (%fleet-line-qualifies-p *recorded-warn-memory-pressure* :warn))
  (true (%fleet-line-qualifies-p *recorded-error-unrelieved* :warn))
  (true (%fleet-line-qualifies-p *recorded-info-roster-gap* :info))
  (true (%fleet-line-qualifies-p *recorded-info-recovered* :info))
  (true (%fleet-line-qualifies-p *recorded-warn-memory-pressure* :info))
  (true (%fleet-line-qualifies-p *recorded-error-unrelieved* :info))
  (false (%fleet-line-qualifies-p *recorded-warn-memory-pressure* :error))
  (true (%fleet-line-qualifies-p *recorded-error-unrelieved* :error))
  (false (%fleet-line-qualifies-p "bus:1 from=old" :info) "a line that is not a fleet line never qualifies"))

(define-test fleet-wake-default-floor-skips-info
  ;; The INFO line is a recorded roster-gap note.
  (call-with-temp-logs
   1 (lambda (log)
       (append-later log *recorded-info-roster-gap* 0.1)
       (append-later log *recorded-warn-memory-pressure* 0.4)
       (multiple-value-bind (outcome line)
           (%wake-wait (list (list nil log nil)) 20
                       :watcher-alive-p (constantly t) :deadline-ms 5000
                       :event-p (floor-predicate
                                 (%fleet-floor (%parse-args '("--wake" "--fleet-log")))))
         (is eq :event outcome)
         (is equal *recorded-warn-memory-pressure* line)))))

(define-test fleet-floor-error-skips-warn
  (call-with-temp-logs
   1 (lambda (log)
       (append-later log *recorded-warn-memory-pressure* 0.1)
       (append-later log *recorded-error-unrelieved* 0.4)
       (multiple-value-bind (outcome line)
           (%wake-wait (list (list nil log nil)) 20
                       :watcher-alive-p (constantly t) :deadline-ms 5000
                       :event-p (floor-predicate :error))
         (is eq :event outcome)
         (is equal *recorded-error-unrelieved* line)))))

(define-test fleet-floor-info-wakes-on-info
  (call-with-temp-logs
   1 (lambda (log)
       (append-later log *recorded-info-roster-gap* 0.1)
       (multiple-value-bind (outcome line)
           (%wake-wait (list (list nil log nil)) 20
                       :watcher-alive-p (constantly t) :deadline-ms 5000
                       :event-p (floor-predicate :info))
         (is eq :event outcome)
         (is equal *recorded-info-roster-gap* line)))))

(defun end-offsets (log)
  "LOG's inode and current size, as the :start-offsets alist a wake takes."
  (let ((stat (sb-posix:stat (uiop:native-namestring log))))
    (list (cons (uiop:native-namestring log)
                (cons (sb-posix:stat-ino stat) (sb-posix:stat-size stat))))))

(define-test fleet-wake-prints-a-burst-in-one-wake
  ;; Every qualifying line one read finds comes back together, oldest first,
  ;; with the INFO line between them left out.
  (call-with-temp-logs
   1 (lambda (log)
       (append-log-line log "an old line")
       (let ((start (end-offsets log)))
         (append-log-line log *recorded-warn-memory-pressure*)
         (append-log-line log *recorded-info-roster-gap*)
         (append-log-line log *recorded-error-unrelieved*)
         (multiple-value-bind (outcome line bus lines)
             (%wake-wait (list (list nil log nil)) 20
                         :watcher-alive-p (constantly t) :deadline-ms 5000
                         :start-offsets start
                         :event-p (floor-predicate :warn))
           (declare (ignore bus))
           (is eq :event outcome)
           (is equal *recorded-warn-memory-pressure* line)
           (is equal (list *recorded-warn-memory-pressure* *recorded-error-unrelieved*)
               lines))))))

(define-test fleet-wake-never-reports-a-line-it-read-past
  ;; A second arm at a lower floor resumes from where the first stopped
  ;; reading, so the INFO lines the first skipped never come back.
  (call-with-temp-logs
   1 (lambda (log)
       (append-later log *recorded-info-roster-gap* 0.2)
       (append-later log *recorded-info-recovered* 0.4)
       (multiple-value-bind (outcome line bus lines ends)
           (%wake-wait (list (list nil log nil)) 20
                       :watcher-alive-p (constantly t) :deadline-ms 1000
                       :event-p (floor-predicate :warn))
         (declare (ignore line bus lines))
         (is eq :timeout outcome)
         (true ends "a timed-out wake returned no position")
         (append-later log *recorded-error-unrelieved* 0.3)
         (multiple-value-bind (outcome line bus lines)
             (%wake-wait (list (list nil log nil)) 20
                         :watcher-alive-p (constantly t) :deadline-ms 5000
                         :start-offsets ends
                         :event-p (floor-predicate :info))
           (declare (ignore bus))
           (is eq :event outcome)
           (is equal *recorded-error-unrelieved* line)
           (is equal (list *recorded-error-unrelieved*) lines))))))

(define-test fleet-wake-reports-a-line-written-between-arms
  (call-with-temp-logs
   1 (lambda (log)
       (append-later log *recorded-warn-memory-pressure* 0.2)
       (multiple-value-bind (outcome line bus lines ends)
           (%wake-wait (list (list nil log nil)) 20
                       :watcher-alive-p (constantly t) :deadline-ms 5000
                       :event-p (floor-predicate :warn))
         (declare (ignore bus lines))
         (is eq :event outcome)
         (is equal *recorded-warn-memory-pressure* line)
         (append-log-line log *recorded-error-unrelieved*)
         (let ((started (get-internal-real-time)))
           (multiple-value-bind (outcome line)
               (%wake-wait (list (list nil log nil)) 20
                           :watcher-alive-p (constantly t) :deadline-ms 5000
                           :start-offsets ends
                           :event-p (floor-predicate :warn))
             (is eq :event outcome)
             (is equal *recorded-error-unrelieved* line))
           (true (< (- (get-internal-real-time) started)
                    internal-time-units-per-second)
                 "a line written between two arms was not reported at once"))))))

(define-test fleet-wake-pass-reports-a-line-written-after-its-read
  ;; The event test appends the ERROR line while it reads the WARN line, so the
  ;; ERROR lands after the read and before the position is saved. Saving the
  ;; file's size instead would skip it.
  (call-with-temp-logs
   2 (lambda (log offset)
       (append-log-line log "an old line")
       (append-later log *recorded-warn-memory-pressure* 0.2)
       (let ((appended nil)
             (seen '()))
         (is eq :event
             (%fleet-wake-pass log offset 20 5000
                               :event-p (lambda (line)
                                          (let ((hit (%fleet-line-qualifies-p line :warn)))
                                            (when (and hit (not appended))
                                              (setf appended t)
                                              (append-log-line log *recorded-error-unrelieved*))
                                            hit))
                               :report (lambda (lines) (setf seen lines))))
         (is equal (list *recorded-warn-memory-pressure*) seen)
         (is eq :event
             (%fleet-wake-pass log offset 20 2000
                               :report (lambda (lines) (setf seen lines))))
         (is equal (list *recorded-error-unrelieved*) seen)))))

(define-test fleet-wake-pass-reads-a-log-rolled-over-between-passes
  ;; The WARN line reaches the old file after the first pass returned, and the
  ;; ERROR line opens the new one. The second pass reports both, oldest first,
  ;; and the third, at the INFO floor, finds nothing it has not already read.
  (call-with-temp-logs
   2 (lambda (log offset)
       (let ((rolled (concatenate 'string (uiop:native-namestring log) ".20261105"))
             (seen '()))
         (unwind-protect
              (progn
                (append-log-line log *recorded-info-roster-gap*)
                (is eq :timeout (%fleet-wake-pass log offset 20 200))
                (append-log-line log *recorded-warn-memory-pressure*)
                (rename-file log rolled)
                (append-log-line log *recorded-error-unrelieved*)
                (append-log-line log *recorded-info-recovered*)
                (is eq :event
                    (%fleet-wake-pass log offset 20 2000
                                      :report (lambda (lines) (setf seen lines))))
                (is equal (list *recorded-warn-memory-pressure* *recorded-error-unrelieved*)
                    seen)
                (is eq :timeout (%fleet-wake-pass log offset 20 200 :floor :info)
                    "a line the last pass read past was reported again"))
           (ignore-errors (delete-file rolled)))))))

(define-test fleet-wake-pass-reads-two-rollovers-between-passes
  ;; Between the passes the WARN line reaches the first file, the log rolls
  ;; over, the ERROR line fills the second file, the log rolls over again, and
  ;; a second WARN line opens the third. All three come back in order.
  (call-with-temp-logs
   2 (lambda (log offset)
       (let* ((name (uiop:native-namestring log))
              (day-1 (concatenate 'string name ".20261101"))
              (day-2 (concatenate 'string name ".20261102"))
              (seen '()))
         (unwind-protect
              (progn
                (append-log-line log *recorded-info-roster-gap*)
                (is eq :timeout (%fleet-wake-pass log offset 20 200))
                (append-log-line log *recorded-warn-memory-pressure*)
                (rename-file log day-1)
                (append-log-line log *recorded-error-unrelieved*)
                (rename-file log day-2)
                (append-log-line log *recorded-warn-memory-pressure*)
                (is eq :event
                    (%fleet-wake-pass log offset 20 2000
                                      :report (lambda (lines) (setf seen lines))))
                (is equal (list *recorded-warn-memory-pressure*
                                *recorded-error-unrelieved*
                                *recorded-warn-memory-pressure*)
                    seen))
           (ignore-errors (delete-file day-1))
           (ignore-errors (delete-file day-2)))))))

(define-test fleet-wake-pass-reads-a-reused-inode-from-its-start
  ;; A saved position past the end of the file carrying its inode means the
  ;; inode was reused by another file, which is read from its start.
  (call-with-temp-logs
   2 (lambda (log offset)
       (let ((seen '()))
         (append-log-line log *recorded-warn-memory-pressure*)
         (%write-offset offset
                        (sb-posix:stat-ino (sb-posix:stat (uiop:native-namestring log)))
                        100000)
         (is eq :event
             (%fleet-wake-pass log offset 20 2000
                               :report (lambda (lines) (setf seen lines))))
         (is equal (list *recorded-warn-memory-pressure*) seen)))))

(define-test fleet-start-reads-a-live-file-it-did-not-save-from-its-start
  ;; The opened live file carries an inode other than the saved one, as when
  ;; the log rolls over just before the wait opens it.
  (call-with-temp-logs
   1 (lambda (log)
       (multiple-value-bind (pos backlog) (%fleet-start log (cons 1 40) 1000 2 80)
         (is eql 0 pos)
         (false backlog)))))

(define-test fleet-start-reads-rolled-over-files-written-since-the-save
  ;; When the saved inode names no file, the rolled-over files modified at or
  ;; after the save are read whole, and the older ones are left.
  (call-with-temp-logs
   1 (lambda (log)
       (let* ((name (uiop:native-namestring log))
              (older (concatenate 'string name ".20261101"))
              (newer (concatenate 'string name ".20261102")))
         (unwind-protect
              (progn
                (append-log-line older *recorded-warn-memory-pressure*)
                (append-log-line newer *recorded-error-unrelieved*)
                (sb-posix:utimes older 1000 1000)
                (sb-posix:utimes newer 3000 3000)
                (multiple-value-bind (pos backlog) (%fleet-start log (cons 0 0) 2000 nil nil)
                  (is eql 0 pos)
                  (is equal (list *recorded-error-unrelieved*) backlog))
                (multiple-value-bind (pos backlog) (%fleet-start log (cons 0 0) nil nil nil)
                  (declare (ignore pos))
                  (false backlog "with no save time a rolled-over file was read")))
           (ignore-errors (delete-file older))
           (ignore-errors (delete-file newer)))))))

(define-test fleet-wake-pass-reads-a-log-created-between-passes
  (call-with-temp-logs
   2 (lambda (log offset)
       (delete-file log)
       (let ((seen '()))
         (is eq :timeout (%fleet-wake-pass log offset 20 200))
         (is equal '(0 . 0) (%read-offset log offset)
             "a pass that never opened the log saved no position the next can use")
         (append-log-line log *recorded-warn-memory-pressure*)
         (is eq :event
             (%fleet-wake-pass log offset 20 2000
                               :report (lambda (lines) (setf seen lines))))
         (is equal (list *recorded-warn-memory-pressure*) seen)))))

(define-test the-fleet-resume-position-is-where-the-wait-read-to
  (let ((log #p"/tmp/fleet/fleet-error.log"))
    (is equal '(7 . 10)
        (%fleet-resume-position (list (cons "/tmp/fleet/fleet-error.log" '(7 . 10)))
                                log))
    (is equal '(0 . 0) (%fleet-resume-position nil log)
        "a wait that never opened the live log saved a position on some file")))

(define-test a-followed-log-survives-truncation-and-replacement
  ;; A half-written line at the arm is not an event, a truncated log is read
  ;; again from the top, and a log replaced under its name is finished first and
  ;; then followed into the new file.
  (call-with-temp-logs
   2 (lambda (log replacement)
       (with-open-file (out log :direction :output :if-exists :supersede)
         (write-string "bus:1 half" out))
       (let ((fol (make-follower :path log)))
         (%follow-open fol t)
         (is equal '() (%follow-lines fol))
         (with-open-file (out log :direction :output :if-exists :append)
           (format out "-written~%bus:2~%"))
         (is equal '("bus:2") (%follow-lines fol)
             "the tail of a line begun before the arm came back as a line")
         (with-open-file (out log :direction :io :if-exists :overwrite)
           (sb-posix:ftruncate (sb-sys:fd-stream-fd out) 0))
         (append-log-line log "bus:3")
         (is equal '("bus:3") (%follow-lines fol) "a truncated log went unread")
         (append-log-line replacement "bus:5")
         (append-log-line log "bus:4")
         (rename-file replacement log)
         (is equal '("bus:4" "bus:5") (%follow-lines fol)
             "a replaced log was not finished and then followed")
         (let ((stream (fol-stream fol)))
           (when stream (close stream)))))))

(define-test the-reader-count-sees-a-tail-and-not-a-writer
  ;; readers=0 beside a live watcher is how a deaf agent is spotted, so a writer
  ;; must never count and a follower always must.
  (call-with-temp-logs
   1 (lambda (log)
       (append-log-line log "bus:1")
       (if (eq :unknown (%log-readers log))
           (skip "no /proc on this host; the reader count answers unknown")
           (let ((path (uiop:native-namestring log))
                 (tail nil)
                 (writer nil))
             (unwind-protect
                  (progn
                    (is eql 0 (%log-readers log))
                    (setf writer (sb-ext:run-program
                                  "/bin/sh"
                                  (list "-c" (format nil "exec sleep 30 >> '~A'" path))
                                  :wait nil))
                    (setf tail (sb-ext:run-program "tail" (list "-f" path)
                                                   :search t :wait nil
                                                   :output nil))
                    (sleep 0.3)
                    (is eql 1 (%log-readers log) "the tail was not counted, or the writer was")
                    (is eql 0 (%log-readers log (list (sb-ext:process-pid tail)))
                        "an excluded pid was still counted")
                    (sb-ext:process-kill tail sb-posix:sigterm)
                    (sb-ext:process-wait tail)
                    (setf tail nil)
                    (is eql 0 (%log-readers log)))
               (dolist (p (list tail writer))
                 (when (and p (sb-ext:process-alive-p p))
                   (sb-ext:process-kill p sb-posix:sigkill)
                   (sb-ext:process-wait p)))))))))

(define-test the-liveness-line-appends-its-reader-count-last
  ;; Fields already on the line keep their places, so a probe parsing it by
  ;; position is unaffected.
  (is string= "live pid=42 age_s=1 bus=dt readers=0"
      (%liveness-line :live 1 42 "dt" 0))
  (is string= "stale pid=42 age_s=9 bus=default readers=2"
      (%liveness-line :stale 9 42 nil 2))
  (is string= "dead bus=dt readers=unknown"
      (%liveness-line :dead nil nil "dt" :unknown))
  (true (opt-wake-p (%parse-args '("--wake")))))

(define-test mail-written-while-a-reader-listens-is-heard
  ;; A line that reached the log while something was following it was heard,
  ;; so it starts no episode at all.
  (multiple-value-bind (state action)
      (%deaf-step (make-deaf-state) 1000 :readers 1 :line-written-p t)
    (is eq :none action)
    (false (deaf-state-unheard-since state))
    (false (deaf-state-latched state)))
  ;; With nobody following, the same line starts the clock at the moment it
  ;; was written, and nothing is raised yet.
  (multiple-value-bind (state action)
      (%deaf-step (make-deaf-state) 1000 :readers 0 :line-written-p t)
    (is eq :none action)
    (is eql 1000 (deaf-state-unheard-since state))
    (false (deaf-state-latched state))))

(define-test unheard-mail-raises-at-the-threshold-and-not-before
  ;; The boundary is inclusive: a line unheard for exactly the threshold raises.
  (let ((pending (make-deaf-state :unheard-since 1000)))
    (multiple-value-bind (state action)
        (%deaf-step pending 1599 :readers 0 :threshold 600)
      (is eq :none action "raised one second early")
      (false (deaf-state-latched state)))
    (multiple-value-bind (state action)
        (%deaf-step pending 1600 :readers 0 :threshold 600)
      (is eq :raise action "did not raise at the threshold")
      (true (deaf-state-latched state))
      (is eql 1000 (deaf-state-unheard-since state)))))

(define-test deafness-is-raised-once-per-episode
  ;; Once raised, the episode stays latched and quiet however long it lasts and
  ;; however much more mail arrives unheard.
  (let ((raised (make-deaf-state :unheard-since 1000 :latched t)))
    (multiple-value-bind (state action) (%deaf-step raised 9999 :readers 0)
      (is eq :none action)
      (true (deaf-state-latched state)))
    (multiple-value-bind (state action)
        (%deaf-step raised 9999 :readers 0 :line-written-p t)
      (is eq :none action)
      (true (deaf-state-latched state)))))

(define-test a-reader-clears-the-episode
  ;; The agent is heard again as soon as anything follows the log: a raised
  ;; episode clears, and the state starts over so the next one can raise.
  (multiple-value-bind (state action)
      (%deaf-step (make-deaf-state :unheard-since 1000 :latched t) 9999 :readers 1)
    (is eq :clear action)
    (false (deaf-state-unheard-since state))
    (false (deaf-state-latched state))))

(define-test a-newer-read-offset-counts-as-heard
  ;; A listener that saved its read offset after the line was written has read
  ;; it, even though nothing holds the log open now.
  (multiple-value-bind (state action)
      (%deaf-step (make-deaf-state :unheard-since 1000 :latched t) 2000
                  :readers 0 :offset-time 1001)
    (is eq :clear action)
    (false (deaf-state-unheard-since state))
    (false (deaf-state-latched state)))
  ;; Before any alarm, the same evidence resets the clock silently.
  (multiple-value-bind (state action)
      (%deaf-step (make-deaf-state :unheard-since 1000) 1200
                  :readers 0 :offset-time 1001)
    (is eq :none action)
    (false (deaf-state-unheard-since state)))
  ;; An offset saved before the line was written says nothing about it.
  (multiple-value-bind (state action)
      (%deaf-step (make-deaf-state :unheard-since 1000) 1600
                  :readers 0 :offset-time 999 :threshold 600)
    (is eq :raise action)
    (true (deaf-state-latched state))))

(define-test parked-suppresses-and-forgets
  ;; A parked agent is meant to be silent: nothing raises, and the pending line
  ;; is forgotten so unparking does not raise for mail from before the park.
  (multiple-value-bind (state action)
      (%deaf-step (make-deaf-state :unheard-since 1000) 5000
                  :readers 0 :parked-p t)
    (is eq :none action)
    (false (deaf-state-unheard-since state))
    (false (deaf-state-latched state)))
  ;; A line written while parked starts nothing either.
  (multiple-value-bind (state action)
      (%deaf-step (make-deaf-state) 5000 :readers 0 :parked-p t :line-written-p t)
    (is eq :none action)
    (false (deaf-state-unheard-since state)))
  ;; The latch is left as it was: parking does not pretend the agent was heard.
  (multiple-value-bind (state action)
      (%deaf-step (make-deaf-state :unheard-since 1000 :latched t) 5000
                  :readers 0 :parked-p t)
    (is eq :none action)
    (true (deaf-state-latched state))))

(define-test unknown-readers-never-raise
  ;; Where the reader count cannot be measured it is not a zero, and an alarm
  ;; built on a guessed zero would be a false one.
  (multiple-value-bind (state action)
      (%deaf-step (make-deaf-state :unheard-since 1000) 5000 :readers :unknown)
    (is eq :none action)
    (false (deaf-state-latched state)))
  (multiple-value-bind (state action)
      (%deaf-step (make-deaf-state) 5000 :readers :unknown :line-written-p t)
    (is eq :none action)
    (false (deaf-state-unheard-since state))))

(define-test a-quiet-bus-never-raises
  ;; Nobody following the log is the normal state between turns. Without a line
  ;; written there is nothing unheard, however long that lasts.
  (multiple-value-bind (state action)
      (%deaf-step (make-deaf-state) most-positive-fixnum :readers 0)
    (is eq :none action)
    (false (deaf-state-unheard-since state))
    (false (deaf-state-latched state))))

(define-test the-deaf-notification-names-agent-bus-and-repository
  (multiple-value-bind (summary body) (%notify-text "/home/x/repo/runciter" "dt" 600)
    (is string= "runciter cannot hear the bus" summary)
    (is string= "bus dt: mail has waited unread for 10 min. Type in /home/x/repo." body))
  ;; Nothing in a name can start a line of its own in the notification.
  (multiple-value-bind (summary body)
      (%notify-text (format nil "/a~Cb/x y" (code-char 10)) nil 60)
    (is string= "x_y cannot hear the bus" summary)
    (is string= "bus default: mail has waited unread for 1 min. Type in /a_b." body)))

(define-test the-notification-finds-the-desktop-when-detached-from-it
  ;; A session bus already named is left alone; a missing or empty one is
  ;; supplied from the per-user socket.
  (is equal '("A=1" "DBUS_SESSION_BUS_ADDRESS=x")
      (%notify-environment '("A=1" "DBUS_SESSION_BUS_ADDRESS=x") 1000))
  (is equal '("DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus" "A=1")
      (%notify-environment '("A=1") 1000))
  (is equal '("DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/7/bus")
      (%notify-environment '("DBUS_SESSION_BUS_ADDRESS=") 7)))

(define-test the-gdbus-fallback-sends-the-text-exactly
  ;; Each string goes to gdbus as a GVariant string literal, so a quote or a
  ;; backslash in the text can neither end it early nor change what it says.
  (let ((args (%gdbus-notify-args "a \"b\" c" "d\\e")))
    (is equal '("call" "--session"
                "--dest" "org.freedesktop.Notifications"
                "--object-path" "/org/freedesktop/Notifications"
                "--method" "org.freedesktop.Notifications.Notify")
        (subseq args 0 8))
    (is equal (list "\"dsmr-bus-watch\"" "0" "\"\""
                    "\"a \\\"b\\\" c\"" "\"d\\\\e\""
                    "[]" "{\"urgency\": <byte 2>}" "0")
        (subseq args 8))))

(define-test deaf-seconds-flag-parses
  (is eql 600 (opt-deaf-seconds (%parse-args '())))
  (is eql 2 (opt-deaf-seconds (%parse-args '("--deaf-seconds" "2"))))
  (is eql 0 (opt-deaf-seconds (%parse-args '("--deaf-seconds" "0"))))
  (is eql 600 (opt-deaf-seconds (%parse-args '("--deaf-seconds" "soon")))))

(define-test liveness-line-appends-park-and-deaf-after-readers
  ;; Both fields come after readers=, parked before deaf, each only when set,
  ;; so a probe parsing the line by position is unaffected.
  (is string= "live pid=1 age_s=0 bus=dt readers=0 parked=1 deaf=1700000000"
      (%liveness-line :live 0 1 "dt" 0 t 1700000000))
  (is string= "live pid=1 age_s=0 bus=dt readers=0 parked=1"
      (%liveness-line :live 0 1 "dt" 0 t nil))
  (is string= "live pid=1 age_s=0 bus=dt readers=0 deaf=1700000000"
      (%liveness-line :live 0 1 "dt" 0 nil 1700000000))
  ;; An unreadable marker is still reported; leaving it out would read as an
  ;; agent that can hear.
  (is string= "dead bus=default readers=unknown deaf=unknown"
      (%liveness-line :dead nil nil nil :unknown nil :unknown)))

(define-test liveness-line-is-unchanged-without-markers
  (is string= "live pid=42 age_s=1 bus=dt readers=0"
      (%liveness-line :live 1 42 "dt" 0 nil nil))
  (is string= (%liveness-line :stale 9 42 nil 2)
      (%liveness-line :stale 9 42 nil 2 nil nil))
  (is string= "dead bus=dt" (%liveness-line :dead nil nil "dt")))

(define-test park-flags-parse
  (true (opt-park-p (%parse-args '("--park"))))
  (true (opt-unpark-p (%parse-args '("--unpark"))))
  (false (opt-park-p (%parse-args '())))
  (false (opt-unpark-p (%parse-args '()))))

;;; server hello ---------------------------------------------------------------

(defun call-with-state-home (thunk)
  "Run THUNK on a fresh empty directory with XDG_STATE_HOME set to it, then
   restore the inherited value and remove the directory. The probe reads detach
   files under the state home, and the server writes its hello there."
  (let ((previous (uiop:getenv "XDG_STATE_HOME"))
        (dir (ensure-directories-exist
              (merge-pathnames
               (format nil "dsmr-hello-state-~D-~D/"
                       (sb-posix:getpid)
                       (random 100000000 (make-random-state t)))
               (uiop:temporary-directory)))))
    (unwind-protect
         (progn (sb-posix:setenv "XDG_STATE_HOME" (namestring dir) 1)
                (funcall thunk dir))
      (if previous
          (sb-posix:setenv "XDG_STATE_HOME" previous 1)
          (ignore-errors (sb-posix:unsetenv "XDG_STATE_HOME")))
      (ignore-errors (uiop:delete-directory-tree dir :validate t)))))

(defmacro with-state-home ((var) &body body)
  `(call-with-state-home (lambda (,var) (declare (ignorable ,var)) ,@body)))

(defun exited-pid ()
  "The pid of a child process that has already exited and been reaped."
  (sb-ext:process-pid (sb-ext:run-program "/bin/true" '() :wait t)))

(defun proc-start-time (pid)
  "Field 22 of /proc/PID/stat, the process start time in clock ticks since
   boot, or NIL when it cannot be read. Read here independently of the code
   under test."
  (let* ((stat (ignore-errors
                (uiop:read-file-string (format nil "/proc/~D/stat" pid))))
         (close (and stat (position #\) stat :from-end t))))
    (and close
         (let ((fields (uiop:split-string
                        (string-trim '(#\Space #\Newline)
                                     (subseq stat (1+ close)))
                        :separator " ")))
           (ignore-errors (parse-integer (nth 19 fields)))))))

(defun plant-hello (path pid &key (start-time (proc-start-time pid))
                                   (written (get-universal-time)))
  "Write a hello at PATH in the server's shape, naming PID as its writer.
   START-TIME defaults to PID's start time as /proc reports it, or NIL; NIL
   writes a hello in the older shape, which has no :START-TIME."
  (ensure-directories-exist path)
  (with-open-file (out path :direction :output :if-exists :supersede
                            :if-does-not-exist :create)
    (prin1 (append (list :pid pid :bus "probe" :agent "probe" :written written)
                   (and start-time (list :start-time start-time)))
           out)))

(defun probe-answer (self-id dir &key (window 100))
  "The --check-live line and exit status for SELF-ID with its beat under DIR,
   on the probe bus."
  (%check-live-answer self-id (beat-path self-id dir) window "probe"))

(defun ends-with-p (suffix string)
  "True when STRING ends with SUFFIX."
  (let ((start (- (length string) (length suffix))))
    (and (>= start 0) (string= suffix string :start2 start))))

(define-test the-verbs-field-is-rendered-last
  ;; Appended after every other field, so a probe parsing by position keeps
  ;; working, and only when set.
  (is string= "live pid=42 age_s=1 bus=b readers=1 verbs=absent"
      (%liveness-line :live 1 42 "b" 1 nil nil t))
  (is string= "live pid=42 age_s=1 bus=b readers=1 parked=1 deaf=7 verbs=absent"
      (%liveness-line :live 1 42 "b" 1 t 7 t))
  (is string= "live pid=42 age_s=1 bus=b readers=1"
      (%liveness-line :live 1 42 "b" 1 nil nil nil)))

(define-test a-live-beat-without-a-hello-reads-verbs-absent
  (with-state-home (home)
    (with-watch-dir (dir)
      (let ((id (agent-id "/tmp/hello-probe/" :name "probe")))
        (write-beat (beat-path id dir) :mode :stream :baseline 0 :poll-ms 250)
        (multiple-value-bind (line status) (probe-answer id dir)
          (is eql 0 (search "live " line) line)
          (true (ends-with-p " verbs=absent" line) line)
          (is eql 0 status "a live watcher still exits 0"))))))

(define-test a-live-hello-clears-the-verbs-field
  (with-state-home (home)
    (with-watch-dir (dir)
      (let ((id (agent-id "/tmp/hello-probe/" :name "probe")))
        (write-beat (beat-path id dir) :mode :stream :baseline 0 :poll-ms 250)
        (true (write-hello (server-hello-path id) :bus "probe" :agent "probe"))
        (is eql (sb-posix:getpid)
            (getf (read-hello (server-hello-path id)) :pid))
        (let ((line (probe-answer id dir)))
          (is eql 0 (search "live " line) line)
          (false (search "verbs=" line) line))))))

(define-test a-hello-from-a-dead-server-reads-verbs-absent
  ;; A crashed server leaves its hello behind; the pid in it is what tells.
  (with-state-home (home)
    (with-watch-dir (dir)
      (let* ((id (agent-id "/tmp/hello-probe/" :name "probe"))
             (pid (exited-pid)))
        (write-beat (beat-path id dir) :mode :stream :baseline 0 :poll-ms 250)
        (plant-hello (server-hello-path id pid) pid)
        (let ((line (probe-answer id dir)))
          (true (ends-with-p " verbs=absent" line) line))))))

(define-test only-a-live-beat-carries-the-verbs-field
  ;; A stale or dead watcher already reads as not listening; the field is about
  ;; a live one with nothing behind it.
  (with-state-home (home)
    (with-watch-dir (dir)
      (let ((id (agent-id "/tmp/hello-probe/" :name "probe")))
        (multiple-value-bind (dead status) (probe-answer id dir)
          (is eql 0 (search "dead " dead) dead)
          (false (search "verbs=" dead) dead)
          (is eql 1 status))
        (write-beat (beat-path id dir) :mode :stream :baseline 0 :poll-ms 250)
        (multiple-value-bind (stale status) (probe-answer id dir :window -1)
          (is eql 0 (search "stale " stale) stale)
          (false (search "verbs=" stale) stale)
          (is eql 1 status))))))

(define-test a-missing-or-unreadable-hello-reads-as-none
  (with-watch-dir (dir)
    (let ((path (hello-path (agent-id "/p" :name "me") dir)))
      (false (read-hello path))
      (with-open-file (out path :direction :output :if-does-not-exist :create)
        (write-string "#.(sb-ext:exit)" out))
      (false (read-hello path))
      (remove-hello path)
      (false (probe-file path))
      ;; Removing an absent hello is quiet.
      (remove-hello path)
      (false (probe-file path)))))

(define-test the-server-hello-and-the-probe-agree
  ;; The server's writer and the watcher's probe, each resolving the identity
  ;; its own way, over one state root. A change to either side's identity rule
  ;; makes the first probe read verbs=absent.
  (with-state-home (home)
    (let* ((opts (%parse-args '("--agent" "probe"
                                "--namespace" "/tmp/hello-pair/"
                                "--bus" "hello-pair")))
           (bus (%resolve-bus opts))
           (id (%resolve-self-id opts))
           (beat (beat-path id (default-watch-dir bus))))
      (write-beat beat :mode :stream :baseline 0 :poll-ms 250)
      (let ((hello (%write-server-hello "/tmp/hello-pair/" "probe" "hello-pair")))
        (true hello)
        (multiple-value-bind (line status) (%check-live-answer id beat 100 bus)
          (is eql 0 (search "live " line) line)
          (false (search "verbs=" line) line)
          (is eql 0 status))
        (remove-hello hello)
        (multiple-value-bind (line status) (%check-live-answer id beat 100 bus)
          (true (ends-with-p " verbs=absent" line) line)
          (is eql 0 status))))))

(defun call-with-stand-in-server (thunk)
  "Call THUNK with the pid of a running child process that stands in for a
   second MCP server, then end the child and collect it."
  (let ((process (sb-ext:run-program "/bin/sleep" '("60") :wait nil)))
    (unwind-protect (funcall thunk (sb-ext:process-pid process))
      (ignore-errors (sb-ext:process-kill process 9))
      (ignore-errors (sb-ext:process-wait process))
      (ignore-errors (sb-ext:process-close process)))))

(defmacro with-stand-in-server ((pid) &body body)
  `(call-with-stand-in-server (lambda (,pid) ,@body)))

(defun plant-server-hello-for (pid root agent bus)
  "Write the hello the server for AGENT in ROOT on BUS writes, as the server
   with PID writes it: the file this process's writer produces, moved to the
   name it carries for PID and naming PID. Returns its path."
  (let* ((own (%write-server-hello root agent bus))
         (native (uiop:native-namestring own))
         (mine (format nil ".~D.hello" (sb-posix:getpid)))
         (path (if (uiop:string-suffix-p native mine)
                   (uiop:parse-native-namestring
                    (format nil "~A.~D.hello"
                            (subseq native 0 (- (length native) (length mine)))
                            pid))
                   own)))
    (delete-file own)
    (plant-hello path pid)
    path))

(define-test one-server-exiting-leaves-another-servers-hello
  ;; Two servers for one identity, the second started after the first: the
  ;; second one's exit must leave the first one's hello standing.
  (with-state-home (home)
    (with-stand-in-server (first-server)
      (let* ((opts (%parse-args '("--agent" "probe"
                                  "--namespace" "/tmp/hello-two/"
                                  "--bus" "hello-two")))
             (bus (%resolve-bus opts))
             (id (%resolve-self-id opts))
             (beat (beat-path id (default-watch-dir bus))))
        (write-beat beat :mode :stream :baseline 0 :poll-ms 250)
        (plant-server-hello-for first-server "/tmp/hello-two/" "probe" "hello-two")
        (let ((*server-hello-path*
                (%write-server-hello "/tmp/hello-two/" "probe" "hello-two")))
          (true *server-hello-path*)
          (%remove-server-hello))
        (let ((line (%check-live-answer id beat 100 bus)))
          (is eql 0 (search "live " line) line)
          (false (search "verbs=" line) line))))))

(define-test a-server-hello-holds-on-a-bus-it-did-not-start-on
  ;; A session holds bus verbs on every bus it joins, and a watcher arms on any
  ;; of them, so the probe on each of them must find the hello.
  (with-state-home (home)
    (let* ((opts (%parse-args '("--agent" "probe"
                                "--namespace" "/tmp/hello-buses/"
                                "--bus" "hello-joined")))
           (bus (%resolve-bus opts))
           (id (%resolve-self-id opts))
           (beat (beat-path id (default-watch-dir bus))))
      (write-beat beat :mode :stream :baseline 0 :poll-ms 250)
      (let ((hello (%write-server-hello "/tmp/hello-buses/" "probe" "hello-home")))
        (true hello)
        (unwind-protect
             (let ((line (%check-live-answer id beat 100 bus)))
               (is eql 0 (search "live " line) line)
               (false (search "verbs=" line) line))
          (remove-hello hello))))))

(define-test a-per-bus-hello-beside-the-beat-still-counts
  ;; A server that writes its hello beside the beat, on one bus, is still a
  ;; running server for that identity on that bus.
  (with-state-home (home)
    (with-watch-dir (dir)
      (let ((id (agent-id "/tmp/hello-probe/" :name "probe")))
        (write-beat (beat-path id dir) :mode :stream :baseline 0 :poll-ms 250)
        (true (ends-with-p " verbs=absent" (probe-answer id dir)))
        (true (write-hello (hello-path id dir) :bus "probe" :agent "probe"))
        (false (search "verbs=" (probe-answer id dir)))
        (plant-hello (hello-path id dir) (exited-pid))
        (true (ends-with-p " verbs=absent" (probe-answer id dir)))))))

(define-test a-hello-for-a-longer-id-is-not-this-ids-hello
  ;; The encoded id of probe.x begins with the encoded id of probe and a dot,
  ;; so only the whole file name decides whose hello a file is.
  (with-state-home (home)
    (let ((mine (agent-id "/tmp/hello-names/" :name "probe"))
          (longer (agent-id "/tmp/hello-names/" :name "probe.1")))
      (true (write-hello (server-hello-path longer) :bus "b" :agent "probe.1"))
      (is equal '() (server-hello-files mine))
      (is = 1 (length (server-hello-files longer)))
      (with-watch-dir (dir)
        (write-beat (beat-path mine dir) :mode :stream :baseline 0 :poll-ms 250)
        (true (ends-with-p " verbs=absent" (probe-answer mine dir)))))))

(define-test a-starting-server-removes-only-dead-hellos
  ;; A crashed server's hello is cleared when the next server for the identity
  ;; starts; a running one's is left alone.
  (with-state-home (home)
    (with-stand-in-server (running)
      (let* ((id (agent-id "/tmp/hello-prune/" :name "probe"))
             (crashed (exited-pid)))
        (plant-hello (server-hello-path id crashed) crashed)
        (plant-hello (server-hello-path id running) running)
        (let ((own (%write-server-hello "/tmp/hello-prune/" "probe" "b")))
          (false (probe-file (server-hello-path id crashed)))
          (true (probe-file (server-hello-path id running)))
          (true (probe-file own))
          (is = 2 (length (server-hello-files id))))))))

(define-test a-hello-whose-pid-was-reused-reads-absent
  ;; A crashed server's pid taken by a later process: the pid is alive, and
  ;; its start time is not the one the hello recorded.
  (with-state-home (home)
    (with-watch-dir (dir)
      (let* ((id (agent-id "/tmp/hello-reuse/" :name "probe"))
             (pid (sb-posix:getpid))
             (path (server-hello-path id pid)))
        (write-beat (beat-path id dir) :mode :stream :baseline 0 :poll-ms 250)
        (plant-hello path pid :start-time (1+ (proc-start-time pid)))
        (true (ends-with-p " verbs=absent" (probe-answer id dir)))
        (remove-dead-server-hellos id)
        (false (probe-file path) "the sweep removes a reused pid's hello")))))

(define-test a-starting-server-removes-a-reused-pids-hello
  (with-state-home (home)
    (with-stand-in-server (other)
      (let* ((id (agent-id "/tmp/hello-reuse/" :name "probe"))
             (reused (server-hello-path id other)))
        (plant-hello reused other :start-time (1+ (proc-start-time other)))
        (let ((own (%write-server-hello "/tmp/hello-reuse/" "probe" "b")))
          (true own)
          (false (probe-file reused))
          (remove-hello own))))))

(define-test a-starting-server-removes-a-dead-per-bus-hello
  ;; The per-bus hello older servers wrote beside the beat is never rewritten,
  ;; so the start sweep is what clears it, on every bus.
  (with-state-home (home)
    (let* ((id (agent-id "/tmp/hello-legacy/" :name "probe"))
           (here (hello-path id (default-watch-dir "hello-legacy")))
           (there (hello-path id (default-watch-dir "hello-other")))
           (unnamed (hello-path id (default-watch-dir)))
           (dead (exited-pid)))
      (plant-hello here dead)
      (plant-hello there dead)
      (plant-hello unnamed dead)
      (let ((own (%write-server-hello "/tmp/hello-legacy/" "probe" "hello-legacy")))
        (true own)
        (false (probe-file here))
        (false (probe-file there))
        (false (probe-file unnamed))
        (remove-hello own)))))

(define-test a-per-bus-hello-counts-only-for-the-process-that-wrote-it
  ;; An older hello records no start time: it counts while its pid names a
  ;; process that started before the hello was written.
  (with-state-home (home)
    (with-watch-dir (dir)
      (let ((id (agent-id "/tmp/hello-legacy/" :name "probe"))
            (pid (sb-posix:getpid)))
        (write-beat (beat-path id dir) :mode :stream :baseline 0 :poll-ms 250)
        (plant-hello (hello-path id dir) pid :start-time nil)
        (false (search "verbs=" (probe-answer id dir)))
        (plant-hello (hello-path id dir) pid :start-time nil :written 0)
        (true (ends-with-p " verbs=absent" (probe-answer id dir)))))))

(define-test a-watch-on-a-foreign-log-records-that-log-in-its-beat
  ;; Recorded from a run of main with --bus a --wal <bus b's log>: the beat
  ;; lands under bus a's watch directory. Paths resolved as main resolves them
  ;; and a poll loop beating as main's does: the beat stays under the resolved
  ;; bus and names the foreign log it reads.
  (with-state-home (home)
    (let* ((foreign (merge-pathnames "dsmr-mcp/bus/beat-other/bus.wal" home))
           (paths (%watch-paths
                   (%parse-args (list "--bus" "beat-here"
                                      "--wal" (uiop:native-namestring foreign)
                                      "--agent" "probe"
                                      "--namespace" "/tmp/beat-probe/"))))
           (beat (getf paths :beat-path)))
      (ensure-directories-exist foreign)
      (append-record foreign 1 "x")
      (false (watch-until-foreign (getf paths :wal-path) 1
                                  :poll-ms 5 :recycle-seconds 0.05
                                  :self-id (getf paths :self-id)
                                  :on-poll (lambda ()
                                             (%poll-beat paths :mode :event
                                                               :baseline 1
                                                               :poll-ms 5))))
      (is equal (uiop:native-namestring (default-watch-dir "beat-here"))
          (uiop:native-namestring (uiop:pathname-directory-pathname beat))
          "the beat follows the resolved bus, not the log")
      (let ((plist (read-beat beat)))
        (is eql (sb-posix:getpid) (getf plist :pid))
        (is equal (uiop:native-namestring foreign) (getf plist :wal)
            "the beat names the log the watch reads")
        (is equal "beat-here" (getf plist :bus))))))
