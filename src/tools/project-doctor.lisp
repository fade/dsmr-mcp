;;;; src/tools/project-doctor.lisp
;;;; SPDX-License-Identifier: AGPL-3.0-or-later
;;;;
;;;; MCP verb: bring an existing repository up to the declared project shape.
;;;;
;;;; What a repository is to the operator (ours, contributing, or forked) is
;;;; declared once and recorded in the repository's untracked .envrc. With
;;;; nothing recorded this verb asks: the result names the question, the three
;;;; answers, what each means, and the origin and upstream found as facts,
;;;; with nothing written. The caller answers with the disposition argument; a
;;;; writing run records it and every later run reads it from the file.
;;;;
;;;; The ask is an ordinary result and an ordinary follow-up call. It asks for
;;;; no capability of the client beyond reading a field out of a response it
;;;; already received, so a client that cannot present a prompt with a required
;;;; field can still answer it.
;;;;
;;;; A restart established inside this call is gone the moment the call returns,
;;;; and the caller's next call cannot resume one. The three outcomes therefore
;;;; cross the wire as a policy argument in and a report out. Their names
;;;; survive as the vocabulary of that argument and of that report; the
;;;; condition and restart machinery stays inside the image, where it works.
;;;;
;;;; Assessment is the default. A call with no policy writes nothing and returns
;;;; every finding together with the outcomes it admits, because an unattended
;;;; run must not decide on its own what to do to a repository.

(defpackage #:dsmr-mcp/src/tools/project-doctor
  (:use #:cl)
  (:import-from #:dsmr-mcp/src/tools/base
                #:mcp-tool
                #:mcp-tool-class
                #:tool-handle
                #:tool-session)
  (:import-from #:dsmr-mcp/src/tools/helpers
                #:make-ht
                #:result
                #:text-content)
  (:import-from #:dsmr-mcp/src/state
                #:session-project-root)
  (:import-from #:dsmr-mcp/src/project-root
                #:ensure-write-path)
  (:import-from #:dsmr-mcp/src/release
                #:guard-report)
  (:import-from #:dsmr-mcp/src/project-doctor
                #:normalise-repository
                #:report-root
                #:report-disposition
                #:report-disposition-source
                #:report-disposition-recorded
                #:report-warnings
                #:report-profile
                #:report-changed
                #:report-already-correct
                #:report-recorded-debt
                #:report-accepted
                #:report-unresolved
                #:report-exclude
                #:report-debt-baseline
                #:report-remote-added
                #:report-envrc
                #:report-gitignore-leak
                #:report-not-in-record
                #:report-dry-run
                #:head-moved-error
                #:write-outside-root-error
                #:write-outside-root-path)
  (:import-from #:dsmr-mcp/src/repo-classify
                #:+dispositions+
                #:+disposition-meanings+
                #:disposition-name
                #:project-disposition-required
                #:disposition-required-directory
                #:disposition-required-origin-url
                #:disposition-required-upstream-url
                #:project-disposition-conflict
                #:project-disposition-unreadable
                #:project-disposition-not-recordable)
  (:import-from #:dsmr-mcp/src/project-deviation
                #:deviation-item
                #:deviation-report-line
                #:available-restarts
                #:foreign-apparatus-tracked
                #:policy-not-applicable-error
                #:policy-not-applicable-deviation)
  (:import-from #:dsmr-mcp/src/project-shape
                #:shape-item-key
                #:shape-item-path
                #:shape-item-match)
  (:import-from #:dsmr-mcp/src/git
                #:not-a-repository-error
                #:not-a-repository-path
                #:git-command-error
                #:git-command-error-exit-code)
  (:import-from #:dsmr-mcp/src/project-scaffold-core
                #:invalid-argument-error)
  (:export #:+accepted-dispositions+
           #:disposition-argument
           #:disposition-question-result
           #:disposition-refusal-result))

(in-package #:dsmr-mcp/src/tools/project-doctor)

;;; ---------------------------------------------------------------------------
;;; The answers the disposition question accepts
;;; ---------------------------------------------------------------------------

(defvar +accepted-dispositions+
  (vector "ours" "contributing" "forked")
  "The answers the disposition question offers, in the order it offers them.

A simple-vector so it encodes as a JSON array.

⚠ This vector and the disposition property's enum in the schema below must
name the same three answers. The schema is a class-allocated literal and cannot
read a variable; the tool test asserts the two agree.

DEFVAR rather than DEFCONSTANT: DEFCONSTANT on a vector re-evaluates to a
fresh, non-EQL object on reload and breaks a warm image.")

;;; ---------------------------------------------------------------------------
;;; The verb
;;; ---------------------------------------------------------------------------

(defclass project-doctor-tool (mcp-tool)
  ((dsmr-mcp/src/tools/base::name
    :allocation :class
    :initform "project-doctor")
   (dsmr-mcp/src/tools/base::description
    :allocation :class
    :initform "Normalize an existing repository into the project shape without \
destroying what is there. Assesses by default and writes nothing; repairs, \
records as debt, or accepts a deviation as deliberate only when a policy says \
so, and reports every change separately from what was already correct. The \
repository's disposition (ours, contributing, or forked) is read from its \
untracked .envrc. With none recorded the call returns the question, the three \
answers, and what each means, and writes nothing; a second call carries the \
answer in disposition, and a writing run records it. For contributing the lint \
gate reports the findings in the forms a commit changes and never refuses the \
commit; for ours and forked it refuses a commit whose changed forms carry a \
warning or an error. A forked repository is held to everything a repository of \
ours is, with our agent and lint files tracked, except that it keeps the \
licence it came with and no licence text is written. Under every disposition \
the gate appends every finding it shows to \
lisp-gate/findings.tsv under the git common directory, classed functional or style \
from the linter's rule category. A contributing repository gets no frozen lint \
baseline under any policy; in ours and forked, a repair measures the lint sites \
present and records them in .gate-baseline.md. A repair also gives the recorded .envrc every \
managed declaration it lacks (bus identity, bus selector, direct addressing, the \
Slynk pair) without changing a line already there, keeping the file's \
permission bits, and names them in envrc. Whenever a run writes a .envrc, by \
recording the disposition, creating the file, or adding declarations, envrc \
carries next_step, the direnv allow command the changed file needs before \
direnv loads it again. \
Every run reports a tracked .gitignore that lists local tooling patterns, with \
the lines to strip, in gitignore_leak, and never edits it; and reports in \
not_in_record each pattern the local exclude carries that the pattern source of \
record lacks. A comment between two pattern lines of the exclude record ends \
its section, so the entries after it are not exported; not_in_record lists \
each such comment in dropped, with its line, text, and entry count, and the \
text names it too. The text content names each changed, recorded-as-debt, accepted \
and unresolved item with its path, and each unresolved one with its reason and \
the outcomes it admits.")
   (dsmr-mcp/src/tools/base::input-schema
    :allocation :class
    :initform '(:object
                :properties
                ((path
                  :type :string
                  :description "Repository directory, relative to the session \
root. Defaults to the session root itself. Must resolve inside the session \
root.")
                 (disposition
                  :type :string
                  :enum ("ours" "contributing" "forked")
                  :description "What the repository is, when its .envrc records \
nothing: ours, code originating with the operator; contributing, a third-party \
project the operator only contributes to; forked, forked to shorten the \
acceptance chain or because upstream is unmaintained. A writing run records it \
in .envrc. Refused when it differs from the recorded value.")
                 (upstream_url
                  :type :string
                  :description "The upstream this repository was forked from. \
Recorded as the upstream remote when none is recorded; it decides nothing about \
the disposition.")
                 (policy
                  :type :string
                  :enum ("repair" "record-as-debt" "accept-as-deliberate")
                  :description "What to do about each deviation found. Omitted \
means assess only, which writes nothing and returns each finding with the \
outcomes it admits.")
                 (dry_run
                  :type :boolean
                  :description "Report what would change and write nothing. The \
report has the same shape either way."))
                :required ())))
  (:metaclass mcp-tool-class)
  (:documentation "MCP tool: bring a repository up to the declared project shape.
Mode-independent (dispatcher-side). No-root guard at entry: call
fs-set-project-root first, and every path is resolved through the write jail.

Assessment is the default and it writes nothing. A repository with no recorded
disposition is returned as a question with the answers it accepts."))

(c2mop:ensure-finalized (find-class 'project-doctor-tool))

;;; ---------------------------------------------------------------------------
;;; Turning a report into wire values
;;; ---------------------------------------------------------------------------

(defun %name-string (value)
  "Return VALUE's symbol name in lower case, or NIL when VALUE is NIL.

Every keyword the report carries reaches the wire through here, so a caller
never receives a printed Lisp form in place of a name."
  (and value (string-downcase (symbol-name value))))

(defun %path-string (value)
  "Return VALUE as a string suitable for the wire, or NIL when VALUE is NIL."
  (typecase value
    (null      nil)
    (pathname  (namestring value))
    (string    value)
    (t         (princ-to-string value))))

(defun %entry-item (entry)
  "Return the shape item key ENTRY is about, or NIL when it names none.

An entry carries the key directly when the repair loop had it; an entry that
carries only the deviation has it one level down. The local exclude is not a
catalogue item at all and legitimately has none."
  (or (getf entry :item)
      (let* ((deviation (getf entry :deviation))
             (item (and deviation (deviation-item deviation))))
        (and item (shape-item-key item)))))

(defun %entry-hash (entry)
  "Return the wire hash for one report ENTRY.

Fields are present on their own terms: a change carries the action taken, a
finding carries its reason and the outcomes it admits, a recorded debt carries
the baseline it was frozen into. One shape with the inapplicable fields left out
means a caller does not have to know which list an entry came from to read it."
  (let ((deviation (getf entry :deviation))
        (path      (getf entry :path))
        (action    (getf entry :action-taken))
        (reason    (getf entry :reason))
        (restarts  (getf entry :restarts))
        (baseline  (getf entry :baseline))
        (hash      (make-ht "item" (or (%name-string (%entry-item entry)) 'null))))
    (when deviation
      (setf (gethash "deviation" hash) (deviation-report-line deviation)))
    (when path
      (setf (gethash "path" hash) (%path-string path)))
    (when action
      (setf (gethash "action_taken" hash) (%name-string action)))
    (when reason
      (setf (gethash "reason" hash) reason))
    (when restarts
      (setf (gethash "available_outcomes" hash)
            (map 'simple-vector #'%name-string restarts)))
    (when baseline
      (setf (gethash "baseline" hash) (%baseline-hash baseline)))
    hash))

(defun %entries (list)
  "Return LIST as a simple-vector of entry hashes, #() when it is empty."
  (map 'simple-vector #'%entry-hash list))

(defun %baseline-hash (baseline)
  "Return the wire hash for the frozen debt baseline BASELINE, or NIL.

The site count is the reason this is a hash rather than a path. A baseline
written after a scan and one that could not be enumerated because no scanner was
reachable are different outcomes, and a caller must be able to tell them apart
without reading the repository."
  (and baseline
       (make-ht "path"         (or (%path-string (getf baseline :path)) 'null)
                "site_count"   (or (getf baseline :site-count) 'null)
                "action_taken" (or (%name-string (getf baseline :action-taken))
                                   'null))))

(defun %exclude-hash (exclude)
  "Return the wire hash for the local exclude repair EXCLUDE, or NIL."
  (and exclude
       (make-ht "path"            (or (%path-string (getf exclude :path)) 'null)
                "backup_path"     (or (%path-string (getf exclude :backup-path))
                                      'null)
                "action_taken"    (or (%name-string (getf exclude :action-taken))
                                      'null)
                "added_patterns"  (coerce (getf exclude :added-patterns)
                                          'simple-vector))))

(defun %remote-hash (remote)
  "Return the wire hash for the upstream remote REMOTE, or NIL."
  (and remote
       (make-ht "remote"       (or (getf remote :remote) 'null)
                "url"          (or (getf remote :url) 'null)
                "action_taken" (or (%name-string (getf remote :action-taken))
                                   'null))))

(defun %envrc-hash (envrc)
  "Return the wire hash for the managed .envrc step ENVRC, or NIL.
Carries path, added (variable names), action_taken, reason when the file was
not written, and next_step when the run wrote any .envrc."
  (and envrc
       (let ((hash (make-ht "path"         (or (%path-string (getf envrc :path))
                                               'null)
                            "added"        (coerce (getf envrc :added)
                                                   'simple-vector)
                            "action_taken" (or (%name-string
                                                (getf envrc :action-taken))
                                               'null))))
         (when (getf envrc :reason)
           (setf (gethash "reason" hash) (getf envrc :reason)))
         (when (getf envrc :next-step)
           (setf (gethash "next_step" hash) (getf envrc :next-step)))
         hash)))

(defun %gitignore-leak-hash (leak)
  "Return the wire hash for the tracked .gitignore finding LEAK, or NIL.
Carries path, lines (objects with line and text), and whole_file."
  (and leak
       (make-ht "path"       (or (%path-string (getf leak :path)) 'null)
                "lines"      (map 'simple-vector
                                  (lambda (entry)
                                    (make-ht "line" (getf entry :line)
                                             "text" (getf entry :text)))
                                  (getf leak :lines))
                "whole_file" (and (getf leak :whole-file) t))))

(defun %not-in-record-hash (finding)
  "Return the wire hash for the pattern-source comparison FINDING, or NIL.
Carries source, source_kind (record or template), patterns, and dropped
(objects with line, text, and count)."
  (and finding
       (make-ht "source"      (or (%path-string (getf finding :source)) 'null)
                "source_kind" (or (%name-string (getf finding :source-kind))
                                  'null)
                "patterns"    (coerce (getf finding :patterns) 'simple-vector)
                "dropped"     (map 'simple-vector
                                   (lambda (block)
                                     (make-ht "line"  (getf block :line)
                                              "text"  (getf block :text)
                                              "count" (getf block :count)))
                                   (getf finding :dropped)))))

(defun %source-string (source)
  "Return the wire form of a disposition SOURCE: \"argument\" or the file's path."
  (if (eq source :argument) "argument" (%path-string source)))

(defun %recorded-hash (recorded)
  "Return the wire hash for the disposition record plist RECORDED, or NIL."
  (and recorded
       (make-ht "path"         (or (%path-string (getf recorded :path)) 'null)
                "disposition"  (or (%name-string (getf recorded :disposition))
                                   'null)
                "action_taken" (or (%name-string (getf recorded :action-taken))
                                   'null))))

(defun %entry-location (entry hash)
  "Return the path a text line names for ENTRY: the path its wire HASH carries,
else the catalogue path of the item its deviation is about, else NIL."
  (or (gethash "path" hash)
      (let* ((deviation (getf entry :deviation))
             (item (and deviation (deviation-item deviation))))
        (and item (or (shape-item-path item) (shape-item-match item))))))

(defun %entry-line (label entry)
  "Return the text line for ENTRY under LABEL: the item, its path, the action
taken, the reason, and the outcomes it admits, each when present.

Read from the hash %ENTRY-HASH returns, so the text and the JSON name the same
item. An entry naming no item is the local exclude."
  (let* ((hash (%entry-hash entry))
         (item (gethash "item" hash))
         (outcomes (gethash "available_outcomes" hash)))
    (format nil "~A: ~A~@[ ~A~]~@[ (~A)~]~@[: ~A~]~@[; outcomes: ~{~A~^, ~}~]"
            label
            (if (stringp item) item "local-exclude")
            (%entry-location entry hash)
            (gethash "action_taken" hash)
            (gethash "reason" hash)
            (and outcomes (coerce outcomes 'list)))))

(defun %dropped-lines (finding)
  "Return one text line per block the record's section ends cut off, from the
pattern-source comparison FINDING."
  (mapcar (lambda (block)
            (format nil "Not exported: ~D entr~:@P after line ~D of ~A (~A), a comment between two pattern lines, which ends the section above it; check whether those entries belong in that section."
                    (getf block :count)
                    (getf block :line)
                    (%path-string (getf finding :source))
                    (getf block :text)))
          (getf finding :dropped)))

(defun %summary-text (report policy)
  "Return the prose summary of REPORT under POLICY.

The counts line comes first, then one line per changed, recorded-as-debt,
accepted and unresolved entry, in that order. Already-correct items are counted
only. After the warnings come one line per block the exclude record's section
ends cut off (%DROPPED-LINES), then the step a written .envrc needs before
direnv loads it again."
  (format nil "project-doctor over ~A: disposition ~A (~A), assessed as ~A.~%~
~D changed, ~D already correct, ~D recorded as debt, ~D accepted, ~D unresolved.~
~{~%~A~}~{~%Warning: ~A~}~{~%~A~}~@[~%~A~]~@[~%~A~]~@[~%~A~]"
          (%path-string (report-root report))
          (%name-string (report-disposition report))
          (%source-string (report-disposition-source report))
          (%name-string (report-profile report))
          (length (report-changed report))
          (length (report-already-correct report))
          (length (report-recorded-debt report))
          (length (report-accepted report))
          (length (report-unresolved report))
          (loop for (label entries)
                  in (list (list "changed" (report-changed report))
                           (list "recorded as debt" (report-recorded-debt report))
                           (list "accepted" (report-accepted report))
                           (list "unresolved" (report-unresolved report)))
                nconc (mapcar (lambda (entry) (%entry-line label entry))
                              entries))
          (report-warnings report)
          (%dropped-lines (report-not-in-record report))
          (getf (report-envrc report) :next-step)
          (when (report-dry-run report)
            "This was a dry run. Nothing was written.")
          (unless policy
            "No policy was supplied, so nothing was written and every finding
carries the outcomes it admits. Call again with policy set to act on them.")))

(defun %success-result (id report policy)
  "Return the JSON-RPC result for a completed run described by REPORT."
  (result id
          (make-ht "disposition"     (%name-string (report-disposition report))
                   "disposition_source" (%source-string
                                         (report-disposition-source report))
                   "disposition_recorded" (or (%recorded-hash
                                               (report-disposition-recorded report))
                                              'null)
                   "warnings"        (coerce (report-warnings report)
                                             'simple-vector)
                   "profile"         (%name-string (report-profile report))
                   "path"            (%path-string (report-root report))
                   "changed"         (%entries (report-changed report))
                   "already_correct" (map 'simple-vector #'%name-string
                                          (report-already-correct report))
                   "recorded_debt"   (%entries (report-recorded-debt report))
                   "accepted"        (%entries (report-accepted report))
                   "unresolved"      (%entries (report-unresolved report))
                   "exclude"         (or (%exclude-hash (report-exclude report))
                                         'null)
                   "debt_baseline"   (or (%baseline-hash
                                          (report-debt-baseline report))
                                         'null)
                   "remote_added"    (or (%remote-hash
                                          (report-remote-added report))
                                         'null)
                   "envrc"           (or (%envrc-hash (report-envrc report))
                                         'null)
                   "gitignore_leak"  (or (%gitignore-leak-hash
                                          (report-gitignore-leak report))
                                         'null)
                   "not_in_record"   (or (%not-in-record-hash
                                          (report-not-in-record report))
                                         'null)
                   "dry_run"         (and (report-dry-run report) t)
                   "server_release"  (guard-report)
                   "content"         (text-content (%summary-text report policy)))))

;;; ---------------------------------------------------------------------------
;;; Reading the arguments
;;; ---------------------------------------------------------------------------

(defun disposition-argument (value)
  "Return the disposition keyword VALUE names.

NIL means the caller did not answer and returns NIL. :INVALID is a supplied
value that is not one of the answers offered. The comparison is explicit, so no
caller string becomes a keyword the enum never offered."
  (cond ((null value)                    nil)
        ((not (stringp value))           :invalid)
        ((string= value "ours")          :ours)
        ((string= value "contributing")  :contributing)
        ((string= value "forked")        :forked)
        (t                               :invalid)))

(defun %policy-keyword (value)
  "Return the policy keyword VALUE names.

NIL means assess only, which is the default call. :INVALID means a value was
supplied that is not one of the three outcomes. Explicit for the same reason
DISPOSITION-ARGUMENT is."
  (cond ((null value)                             nil)
        ((not (stringp value))                    :invalid)
        ((string= value "repair")                 :repair)
        ((string= value "record-as-debt")         :record-as-debt)
        ((string= value "accept-as-deliberate")   :accept-as-deliberate)
        (t                                        :invalid)))

(defun %resolve-target (path root)
  "Return the repository directory PATH names under ROOT, or NIL when it escapes.

An absent or blank PATH is the session root itself: that is the default call,
and the one an agent reaches for first. Any other value goes through the write
jail's symlink-safe containment check before anything is done with it, so a
parent symlink cannot carry a run out of the tree it was asked about."
  (if (or (null path)
          (zerop (length (string-trim '(#\Space #\Tab) path))))
      (uiop:ensure-directory-pathname root)
      (ensure-write-path (uiop:ensure-directory-pathname path) root)))

(defun %invalid-argument (id message)
  "Return the JSON-RPC result rejecting an argument, carrying MESSAGE."
  (result id (make-ht "isError" t
                      "error_type" "invalid-argument"
                      "content" (text-content message))))

(defun disposition-refusal-result (id error-type condition verb)
  "Return the JSON-RPC result for a disposition refusal of ERROR-TYPE by the tool
named VERB, carrying CONDITION's report and the statement that nothing was
written."
  (result id (make-ht "isError" t
                      "error_type" error-type
                      "content"
                      (text-content
                       (format nil "~A refused and has written nothing.~%~A"
                               verb (princ-to-string condition))))))

(defun %meanings-hash ()
  "Return a hash of each accepted disposition's name to what declaring it means."
  (let ((hash (make-hash-table :test 'equal)))
    (dolist (entry +disposition-meanings+ hash)
      (setf (gethash (disposition-name (car entry)) hash) (cdr entry)))))

(defun disposition-question-result (id condition verb)
  "Return the JSON-RPC result asking for a disposition, for CONDITION, a
PROJECT-DISPOSITION-REQUIRED signalled under the tool named VERB.

The result carries the three answers, what each means, and the remotes found as
facts, and says that nothing was written and that VERB takes the answer."
  (result id
          (make-ht "isError" t
                   "error_type" "project-disposition-required"
                   "requires_disposition" t
                   "directory"
                   (or (%path-string (disposition-required-directory condition))
                       'null)
                   "origin_url"
                   (or (disposition-required-origin-url condition) 'null)
                   "upstream_url"
                   (or (disposition-required-upstream-url condition) 'null)
                   "accepted_dispositions" +accepted-dispositions+
                   "disposition_meanings" (%meanings-hash)
                   "content"
                   (text-content
                    (format nil "~A is asking, not failing, and it has written \
nothing.~%~A~%~{~A~%~}Call ~A again with disposition set to one of those. The \
remotes are reported as facts and decide nothing."
                            verb
                            (princ-to-string condition)
                            (mapcar (lambda (entry)
                                      (format nil "  ~A: ~A"
                                              (disposition-name (car entry))
                                              (cdr entry)))
                                    +disposition-meanings+)
                            verb)))))

;;; ---------------------------------------------------------------------------
;;; The call
;;; ---------------------------------------------------------------------------

(defmethod tool-handle ((tool project-doctor-tool) id args)
  (let* ((session (tool-session tool))
         (root    (session-project-root session))
         (args    (or args (make-hash-table :test 'equal))))
    ;; No-root guard: every path this verb touches is resolved under the
    ;; session root, and there is nothing to resolve against without one.
    (unless root
      (return-from tool-handle
        (result id (make-ht "isError" t
                            "error_type" "project-root-not-set"
                            "content"
                            (text-content "project-doctor: no project root set. \
Call fs-set-project-root first.")))))
    (let ((path-arg           (gethash "path" args))
          (disposition-arg    (gethash "disposition" args))
          (upstream-arg       (gethash "upstream_url" args))
          (policy-arg         (gethash "policy" args))
          (dry-run            (and (gethash "dry_run" args) t)))
      (when (and path-arg (not (stringp path-arg)))
        (return-from tool-handle
          (%invalid-argument id "project-doctor: path must be a string.")))
      (when (and upstream-arg (not (stringp upstream-arg)))
        (return-from tool-handle
          (%invalid-argument id "project-doctor: upstream_url must be a string.")))
      (let ((disposition (disposition-argument disposition-arg))
            (policy      (%policy-keyword policy-arg)))
        (when (eq disposition :invalid)
          (return-from tool-handle
            (%invalid-argument
             id
             (format nil "project-doctor: disposition must be one of ~{~A~^, ~}."
                     (coerce +accepted-dispositions+ 'list)))))
        (when (eq policy :invalid)
          (return-from tool-handle
            (%invalid-argument
             id
             "project-doctor: policy must be one of repair, record-as-debt, \
accept-as-deliberate.")))
        (let ((target (%resolve-target path-arg root)))
          (unless target
            (return-from tool-handle
              (result id (make-ht "isError" t
                                  "error_type" "sandbox-violation"
                                  "content"
                                  (text-content
                                   (format nil "project-doctor: ~A resolves \
outside the session root and was not read."
                                           path-arg))))))
          (handler-case
              (%success-result id
                               (normalise-repository
                                target
                                :policy policy
                                :disposition disposition
                                :upstream-url upstream-arg
                                :dry-run dry-run
                                :session-root root)
                               policy)

            ;; The question. Not a failure: the answer is one field on the next
            ;; call. Nothing has been written at this point.
            (project-disposition-required (condition)
              (disposition-question-result id condition "project-doctor"))

            (project-disposition-conflict (condition)
              (disposition-refusal-result
               id "project-disposition-conflict" condition "project-doctor"))
            (project-disposition-unreadable (condition)
              (disposition-refusal-result
               id "project-disposition-unreadable" condition "project-doctor"))
            (project-disposition-not-recordable (condition)
              (disposition-refusal-result
               id "project-disposition-not-recordable" condition "project-doctor"))

            (not-a-repository-error (condition)
              (result id (make-ht "isError" t
                                  "error_type" "not-a-git-repository"
                                  "path" (or (%path-string
                                              (not-a-repository-path condition))
                                             'null)
                                  "content"
                                  (text-content (princ-to-string condition)))))

            (git-command-error (condition)
              (result id (make-ht "isError" t
                                  "error_type" "git-command-failed"
                                  "exit_code"
                                  (git-command-error-exit-code condition)
                                  "content"
                                  (text-content (princ-to-string condition)))))

            (policy-not-applicable-error (condition)
              (let* ((deviation (policy-not-applicable-deviation condition))
                     (outcomes  (if deviation (available-restarts deviation) '())))
                (result id
                        (make-ht "isError" t
                                 "error_type" "policy-not-applicable"
                                 "deviation" (if deviation
                                                 (deviation-report-line deviation)
                                                 'null)
                                 "available_outcomes"
                                 (map 'simple-vector #'%name-string outcomes)
                                 "content"
                                 (text-content (princ-to-string condition))))))

            ;; Our apparatus reached the repository's index. Reported with its
            ;; own type rather than as a generic failure, because it is the one
            ;; outcome whose consequence lands in somebody else's tree.
            (foreign-apparatus-tracked (condition)
              (result id (make-ht "isError" t
                                  "error_type" "apparatus-tracked"
                                  "content"
                                  (text-content (princ-to-string condition)))))

            ;; A run that makes no commits found the head somewhere else
            ;; afterwards. Surfaced rather than swallowed: it means something
            ;; ran that should not have.
            (head-moved-error (condition)
              (result id (make-ht "isError" t
                                  "error_type" "repository-head-moved"
                                  "content"
                                  (text-content (princ-to-string condition)))))

            (write-outside-root-error (condition)
              (result id (make-ht "isError" t
                                  "error_type" "sandbox-violation"
                                  "path" (or (%path-string
                                              (write-outside-root-path condition))
                                             'null)
                                  "content"
                                  (text-content (princ-to-string condition)))))

            (invalid-argument-error (condition)
              (%invalid-argument id (princ-to-string condition)))))))))
