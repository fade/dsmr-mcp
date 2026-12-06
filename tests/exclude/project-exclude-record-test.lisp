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
                #:template-exclude-patterns
                #:parse-exclude-patterns
                #:repo-exclude-path
                #:repair-repo-exclude)
  (:import-from #:dsmr-mcp/tests/support/git-fixture
                #:with-temp-git-repo)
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
