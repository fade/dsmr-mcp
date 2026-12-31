;;;; tests/integration/stdio-elicitation-test.lisp
;;;; SPDX-License-Identifier: AGPL-3.0-or-later
;;;;
;;;; Cross-process regression guard for the launch-time `.envrc` elicitation
;;;; round-trip over the REAL stdio transport.
;;;;
;;;; In-process fixtures (tests/elicitation/launch-trigger-test) drive the
;;;; non-stdio path: a router thread satisfies the condition-variable wait.
;;;; They structurally CANNOT cover the stdio path, because that path depends
;;;; on the single-threaded read loop itself reading the client's elicitation
;;;; response as the very next stdin line (%elicit-via-read-loop's in-reader),
;;;; interleaved with dispatching held tool-call lines.  Only a genuine server
;;;; subprocess speaking JSON-RPC over OS pipes exercises that loop.  This test
;;;; spawns exactly that and drives the four UAT scenarios end-to-end with a
;;;; pre-queued stdin sequence.
;;;;
;;;; The child is launched with the SAME clean invocation the installer now
;;;; generates (--no-userinit + explicit Quicklisp setup.lisp to stderr +
;;;; stderr-wrapped asdf load + run :stdio), so a regression in that command's
;;;; stdout hygiene also surfaces here: a bootstrap banner on stdout would make
;;;; the first response line fail to parse.
;;;;
;;;; Each scenario spawns a cold-ish child (~10-12s), so this leaf lives under
;;;; the SEPARATE dsmr-mcp/tests/integration system, NOT the fast
;;;; dsmr-mcp/tests umbrella.  It skips cleanly (zebra skip, not fail) when
;;;; the environment cannot spawn a server (no sbcl on PATH, no Quicklisp
;;;; setup.lisp), so a constrained CI is never red-flagged.

(defpackage #:dsmr-mcp/tests/integration/stdio-elicitation-test
  (:use #:cl #:zebra)
  (:local-nicknames (#:jzon #:com.inuoe.jzon))
  (:import-from #:dsmr-mcp/src/install/config
                #:canonical-server-entry)
  (:import-from #:dsmr-mcp/src/envrc-template
                #:read-envrc-template)
  (:import-from #:dsmr-mcp/src/envrc-init
                #:envrc-content-with-derived-port)
  (:import-from #:dsmr-mcp/src/envrc-vars
                #:setup-complete-p)
  (:import-from #:dsmr-mcp/tests/integration/support
                #:sbcl-path
                #:with-mcp-server-child-or-skip
                #:launch-server-child
                #:with-server-child-state-home))

(in-package #:dsmr-mcp/tests/integration/stdio-elicitation-test)

;;; ---------------------------------------------------------------------------
;;; Environment probes / spawn
;;; ---------------------------------------------------------------------------

(defun %launch-args ()
  "Return the SBCL args list the installer would generate for dsmr-mcp.
Reused verbatim so this test guards the SAME launch command operators run."
  (coerce (gethash "args" (canonical-server-entry "dsmr-mcp")) 'list))

(defun %spawn-server (state-home &key project-root)
  "Spawn a child sbcl running dsmr-mcp :stdio with the generated launch args.
Returns a UIOP process-info with :stream input/output/error.  The caller
closes the input stream to trigger EOF and reaps the process.

The child runs under STATE-HOME with the inherited environment minus every
DSMR_ variable and minus LISP_SCRATCHSPACE, so the developer's scratchspace
cannot exempt the temp roots these tests ask about.  PROJECT-ROOT, when given,
reaches it as DSMR_PROJECT_ROOT, which seeds the session root at launch.  The
child's cwd is not relied upon -- it is harder to control across spawn
backends, and the env var is exactly the launch seam the operator's .envrc
itself exports."
  (launch-server-child (cons (sbcl-path) (%launch-args))
                       state-home
                       :assignments
                       (when project-root
                         (list (format nil "DSMR_PROJECT_ROOT=~A"
                                       (namestring project-root))))
                       :inherited
                       (remove-if (lambda (entry)
                                    (uiop:string-prefix-p "LISP_SCRATCHSPACE="
                                                          entry))
                                  (sb-ext:posix-environ))))

;;; ---------------------------------------------------------------------------
;;; JSON-RPC line plumbing
;;; ---------------------------------------------------------------------------

(defun %obj (&rest kvs)
  "Build an equal-keyed hash-table from alternating KEY VALUE pairs."
  (let ((h (make-hash-table :test 'equal)))
    (loop for (k v) on kvs by #'cddr do (setf (gethash k h) v))
    h))

(defun %line (obj)
  "Stringify OBJ to a single JSON line."
  (jzon:stringify obj))

(defun %initialize-line (&key elicitation)
  "Return an initialize request line.  When ELICITATION is true the client
advertises the elicitation capability; otherwise it advertises none."
  (%line (%obj "jsonrpc" "2.0"
               "id" 0
               "method" "initialize"
               "params" (%obj "protocolVersion" "2025-06-18"
                              "capabilities" (if elicitation
                                                 (%obj "elicitation" (%obj))
                                                 (%obj))
                              "clientInfo" (%obj "name" "integration"
                                                 "version" "0")))))

(defun %initialized-line ()
  (%line (%obj "jsonrpc" "2.0" "method" "notifications/initialized")))

(defun %set-root-line (id path)
  "A fs-set-project-root tools/call with human_approved true (D-05: re-rooting
to a non-whitelisted dir is consent-gated)."
  (%line (%obj "jsonrpc" "2.0"
               "id" id
               "method" "tools/call"
               "params" (%obj "name" "fs-set-project-root"
                              "arguments" (%obj "path" path
                                                "human_approved" t)))))

(defun %trigger-line (id)
  "A tools/call line that trips the (search \"tools/call\" ...) intercept gate.
pool-status is used because its argument map is empty and it need not succeed
for the intercept to fire."
  (%line (%obj "jsonrpc" "2.0"
               "id" id
               "method" "tools/call"
               "params" (%obj "name" "pool-status"
                              "arguments" (%obj)))))

(defun %elicit-response-line (&key (action "accept"))
  "The client's elicitation response.  The first prompt id is 1 (the session
counter incf's from 0)."
  (%line (%obj "jsonrpc" "2.0"
               "id" 1
               "result" (%obj "action" action
                              "content" (%obj "confirm" t)))))

(defun %parse-json-line (line)
  "Parse LINE as JSON, returning the hash-table or NIL for a non-JSON line.
Non-JSON lines (a stray banner that slipped through) are ignored defensively."
  (and line (ignore-errors (jzon:parse line))))

(defun %elicitation-create-p (obj)
  "True when OBJ is a server->client elicitation/create request (method-bearing)."
  (and (hash-table-p obj)
       (equal "elicitation/create" (gethash "method" obj))))

(defun %drain-stdout (out &key (deadline-seconds 120))
  "Read every line available on OUT until EOF or DEADLINE-SECONDS elapse,
returning the parsed JSON objects (non-JSON lines dropped).  The caller closes
the child's stdin first so the child reaches EOF, exits, and closes its stdout
end, terminating this drain."
  (let ((objs '())
        (deadline (+ (get-internal-real-time)
                     (* deadline-seconds internal-time-units-per-second))))
    (loop
      (when (> (get-internal-real-time) deadline) (return))
      (let ((line (handler-case
                      (sb-ext:with-timeout deadline-seconds (read-line out nil :eof))
                    (sb-ext:timeout () :eof))))
        (when (eq line :eof) (return))
        (let ((obj (%parse-json-line line)))
          (when obj (push obj objs)))))
    (nreverse objs)))

(defun %count-elicitation-creates (objs)
  (count-if #'%elicitation-create-p objs))

(defun %count-occurrences (needle haystack)
  "Return the number of non-overlapping occurrences of NEEDLE in HAYSTACK.
Used to assert an export survives an append exactly once (no duplication)."
  (loop with len = (length needle)
        for start = 0 then (+ pos len)
        for pos = (search needle haystack :start2 start)
        while pos
        count t))

(defun %result-with-id-p (obj id)
  "True when OBJ is a JSON-RPC response (result OR error) bearing ID.
Used by the handshake reader to detect that a specific request has been
answered -- proof the server processed everything up to and including it."
  (and (hash-table-p obj)
       (eql id (gethash "id" obj))
       (or (nth-value 1 (gethash "result" obj))
           (nth-value 1 (gethash "error" obj)))))

(defun %send-line (line in)
  "Write LINE to the child's stdin and flush it immediately, so the child's
single-threaded read loop sees it without waiting on buffer fill."
  (write-line line in)
  (finish-output in))

(defun %read-until (out predicate accumulator &key (deadline-seconds 120))
  "Read JSON-RPC lines from OUT, pushing each parsed object onto ACCUMULATOR (a
list, returned extended), until one SATISFIES PREDICATE or the deadline / EOF is
reached.  Each individual READ-LINE is itself bounded so a child that never
answers cannot pin the reader forever.  Returns two values: the (reverse-built)
accumulator with newly-read objects appended in arrival order, and the matching
object (or NIL when the deadline/EOF was hit first).

This is the core of the request/response handshake: rather than blasting all
input and guessing at timing, each step writes its line(s) then waits here for
the server's own acknowledgement (a specific result id, or an
elicitation/create) before proceeding.  Waiting on the server's reply -- not a
wall clock -- is what makes the driver deterministic across the child's
variable boot time."
  (let ((deadline (+ (get-internal-real-time)
                     (* deadline-seconds internal-time-units-per-second)))
        (match nil)
        (objs accumulator))
    (loop
      (when (> (get-internal-real-time) deadline) (return))
      (let* ((budget (max 1 (/ (- deadline (get-internal-real-time))
                               internal-time-units-per-second)))
             (line (handler-case
                       (sb-ext:with-timeout budget (read-line out nil :eof))
                     (sb-ext:timeout () :eof))))
        (when (eq line :eof) (return))
        (let ((obj (%parse-json-line line)))
          (when obj
            (push obj objs)
            (when (funcall predicate obj)
              (setf match obj)
              (return))))))
    (values objs match)))

;;; ---------------------------------------------------------------------------
;;; Scenario driver
;;; ---------------------------------------------------------------------------

(defmacro %with-temp-root ((root-var &key envrc-content) &body body)
  "Bind ROOT-VAR to a fresh temp directory holding a `.asd` file (so it is a
qualifying Lisp project).  When ENVRC-CONTENT is non-nil, seed a `.envrc` with
that content first.  Always tear the directory down."
  (let ((dir (gensym "DIR-")))
    `(let* ((,dir (uiop:ensure-directory-pathname
                   (format nil "/tmp/dsmr-stdio-elicit-~A-~A"
                           (get-universal-time) (random 1000000))))
            (,root-var ,dir))
       (unwind-protect
            (progn
              (ensure-directories-exist ,dir)
              (with-open-file (s (merge-pathnames "project.asd" ,dir)
                                 :direction :output :if-exists :supersede
                                 :if-does-not-exist :create)
                (write-string "(asdf:defsystem :stub)" s))
              ,@(when envrc-content
                  `((with-open-file (s (merge-pathnames ".envrc" ,dir)
                                       :direction :output :if-exists :supersede
                                       :if-does-not-exist :create)
                      (write-string ,envrc-content s))))
              ,@body)
         (ignore-errors
          (uiop:delete-directory-tree ,dir :validate t
                                           :if-does-not-exist :ignore))))))

(defun %run-scenario (root &key elicitation (response-action "accept")
                                (second-trigger t))
  "Spawn a real server, feed the pre-queued client sequence over stdin, drain
stdout, and return the parsed response objects.

The stdin sequence: initialize, notifications/initialized, fs-set-project-root,
trigger.  The launch root is seeded (via DSMR_PROJECT_ROOT in the child env) to
the non-qualifying `/tmp` directory -- /tmp holds no `*.asd`, so the intercept
no-ops on the first tools/call line (fs-set-project-root), preserving the
original pre-launch-seeding precondition.  That line's dispatch then re-roots
the session to ROOT (a qualifying temp dir).  The NEXT tools/call (the trigger)
is the first qualifying one, so it fires the prompt against ROOT.  When
ELICITATION and RESPONSE-ACTION are set, the elicitation response line is queued
immediately after the trigger so the in-line read loop consumes it.  When
SECOND-TRIGGER is true, a second trigger follows to prove the once-per-session
guard yields no further prompt.

Seeding the launch root at `/tmp` is necessary because run now seeds the
session's project root at launch (parity with the tcp/http transports): without
the override the launch root would be the harness cwd (the dsmr-mcp project
directory), which IS qualifying, and the intercept would fire on the
fs-set-project-root line itself -- writing a `.envrc` into the project tree.

stdin is closed after the last line so the child reaches EOF and exits."
  (with-server-child-state-home (state)
    (let ((proc (%spawn-server state :project-root #p"/tmp/"))
          (root-str (namestring root)))
      (unwind-protect
           (let ((in  (uiop:process-info-input proc))
                 (out (uiop:process-info-output proc)))
             (write-line (%initialize-line :elicitation elicitation) in)
             (write-line (%initialized-line) in)
             (write-line (%set-root-line 2 root-str) in)
             (write-line (%trigger-line 3) in)
             (when (and elicitation response-action)
               (write-line (%elicit-response-line :action response-action) in))
             (when second-trigger
               (write-line (%trigger-line 4) in))
             (force-output in)
             ;; Close stdin -> child hits EOF on the loop -> exits cleanly.
             (close in)
             (prog1 (%drain-stdout out :deadline-seconds 120)
               (ignore-errors (uiop:wait-process proc))))
        (ignore-errors (close (uiop:process-info-input proc)))
        (ignore-errors (uiop:terminate-process proc))
        (ignore-errors (uiop:wait-process proc))))))

(defun %run-launch-seeded-scenario (root &key elicitation (response-action "accept"))
  "Spawn a real server with the launch root seeded via DSMR_PROJECT_ROOT in the
CHILD environment (NO fs-set-project-root sent), feed the client sequence over
stdin, drain stdout, and return the parsed response objects.

The stdin sequence is initialize, notifications/initialized, then a SINGLE
tools/call trigger.  Because the root is already seeded at launch, that first
qualifying tools/call is the one that fires the prompt -- proving the
seeded-at-launch behavior end-to-end with no prior re-root.  When ELICITATION
and RESPONSE-ACTION are set, the elicitation response line is queued right after
the trigger so the in-line read loop consumes it.

stdin is closed after the last line so the child reaches EOF and exits."
  (with-server-child-state-home (state)
    (let ((proc (%spawn-server state :project-root root)))
      (unwind-protect
           (let ((in  (uiop:process-info-input proc))
                 (out (uiop:process-info-output proc)))
             (write-line (%initialize-line :elicitation elicitation) in)
             (write-line (%initialized-line) in)
             (write-line (%trigger-line 1) in)
             (when (and elicitation response-action)
               (write-line (%elicit-response-line :action response-action) in))
             (force-output in)
             (close in)
             (prog1 (%drain-stdout out :deadline-seconds 120)
               (ignore-errors (uiop:wait-process proc))))
        (ignore-errors (close (uiop:process-info-input proc)))
        (ignore-errors (uiop:terminate-process proc))
        (ignore-errors (uiop:wait-process proc))))))

(defun %run-set-root-fires-scenario (root &key (response-action "accept")
                                              second-trigger)
  "Spawn a real server seeded at the NON-qualifying /tmp launch root, then send
ONLY a fs-set-project-root to ROOT (a qualifying temp dir) followed immediately
by the elicitation response -- NO separate trigger tools/call precedes the
response.

This isolates the post-dispatch path: with the launch root non-qualifying, the
pre-dispatch (search \"tools/call\" ...) intercept cannot offer the .envrc (the
session root is still /tmp when it runs), and there is no later tools/call to
trip it.  The only way a prompt can appear is the set-root call arming the
just-set flag and the loop's post-dispatch hook consuming it on the same call.

When SECOND-TRIGGER is true, a trigger tools/call follows the response so the
test can prove the once-per-session guard yields no further prompt and the
server stays alive to answer it.  stdin is closed after the last line so the
child reaches EOF and exits."
  (with-server-child-state-home (state)
    (let ((proc (%spawn-server state :project-root #p"/tmp/"))
          (root-str (namestring root)))
      (unwind-protect
           (let ((in  (uiop:process-info-input proc))
                 (out (uiop:process-info-output proc)))
             (write-line (%initialize-line :elicitation t) in)
             (write-line (%initialized-line) in)
             (write-line (%set-root-line 2 root-str) in)
             (when response-action
               (write-line (%elicit-response-line :action response-action) in))
             (when second-trigger
               (write-line (%trigger-line 3) in))
             (force-output in)
             (close in)
             (prog1 (%drain-stdout out :deadline-seconds 120)
               (ignore-errors (uiop:wait-process proc))))
        (ignore-errors (close (uiop:process-info-input proc)))
        (ignore-errors (uiop:terminate-process proc))
        (ignore-errors (uiop:wait-process proc))))))

;;; ---------------------------------------------------------------------------
;;; Scenarios (mirror 13-UAT.md, all assert hard)
;;; ---------------------------------------------------------------------------

(define-test stdio-elicitation-launch-seeded-root-prompts
  "Launch-time seeding: with the root seeded at launch via DSMR_PROJECT_ROOT and
NO fs-set-project-root sent, the FIRST qualifying tools/call fires exactly ONE
elicitation/create; on accept the .envrc is created byte-for-byte equal to the
template.  This proves run seeds the stdio session root at launch (the prompt
fires without any prior re-root)."
  (with-mcp-server-child-or-skip
    (%with-temp-root (root)
      (let* ((objs (%run-launch-seeded-scenario root :elicitation t
                                                     :response-action "accept"))
             (prompts (remove-if-not #'%elicitation-create-p objs)))
        (is = 1 (length prompts)
            "exactly one elicitation/create on the first qualifying tools/call")
        (when (= 1 (length prompts))
          (is = 1 (gethash "id" (first prompts)) "first prompt id is 1"))
        (let ((envrc (merge-pathnames ".envrc" root)))
          (true (probe-file envrc) ".envrc written on accept")
          (when (probe-file envrc)
            (is string= (envrc-content-with-derived-port (read-envrc-template)
                                                         root)
                (uiop:read-file-string envrc)
                ".envrc is the template with the project-derived port")))))))

(define-test stdio-elicitation-set-root-call-fires-prompt
  "Set-root-this-call: with the launch root non-qualifying (/tmp) and NO trigger
preceding the response, the fs-set-project-root call that newly adopts a
qualifying root fires the .envrc offer on that SAME tools/call -- exactly one
elicitation/create (id 1) -- and on accept the .envrc is written byte-for-byte
equal to the template.  A second trigger afterward yields NO further prompt
(once-per-session guard) and is still answered, proving the server stays alive
and the post-dispatch path does not double-fire with the pre-dispatch one.
Guards the gap where the offer used to wait for a later tools/call."
  (with-mcp-server-child-or-skip
    (%with-temp-root (root)
      (let* ((objs (%run-set-root-fires-scenario root :response-action "accept"
                                                      :second-trigger t))
             (prompts (remove-if-not #'%elicitation-create-p objs)))
        (is = 1 (length prompts)
            "exactly one elicitation/create on the set-root call itself")
        (when (= 1 (length prompts))
          (is = 1 (gethash "id" (first prompts)) "prompt id is 1"))
        (let ((envrc (merge-pathnames ".envrc" root)))
          (true (probe-file envrc) ".envrc written on accept")
          (when (probe-file envrc)
            (is string= (envrc-content-with-derived-port (read-envrc-template)
                                                         root)
                (uiop:read-file-string envrc)
                ".envrc is the template with the project-derived port")))
        ;; The post-response trigger (id 3) still received a JSON-RPC response,
        ;; proving no double-prompt stalled the loop and the server stayed alive.
        (true (some (lambda (o)
                      (and (hash-table-p o) (eql 3 (gethash "id" o))))
                    objs)
              "the trigger after the response was answered")))))

(define-test stdio-elicitation-accept-writes-envrc
  "Accept + once-per-session: exactly ONE elicitation/create (id 1) despite two
tool triggers; .envrc created byte-for-byte equal to the template; the second
trigger produces no further prompt."
  (with-mcp-server-child-or-skip
    (%with-temp-root (root)
      (let* ((objs (%run-scenario root :elicitation t :response-action "accept"))
             (prompts (remove-if-not #'%elicitation-create-p objs)))
        (is = 1 (length prompts) "exactly one elicitation/create across two triggers")
        (when (= 1 (length prompts))
          (is = 1 (gethash "id" (first prompts)) "first prompt id is 1"))
        (let ((envrc (merge-pathnames ".envrc" root)))
          (true (probe-file envrc) ".envrc written on accept")
          (when (probe-file envrc)
            (is string= (envrc-content-with-derived-port (read-envrc-template)
                                                         root)
                (uiop:read-file-string envrc)
                ".envrc is the template with the project-derived port")))))))

(define-test stdio-elicitation-no-clobber
  "A pre-existing `.envrc` that declares every setup marker variable yields zero
elicitation/create over real stdio and is left byte-for-byte unchanged. The
fixture is checked against SETUP-COMPLETE-P before a server is spawned, so a
marker added to the managed table fails that check instead of surfacing as a
prompt."
  (let ((complete-envrc "export DSMR_SLYNK_ATTACH=127.0.0.1:4005
export DSMR_BUS_AGENT=stub
export DSMR_BUS_SELECTOR=\"\"
export DSMR_BUS_DIRECT_ADDRESSING=1
"))
    (true (setup-complete-p complete-envrc)
          "the fixture .envrc lacks a setup marker; check +MANAGED-VARIABLES+")
    (with-mcp-server-child-or-skip
      (%with-temp-root (root :envrc-content complete-envrc)
        (let ((objs (%run-scenario root :elicitation t :response-action nil)))
          (is = 0 (%count-elicitation-creates objs)
              "a complete .envrc drew a prompt")
          (is string= complete-envrc
              (uiop:read-file-string (merge-pathnames ".envrc" root))
              "the complete .envrc was changed"))))))

(define-test stdio-elicitation-update-appends-block
  "An existing .envrc that lacks the dsmr-mcp setup fires exactly ONE
elicitation/create; on accept the dsmr-mcp managed block is APPENDED while the
user's original lines are preserved (append, not clobber)."
  (with-mcp-server-child-or-skip
  (%with-temp-root (root :envrc-content "export FOO=bar
")
    (let* ((objs (%run-scenario root :elicitation t :response-action "accept"))
           (prompts (remove-if-not #'%elicitation-create-p objs)))
      (is = 1 (length prompts)
          "exactly one elicitation/create for the update prompt")
      (let ((text (uiop:read-file-string (merge-pathnames ".envrc" root))))
        (true (search "FOO=bar" text)
              "the user's original line is preserved")
        (true (search "DSMR_SLYNK_ATTACH" text)
              "the dsmr-mcp managed block was appended")
        (is = 1 (%count-occurrences "export DSMR_BUS_SELECTOR=" text)
            "the appended block carries the fleet selector exactly once"))))))

(define-test stdio-elicitation-bus-only-appends-slynk
  "A bus-identity-only .envrc (exports DSMR_BUS_AGENT, lacks DSMR_SLYNK_ATTACH --
the hand-written-bus-identity case) fires exactly ONE elicitation/create; on
accept the slynk stanza is APPENDED, adding DSMR_SLYNK_ATTACH, preserving the
user's lines, and leaving EXACTLY ONE DSMR_BUS_AGENT (no duplication). This is
the previously-unsatisfiable case: the old handler judged the bus marker 'done'
and wrote nothing, so the trigger re-prompted every session and Accept could
never resolve. Proven end-to-end over real stdio here."
  (with-mcp-server-child-or-skip
  (%with-temp-root (root :envrc-content "export FOO=bar
export DSMR_BUS_AGENT=stub
")
    (let* ((objs (%run-scenario root :elicitation t :response-action "accept"))
           (prompts (remove-if-not #'%elicitation-create-p objs)))
      (is = 1 (length prompts)
          "exactly one elicitation/create for the bus-only update prompt")
      (let ((text (uiop:read-file-string (merge-pathnames ".envrc" root))))
        (true (search "FOO=bar" text)
              "the user's original line is preserved")
        (true (search "DSMR_SLYNK_ATTACH" text)
              "the missing slynk attach setup was appended")
        (is = 1 (%count-occurrences "DSMR_BUS_AGENT" text)
            "exactly one DSMR_BUS_AGENT after the slynk-only append")
        (is = 1 (%count-occurrences "export DSMR_BUS_SELECTOR=" text)
            "the fleet selector is added exactly once"))))))

(define-test stdio-elicitation-decline-writes-nothing
  "Decline: exactly one elicitation/create; no .envrc written afterward."
  (with-mcp-server-child-or-skip
    (%with-temp-root (root)
      (let ((objs (%run-scenario root :elicitation t :response-action "decline")))
        (is = 1 (%count-elicitation-creates objs)
            "exactly one elicitation/create on decline")
        (false (probe-file (merge-pathnames ".envrc" root))
               "no .envrc written on decline")))))

(define-test stdio-elicitation-no-capability
  "Without the elicitation capability: zero elicitation/create, no error, the
tool is still answered."
  (with-mcp-server-child-or-skip
    (%with-temp-root (root)
      (let ((objs (%run-scenario root :elicitation nil :response-action nil)))
        (is = 0 (%count-elicitation-creates objs)
            "no prompt without the elicitation capability")
        (false (probe-file (merge-pathnames ".envrc" root))
               "no .envrc written without capability")
        ;; The trigger tools/call still received a JSON-RPC response (id 3 or 4),
        ;; proving the server stayed alive and answered.
        (true (some (lambda (o)
                      (and (hash-table-p o)
                           (member (gethash "id" o) '(3 4) :test #'eql)))
                    objs)
              "trigger tool call was answered")))))
