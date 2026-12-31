;;;; tests/transport/stdio-envrc-question-test.lisp
;;;; SPDX-License-Identifier: AGPL-3.0-or-later
;;;;
;;;; The launch-time .envrc question over the real stdio serve loop.
;;;;
;;;; serve-streams runs on its own thread over OS pipes. Its input is a synonym
;;;; stream to a global special that holds the pipe's fd-stream, which is the
;;;; shape run.lisp hands the real server (the wire is a synonym of
;;;; sb-sys:*stdin*). Every client read is bounded, so a session that stops
;;;; serving fails the case instead of pinning the suite.

;; Package evolution guard: drop a prior incarnation so a reload picks up the
;; current import set.
(eval-when (:compile-toplevel :load-toplevel :execute)
  (let ((pkg (find-package '#:dsmr-mcp/tests/transport/stdio-envrc-question-test)))
    (when pkg
      (sb-ext:without-package-locks (delete-package pkg)))))

;; sb-posix must be loaded before any form below that names sb-posix:pipe is
;; read, so this require stays its own earlier top-level form.
(eval-when (:compile-toplevel :load-toplevel :execute)
  (require :sb-posix))

(defpackage #:dsmr-mcp/tests/transport/stdio-envrc-question-test
  (:use #:cl #:zebra)
  (:local-nicknames (#:jzon #:com.inuoe.jzon))
  (:import-from #:dsmr-mcp/src/transport/stdio
                #:serve-streams
                #:%read-line-with-timeout)
  (:import-from #:dsmr-mcp/src/envrc-init
                #:+envrc-prompt-timeout+)
  (:import-from #:dsmr-mcp/src/state
                #:make-session
                #:session-project-root)
  (:import-from #:dsmr-mcp/tests/support/fs-fixture
                #:with-temp-project-root
                #:write-fixture-file)
  (:import-from #:dsmr-mcp/tests/support/git-fixture
                #:with-temp-git-repo
                #:with-linked-worktree)
  (:import-from #:bordeaux-threads
                #:make-thread
                #:join-thread)
  ;; The serve loop reaches these at run time only, by symbol lookup or the
  ;; tool registry, so a cold load of this leaf must name them to load them.
  (:import-from #:dsmr-mcp/src/main)
  (:import-from #:dsmr-mcp/src/tools/fs-get-project-info)
  (:import-from #:dsmr-mcp/src/tools/fs-set-project-root))

(in-package #:dsmr-mcp/tests/transport/stdio-envrc-question-test)

;;; ---------------------------------------------------------------------------
;;; JSON-RPC lines
;;; ---------------------------------------------------------------------------

(defun %initialize-line ()
  "An initialize request that advertises the elicitation capability."
  "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-06-18\",\"capabilities\":{\"elicitation\":{}},\"clientInfo\":{\"name\":\"t\",\"version\":\"0\"}}}")

(defun %initialized-line ()
  "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}")

(defun %project-info-line (id)
  (format nil "{\"jsonrpc\":\"2.0\",\"id\":~D,\"method\":\"tools/call\",\"params\":{\"name\":\"fs-get-project-info\",\"arguments\":{}}}" id))

(defun %ping-line (id)
  (format nil "{\"jsonrpc\":\"2.0\",\"id\":~D,\"method\":\"ping\"}" id))

(defun %answer-line (id action)
  "A client's answer to the elicitation request ID, with ACTION."
  (format nil "{\"jsonrpc\":\"2.0\",\"id\":~D,\"result\":{\"action\":\"~A\",\"content\":{}}}"
          id action))

(defun %set-root-line (id directory)
  "A tools/call of fs-set-project-root to DIRECTORY, approved by the operator."
  (jzon:stringify
   (let ((args (make-hash-table :test 'equal))
         (params (make-hash-table :test 'equal))
         (msg (make-hash-table :test 'equal)))
     (setf (gethash "path" args) (namestring directory)
           (gethash "human_approved" args) t)
     (setf (gethash "name" params) "fs-set-project-root"
           (gethash "arguments" params) args)
     (setf (gethash "jsonrpc" msg) "2.0"
           (gethash "id" msg) id
           (gethash "method" msg) "tools/call"
           (gethash "params" msg) params)
     msg)))

;;; ---------------------------------------------------------------------------
;;; Globals the fixture sets and restores
;;; ---------------------------------------------------------------------------

(defvar *server-wire-in* nil
  "The pipe fd-stream the serve loop reads, reached through a synonym stream.")

(defun %set-envrc-prompt-timeout (seconds)
  "Set the question's timeout globally, so the serve thread sees it."
  (setf (symbol-value '+envrc-prompt-timeout+) seconds))

(defun %restore-env (name saved)
  "Put environment variable NAME back to SAVED, unsetting it when SAVED is NIL."
  (if saved
      (setf (uiop:getenv name) saved)
      (sb-posix:unsetenv name)))

(defmacro with-scratchspace ((value) &body body)
  "Run BODY with LISP_SCRATCHSPACE set to VALUE, then restore its prior value."
  (let ((saved (gensym "SAVED-")))
    `(let ((,saved (uiop:getenv "LISP_SCRATCHSPACE")))
       (unwind-protect
            (progn (setf (uiop:getenv "LISP_SCRATCHSPACE") ,value)
                   ,@body)
         (%restore-env "LISP_SCRATCHSPACE" ,saved)))))

;;; ---------------------------------------------------------------------------
;;; Serve-loop fixture
;;; ---------------------------------------------------------------------------

(defun call-with-envrc-question-server (session body &key (prompt-timeout 1))
  "Serve SESSION over OS pipes on a thread and call BODY with SEND and RECV.

SEND writes its argument lines in one write and finishes the output. RECV reads
one line, bounded at 10 seconds, and returns it parsed. The handshake runs
first: initialize with the elicitation capability, then initialized, and the
initialize response is drained.

The question's timeout is set to PROMPT-TIMEOUT seconds and LISP_SCRATCHSPACE
to the empty string for the duration. Cleanup closes the client's output to
drive the loop to EOF, joins the thread under a 5 second bound, closes the
streams, and restores every global it set."
  (let ((saved-wire (symbol-value '*server-wire-in*))
        (saved-timeout +envrc-prompt-timeout+)
        (serve-thread nil))
    (multiple-value-bind (in-read in-write) (sb-posix:pipe)
      (multiple-value-bind (out-read out-write) (sb-posix:pipe)
        (let ((server-in  (sb-sys:make-fd-stream in-read :input t
                                                 :external-format :utf-8))
              (client-out (sb-sys:make-fd-stream in-write :output t
                                                 :external-format :utf-8
                                                 :buffering :full))
              (server-out (sb-sys:make-fd-stream out-write :output t
                                                 :external-format :utf-8
                                                 :buffering :none))
              (client-in  (sb-sys:make-fd-stream out-read :input t
                                                 :external-format :utf-8)))
          (with-scratchspace ("")
            (unwind-protect
                 (progn
                   (setf (symbol-value '*server-wire-in*) server-in)
                   (%set-envrc-prompt-timeout prompt-timeout)
                   (setf serve-thread
                         (make-thread
                          (lambda ()
                            (serve-streams (make-synonym-stream '*server-wire-in*)
                                           server-out :session session))
                          :name "stdio-envrc-question-serve"))
                   (flet ((send (&rest lines)
                            (dolist (line lines)
                              (write-line line client-out))
                            (finish-output client-out))
                          (recv ()
                            (sb-ext:with-timeout 10
                              (jzon:parse (read-line client-in)))))
                     (send (%initialize-line) (%initialized-line))
                     (recv)
                     (funcall body #'send #'recv)))
              (ignore-errors (close client-out))
              (when serve-thread
                (ignore-errors (sb-ext:with-timeout 5 (join-thread serve-thread))))
              (ignore-errors (close server-in))
              (ignore-errors (close server-out))
              (ignore-errors (close client-in))
              (%set-envrc-prompt-timeout saved-timeout)
              (setf (symbol-value '*server-wire-in*) saved-wire))))))))

(defun %seconds-since (start)
  (/ (- (get-internal-real-time) start) internal-time-units-per-second))

(defun %method (msg)
  (and (hash-table-p msg) (gethash "method" msg)))

(defun %id (msg)
  (and (hash-table-p msg) (gethash "id" msg)))

;;; ---------------------------------------------------------------------------
;;; The question ends, and serving continues
;;; ---------------------------------------------------------------------------

(define-test unanswered-question-ends-and-serving-continues
  "A question nobody answers ends at its timeout even when the client sends
nothing. The question is withdrawn, the call behind it is answered, later lines
are answered in order, and a late answer writes nothing and gets no reply."
  (with-temp-project-root (session root)
    (write-fixture-file root "foo.asd" "x")
    (call-with-envrc-question-server
     session
     (lambda (send recv)
       (funcall send (%project-info-line 2))
       (let* ((question (funcall recv))
              (asked-at (get-internal-real-time))
              (question-id (%id question)))
         (is equal "elicitation/create" (%method question))
         ;; Read up to the answer to call 2, keeping what came before it, so
         ;; the withdrawal and the answer are checked apart.
         (let* ((before (loop repeat 3
                              for msg = (funcall recv)
                              until (eql 2 (%id msg))
                              collect msg))
                (cancelled (find "notifications/cancelled" before
                                 :key #'%method :test #'equal)))
           (true (< (%seconds-since asked-at) 5)
                 "the call behind the question is answered soon after the timeout")
           (true (every (lambda (msg)
                          (equal "notifications/cancelled" (%method msg)))
                        before)
                 "nothing but the withdrawal comes before the answer")
           (true cancelled "the question is withdrawn on timeout")
           (is equal question-id
               (and cancelled
                    (gethash "requestId" (gethash "params" cancelled)))))
         (funcall send (%ping-line 3) (%ping-line 4))
         (is = 3 (%id (funcall recv)))
         (is = 4 (%id (funcall recv)))
         (funcall send (%answer-line question-id "accept"))
         (funcall send (%ping-line 5))
         (is = 5 (%id (funcall recv))
             "a late answer produces no reply line")
         (false (probe-file (merge-pathnames ".envrc" root))
                "a late answer writes no .envrc"))))))

(define-test answered-question-still-writes
  "While the question waits, a request is answered, and an accept that arrives
in time writes .envrc before the held call is answered."
  (with-temp-project-root (session root)
    (write-fixture-file root "foo.asd" "x")
    (call-with-envrc-question-server
     session
     (lambda (send recv)
       (funcall send (%project-info-line 2))
       (let* ((question (funcall recv))
              (question-id (%id question)))
         (is equal "elicitation/create" (%method question))
         (funcall send (%ping-line 3))
         (is = 3 (%id (funcall recv)))
         (funcall send (%answer-line question-id "accept"))
         (is = 2 (%id (funcall recv)))
         (true (probe-file (merge-pathnames ".envrc" root))
               "an accept in time writes .envrc")))
     :prompt-timeout 20)))

;;; ---------------------------------------------------------------------------
;;; No question in a linked worktree, at launch or after a re-root
;;; ---------------------------------------------------------------------------

(define-test worktree-root-is-not-asked-at-launch
  "A session seeded at a linked worktree that holds an .asd and no .envrc is not
asked: its first call is answered directly, and the next line is the next
response."
  (with-temp-git-repo (repo :initial-file "foo.asd" :initial-content "x")
    (with-linked-worktree (worktree repo)
      (call-with-envrc-question-server
       (make-session :id "test" :project-root worktree)
       (lambda (send recv)
         (funcall send (%project-info-line 2))
         (let ((first (funcall recv)))
           (false (%method first) "no elicitation/create is sent")
           (is = 2 (%id first)))
         (funcall send (%ping-line 3))
         (is = 3 (%id (funcall recv))))))))

(define-test worktree-root-is-not-asked-after-reroot
  "A session that sets its project root to a linked worktree is not asked: the
line after the set-root response is the response to the next request."
  (with-temp-git-repo (repo :initial-file "foo.asd" :initial-content "x")
    (with-linked-worktree (worktree repo)
      (call-with-envrc-question-server
       (make-session :id "test")
       (lambda (send recv)
         (funcall send (%set-root-line 2 worktree))
         (let ((set-root (funcall recv)))
           (is = 2 (%id set-root))
           (true (gethash "result" set-root) "the re-root succeeds"))
         (funcall send (%ping-line 3))
         (let ((next (funcall recv)))
           (false (%method next) "no elicitation/create is sent")
           (is = 3 (%id next))))))))

(define-test ordinary-root-is-asked-after-reroot
  "The control for the re-root case: setting the project root to an ordinary
directory with an .asd and no .envrc is followed by the question, which the
client declines, and serving continues."
  (with-temp-project-root (unrooted ordinary)
    (write-fixture-file ordinary "foo.asd" "x")
    (setf (session-project-root unrooted) nil)
    (call-with-envrc-question-server
     unrooted
     (lambda (send recv)
       (funcall send (%set-root-line 2 ordinary))
       (is = 2 (%id (funcall recv)))
       (let ((question (funcall recv)))
         (is equal "elicitation/create" (%method question))
         (funcall send (%answer-line (%id question) "decline")))
       (funcall send (%ping-line 3))
       (is = 3 (%id (funcall recv)))
       (false (probe-file (merge-pathnames ".envrc" ordinary))
              "a decline writes nothing"))
     :prompt-timeout 20)))

;;; ---------------------------------------------------------------------------
;;; The timed read on its own
;;; ---------------------------------------------------------------------------

(defvar *timed-read-wire* nil
  "The pipe fd-stream a timed read reaches through a synonym stream.")

(defun call-with-pipe (body)
  "Call BODY with the read end of an OS pipe as an fd-stream with default
buffering, and a function that writes its argument lines to the write end in
one write. Given :CLOSE as its only argument, that function closes the write
end instead. Both ends are closed afterwards."
  (multiple-value-bind (read-fd write-fd) (sb-posix:pipe)
    (let ((reader (sb-sys:make-fd-stream read-fd :input t
                                         :external-format :utf-8))
          (writer (sb-sys:make-fd-stream write-fd :output t
                                         :external-format :utf-8
                                         :buffering :full)))
      (unwind-protect
           (funcall body reader
                    (lambda (&rest lines)
                      (if (equal lines '(:close))
                          (close writer)
                          (progn
                            (dolist (line lines) (write-line line writer))
                            (finish-output writer)))))
        (ignore-errors (close writer))
        (ignore-errors (close reader))))))

(defun %timed-read (stream seconds)
  "Read one line from STREAM, waiting at most SECONDS, under a 10 second bound."
  (sb-ext:with-timeout 10
    (%read-line-with-timeout stream :eof 4096 seconds)))

(defun %check-timeout-then-late-line (stream write)
  "Assert that a timed read on an idle STREAM returns :TIMEOUT near its limit,
and that a line written afterwards is the next line read."
  (let ((start (get-internal-real-time)))
    (is eq :timeout (%timed-read stream 0.5d0))
    (let ((elapsed (%seconds-since start)))
      (true (>= elapsed 0.4) "the read waited for its time")
      (true (< elapsed 3) "the read did not wait much longer than its time")))
  (funcall write "late")
  (is equal "late" (%timed-read stream 5d0)))

(define-test timed-read-leaves-a-late-line
  "With nothing written, the read times out and consumes nothing, so a line
written afterwards is the next line read."
  (call-with-pipe
   (lambda (reader write)
     (%check-timeout-then-late-line reader write))))

(define-test timed-read-sees-a-buffered-line
  "A second line that arrived in the same write as the first sits in the
stream's own buffer, which the descriptor does not report. It is read, not
reported as a timeout."
  (call-with-pipe
   (lambda (reader write)
     (funcall write "first" "second")
     (is equal "first" (%timed-read reader 5d0))
     (is equal "second" (%timed-read reader 0.2d0)))))

(define-test timed-read-reports-eof
  "When the client closes its end, the read returns the EOF value at once."
  (call-with-pipe
   (lambda (reader write)
     (funcall write :close)
     (let ((start (get-internal-real-time)))
       (is eq :eof (%timed-read reader 5d0))
       (true (< (%seconds-since start) 2) "end of file is seen without waiting")))))

(define-test timed-read-through-a-synonym-stream
  "The timeout and the late line hold through a synonym stream to a global
special, the shape of the real server's wire."
  (let ((saved (symbol-value '*timed-read-wire*)))
    (unwind-protect
         (call-with-pipe
          (lambda (reader write)
            (setf (symbol-value '*timed-read-wire*) reader)
            (%check-timeout-then-late-line
             (make-synonym-stream '*timed-read-wire*) write)))
      (setf (symbol-value '*timed-read-wire*) saved))))

(define-test timed-read-on-a-closed-descriptor-reports-eof
  "When the descriptor under the stream is closed, the read returns the EOF value
at once rather than waiting out its time."
  (multiple-value-bind (read-fd write-fd) (sb-posix:pipe)
    ;; The stream is never closed: its descriptor is closed underneath it, and
    ;; closing the stream would close that number a second time.
    (let ((reader (sb-sys:make-fd-stream read-fd :input t :auto-close nil
                                                 :external-format :utf-8)))
      (unwind-protect
           (progn
             (sb-posix:close read-fd)
             (let ((start (get-internal-real-time)))
               (is eq :eof (%timed-read reader 3d0))
               (true (< (%seconds-since start) 1)
                     "a closed descriptor is reported without waiting")))
        (sb-posix:close write-fd)))))

(define-test timed-read-of-a-plain-stream-at-end-reports-eof
  "A stream with no descriptor under it reports end of file as the EOF value at
once, not as a timeout, and a line it holds is read."
  (let ((start (get-internal-real-time)))
    (is eq :eof (%timed-read (make-concatenated-stream) 3d0))
    (true (< (%seconds-since start) 1) "end of file is seen without waiting"))
  (is equal "held"
      (%timed-read (make-concatenated-stream
                    (make-string-input-stream (format nil "held~%")))
                   3d0)))

(define-test timed-read-of-a-plain-stream-waits-then-reads
  "A stream with no descriptor the read can reach, here an echo stream over a
pipe, times out when idle, then reads a late line, then reports end of file."
  (call-with-pipe
   (lambda (reader write)
     (let ((echo (make-echo-stream reader (make-broadcast-stream))))
       (%check-timeout-then-late-line echo write)
       (funcall write :close)
       (is eq :eof (%timed-read echo 3d0))))))

;;; ---------------------------------------------------------------------------
;;; Every write the question makes takes the wire lock
;;; ---------------------------------------------------------------------------

(defun call-recording-wire-writes (body)
  "Call BODY with a function that returns, parsed, every line written so far
through the serve loop's locked wire writer. The writer is restored afterwards."
  (let* ((name 'dsmr-mcp/src/transport/stdio::%write-wire-line)
         (original (fdefinition name))
         (lock (bordeaux-threads:make-lock "recorded-wire-writes"))
         (lines '()))
    (unwind-protect
         (progn
           (setf (fdefinition name)
                 (lambda (line out write-lock)
                   (bordeaux-threads:with-lock-held (lock)
                     (push line lines))
                   (funcall original line out write-lock)))
           (funcall body
                    (lambda ()
                      (mapcar #'jzon:parse
                              (bordeaux-threads:with-lock-held (lock)
                                (reverse lines))))))
      (setf (fdefinition name) original))))

(define-test question-writes-go-through-the-locked-writer
  "The question, a reply written while it waits, and its withdrawal all go
through the same locked writer as every other response, so none of them can
interleave with a dispatch-pool worker's write."
  (with-temp-project-root (session root)
    (write-fixture-file root "foo.asd" "x")
    (call-recording-wire-writes
     (lambda (recorded)
       (call-with-envrc-question-server
        session
        (lambda (send recv)
          (funcall send (%project-info-line 2))
          (is equal "elicitation/create" (%method (funcall recv)))
          (funcall send (%ping-line 3))
          (is = 3 (%id (funcall recv)))
          ;; Read on to the answer to the held call, past the withdrawal.
          (loop repeat 3
                until (eql 2 (%id (funcall recv))))
          (let ((written (funcall recorded)))
            (true (find "elicitation/create" written
                        :key #'%method :test #'equal)
                  "the question takes the lock")
            (true (find 3 written :key #'%id :test #'eql)
                  "a reply written during the wait takes the lock")
            (true (find "notifications/cancelled" written
                        :key #'%method :test #'equal)
                  "the withdrawal takes the lock")))
        :prompt-timeout 2)))))
