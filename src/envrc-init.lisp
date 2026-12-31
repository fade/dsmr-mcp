;;;; src/envrc-init.lisp
;;;; SPDX-License-Identifier: AGPL-3.0-or-later
;;;;
;;;; Launch-time, consent-gated `.envrc` bring-up. When dsmr-mcp serves a
;;;; session in a Lisp project (a `*.asd` is present) that has no `.envrc`, and
;;;; the client declared the MCP `elicitation` capability, the operator is
;;;; prompted -- at most once per session, before the first qualifying tool
;;;; call -- to create a `.envrc`. On accept the file is written through the
;;;; per-session write jail; on decline / cancel / timeout nothing is written.
;;;; An existing `.envrc` is never clobbered.
;;;;
;;;; A root in a linked git worktree or under LISP_SCRATCHSPACE is never asked,
;;;; neither to create nor to update: no operator answers in a worktree or a
;;;; scratch copy. The once-per-session guard is left unset for such a root, so
;;;; a later move to an ordinary root is still asked.
;;;;
;;;; Single function, two code paths keyed on an optional in-reader:
;;;;
;;;;   maybe-prompt-and-write-envrc (session out &optional in-reader)
;;;;
;;;; stdio is single-threaded: the loop thread that runs this intercept is the
;;;; same thread that must read the client's elicitation response. So when the
;;;; transport supplies an in-reader (a function of the seconds left that reads
;;;; the next client line), this code must NOT block on a condition-variable wait
;;;; that another thread would have to satisfy -- there is no other thread.
;;;; Instead it registers a pending cell, writes the elicitation/create request,
;;;; then drives the read loop itself: each line it reads is fed to
;;;; process-json-line, which routes a matching response into the pending cell
;;;; and returns a reply string for any non-response request -- those replies
;;;; are written straight back so no client request is dropped while we wait.
;;;; This MIRRORS (does not call) send-elicitation-request's register/write
;;;; front half, keeping the whole round-trip on the one stdio thread.
;;;;
;;;; The in-reader returns :timeout when no input arrives in the time left, so
;;;; the wait ends at its limit even when the client sends nothing. Nothing is
;;;; read after the limit: a later line stays in the stream for the serve loop.
;;;; On timeout the question is withdrawn with notifications/cancelled.
;;;;
;;;; When in-reader is nil (tests and any future multi-threaded transport) the
;;;; consent action comes from send-elicitation-request, which blocks on a
;;;; condition variable until another thread routes the response.
;;;;
;;;; Trust boundary: the elicitation response is untrusted; an accept authorizes
;;;; a filesystem write. The write goes only through ensure-write-path (the
;;;; session write jail) plus a re-check that the file still does not exist, so
;;;; a path that resolves outside the session root yields no write and an
;;;; existing `.envrc` is never overwritten.

(defpackage #:dsmr-mcp/src/envrc-init
  (:use #:cl)
  (:local-nicknames (#:jzon #:com.inuoe.jzon)
                    (#:envrc-vars #:dsmr-mcp/src/envrc-vars))
  (:import-from #:bordeaux-threads
                #:make-condition-variable
                #:with-lock-held)
  (:import-from #:dsmr-mcp/src/state
                #:session-elicitation-p
                #:session-envrc-prompted-p
                #:session-project-root
                #:session-elicitation-id-counter
                #:session-elicitation-lock
                #:session-pending-elicitation)
  (:import-from #:dsmr-mcp/src/elicitation
                #:send-elicitation-request)
  (:import-from #:dsmr-mcp/src/protocol
                #:process-json-line)
  (:import-from #:dsmr-mcp/src/project-root
                #:ensure-write-path)
  (:import-from #:dsmr-mcp/src/fs
                #:write-file-string-atomically)
  (:import-from #:dsmr-mcp/src/envrc-template
                #:read-envrc-template)
  (:import-from #:dsmr-mcp/src/slynk-port
                #:derive-slynk-port)
  (:import-from #:cl-ppcre
                #:regex-replace)
  (:import-from #:dsmr-mcp/src/tools/helpers
                #:make-ht)
  (:import-from #:dsmr-mcp/src/log
                #:log-event)
  (:export #:lisp-project-without-envrc-p
           #:lisp-project-envrc-needs-setup-p
           #:linked-worktree-p
           #:under-scratchspace-p
           #:envrc-prompt-exemption
           #:maybe-prompt-and-write-envrc
           #:envrc-elicitation-schema
           #:envrc-content-with-derived-port
           #:+envrc-prompt-timeout+))

(in-package #:dsmr-mcp/src/envrc-init)

;;; ---------------------------------------------------------------------------
;;; Qualifying-project predicate
;;; ---------------------------------------------------------------------------

(defun lisp-project-without-envrc-p (project-root)
  "Return T when PROJECT-ROOT names a directory that holds at least one `*.asd`
system definition and does NOT already contain a `.envrc`. Nil-safe: a NIL
root yields NIL. This is the launch-time trigger gate -- a `.envrc` that
already exists makes the predicate false, which is the no-clobber guard."
  (and project-root
       (some #'identity (directory (merge-pathnames "*.asd" project-root)))
       (not (probe-file (merge-pathnames ".envrc" project-root)))
       t))

(defun lisp-project-envrc-needs-setup-p (project-root)
  "Return T when PROJECT-ROOT names a Lisp project (`*.asd` present) whose
`.envrc` EXISTS but has not had the dsmr-mcp settings applied. The question is
asked one variable at a time through the accessor leaf: the file qualifies when
any variable that marks the settings as applied is undeclared, so a fully
pre-dsmr-mcp file, an externally authored bus-identity-only file, and a slynk
file that predates the coordination bus all qualify, while a file carrying every
marker does not.

This is the update trigger gate: an `.envrc` created from the current template
already declares them all, so it is never re-nagged, and a hand-written export
outside the managed markers is respected exactly as a machine-written one is.
Nil-safe: a NIL root yields NIL. The `.envrc` is read under IGNORE-ERRORS so an
unreadable file yields NIL rather than an error.

The trigger and the handler that acts on accept (%append-envrc-on-accept) now
agree by construction: both read the same variable table through the same
accessor, so a variable the trigger calls missing is a variable the handler
writes. Keeping them in step matters because a past disagreement between them
left the operator in an unresolvable loop, prompted every session with an Accept
that could never settle the file."
  (and project-root
       (some #'identity (directory (merge-pathnames "*.asd" project-root)))
       (let ((envrc (merge-pathnames ".envrc" project-root)))
         (and (probe-file envrc)
              (let ((text (ignore-errors (uiop:read-file-string envrc))))
                (and text
                     (not (envrc-vars:setup-complete-p text))))))
       t))

;;; ---------------------------------------------------------------------------
;;; Roots that are never asked
;;; ---------------------------------------------------------------------------

(defun %first-line-of (file limit)
  "Return the first line of FILE, at most LIMIT characters of it."
  (with-open-file (in file :external-format :utf-8)
    (with-output-to-string (line)
      (loop repeat limit
            for ch = (read-char in nil nil)
            while (and ch (char/= ch #\Newline))
            do (write-char ch line)))))

(defun %gitdir-names-linked-worktree-p (git-file)
  "Return T when the `.git` file GIT-FILE names, on its first line, a git
directory that holds a commondir file."
  (let* ((line (string-trim '(#\Space #\Tab #\Return #\Newline)
                            (%first-line-of git-file 4096)))
         (prefix "gitdir:"))
    (when (and (>= (length line) (length prefix))
               (string= prefix line :end2 (length prefix)))
      (let* ((named (string-trim '(#\Space #\Tab) (subseq line (length prefix))))
             (gitdir (and (plusp (length named))
                          (uiop:ensure-directory-pathname
                           (uiop:merge-pathnames*
                            (uiop:parse-native-namestring named)
                            (uiop:pathname-directory-pathname git-file))))))
        (and gitdir
             (uiop:file-exists-p (merge-pathnames "commondir" gitdir))
             t)))))

(defun linked-worktree-p (directory)
  "Return T when DIRECTORY lies in a linked git worktree.

A pure file-system check: no git process is run. From the truename of
DIRECTORY upward, the first `.git` entry decides. A directory means a main
checkout, which is not linked. A file whose first line is `gitdir: PATH` means
a linked worktree when PATH holds a commondir file. PATH is taken relative to
the directory holding the file when it is not absolute. This is git's own rule:
a git directory with a commondir file belongs to a linked worktree.

Bounds:
- GIT_DIR, GIT_WORK_TREE, and GIT_CEILING_DIRECTORIES are not consulted.
- A submodule's `.git` file names a git directory without commondir, so a
  submodule is not a linked worktree.
- A worktree whose git directory was pruned or moved is not detected.
- At most the first 4096 characters of the `.git` file are read.
Any error while reading or resolving yields NIL."
  (handler-case
      (let ((start (and directory
                        (uiop:directory-exists-p
                         (uiop:ensure-directory-pathname directory)))))
        (loop for dir = start then parent
              for parent = (and dir (uiop:pathname-parent-directory-pathname dir))
              while dir
              do (cond
                   ((uiop:directory-exists-p (merge-pathnames ".git/" dir))
                    (return nil))
                   ((uiop:file-exists-p (merge-pathnames ".git" dir))
                    (return (%gitdir-names-linked-worktree-p
                             (merge-pathnames ".git" dir)))))
                 (when (equal parent dir)
                   (return nil))))
    (error () nil)))

(defun under-scratchspace-p (directory
                             &optional (scratchspace
                                        (uiop:getenv "LISP_SCRATCHSPACE")))
  "Return T when DIRECTORY is SCRATCHSPACE or lies below it.
SCRATCHSPACE defaults to the value of LISP_SCRATCHSPACE read at call time. An
unset, empty, or relative value, or one that names no existing directory,
matches nothing. Both directories are compared by truename."
  (handler-case
      (let* ((named (and (stringp scratchspace)
                         (plusp (length scratchspace))
                         (uiop:parse-native-namestring scratchspace)))
             (scratch (and named
                           (uiop:absolute-pathname-p named)
                           (uiop:directory-exists-p
                            (uiop:ensure-directory-pathname named))))
             (root (and scratch directory
                        (uiop:directory-exists-p
                         (uiop:ensure-directory-pathname directory)))))
        (and root
             (let ((s (namestring scratch))
                   (r (namestring root)))
               (and (<= (length s) (length r))
                    (string= s r :end2 (length s))))
             t))
    (error () nil)))

(defun envrc-prompt-exemption (root)
  "Return why ROOT is never asked about its `.envrc`, or NIL when it may be.
The reason is :LINKED-WORKTREE or :SCRATCHSPACE. Nobody answers the question
in a linked worktree or a scratch copy."
  (cond ((linked-worktree-p root) :linked-worktree)
        ((under-scratchspace-p root) :scratchspace)
        (t nil)))

;;; ---------------------------------------------------------------------------
;;; Wire-string coercion
;;; ---------------------------------------------------------------------------

(defun %wire-string (s)
  "Coerce S to a string of element-type CHARACTER.
Strings produced by FORMAT, UIOP, or literals can be simple-base-string on
SBCL; a base-string that reaches the JSON-RPC wire serializes as a
`#A(... BASE-CHAR ...)` reader literal that breaks framing. Coercing here keeps
the round-trip's wire payload safe."
  (map 'string #'identity s))

;;; ---------------------------------------------------------------------------
;;; Project-basename default for the bus identity
;;; ---------------------------------------------------------------------------

(defun %project-basename (project-root)
  "Return the basename of PROJECT-ROOT's directory as a CHARACTER string -- the
last directory component of the pathname (e.g. #p\"/tmp/myproj/\" -> \"myproj\").
This is the default value for DSMR_BUS_AGENT: a project's stable main-agent bus
identity. When PROJECT-ROOT is nil, or no directory component can be derived,
the neutral literal \"agent\" is used instead. Delegates to the accessor leaf so
the default written here and the default written into the managed block are the
same computation rather than two that happen to agree."
  (%wire-string (envrc-vars:project-basename project-root)))

;;; ---------------------------------------------------------------------------
;;; Managed append block (marker-delimited)
;;; ---------------------------------------------------------------------------

(defun envrc-managed-block (&optional project-root)
  "Return the dsmr-mcp managed `.envrc` block as an element-type CHARACTER
string. The block is wrapped in `# >>> dsmr-mcp ... >>>` / `# <<< dsmr-mcp <<<`
markers so it can be located, re-edited, or removed by hand, and carries the
same export lines (values and forms) as the body of
templates/dsmr-mcp.envrc.template -- without that file's header comment. This is
the creation shape for a project that has no managed region at all; the append
path adds missing declarations one at a time instead.

Built from the accessor leaf's variable table, so the block and the per-variable
append cannot disagree about spelling, order, or defaults: adding a variable to
the table reaches both without a second edit.

When PROJECT-ROOT is supplied, the SLYNK_PORT default is derived from it into a
stable per-project value in [4096, 32768), so concurrent projects get distinct
ports and do not converge on one shared Slynk image, and DSMR_BUS_AGENT defaults
to the project directory name. When PROJECT-ROOT is nil the legacy literal 4005
and the neutral identity are used, which stay valid for hand-editable blocks and
operator overrides."
  (%wire-string (envrc-vars:managed-block project-root)))

(defun envrc-bus-stanza (&optional project-root)
  "Return the marker-delimited dsmr-mcp BUS stanza as an element-type CHARACTER
string: only the DSMR_BUS_AGENT export, wrapped in its own
`# >>> dsmr-mcp (bus) ... >>>` / `# <<< dsmr-mcp (bus) <<<` markers. This is the
append shape for a `.envrc` that is already slynk-complete (exports
DSMR_SLYNK_ATTACH) but predates the coordination bus -- appending the full
managed block would duplicate the slynk exports, so only the missing bus
identity is added. The default value is the project-directory basename. Built
via FORMAT then coerced through %wire-string so nothing on it is a
simple-base-string."
  (let ((agent (%project-basename project-root)))
    (%wire-string
     (format nil
"# >>> dsmr-mcp (bus) (added automatically; edit or remove freely) >>>
export DSMR_BUS_AGENT=\"${DSMR_BUS_AGENT:-~A}\"
# <<< dsmr-mcp (bus) <<<
"
             agent))))

(defun envrc-slynk-stanza (&optional project-root)
  "Return the marker-delimited dsmr-mcp SLYNK stanza as an element-type CHARACTER
string: the slynk-side exports (LISP_WORKSPACE, SLYNK_HOST, SLYNK_PORT,
DSMR_MODE, DSMR_SLYNK_ATTACH, DSMR_LOG_LEVEL) wrapped in their own
`# >>> dsmr-mcp (slynk) ... >>>` / `# <<< dsmr-mcp (slynk) <<<` markers, with NO
DSMR_BUS_AGENT line. This is the append shape -- symmetric to ENVRC-BUS-STANZA --
for a `.envrc` that already carries a bus identity (exports DSMR_BUS_AGENT) but
lacks the slynk attach setup. Appending the full managed block would duplicate
the bus identity the file already owns, so only the missing slynk exports are
added.

When PROJECT-ROOT is supplied the SLYNK_PORT default is derived from it into a
stable per-project value in [4096, 32768) -- the same derivation the managed
block uses -- so concurrent projects do not converge on one shared Slynk image.
When PROJECT-ROOT is nil the legacy literal 4005 is used. Built via FORMAT then
coerced through %wire-string so nothing on it is a simple-base-string."
  (let* ((derived (and project-root
                       (handler-case (derive-slynk-port project-root)
                         (error () nil))))
         (port    (if derived (princ-to-string derived) "4005")))
    (%wire-string
     (format nil
"# >>> dsmr-mcp (slynk) (added automatically; edit or remove freely) >>>
export LISP_WORKSPACE=\"${LISP_WORKSPACE:-$HOME/SourceCode/lisp/}\"
export SLYNK_HOST=\"${SLYNK_HOST:-127.0.0.1}\"
export SLYNK_PORT=\"${SLYNK_PORT:-~A}\"
export DSMR_MODE=auto
export DSMR_SLYNK_ATTACH=\"${SLYNK_HOST}:${SLYNK_PORT}\"
export DSMR_LOG_LEVEL=info
# <<< dsmr-mcp (slynk) <<<
"
             port))))

;;; ---------------------------------------------------------------------------
;;; Template port substitution
;;; ---------------------------------------------------------------------------

(defun %envrc-with-derived-port (template project-root)
  "Return TEMPLATE (a `.envrc` content string) with the SLYNK_PORT default
substituted to the per-project derived value when PROJECT-ROOT is known.

The substitution targets the shell expression `:-NNNN}` on the SLYNK_PORT line —
the same override-preserving shape the template already uses. When derivation
signals an error, or when no SLYNK_PORT line is found, TEMPLATE is returned
unchanged rather than writing a broken file."
  (when (or (null project-root)
            (not (stringp template))
            (zerop (length template)))
    (return-from %envrc-with-derived-port template))
  (let ((derived (handler-case (derive-slynk-port project-root) (error () nil))))
    (unless derived (return-from %envrc-with-derived-port template))
    ;; Rebuild the whole SLYNK_PORT="${SLYNK_PORT:-<port>}" line with the derived
    ;; default. The prefix/suffix are fixed literals, so a register-free literal
    ;; replacement is enough — and is the *only* safe form here: a `\1`-style
    ;; back-reference would sit immediately before the port digits, and cl-ppcre
    ;; reads `\16762` as register 16762, signals "non-existent register", and the
    ;; surrounding handler-case would silently return the template with the
    ;; default port unchanged.
    (let ((port-str (princ-to-string derived)))
      (handler-case
          (%wire-string
           (regex-replace
            "SLYNK_PORT=\"\\$\\{SLYNK_PORT:-[0-9]+\\}\""
            template
            (format nil "SLYNK_PORT=\"${SLYNK_PORT:-~A}\"" port-str)))
        (error () template)))))

(defun envrc-content-with-derived-port (content project-root)
  "Return CONTENT (a `.envrc` template string) with the SLYNK_PORT default
replaced by the per-project derived port for PROJECT-ROOT. Public seam used
by the project scaffold and the per-project write paths."
  (%envrc-with-derived-port content project-root))

;;; ---------------------------------------------------------------------------
;;; Elicitation schema
;;; ---------------------------------------------------------------------------

(defun envrc-elicitation-schema ()
  "Return the requestedSchema hash-table for the `.envrc` consent prompt.

A confirmation-only elicitation: the accept/decline action already carries the
operator's consent, so the schema requests no input fields (an empty flat
object). MCP elicitation schemas are restricted to flat objects of primitive
properties; an empty `properties` renders as a plain Accept/Decline
confirmation with no field for the client to demand. (A required boolean here
made the client reject an accept until the box was ticked -- only decline could
clear the dialog.) Built with make-ht so nothing on the wire is a
simple-base-string or a reader literal."
  (make-ht "type" "object"
           "properties" (make-ht)))

;;; ---------------------------------------------------------------------------
;;; Consent action -> keyword (mirrors elicitation's mapping for the stdio path)
;;; ---------------------------------------------------------------------------

(defun %result-action-keyword (result)
  "Map a resolved elicitation RESULT hash-table to its action keyword.
\"accept\" -> :accept, \"decline\" -> :decline, anything else -> :cancel.
Mirrors send-elicitation-request's mapping so the stdio path (which inspects
the routed cell directly) reaches the same verdict as the non-stdio path."
  (let ((action (and (hash-table-p result) (gethash "action" result))))
    (cond ((and (stringp action) (string= action "accept"))  :accept)
          ((and (stringp action) (string= action "decline")) :decline)
          (t                                                  :cancel))))

;;; ---------------------------------------------------------------------------
;;; stdio path: in-line driven round-trip (no CV wait on the loop thread)
;;; ---------------------------------------------------------------------------

(defun %emit-wire-line (out line)
  "Write LINE to the client through OUT.
OUT is either a function of one line, which then does the write and holds
whatever lock the transport needs, or a stream, which is written and flushed
directly."
  (if (functionp out)
      (funcall out line)
      (progn (write-line line out)
             (force-output out))))

(defun %write-elicitation-cancelled (id out)
  "Write a notifications/cancelled line for the elicitation request ID to OUT.
OUT is a writer function or a stream, as for %EMIT-WIRE-LINE. Tells the client
that the question was not answered in time and nothing was written. A stream
error on the write is ignored: the wire may be closing."
  (let* ((reason (%wire-string
                  "The .envrc question was not answered in time; nothing was written."))
         (note   (make-ht "jsonrpc" "2.0"
                          "method"  "notifications/cancelled"
                          "params"  (make-ht "requestId" id
                                             "reason"    reason))))
    (handler-case
        (%emit-wire-line out (%wire-string (jzon:stringify note)))
      (stream-error () nil))))

(defun %elicit-via-read-loop (session out message requested-schema in-reader
                              &key (timeout 30))
  "Run the elicitation round-trip in-line on the calling (stdio loop) thread.

Register a pending cell on the session, write the elicitation/create request to
OUT, then drive a bounded read loop via IN-READER. Each line read is fed to
process-json-line, which routes a matching response into the pending cell (via
route-elicitation-response) and returns a reply string for any non-response
request -- every non-nil reply is written back to OUT so no client request is
dropped while we wait. OUT is a writer function or a stream (see
%EMIT-WIRE-LINE), and every line this function writes goes through it.

IN-READER takes one argument, the seconds left until the deadline (a
non-negative double-float), and returns a line, :EOF, or :TIMEOUT. :TIMEOUT
means no input arrived in time and nothing was consumed. The loop ends when the
pending cell resolves, the reader yields :EOF, or the TIMEOUT seconds run out.
Nothing is read after the deadline, so a line that arrives later stays with the
caller's stream. A late answer to this question then finds no pending cell and
is logged as unmatched.

On timeout, and not on :EOF, one notifications/cancelled line for the question's
id is written to OUT so the client can withdraw the dialog.

Returns (values ACTION CONTENT), action one of :accept :decline :cancel
:timeout; CONTENT is the response content hash-table on :accept, else NIL.

This MIRRORS the register/write front half of send-elicitation-request rather
than calling it, because send-elicitation-request blocks on a condition wait
that, on the single stdio thread, nothing else could ever satisfy."
  (let* ((id     (with-lock-held ((session-elicitation-lock session))
                   (incf (session-elicitation-id-counter session))))
         (cv     (make-condition-variable :name (format nil "elicit-~A" id)))
         ;; A private fresh-cons marker as the cell's initial result: resolution
         ;; is detectable with EQ once route-elicitation-response replaces it.
         (marker (list :unset))
         (cell   (list marker nil))
         (req    (make-ht "jsonrpc" "2.0"
                          "id"      id
                          "method"  "elicitation/create"
                          "params"  (make-ht "message"         (%wire-string message)
                                              "requestedSchema" requested-schema))))
    (with-lock-held ((session-elicitation-lock session))
      (setf (session-pending-elicitation session) (list id cv cell)))
    (unwind-protect
         (progn
           (%emit-wire-line out (%wire-string (jzon:stringify req)))
           (log-event :debug "envrc.elicit.sent" "id" id)
           (let* ((deadline (+ (get-internal-real-time)
                               (* timeout internal-time-units-per-second)))
                  (resolved-result
                    (loop
                      ;; Resolved? route-elicitation-response replaced the marker.
                      (let ((current (with-lock-held
                                         ((session-elicitation-lock session))
                                       (car cell))))
                        (unless (eq current marker)
                          (return current)))
                      (let ((left (/ (- deadline (get-internal-real-time))
                                     internal-time-units-per-second)))
                        (when (<= left 0)
                          (return :timeout))
                        (let ((line (funcall in-reader
                                             (coerce left 'double-float))))
                          (case line
                            (:eof (return :eof))
                            ;; No input in time: the next pass checks the
                            ;; cell once more, then finds the deadline passed.
                            (:timeout nil)
                            (t
                             (let ((reply (ignore-errors
                                           (process-json-line line session))))
                               (when reply
                                 (handler-case (%emit-wire-line out reply)
                                   (stream-error () (return :eof))))))))))))
             (cond
               ((member resolved-result '(:timeout :eof))
                (log-event :debug "envrc.elicit.timeout"
                           "id" id "ended-by" resolved-result)
                (when (eq resolved-result :timeout)
                  (%write-elicitation-cancelled id out))
                (values :timeout nil))
               (t
                (let ((kw (%result-action-keyword resolved-result)))
                  (values kw
                          (and (eq kw :accept)
                               (hash-table-p resolved-result)
                               (gethash "content" resolved-result))))))))
      (with-lock-held ((session-elicitation-lock session))
        (setf (session-pending-elicitation session) nil)))))

;;; ---------------------------------------------------------------------------
;;; The intercept
;;; ---------------------------------------------------------------------------

(defparameter +envrc-prompt-message+
  "No .envrc found. Create one for this project from the dsmr-mcp template? You'll then run 'direnv allow .' to load it."
  "The human-readable prompt shown to the operator for the .envrc CREATE consent.")

(defparameter +envrc-update-message+
  "Your .envrc is missing some dsmr-mcp settings. Bring it up to date? You'll need to run 'direnv allow' again."
  "The human-readable prompt shown when an existing .envrc is missing one or more
dsmr-mcp settings (either the full slynk setup, or just the bus identity on a
file that predates the coordination bus) and the operator is asked to APPEND the
missing settings. Worded to be accurate for both cases -- it does not claim the
entire dsmr-mcp setup is absent.")

(defparameter +envrc-prompt-timeout+ 30
  "Seconds to wait for the operator's elicitation response before giving up.")

(defun %write-envrc-on-accept (session content)
  "Write `.envrc` under the session root when the operator confirmed.
Returns T when a file was written, NIL otherwise. The write goes only through
the session write jail (ensure-write-path) and is skipped when the operator's
submitted `confirm` is explicitly false or when a `.envrc` already exists
(re-checked here -- no clobber). CONTENT is the accept response content."
  ;; Honour an explicit false confirm; a missing confirm defaults to write
  ;; (the accept action already expressed consent).
  (when (and (hash-table-p content)
             (nth-value 1 (gethash "confirm" content))
             (not (gethash "confirm" content)))
    (log-event :info "envrc.write.declined-in-content")
    (return-from %write-envrc-on-accept nil))
  (let* ((root   (session-project-root session))
         (target (ensure-write-path ".envrc" root)))
    (cond
      ((null target)
       (log-event :warn "envrc.write.outside-jail")
       nil)
      ((probe-file target)
       (log-event :info "envrc.write.exists-no-clobber"
                  "path" (namestring target))
       nil)
      (t
       (let ((content (%envrc-with-derived-port (read-envrc-template) root)))
         (write-file-string-atomically target content))
       (log-event :info "envrc.write.created" "path" (namestring target))
       t))))

(defun %append-envrc-on-accept (session content)
  "Append the missing dsmr-mcp settings to an EXISTING `.envrc` under the session
root when the operator confirmed. Returns T when something was appended, NIL
otherwise. The write goes only through the session write jail
(ensure-write-path) and is skipped when the operator's submitted `confirm` is
explicitly false, when the file no longer exists (never created here -- the
create path owns that), or when nothing turned out to be missing.

What gets appended is decided one variable at a time. Each managed variable the
file does not already declare gains its declaration; each one it does declare is
left exactly as the operator wrote it, because the declaration form defers to
their environment and rewriting a hand-edited value would be a regression
dressed as a cleanup. A file that already declares everything therefore produces
no change and no write, which is the idempotency guard falling out of the work
rather than sitting beside it as a separate check that could drift.

That drift is the point. Presence used to be a combination: two variables gave a
three-branch shape selection, a third would give eight states, and the state
that is genuinely new (both older markers present, the newest variable absent)
fell through to the branch that re-appends the whole block and duplicates the
exports already there. Asking per variable makes those states disappear.

The trigger (LISP-PROJECT-ENVRC-NEEDS-SETUP-P) and this handler now agree by
construction: both read the same variable table through the same accessor. A
past disagreement between them left the operator prompted every session with an
Accept that could never settle the file, so keeping them in step is not a tidy
detail.

The operator's existing lines are preserved byte for byte and in order. A new
declaration joins the managed region the file already carries; a file with no
region gains one after a blank-line separator, with a newline added first when
the file does not already end in one, so nothing ever joins their last line.
CONTENT is the accept response content."
  ;; Honour an explicit false confirm; a missing confirm defaults to write
  ;; (the accept action already expressed consent).
  (when (and (hash-table-p content)
             (nth-value 1 (gethash "confirm" content))
             (not (gethash "confirm" content)))
    (log-event :info "envrc.append.declined-in-content")
    (return-from %append-envrc-on-accept nil))
  (let* ((root   (session-project-root session))
         (target (ensure-write-path ".envrc" root)))
    (cond
      ((null target)
       (log-event :warn "envrc.append.outside-jail")
       nil)
      ((not (probe-file target))
       (log-event :info "envrc.append.missing-no-create"
                  "path" (namestring target))
       nil)
      (t
       (let ((existing (ignore-errors (uiop:read-file-string target))))
         (cond
           ((null existing)
            (log-event :warn "envrc.append.unreadable" "path" (namestring target))
            nil)
           (t
            (multiple-value-bind (updated changed)
                (envrc-vars:ensure-managed-declarations existing root)
              (cond
                ((not changed)
                 (log-event :info "envrc.append.already-present"
                            "path" (namestring target))
                 nil)
                (t
                 (write-file-string-atomically target (%wire-string updated))
                 (log-event :info "envrc.append.added" "path" (namestring target))
                 t))))))))))

(defun %prompt-and-act (session out in-reader message on-accept-fn)
  "Run one consent round-trip for MESSAGE and act on the verdict.

The consent action is obtained on ONE of two paths keyed on IN-READER:
  - IN-READER supplied (stdio, single-threaded): drive the round-trip in-line
    via %elicit-via-read-loop -- no condition-variable wait on the loop thread.
    IN-READER takes the seconds left and returns a line, :EOF, or :TIMEOUT.
    OUT may be a writer function of one line (see %EMIT-WIRE-LINE).
  - IN-READER nil (tests / non-stdio): send-elicitation-request, which blocks
    on a condition variable until another thread routes the response. OUT
    must be a stream on this path.

Both create and update share this front half (same flat `confirm` schema); they
differ only in MESSAGE and ON-ACCEPT-FN. The action is validated before acting
(V5): only the known keywords are honoured, and only :accept reaches ON-ACCEPT-FN
(called with SESSION and the response CONTENT). Returns whatever ON-ACCEPT-FN
returns on :accept, NIL otherwise."
  (let ((schema (envrc-elicitation-schema)))
    (multiple-value-bind (action content)
        (if in-reader
            (%elicit-via-read-loop session out message schema
                                   in-reader :timeout +envrc-prompt-timeout+)
            (send-elicitation-request session out message schema
                                      :timeout +envrc-prompt-timeout+))
      (case action
        (:accept (funcall on-accept-fn session content))
        ((:decline :cancel :timeout)
         (log-event :info "envrc.prompt.outcome" "action" action)
         nil)
        (t
         (log-event :warn "envrc.prompt.unexpected-action" "action" action)
         nil)))))

(defun %act-if-root-still-asked (session asked-root content on-accept-fn)
  "Call ON-ACCEPT-FN with SESSION and CONTENT when an accept still applies.
The accept applies when the session's project root is still ASKED-ROOT and that
root has not become exempt (see ENVRC-PROMPT-EXEMPTION) while the question
waited. Otherwise nothing is written, the reason is logged, and NIL is
returned."
  (let ((current (session-project-root session)))
    (cond
      ((not (and current (uiop:pathname-equal current asked-root)))
       (log-event :info "envrc.accept.root-changed"
                  "asked" (namestring asked-root)
                  "current" (if current (namestring current) "none"))
       nil)
      ((envrc-prompt-exemption current)
       (log-event :info "envrc.accept.root-exempt"
                  "reason" (envrc-prompt-exemption current)
                  "root" (namestring current))
       nil)
      (t (funcall on-accept-fn session content)))))

(defun maybe-prompt-and-write-envrc (session out &optional in-reader)
  "Launch-time consent gate for bringing a project `.envrc` up to date.

A no-op (returns NIL, writes nothing, sets no flag) unless the client declared
elicitation and this session has not been prompted yet. When those hold, the
session's project root is matched against two mutually exclusive trigger states,
in order:
  - no `.envrc` at all (a qualifying Lisp project): prompt to CREATE one from
    the template; on :accept write through the write jail.
  - an `.envrc` that exists but for which SETUP-COMPLETE-P is false (a setup
    marker variable in the managed table is undeclared): prompt to APPEND the
    missing declarations; on :accept append (the user's lines are preserved).
A `.envrc` for which SETUP-COMPLETE-P is true matches neither state, so it is
never re-prompted. When a branch fires, the once-per-session guard is set FIRST
(inside the branch) so even a decline / cancel / timeout suppresses any later
prompt this session; when neither state qualifies the guard is left untouched so
a later qualifying call can still prompt.

A root in a linked git worktree or under LISP_SCRATCHSPACE is never asked
(see ENVRC-PROMPT-EXEMPTION), because nobody answers the question there. The
guard is left unset for such a root, so a later move to an ordinary root is
still asked once. An accept writes nothing when, by the time it arrives, the
session has moved to another root or the asked root has become exempt.

OUT is the JSON-RPC output stream, or on the stdio path a writer function of
one line (see %EMIT-WIRE-LINE); IN-READER selects the stdio vs non-stdio
consent path (see %prompt-and-act). Returns T when a `.envrc` was written or
appended, NIL otherwise."
  (when (and (session-elicitation-p session)
             (not (session-envrc-prompted-p session)))
    (let ((root (session-project-root session)))
      (flet ((ask (message on-accept-fn)
               (let ((exemption (envrc-prompt-exemption root)))
                 (cond
                   (exemption
                    (log-event :debug "envrc.prompt.skipped"
                               "reason" exemption
                               "root" (namestring root))
                    nil)
                   (t
                    (setf (session-envrc-prompted-p session) t)
                    (%prompt-and-act session out in-reader message
                                     (lambda (session content)
                                       (%act-if-root-still-asked
                                        session root content on-accept-fn))))))))
        (cond
          ((lisp-project-without-envrc-p root)
           (ask +envrc-prompt-message+ #'%write-envrc-on-accept))
          ((lisp-project-envrc-needs-setup-p root)
           (ask +envrc-update-message+ #'%append-envrc-on-accept)))))))
