;;;; src/project-exclude.lisp
;;;; SPDX-License-Identifier: AGPL-3.0-or-later
;;;;
;;;; Drift detection and repair for a repository's local exclude file.
;;;;
;;;; The patterns that keep local tooling artifacts out of a repository live in
;;;; .git/info/exclude and nowhere else. That file is untracked and invisible
;;;; upstream, so writing it is safe even in a repository somebody else owns,
;;;; and it is the reason nothing here ever writes a tracked file.
;;;;
;;;; The pattern set of record is read at run time, never copied into Lisp: a
;;;; copy here would be a second definition that drifts the moment a pattern is
;;;; added at the source, which is precisely the failure this module exists to
;;;; find. git seeds a repository's exclude once, at creation, and nothing
;;;; re-syncs an existing one.
;;;;
;;;; The source is a record file when DSMR_EXCLUDE_RECORD names one: only the
;;;; sections under the header prefixes in DSMR_EXCLUDE_RECORD_SECTIONS are
;;;; read, so the record's own project-local entries are never copied.
;;;; Otherwise the source is the git template's exclude file.
;;;;
;;;; The shape mirrors src/install/hooks.lisp function for function: an
;;;; idempotency predicate checked before acting, a pure transform that never
;;;; mutates its input, a re-parse of the rendered output that aborts the write
;;;; when it does not carry what was asked for, a timestamped backup confirmed
;;;; on disk before the original is overwritten, and a report whose action-taken
;;;; keyword says what CHANGED separately from what was already correct.
;;;;
;;;; The merge is additive. Local entries a repository carries for its own
;;;; reasons are never removed, never reordered and never deduplicated.

(defpackage #:dsmr-mcp/src/project-exclude
  (:use #:cl)
  (:import-from #:dsmr-mcp/src/fs
                #:write-file-string-atomically)
  (:import-from #:dsmr-mcp/src/git
                #:git-repository-p
                #:git-toplevel
                #:git-common-dir
                #:not-a-repository-error)
  (:export #:*exclude-template-path*
           #:exclude-template-path
           #:exclude-template-missing-error
           #:exclude-template-missing-path
           #:template-exclude-patterns
           #:exclude-record-configuration
           #:record-exclude-patterns
           #:record-dropped-blocks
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
           #:exclude-record-main
           #:parse-exclude-patterns
           #:repo-exclude-path
           #:missing-exclude-patterns
           #:ensure-exclude-patterns
           #:repair-repo-exclude))

(in-package #:dsmr-mcp/src/project-exclude)

;;; ---------------------------------------------------------------------------
;;; The pattern set of record
;;; ---------------------------------------------------------------------------

(defvar *exclude-template-path*
  (merge-pathnames ".config/git/template/info/exclude" (user-homedir-pathname))
  "The file holding the patterns every repository is measured against.

git seeds this same file into a new repository through init.templateDir, so
reading it here means the two agree by construction rather than by maintenance.

A DEFVAR rather than a DEFPARAMETER so reloading the system does not discard an
override an operator or a test has already put in place.")

(defun exclude-template-path ()
  "Return the template file to read the pattern set from.

DSMR_GIT_EXCLUDE_TEMPLATE overrides *EXCLUDE-TEMPLATE-PATH* when it is set to
something non-empty. It is consulted on every call rather than once at load
time, so a caller can point the check at a fixture without rebuilding."
  (let ((override (uiop:getenv "DSMR_GIT_EXCLUDE_TEMPLATE")))
    (if (and (stringp override) (string/= override ""))
        (pathname override)
        *exclude-template-path*)))

(define-condition exclude-template-missing-error (error)
  ((path :initarg :path :reader exclude-template-missing-path))
  (:documentation
   "Signalled when the template holding the pattern set of record is absent.

There is deliberately no fallback to a list written into this file. A host with
no template would then report every repository it examined as carrying every
pattern, which is a false clean answer on the one check that exists to catch a
missing pattern, and it would be silent.")
  (:report
   (lambda (condition stream)
     (format stream "The exclude pattern template ~A does not exist."
             (exclude-template-missing-path condition)))))

(setf (documentation 'exclude-template-missing-path 'function)
      "Return the template pathname that was expected to exist.")

;;; ---------------------------------------------------------------------------
;;; Reading patterns out of an exclude file
;;; ---------------------------------------------------------------------------

(defun %trim (line)
  "Return LINE with surrounding whitespace removed."
  (string-trim '(#\Space #\Tab #\Return) (or line "")))

(defun parse-exclude-patterns (text)
  "Return the patterns TEXT declares, in the order they appear.

Blank lines and comment lines, meaning those whose first non-whitespace
character is #\\#, carry no pattern and are dropped. Every remaining line is
trimmed. An exclude file is mostly prose, so counting its lines and counting its
patterns are different measurements and only this one answers the question."
  (let ((patterns '()))
    (dolist (line (uiop:split-string (or text "") :separator '(#\Newline))
                  (nreverse patterns))
      (let ((trimmed (%trim line)))
        (unless (or (string= trimmed "")
                    (char= (char trimmed 0) #\#))
          (push trimmed patterns))))))

;;; ---------------------------------------------------------------------------
;;; The record, read by section header
;;; ---------------------------------------------------------------------------

(define-condition exclude-record-error (error)
  ((path :initarg :path :initform nil :reader exclude-record-path)
   (prefix :initarg :prefix :initform nil :reader exclude-record-prefix))
  (:documentation
   "Signalled when the configured exclude record cannot supply a pattern set.
The record is read before any exclude file is opened, so nothing is written.")
  (:report
   (lambda (condition stream)
     (format stream "exclude record ~A: no pattern set; check DSMR_EXCLUDE_RECORD."
             (exclude-record-path condition)))))

(define-condition exclude-record-section-missing (exclude-record-error)
  ()
  (:documentation "Signalled when no header of the record starts with a configured prefix.")
  (:report
   (lambda (condition stream)
     (format stream "exclude record ~A: no header starts with ~S; check that the header was not renamed, or update DSMR_EXCLUDE_RECORD_SECTIONS."
             (exclude-record-path condition) (exclude-record-prefix condition)))))

(define-condition exclude-record-section-ambiguous (exclude-record-error)
  ((line-numbers :initarg :line-numbers :initform nil
                 :reader exclude-record-line-numbers))
  (:documentation "Signalled when more than one header of the record starts with a configured
prefix. EXCLUDE-RECORD-LINE-NUMBERS returns their 1-based line numbers.")
  (:report
   (lambda (condition stream)
     (format stream "exclude record ~A: the headers on lines ~{~D~^, ~} all start with ~S; check for a duplicated header, or lengthen the prefix in DSMR_EXCLUDE_RECORD_SECTIONS."
             (exclude-record-path condition)
             (exclude-record-line-numbers condition)
             (exclude-record-prefix condition)))))

(define-condition exclude-record-empty (exclude-record-error)
  ()
  (:documentation "Signalled when the configured sections of the record hold no pattern.")
  (:report
   (lambda (condition stream)
     (format stream "exclude record ~A: the configured sections hold no pattern; check that their entries are still under those headers."
             (exclude-record-path condition)))))

(define-condition exclude-record-unconfigured (exclude-record-error)
  ()
  (:documentation "Signalled when a record is named and no section prefix is configured.")
  (:report
   (lambda (condition stream)
     (format stream "exclude record ~A: DSMR_EXCLUDE_RECORD is set and DSMR_EXCLUDE_RECORD_SECTIONS names no section; set DSMR_EXCLUDE_RECORD_SECTIONS to the header prefixes, joined by |."
             (exclude-record-path condition)))))

(define-condition exclude-record-unreadable (exclude-record-error)
  ()
  (:documentation "Signalled when the record file is absent or cannot be read.")
  (:report
   (lambda (condition stream)
     (format stream "exclude record ~A: the file cannot be read; check the path in DSMR_EXCLUDE_RECORD."
             (exclude-record-path condition)))))

(defun exclude-record-configuration ()
  "Return the exclude record path and its section header prefixes, as two values.

The path is DSMR_EXCLUDE_RECORD as a pathname, or NIL when that is unset or
empty. The prefixes are DSMR_EXCLUDE_RECORD_SECTIONS split on #\\|, each
trimmed, with empty ones dropped. Both are read on every call."
  (let ((path (uiop:getenv "DSMR_EXCLUDE_RECORD"))
        (sections (uiop:getenv "DSMR_EXCLUDE_RECORD_SECTIONS")))
    (values (when (and (stringp path) (string/= path ""))
              (pathname path))
            (remove "" (mapcar #'%trim (uiop:split-string (or sections "")
                                                          :separator '(#\|)))
                    :test #'string=))))

(defun %comment-line-p (trimmed)
  "Return true when the trimmed line TRIMMED is a comment line."
  (and (plusp (length trimmed))
       (char= (char trimmed 0) #\#)))

(defun %header-matches-p (prefix trimmed)
  "Return true when TRIMMED is a comment line whose text, after the #\\# and any
blanks following it, starts with PREFIX."
  (and (%comment-line-p trimmed)
       (let ((text (string-left-trim '(#\Space #\Tab) (subseq trimmed 1))))
         (and (>= (length text) (length prefix))
              (string= prefix text :end2 (length prefix))))))

(defun %pattern-line-p (line)
  "Return true when LINE holds a pattern: neither blank nor a comment."
  (let ((trimmed (and line (%trim line))))
    (and trimmed
         (string/= "" trimmed)
         (not (%comment-line-p trimmed)))))

(defun %section-end (lines start headers)
  "Return the index in the vector LINES where the section whose header is at
START ends: the next index in HEADERS, the configured header indices, or the
next comment line, or the length of LINES."
  (loop for index from (1+ start) below (length lines)
        when (or (member index headers)
                 (%comment-line-p (%trim (aref lines index))))
          return index
        finally (return (length lines))))

(defun %section-patterns (lines start headers)
  "Return the patterns on LINES after index START, up to %SECTION-END."
  (let ((all (coerce lines 'vector)))
    (parse-exclude-patterns
     (format nil "~{~A~%~}"
             (coerce (subseq all (1+ start) (%section-end all start headers))
                     'list)))))

(defun %section-drop (lines start headers)
  "Return the block a section's end may have cut off, or NIL.

When the section whose header is at START ends at a comment line that is not
in HEADERS and has a pattern line directly before and directly after it, the
comment may be a note inside the section or the header of another block. The
section ends there either way, and this returns (:LINE N :TEXT TEXT :COUNT K):
the comment's 1-based line number and trimmed text, and K, the pattern lines
after it up to the next comment line."
  (let* ((all (coerce lines 'vector))
         (end (%section-end all start headers)))
    (when (and (< (1+ start) end (1- (length all)))
               (not (member end headers))
               (%pattern-line-p (aref all (1- end)))
               (%pattern-line-p (aref all (1+ end))))
      (list :line (1+ end)
            :text (%trim (aref all end))
            :count (loop for index from (1+ end) below (length all)
                         for line = (aref all index)
                         until (%comment-line-p (%trim line))
                         count (%pattern-line-p line))))))

(defun %read-record-lines (path)
  "Return the lines of the record file at PATH.
Signals EXCLUDE-RECORD-UNREADABLE when it is absent or cannot be read."
  (handler-case
      (uiop:split-string (uiop:read-file-string path :external-format :utf-8)
                         :separator '(#\Newline))
    ((or file-error stream-error) ()
      (error 'exclude-record-unreadable :path path))))

(defun %section-starts (lines sections path)
  "Return the indices in LINES of the headers SECTIONS names, ascending.

Signals EXCLUDE-RECORD-SECTION-MISSING for a prefix no header starts with, and
EXCLUDE-RECORD-SECTION-AMBIGUOUS for one more than one header starts with."
  (sort (remove-duplicates
         (loop for prefix in sections
               for hits = (loop for line in lines
                                for index from 0
                                when (%header-matches-p prefix (%trim line))
                                  collect index)
               do (cond ((null hits)
                         (error 'exclude-record-section-missing
                                :path path :prefix prefix))
                        ((rest hits)
                         (error 'exclude-record-section-ambiguous
                                :path path :prefix prefix
                                :line-numbers (mapcar #'1+ hits))))
               append hits))
        #'<))

(defun record-exclude-patterns (path sections)
  "Return the patterns under the SECTIONS headers of the record file at PATH, in
file order, and the blocks a section's end may have cut off.

SECTIONS is a list of header prefixes. A header is a comment line whose text,
after the #\\# and any blanks, starts with a prefix. A section holds the pattern
lines after its header up to the next comment line, which opens another block
such as the record's project-local entries. An entry under an unconfigured
header is therefore never returned.

A comment line with a pattern line directly before and directly after it may
be a note inside the section or a header written with no blank line before it.
It ends the section all the same, and the second value reports it: a list of
(:LINE N :TEXT TEXT :COUNT K), one per section that ends at such a comment,
giving the comment's 1-based line number and text and K, the pattern lines
after it up to the next comment line. None of those entries is returned.

Each prefix must match exactly one header and the sections together must hold a
pattern. Signals a subtype of EXCLUDE-RECORD-ERROR otherwise, or when SECTIONS
is empty or the file cannot be read."
  (unless sections (error 'exclude-record-unconfigured :path path))
  (let* ((lines (%read-record-lines path))
         (starts (%section-starts lines sections path))
         (patterns
          (loop for start in starts
                append (%section-patterns lines start starts))))
    (unless patterns (error 'exclude-record-empty :path path))
    (values patterns
            (loop for start in starts
                  for drop = (%section-drop lines start starts)
                  when drop collect drop))))

(defun template-exclude-patterns ()
  "Return the pattern set every exclude write uses, in source order.

With DSMR_EXCLUDE_RECORD set, return RECORD-EXCLUDE-PATTERNS of that record for
the prefixes in DSMR_EXCLUDE_RECORD_SECTIONS. Otherwise return the patterns of
the template EXCLUDE-TEMPLATE-PATH names.

Signals EXCLUDE-TEMPLATE-MISSING-ERROR when the template is the source and is
absent, and EXCLUDE-RECORD-ERROR when the record is the source and cannot supply
a pattern set. Neither falls back to the other: an empty or substituted set
would report every repository compliant."
  (multiple-value-bind (record sections) (exclude-record-configuration)
    (if record
        (record-exclude-patterns record sections)
        (let ((path (exclude-template-path)))
          (unless (probe-file path)
            (error 'exclude-template-missing-error :path path))
          (parse-exclude-patterns (uiop:read-file-string path))))))

(defun record-dropped-blocks ()
  "Return the blocks the configured record's section ends cut off: the second
value of RECORD-EXCLUDE-PATTERNS for DSMR_EXCLUDE_RECORD and
DSMR_EXCLUDE_RECORD_SECTIONS. NIL when no record is configured. Signals
EXCLUDE-RECORD-ERROR as TEMPLATE-EXCLUDE-PATTERNS does."
  (multiple-value-bind (record sections) (exclude-record-configuration)
    (and record
         (nth-value 1 (record-exclude-patterns record sections)))))

(defun repo-exclude-path (root)
  "Return the local exclude file of the repository at ROOT.
It lives in the git directory every worktree shares, so a linked worktree, a
submodule, or a separate git directory resolves to the file git reads.
Signals GIT-COMMAND-ERROR when ROOT is not in a repository."
  (merge-pathnames "info/exclude" (git-common-dir root)))

;;; ---------------------------------------------------------------------------
;;; Idempotency predicate and pure transform
;;; ---------------------------------------------------------------------------

(defun missing-exclude-patterns (existing template-patterns)
  "Return the members of TEMPLATE-PATTERNS absent from EXISTING, in template order.

EXISTING is a list of patterns as PARSE-EXCLUDE-PATTERNS returns them. NIL means
nothing is missing, which is what makes the transform below idempotent."
  (remove-if (lambda (pattern)
               (member pattern existing :test #'string=))
             template-patterns))

(defun ensure-exclude-patterns (existing-text template-patterns)
  "Return NEW exclude text carrying every pattern in TEMPLATE-PATTERNS.

EXISTING-TEXT is never mutated and may be NIL for a repository with no exclude
file yet. Every pre-existing line survives verbatim, comments included and local
entries the template does not list included: the result is the existing
text followed, only when something is actually missing, by a blank line, a
one-line comment saying what the block is for, and the missing patterns one per
line. Nothing is reordered, nothing is deduplicated and nothing is removed.

Idempotent by construction, because the append is gated on
MISSING-EXCLUDE-PATTERNS being non-empty: applying it twice yields text equal to
applying it once."
  (let* ((existing (or existing-text ""))
         (missing (missing-exclude-patterns
                   (parse-exclude-patterns existing)
                   template-patterns)))
    (if (null missing)
        existing
        (with-output-to-string (out)
          (write-string existing out)
          (when (plusp (length existing))
            (unless (char= (char existing (1- (length existing))) #\Newline)
              (terpri out))
            (terpri out))
          (write-line "# Local tooling artifacts, kept out of the repository and never tracked."
                      out)
          (dolist (pattern missing)
            (write-line pattern out))))))

;;; ---------------------------------------------------------------------------
;;; Backup naming
;;; ---------------------------------------------------------------------------

(defun %timestamp ()
  "A compact YYYYMMDDHHMMSS stamp for a unique backup suffix."
  (multiple-value-bind (s m h d mo y) (decode-universal-time (get-universal-time))
    (format nil "~4,'0D~2,'0D~2,'0D~2,'0D~2,'0D~2,'0D" y mo d h m s)))

(defun %backup-path (path)
  "Return the timestamped backup pathname for PATH: <path>.bak-YYYYMMDDHHMMSS.
Mirrors the installer's backup naming so both repair paths look the same."
  (pathname (format nil "~A.bak-~A" (namestring path) (%timestamp))))

;;; ---------------------------------------------------------------------------
;;; The repair
;;; ---------------------------------------------------------------------------

(defun %validate-rendered (rendered template-patterns path)
  "Confirm RENDERED parses back to text carrying every pattern in
TEMPLATE-PATTERNS, and signal naming PATH when it does not.

The check runs against the rendered text rather than against the transform's
inputs, so a rendering fault is caught while the original file is still intact."
  (let ((round-trip (parse-exclude-patterns rendered)))
    (dolist (pattern template-patterns)
      (unless (member pattern round-trip :test #'string=)
        (error "The repaired exclude text does not carry ~S; leaving ~A untouched."
               pattern (namestring path))))))

(defun repair-repo-exclude (root &key (template-patterns (template-exclude-patterns))
                                      dry-run)
  "Bring the local exclude file of the repository at ROOT up to TEMPLATE-PATTERNS.

Signals NOT-A-REPOSITORY-ERROR when ROOT is not inside a repository, since there
is no local exclude file to repair outside one. The file written is the one
belonging to the repository ROOT sits in, found through GIT-TOPLEVEL, so a call
against a subdirectory repairs the real file rather than creating a second one
git would never read.

The existing file is read, the missing patterns computed, and the merged text
re-parsed to confirm it carries what was asked for before anything is written.
An existing file is copied to a timestamped backup whose existence is confirmed
before the atomic overwrite, so the original is always recoverable. A repository
already carrying every pattern is NOT rewritten: leaving the file alone is what
makes a second run observably a no-op.

DRY-RUN reports what would be added and writes nothing.

Returns a plist (:path PATH :backup-path {PATH | NIL} :action-taken
{:created | :updated | :already-present | :would-update} :added-patterns LIST)."
  (unless (git-repository-p root)
    (error 'not-a-repository-error :path root))
  (let ((toplevel (git-toplevel root)))
    (unless toplevel
      (error 'not-a-repository-error :path root))
    (let* ((path (repo-exclude-path toplevel))
           (existed (and (probe-file path) t))
           (existing-text (when existed (uiop:read-file-string path)))
           (missing (missing-exclude-patterns
                     (parse-exclude-patterns (or existing-text ""))
                     template-patterns))
           (rendered (ensure-exclude-patterns existing-text template-patterns)))
      (%validate-rendered rendered template-patterns path)
      (cond
        ((null missing)
         (list :path path :backup-path nil
               :action-taken :already-present :added-patterns nil))
        (dry-run
         (list :path path :backup-path nil
               :action-taken :would-update :added-patterns missing))
        (t
         (let ((backup (when existed (%backup-path path))))
           (when backup
             (uiop:copy-file path backup)
             (unless (probe-file backup)
               (error "The backup ~A was not created; leaving ~A untouched."
                      (namestring backup) (namestring path))))
           (write-file-string-atomically path rendered)
           (list :path path
                 :backup-path backup
                 :action-taken (if existed :updated :created)
                 :added-patterns missing)))))))

;;; ---------------------------------------------------------------------------
;;; Reporting the lists that fall short of the record
;;; ---------------------------------------------------------------------------

;;; The template and every comparison list are opened for reading only: each
;;; list's owner fixes it, so a report never copies into the lists it compares.

(defun %report-source (stream label path record-patterns)
  "Write to STREAM the source line for PATH under LABEL, then one missing line
per member of RECORD-PATTERNS the file lacks, a complete line when it lacks
none, or an absent line when PATH is not a readable file."
  (format stream "source ~A ~A~%" label (namestring path))
  (let ((found (probe-file path)))
    (if (or (null found) (uiop:directory-pathname-p found))
        (format stream "absent ~A~%" label)
        (let ((missing (missing-exclude-patterns
                        (parse-exclude-patterns
                         (uiop:read-file-string found :external-format :utf-8))
                        record-patterns)))
          (if missing
              (dolist (pattern missing)
                (format stream "missing ~A ~A~%" label pattern))
              (format stream "complete ~A~%" label))))))

(defun exclude-record-report (stream &key record sections template-path compare-paths)
  "Write to STREAM which patterns of RECORD each other list lacks. Writes nothing
else.

Lines, in order:
  record <RECORD>
  patterns <count of RECORD-EXCLUDE-PATTERNS of RECORD and SECTIONS>
then, for TEMPLATE-PATH when given (label template) and for each of
COMPARE-PATHS (labels compare-1, compare-2, and so on):
  source <label> <path>
  missing <label> <pattern>, one per record pattern the file lacks,
  or complete <label> when it lacks none,
  or absent <label> when the file does not exist.

Signals EXCLUDE-RECORD-ERROR before writing anything when the record cannot
supply a pattern set."
  (let ((patterns (record-exclude-patterns record sections)))
    (format stream "record ~A~%patterns ~D~%" (namestring record) (length patterns))
    (when template-path
      (%report-source stream "template" template-path patterns))
    (loop for path in compare-paths
          for index from 1
          do (%report-source stream (format nil "compare-~D" index) path patterns))))

(defun exclude-record-status (&key (output *standard-output*) (errors *error-output*))
  "Write the report of the configured record to OUTPUT and return a process
status. Does not exit.

The record and sections come from EXCLUDE-RECORD-CONFIGURATION, the template
from EXCLUDE-TEMPLATE-PATH, and the comparison files from DSMR_EXCLUDE_COMPARE,
separated by colons. Returns:
  0 after the report;
  2 after an EXCLUDE-RECORD-ERROR, whose report goes to ERRORS;
  3 when DSMR_EXCLUDE_RECORD is unset, with a line on ERRORS.
OUTPUT receives nothing unless the status is 0."
  (multiple-value-bind (record sections) (exclude-record-configuration)
    (if (null record)
        (progn
          (format errors "exclude record: DSMR_EXCLUDE_RECORD is not set; set it to the record file and DSMR_EXCLUDE_RECORD_SECTIONS to its header prefixes.~%")
          3)
        (handler-case
            (let ((compare (remove "" (mapcar #'%trim
                                              (uiop:split-string
                                               (or (uiop:getenv "DSMR_EXCLUDE_COMPARE") "")
                                               :separator '(#\:)))
                                   :test #'string=)))
              (write-string
               (with-output-to-string (report)
                 (exclude-record-report report
                                        :record record
                                        :sections sections
                                        :template-path (exclude-template-path)
                                        :compare-paths (mapcar #'pathname compare)))
               output)
              0)
          (exclude-record-error (condition)
            (format errors "~A~%" condition)
            2)))))

(defun exclude-record-main ()
  "Print the report of the configured record on standard output and exit with
the status EXCLUDE-RECORD-STATUS returns: 0, 2 or 3.
Entry point for sbcl --eval."
  (let ((status (exclude-record-status)))
    (finish-output *standard-output*)
    (finish-output *error-output*)
    (uiop:quit status)))
