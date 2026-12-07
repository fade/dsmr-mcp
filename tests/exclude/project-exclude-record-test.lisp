;;;; tests/exclude/project-exclude-record-test.lisp
;;;; SPDX-License-Identifier: AGPL-3.0-or-later
;;;;
;;;; Zebra tests for reading the exclude pattern set from a record file by
;;;; section header.
;;;;
;;;; The record fixture carries a real header grammar, described in
;;;; fixtures/exclude-record/SOURCE. Its last section is project-local and its
;;;; entries must never be copied, so each test that reads the record also
;;;; asserts those entries are absent, after a control shows they are present
;;;; in the file.

;; Package evolution guard - delete prior definition on warm reload.
(eval-when (:compile-toplevel :load-toplevel :execute)
  (let ((pkg (find-package '#:dsmr-mcp/tests/exclude/project-exclude-record-test)))
    (when pkg
      (sb-ext:without-package-locks (delete-package pkg)))))

(defpackage #:dsmr-mcp/tests/exclude/project-exclude-record-test
  (:use #:cl #:zebra)
  (:import-from #:dsmr-mcp/src/project-exclude
                #:*exclude-template-path*
                #:exclude-record-configuration
                #:record-exclude-patterns
                #:exclude-record-error
                #:exclude-record-path
                #:exclude-record-prefix
                #:exclude-record-section-missing
                #:exclude-record-section-ambiguous
                #:exclude-record-line-numbers
                #:exclude-record-empty
                #:exclude-record-unconfigured
                #:exclude-record-unreadable
                #:exclude-record-report
                #:exclude-record-status
                #:template-exclude-patterns
                #:parse-exclude-patterns
                #:repo-exclude-path
                #:repair-repo-exclude)
  (:import-from #:dsmr-mcp/tests/support/git-fixture
                #:with-temp-git-repo
                #:seed-exclude-patterns)
  (:import-from #:dsmr-mcp/tests/support/fs-fixture
                #:%make-temp-directory))

(in-package #:dsmr-mcp/tests/exclude/project-exclude-record-test)

;;; ---------------------------------------------------------------------------
;;; Fixture data
;;; ---------------------------------------------------------------------------

(defvar +record-sections+
  '("AI/planning tooling artifacts"
    "AI-tooling (dsmr-mcp / agent prompts)"
    "opencode-ai-artifacts"
    "claude-code-runtime")
  "The header prefixes configured for the fixture record, in file order.")

(defvar +record-patterns+
  '(".planning/" ".planning" ".opencode/" ".opencode" ".claude/" ".claude"
    ".agent-shell/" ".agent-shell" "graphify-out/" "graphify-out"
    "AGENTS.md" "OPENCODE.md" "CLAUDE.md" "CONTEXT-HANDOFF.md"
    ".envrc" "prompts/"
    "**/.claude/scheduled_tasks.lock" "**/.claude/scheduled_tasks.json"
    "**/.claude/routines/.state/" "**/.claude/worktrees/"
    "**/.claude/checkpoints/" "**/.claude/mailbox/"
    "**/.claude/agent-registry.json" "**/.claude/agent-memory-local"
    "**/.claude/first-run" "**/.claude/assistant-daemon-state.json")
  "The patterns under the configured sections of the fixture record, in file
order.")

(defvar +project-local-patterns+
  '("/neutral-build/" "neutral-notes/")
  "The entries under the fixture record's project-local header.")

(defvar +template-patterns+
  '("TEMPLATE-ONLY/" ".planning/")
  "The patterns of the template written by WITH-FIXTURE-TEMPLATE.")

(defun %fixture (name)
  "Return the pathname of the exclude-record fixture file NAME."
  (asdf:system-relative-pathname
   "dsmr-mcp" (format nil "tests/exclude/fixtures/exclude-record/~A" name)))

(defun %sections-value (&optional (sections +record-sections+))
  "Return SECTIONS joined by #\\| as DSMR_EXCLUDE_RECORD_SECTIONS carries them."
  (format nil "~{~A~^|~}" sections))

;;; ---------------------------------------------------------------------------
;;; Environment and template scaffolding
;;; ---------------------------------------------------------------------------

(defmacro with-environment ((&rest bindings) &body body)
  "Run BODY with each (NAME VALUE) of BINDINGS set in the process environment.

A NIL VALUE sets the empty string, which the readers under test treat as unset.
The previous values are restored on exit, normal or not."
  (let ((names (gensym "NAMES-"))
        (saved (gensym "SAVED-")))
    `(let* ((,names (list ,@(mapcar #'first bindings)))
            (,saved (mapcar #'uiop:getenv ,names)))
       (unwind-protect
            (progn
              (mapc (lambda (name value)
                      (setf (uiop:getenv name) (or value "")))
                    ,names (list ,@(mapcar #'second bindings)))
              ,@body)
         (mapc (lambda (name value)
                 (setf (uiop:getenv name) (or value "")))
               ,names ,saved)))))

(defmacro with-fixture-template ((path-var) &body body)
  "Bind PATH-VAR to a template file holding +TEMPLATE-PATTERNS+, make it the
template for BODY's extent, and delete it afterwards.

DSMR_GIT_EXCLUDE_TEMPLATE is cleared for the extent, so a developer's shell
cannot change the template under test."
  (let ((dir (gensym "TEMPLATE-DIR-")))
    `(let* ((,dir (%make-temp-directory))
            (,path-var (merge-pathnames "exclude" ,dir))
            (*exclude-template-path* ,path-var))
       (declare (ignorable ,path-var))
       (unwind-protect
            (progn
              (with-open-file (out ,path-var :direction :output
                                             :if-exists :supersede
                                             :if-does-not-exist :create)
                (write-line "# A fixture template." out)
                (dolist (pattern +template-patterns+)
                  (write-line pattern out)))
              (with-environment (("DSMR_GIT_EXCLUDE_TEMPLATE" nil))
                ,@body))
         (uiop:delete-directory-tree ,dir :validate t
                                          :if-does-not-exist :ignore)))))

(defmacro with-configured-record ((&key (path '(namestring (%fixture "record")))
                                        (sections '(%sections-value)))
                                  &body body)
  "Run BODY with DSMR_EXCLUDE_RECORD set to PATH and DSMR_EXCLUDE_RECORD_SECTIONS
set to SECTIONS."
  `(with-environment (("DSMR_EXCLUDE_RECORD" ,path)
                      ("DSMR_EXCLUDE_RECORD_SECTIONS" ,sections))
     ,@body))

(defun %ignored-p (root path)
  "Return true when the repository at ROOT ignores PATH by its own rules.

The host's global excludes file is switched off for the check, so a pattern it
carries cannot answer for the repository."
  (zerop (nth-value 2 (uiop:run-program
                       (list "git" "-C" (namestring root)
                             "-c" "core.excludesFile=/dev/null"
                             "check-ignore" "-q" path)
                       :ignore-error-status t))))

;;; ---------------------------------------------------------------------------
;;; Reading the record
;;; ---------------------------------------------------------------------------

(define-test a-record-yields-only-its-configured-sections
  "The configured sections come back in file order; the project-local section
does not.

CONTROL: the project-local entries are shown present in the file, so their
absence from the result is a measurement."
  (let ((all (parse-exclude-patterns (uiop:read-file-string (%fixture "record"))))
        (patterns (record-exclude-patterns (%fixture "record") +record-sections+)))
    (dolist (pattern +project-local-patterns+)
      (true (member pattern all :test #'string=)
            (format nil "control: ~S is in the record file" pattern)))
    (is equal +record-patterns+ patterns)
    (dolist (pattern +project-local-patterns+)
      (false (member pattern patterns :test #'string=)
             (format nil "~S is not copied" pattern)))))

(define-test the-configuration-is-read-from-the-environment
  "The record path and the trimmed, non-empty section prefixes come from the
environment at call time."
  (with-environment (("DSMR_EXCLUDE_RECORD" "/some/record")
                     ("DSMR_EXCLUDE_RECORD_SECTIONS" " first | second || "))
    (multiple-value-bind (path sections) (exclude-record-configuration)
      (is equal "/some/record" (namestring path))
      (is equal '("first" "second") sections)))
  (with-environment (("DSMR_EXCLUDE_RECORD" nil)
                     ("DSMR_EXCLUDE_RECORD_SECTIONS" nil))
    (multiple-value-bind (path sections) (exclude-record-configuration)
      (is eq nil path)
      (is eq nil sections))))

(define-test the-record-replaces-the-template-when-configured
  "With a record configured, the template is not read."
  (with-fixture-template (template)
    (with-configured-record ()
      (is equal +record-patterns+ (template-exclude-patterns)))))

(define-test with-no-record-the-template-is-the-source
  "With DSMR_EXCLUDE_RECORD unset, the template supplies the patterns even when
section prefixes are set."
  (with-fixture-template (template)
    (with-configured-record (:path nil)
      (is equal +template-patterns+ (template-exclude-patterns)))))

;;; ---------------------------------------------------------------------------
;;; Repair from the record
;;; ---------------------------------------------------------------------------

(define-test a-repair-writes-the-record-into-a-fresh-repository
  "A repair driven only by the two environment variables writes every record
pattern, none of the project-local ones, and nothing of the template; a second
run adds nothing.

CONTROL: before the repair the repository ignores neither .planning nor .envrc."
  (with-fixture-template (template)
    (with-configured-record ()
      (with-temp-git-repo (root)
        (false (%ignored-p root ".planning") "control: .planning not yet ignored")
        (false (%ignored-p root ".envrc") "control: .envrc not yet ignored")
        (let ((report (repair-repo-exclude root)))
          (true (member (getf report :action-taken) '(:created :updated)))
          (is equal +record-patterns+ (getf report :added-patterns)))
        (true (%ignored-p root ".planning") ".planning is ignored")
        (true (%ignored-p root ".envrc") ".envrc is ignored")
        (let ((written (parse-exclude-patterns
                        (uiop:read-file-string (repo-exclude-path root)))))
          (dolist (pattern (cons "TEMPLATE-ONLY/" +project-local-patterns+))
            (false (member pattern written :test #'string=)
                   (format nil "~S is not written" pattern))))
        (let ((second (repair-repo-exclude root)))
          (is eq :already-present (getf second :action-taken))
          (is eq nil (getf second :added-patterns)))))))

;;; ---------------------------------------------------------------------------
;;; A record that drifts from its configuration
;;; ---------------------------------------------------------------------------

;;; Each failing record is the fixture text with one edit, written to a temp
;;; directory, so every planted defect is visibly one edit away from the real
;;; grammar.

(defun %fixture-text ()
  "Return the text of the fixture record."
  (uiop:read-file-string (%fixture "record") :external-format :utf-8))

(defun %replace-once (text old new)
  "Return TEXT with its one occurrence of OLD replaced by NEW.
Signals an error when OLD does not occur in TEXT exactly once."
  (let ((start (search old text)))
    (assert (and start (null (search old text :start2 (1+ start)))) ()
            "~S does not occur exactly once in the record text" old)
    (concatenate 'string (subseq text 0 start) new
                 (subseq text (+ start (length old))))))

(defun %without-configured-patterns (text)
  "Return TEXT without the pattern lines that come before the project-local
header; comment lines, blank lines and the project-local section stay."
  (let ((local nil))
    (format nil "~{~A~%~}"
            (loop for line in (uiop:split-string text :separator '(#\Newline))
                  for trimmed = (string-trim '(#\Space #\Tab) line)
                  when (eql 0 (search "# project-local" trimmed))
                    do (setf local t)
                  when (or local
                           (string= trimmed "")
                           (char= (char trimmed 0) #\#))
                    collect line))))

(defmacro with-planted-record ((path-var text) &body body)
  "Bind PATH-VAR to a temporary record file holding TEXT for BODY's extent."
  (let ((dir (gensym "RECORD-DIR-")))
    `(let* ((,dir (%make-temp-directory))
            (,path-var (merge-pathnames "record" ,dir)))
       (unwind-protect
            (progn
              (with-open-file (out ,path-var :direction :output
                                             :if-exists :supersede
                                             :if-does-not-exist :create
                                             :external-format :utf-8)
                (write-string ,text out))
              ,@body)
         (uiop:delete-directory-tree ,dir :validate t
                                          :if-does-not-exist :ignore)))))

(defmacro %signalled (form)
  "Return the EXCLUDE-RECORD-ERROR FORM signals, or NIL when it returns."
  `(handler-case (progn ,form nil)
     (exclude-record-error (condition) condition)))

(defun %missing-from-report (condition &rest strings)
  "Return the members of STRINGS that CONDITION's report does not contain."
  (let ((report (princ-to-string condition)))
    (remove-if (lambda (string) (search string report)) strings)))

(define-test a-renamed-header-stops-the-read
  "A configured header that no longer matches any line signals, naming the
prefix and the record.

CONTROL: the unedited record reads with the same configuration."
  (true (record-exclude-patterns (%fixture "record") +record-sections+))
  (with-planted-record (path (%replace-once (%fixture-text)
                                            "# AI-tooling (dsmr-mcp"
                                            "# AI tooling (dsmr-mcp"))
    (fail (record-exclude-patterns path +record-sections+)
        'exclude-record-section-missing)
    (let ((condition (%signalled (record-exclude-patterns path +record-sections+))))
      (is equal "AI-tooling (dsmr-mcp / agent prompts)"
          (exclude-record-prefix condition))
      (is equal nil (%missing-from-report condition
                                          "AI-tooling (dsmr-mcp / agent prompts)"
                                          (namestring path))))))

(define-test a-duplicated-header-is-ambiguous
  "A configured header present twice signals, naming the prefix and both line
numbers."
  (with-planted-record (path (concatenate 'string (%fixture-text)
                                          (format nil "# claude-code-runtime~%extra-state/~%")))
    (fail (record-exclude-patterns path +record-sections+)
        'exclude-record-section-ambiguous)
    (let ((condition (%signalled (record-exclude-patterns path +record-sections+))))
      (is equal "claude-code-runtime" (exclude-record-prefix condition))
      (is equal '(24 39) (exclude-record-line-numbers condition))
      (is equal nil (%missing-from-report condition "claude-code-runtime"
                                          "24" "39" (namestring path))))))

(define-test a-record-with-no-pattern-is-empty
  "Configured sections that hold no pattern at all signal, naming the record.
The bare marker section is not an error beside a section that holds patterns.

CONTROL: the emptied record still carries its project-local entries, so the
signal concerns the configured sections, not the whole file."
  (true (equal (last +record-patterns+ 10)
               (record-exclude-patterns (%fixture "record")
                                        '("opencode-ai-artifacts"
                                          "claude-code-runtime")))
        "the empty marker section beside a full one reads cleanly")
  (fail (record-exclude-patterns (%fixture "record") '("opencode-ai-artifacts"))
      'exclude-record-empty)
  (let ((text (%without-configured-patterns (%fixture-text))))
    (true (search "/neutral-build/" text) "control: project-local entries remain")
    (with-planted-record (path text)
      (fail (record-exclude-patterns path +record-sections+) 'exclude-record-empty)
      (is equal nil (%missing-from-report
                     (%signalled (record-exclude-patterns path +record-sections+))
                     (namestring path))))))

(define-test a-record-without-sections-is-unconfigured
  "A record path set with no section prefixes signals, naming both variables."
  (with-fixture-template (template)
    (with-configured-record (:sections nil)
      (fail (template-exclude-patterns) 'exclude-record-unconfigured)
      (is equal nil (%missing-from-report (%signalled (template-exclude-patterns))
                                          "DSMR_EXCLUDE_RECORD is set"
                                          "DSMR_EXCLUDE_RECORD_SECTIONS"))))
  (fail (record-exclude-patterns (%fixture "record") '())
      'exclude-record-unconfigured))

(define-test a-missing-record-file-is-unreadable
  "A record path that does not exist signals, naming the path, and the template
is not read in its place."
  (let* ((dir (%make-temp-directory))
         (path (merge-pathnames "no-such-record" dir)))
    (unwind-protect
         (progn
           (fail (record-exclude-patterns path +record-sections+)
               'exclude-record-unreadable)
           (is equal nil (%missing-from-report
                          (%signalled (record-exclude-patterns path +record-sections+))
                          (namestring path)))
           (with-fixture-template (template)
             (with-configured-record (:path (namestring path))
               (fail (template-exclude-patterns) 'exclude-record-unreadable))))
      (uiop:delete-directory-tree dir :validate t :if-does-not-exist :ignore))))

(define-test a-new-entry-under-a-configured-header-flows-through
  "A pattern added under a configured header is read; one added under the
project-local header is not."
  (with-planted-record (path (%replace-once
                              (%replace-once (%fixture-text)
                                             (format nil "prompts/~%")
                                             (format nil "prompts/~%new-tool-state/~%"))
                              (format nil "/neutral-build/~%")
                              (format nil "/neutral-build/~%leaked-local/~%")))
    (let ((patterns (record-exclude-patterns path +record-sections+)))
      (true (member "new-tool-state/" patterns :test #'string=))
      (false (member "leaked-local/" patterns :test #'string=)))))

(define-test a-comment-between-two-patterns-ends-the-section-and-reports-the-drop
  "A comment with a pattern line directly before and after it could be a note
or a new header, so it ends the configured section. The entries after it are
not read, and the second value names the comment's line, its text and how
many entries it dropped."
  (with-planted-record (path (%replace-once (%fixture-text)
                                            (format nil ".envrc~%")
                                            (format nil ".envrc~%# a note~%")))
    (multiple-value-bind (patterns dropped)
        (record-exclude-patterns path +record-sections+)
      (true (member ".envrc" patterns :test #'string=))
      (false (member "prompts/" patterns :test #'string=)
             "the entry after the comment is not read")
      (is equal '((:line 22 :text "# a note" :count 1)) dropped))))

(define-test an-unconfigured-block-with-no-blank-line-before-it-is-not-read
  "An unconfigured header written directly under the last configured entry, with
no blank line, opens its own block: its entries are not read, and the second
value names it.

CONTROL: the unedited record drops nothing."
  (is equal nil (nth-value 1 (record-exclude-patterns (%fixture "record")
                                                      +record-sections+)))
  (with-planted-record (path (%replace-once
                              (%fixture-text)
                              (format nil "**/.claude/assistant-daemon-state.json~%")
                              (format nil "**/.claude/assistant-daemon-state.json~%# proving-ground lab state~%docs/research/~%")))
    (multiple-value-bind (patterns dropped)
        (record-exclude-patterns path +record-sections+)
      (is equal +record-patterns+ patterns)
      (false (member "docs/research/" patterns :test #'string=))
      (is equal '((:line 35 :text "# proving-ground lab state" :count 1))
          dropped))))

(define-test a-comment-after-a-blank-line-ends-a-section
  "A comment line with a blank line before it is header-shaped, so it ends the
configured section above it and the entries under it are not read."
  (with-planted-record (path (%replace-once (%fixture-text)
                                            (format nil "prompts/~%")
                                            (format nil "prompts/~%~%# another tool~%other-local/~%")))
    (let ((patterns (record-exclude-patterns path +record-sections+)))
      (true (member "prompts/" patterns :test #'string=))
      (false (member "other-local/" patterns :test #'string=)))))

(define-test a-misconfigured-record-writes-nothing
  "A repair under a record that drifted, or under no sections, leaves the
repository's exclude file byte-identical and makes no backup.

CONTROL: the same repair under the intact record changes the file."
  (with-fixture-template (template)
    (with-planted-record (path (%replace-once (%fixture-text)
                                              "# claude-code-runtime"
                                              "# claude-runtime"))
      (with-temp-git-repo (root)
        (seed-exclude-patterns root '("# kept by this repository" "local-scratch/"))
        (let* ((exclude (repo-exclude-path root))
               (before (uiop:read-file-string exclude)))
          (with-configured-record (:path (namestring path))
            (fail (repair-repo-exclude root) 'exclude-record-section-missing))
          (with-configured-record (:sections nil)
            (fail (repair-repo-exclude root) 'exclude-record-unconfigured))
          (is string= before (uiop:read-file-string exclude)
              "the exclude file is byte-identical")
          (is eq nil (remove-if-not
                      (lambda (file) (search ".bak-" (namestring file)))
                      (uiop:directory-files (uiop:pathname-directory-pathname exclude)))
              "no backup was made")
          (with-configured-record ()
            (repair-repo-exclude root))
          (isnt string= before (uiop:read-file-string exclude)
                "control: the intact record changes the file"))))))

;;; ---------------------------------------------------------------------------
;;; Reporting the lists that fall short of the record
;;; ---------------------------------------------------------------------------

(defun %replace-all (text old new)
  "Return TEXT with every occurrence of OLD replaced by NEW."
  (with-output-to-string (out)
    (loop with start = 0
          for hit = (search old text :start2 start)
          while hit
          do (write-string text out :start start :end hit)
             (write-string new out)
             (setf start (+ hit (length old)))
          finally (write-string text out :start start))))

(defun %masked (text)
  "Return TEXT with the fixture directory replaced by FIXTURES/."
  (%replace-all text
                (namestring (uiop:pathname-directory-pathname (%fixture "record")))
                "FIXTURES/"))

(defun %report (&rest compare-paths)
  "Return the report of the fixture record against the fixture template and
COMPARE-PATHS."
  (with-output-to-string (out)
    (exclude-record-report out :record (%fixture "record")
                               :sections +record-sections+
                               :template-path (%fixture "template")
                               :compare-paths compare-paths)))

(define-test the-report-names-what-each-list-lacks
  "The report of the fixtures equals report.out once the fixture directory is
masked, and each missing line in it is true of the fixtures.

CONTROL: report.out holds missing lines for both lists, so the pinned report
can show a gap, and each one is checked against the files rather than taken
from the program under test."
  (let* ((report (%report (%fixture "compare")))
         (lines (uiop:split-string (string-right-trim '(#\Newline) report)
                                   :separator '(#\Newline)))
         (lists `(("template" . ,(parse-exclude-patterns
                                  (uiop:read-file-string (%fixture "template"))))
                  ("compare-1" . ,(parse-exclude-patterns
                                   (uiop:read-file-string (%fixture "compare")))))))
    (is string= (uiop:read-file-string (%fixture "report.out") :external-format :utf-8)
        (%masked report))
    (dolist (entry lists)
      (let* ((prefix (format nil "missing ~A " (car entry)))
             (missing (loop for line in lines
                            when (eql 0 (search prefix line))
                              collect (subseq line (length prefix)))))
        (true missing (format nil "control: ~A has a missing line" (car entry)))
        (is equal (remove-if (lambda (pattern)
                               (member pattern (cdr entry) :test #'string=))
                             +record-patterns+)
            missing
            (format nil "~A lacks exactly what its missing lines name" (car entry)))))))

(define-test an-absent-comparison-file-is-reported-not-fatal
  "A comparison file that does not exist gives an absent line and the report
goes on to the next file; a list that lacks nothing gives a complete line."
  (let* ((dir (%make-temp-directory))
         (absent (merge-pathnames "no-such-list" dir))
         (full (merge-pathnames "full-list" dir)))
    (unwind-protect
         (progn
           (with-open-file (out full :direction :output :if-does-not-exist :create)
             (format out "~{~A~%~}" +record-patterns+))
           (let ((lines (uiop:split-string (%report absent full (%fixture "compare"))
                                           :separator '(#\Newline))))
             (true (member (format nil "source compare-1 ~A" (namestring absent)) lines
                           :test #'string=))
             (true (member "absent compare-1" lines :test #'string=))
             (true (member "complete compare-2" lines :test #'string=))
             (false (find-if (lambda (line) (search "missing compare-2 " line)) lines))
             (true (member "missing compare-3 prompts/" lines :test #'string=)
                   "the file after the absent one is still compared")))
      (uiop:delete-directory-tree dir :validate t :if-does-not-exist :ignore))))

(define-test the-entry-status-separates-report-misconfiguration-and-no-record
  "The entry status is 0 after a report, 2 after a record error with its report
on the error stream, and 3 with no record configured, naming both variables.
DSMR_EXCLUDE_COMPARE lists the comparison files, separated by colons."
  (flet ((run ()
           (let* ((out (make-string-output-stream))
                  (err (make-string-output-stream))
                  (status (exclude-record-status :output out :errors err)))
             (list status (get-output-stream-string out)
                   (get-output-stream-string err)))))
    (with-fixture-template (template)
      (with-environment (("DSMR_EXCLUDE_COMPARE"
                          (format nil "~A:~A" (namestring (%fixture "compare"))
                                  (namestring (%fixture "no-such-list")))))
        (with-configured-record ()
          (destructuring-bind (status out err) (run)
            (is = 0 status)
            (true (eql 0 (search "record " out)))
            (true (search "missing template .opencode/" out)
                  "control: the template lacks part of the record")
            (true (search "source compare-1 " out))
            (true (search "absent compare-2" out))
            (is string= "" err)))
        (with-planted-record (path (%replace-once (%fixture-text)
                                                  "# claude-code-runtime"
                                                  "# claude-runtime"))
          (with-configured-record (:path (namestring path))
            (destructuring-bind (status out err) (run)
              (is = 2 status)
              (is string= "" out)
              (true (search "no header starts with \"claude-code-runtime\"" err)))))
        (with-configured-record (:path nil)
          (destructuring-bind (status out err) (run)
            (is = 3 status)
            (is string= "" out)
            (true (search "DSMR_EXCLUDE_RECORD " err))
            (true (search "DSMR_EXCLUDE_RECORD_SECTIONS" err))))))))
