;;;; tests/fs/lisp-read-file-test.lisp
;;;; SPDX-License-Identifier: AGPL-3.0-or-later
;;;;
;;;; Tests for VERB-06: lisp-read-file tool and read-file-collapsed.
;;;; - Collapsed view shows signatures only with in-package in full.
;;;; - name_pattern expands exactly the matching form.
;;;; - Raw mode slices by offset/limit and appends a pagination footer.

;; Package evolution guard
(eval-when (:compile-toplevel :load-toplevel :execute)
  (let ((pkg (find-package '#:dsmr-mcp/tests/fs/lisp-read-file-test)))
    (when pkg
      (sb-ext:without-package-locks (delete-package pkg)))))

(defpackage #:dsmr-mcp/tests/fs/lisp-read-file-test
  (:use #:cl #:zebra)
  (:import-from #:dsmr-mcp/src/lisp-read-file
                #:read-file-collapsed)
  (:import-from #:dsmr-mcp/src/state
                #:get-tool-instance)
  (:import-from #:dsmr-mcp/src/tools/base
                #:tool-handle)
  (:import-from #:dsmr-mcp/src/tools/lisp-read-file)
  (:import-from #:dsmr-mcp/tests/support/fs-fixture
                #:with-temp-project-root
                #:write-fixture-file))

(in-package #:dsmr-mcp/tests/fs/lisp-read-file-test)

;;; Sample Lisp source used throughout these tests.

(defparameter *sample-lisp*
  "(in-package #:cl-user)

(defun foo (x y)
  \"Foo docstring.\"
  (+ x y))

(defun bar (z)
  \"Bar docstring.\"
  (* z z))

(defvar *counter* 0
  \"A counter.\")
"
  "Small Lisp snippet with two defuns, an in-package, and a defvar.")

;;;; -------------------------------------------------------------------------
;;;; Unit tests for read-file-collapsed
;;;; -------------------------------------------------------------------------

(define-test collapsed-view-shows-signatures-only
  "Collapsed mode renders definition signatures with '...' body markers
and includes in-package forms in full."
  (multiple-value-bind (display mode meta)
      (read-file-collapsed *sample-lisp*
                           :collapsed t
                           :source-path #p"test.lisp")
    ;; mode must be lisp-collapsed (no pattern matched)
    (is string= "lisp-collapsed" mode)
    ;; The display must contain collapsed signatures for both defuns.
    ;; A collapsed defun looks like "(defun name args ...)"
    (true (search "defun foo" display))
    (true (search "..." display))
    (true (search "defun bar" display))
    ;; in-package must appear in full (not collapsed to "(in-package ...)")
    (true (search "(in-package" display))
    ;; in-package form should not have "..." appended -- it's shown in full
    (false (search "(in-package ...)" display))
    ;; meta must report 4 total forms (in-package + foo + bar + *counter*)
    (is = 4 (gethash "total_forms" meta))
    ;; in-package is always expanded; no pattern so only 1 form expanded.
    (is = 1 (gethash "expanded_forms" meta))))

(define-test name-pattern-expands-only-matching-form
  "name_pattern regex expands exactly the matching definition; mode becomes
lisp-snippet and expanded_forms is 1."
  (multiple-value-bind (display mode meta)
      (read-file-collapsed *sample-lisp*
                           :collapsed t
                           :name-pattern "^foo$"
                           :source-path #p"test.lisp")
    ;; mode must be lisp-snippet because a pattern matched
    (is string= "lisp-snippet" mode)
    ;; in-package + foo both expanded = 2
    (is = 2 (gethash "expanded_forms" meta))
    ;; The expanded foo body must appear (raw form text)
    (true (search "(+ x y)" display))
    ;; bar must still be collapsed (signature only)
    (true (search "defun bar" display))
    ;; bar's body must not appear in the output
    (false (search "(* z z)" display))))

(define-test raw-mode-slices-by-offset-limit
  "collapsed=nil with limit=3 returns only 3 lines and appends a pagination
footer.  meta reports truncated=t and the correct total_lines."
  (multiple-value-bind (display mode meta)
      (read-file-collapsed *sample-lisp*
                           :collapsed nil
                           :offset 0
                           :limit 3)
    (is string= "raw" mode)
    ;; Footer is present when more lines remain
    (true (search "[Showing lines" display))
    ;; Truncated flag is true (CL boolean, not JSON)
    (true (gethash "truncated" meta))
    ;; total_lines reflects the full file (more than 3 lines)
    (let ((total (gethash "total_lines" meta)))
      ;; zebra (is > expected actual): (> 3 total) must be false, so test (> total 3)
      (is > 3 total))))

(define-test collapsed-view-reads-past-undefined-dispatch-syntax
  "An undefined # sub-character is read together with the string directly after it.
The forms below still appear, the assumption is noted with its line, and an
expanded form keeps the spelling of the source."
  (dolist (syntax '("#@\"/account\"" "#12?\"a\\n\\\"b\""))
    (multiple-value-bind (display mode meta)
        (read-file-collapsed
         (format nil "(in-package #:cl-user)~2%(route home ~A (x)~%  (render x))~2%~
(defun below () 1)~%"
                 syntax)
         :content-pattern "render"
         :source-path #p"routes.lisp")
      (declare (ignore mode))
      (true (search "(defun below" display))
      (true (search (format nil "(route home ~A" syntax) display))
      (true (search "line 3" display))
      (is = 3 (gethash "total_forms" meta))
      (false (gethash "parse_stopped" meta))
      (let ((assumed (gethash "assumed_reads" meta)))
        (is = 1 (length assumed))
        (when (plusp (length assumed))
          (is = 3 (gethash "line" (elt assumed 0)))
          (is string= (string (char (string-left-trim "#0123456789" syntax) 0))
              (gethash "sub_character" (elt assumed 0))))))))

(define-test collapsed-view-reports-where-the-parse-stopped
  "Input the reader cannot get past ends the view with a line that gives the
line, the column, and the reason, and the metadata carries the same facts."
  (loop for (syntax column reason)
          in '(("#<thing>" 9 "sub-character")
               ("#)" 9 "sub-character")
               ("# x" 9 "sub-character")
               ("#@ x" 9 "sub-character")
               ("#@'x" 9 "sub-character")
               ("#@/account" 9 "sub-character")
               ("#@(a b)" 9 "sub-character")
               ("#@|a b|" 9 "sub-character")
               ("#@\"/a\"x" 8 "followed by more text")
               ("#@\"/a
/b\"" 8 "spans lines")
               ("#;x" 9 "sub-character")
               ("#\"x\"" 9 "sub-character")
               ("#[x]" 9 "sub-character")
               ("#\\NoSuchName" 10 "NoSuchName"))
        do (multiple-value-bind (display mode meta)
               (read-file-collapsed
                (format nil "(defun above () 1)~2%(route ~A)~2%(defun below () 1)~%"
                        syntax)
                :source-path #p"routes.lisp")
             (declare (ignore mode))
             (true (search "(defun above" display))
             (false (search "(defun below" display))
             (true (search (format nil "line 3, column ~D" column) display))
             (true (search reason display))
             (true (gethash "parse_stopped" meta))
             (is eql 3 (gethash "parse_stopped_line" meta))
             (is eql column (gethash "parse_stopped_column" meta))
             (true (search reason (gethash "parse_stopped_reason" meta ""))))))

(define-test parse-stops-before-a-form-whose-end-undefined-syntax-hides
  "Undefined # syntax with delimiters or escapes of its own can make several
definitions read as one form.  The parse stops before that form instead, with
or without a reader conditional in front of it, and says why."
  (loop for (first-form last-form reason)
          in '(("(defparameter *a* #?r\"\\\")" "(defparameter *b* #?r\"\\\")" "sub-character")
               ("(defun q (x) (scan #/\"/ x))" "(defun r (x) (scan #/\"/ x))" "spans lines")
               ("(defun q (x) (scan #/a \"/ x))" "(defun r (x) (scan #/a \"/ x))"
                "sub-character")
               ("(defun q (x) (scan #/\" / \" x\"))" "(defun r (x) (scan #/\" / \" x\"))"
                "column 1")
               ("(defun q (x) (scan #/\" / \" x\"))" " (defun r (x) (scan #/\" / \" x\"))"
                "column 1")
               ("#-sbcl (defun q (x) (scan #/\" / \" x\"))"
                "#-sbcl (defun r (x) (scan #/\" / \" x\"))" "column 1"))
        do (multiple-value-bind (display mode meta)
               (read-file-collapsed
                (format nil "(defun above () 1)~2%~A~2%(defun hidden () 1)~2%~A~2%~
(defun below () 2)~%"
                        first-form last-form)
                :source-path #p"merge.lisp")
             (declare (ignore mode))
             (is = 1 (gethash "total_forms" meta))
             (is eql 3 (gethash "parse_stopped_line" meta))
             (true (search reason (gethash "parse_stopped_reason" meta "")))
             (true (search "No form after line 1 was returned" display))
             (false (search "(defun hidden" display)))))

(define-test parse-stops-when-a-later-string-holds-a-line-like-code
  "A string or a |...| symbol below undefined # syntax in the same form may be a
misread of that syntax when a line inside it begins as a form does.  The parse
then stops before the form.  A string of plain lines, one above the syntax, or a
comment or list that spans lines, is no such sign."
  (loop for (form stops) in '(("(page #/\" / \" x\")
 (defun hidden () 1)
 (page #/\" / \" x\")" t)
                              ("(page #/\" / \" x\")
#+sbcl (defun hidden () 1)
#+sbcl (page #/\" / \" x\")" t)
                              ("(page #/\" / \" x\")
'(defun hidden () 1)
'(page #/\" / \" x\")" t)
                              ("(page #/\" / \" x\")
`(defun hidden () 1)
`(page #/\" / \" x\")" t)
                              ("(page #@\"/a\" (x '|one
  (two)|))" t)
                              ("(page #@\"/a\" (x '|one
 two|))" nil)
                              ("(page #@\"/a\" \"(One)

 two; (three) #four
\")" nil)
                              ("(page \"one
 (two)\" #@\"/a\")" nil)
                              ("(page #@\"/a\" #| one
 (two) |# (
 (x)) x)" nil)
                              ("(page #@\"/a\") \"one
 (two)\"" nil))
        do (multiple-value-bind (display mode meta)
               (read-file-collapsed (format nil "(defun above () 1)~2%~A~2%(defvar *z* 2)~%" form)
                                    :source-path #p"later.lisp")
             (declare (ignore mode))
             (is eq stops (gethash "parse_stopped" meta))
             (is eq (not stops) (and (search "(defvar *z*" display) t))
             (when stops
               (is = 1 (gethash "total_forms" meta))
               (is eql 3 (gethash "parse_stopped_line" meta))
               (true (search "a string or symbol"
                             (gethash "parse_stopped_reason" meta "")))))))

(define-test comment-text-at-column-zero-does-not-stop-the-parse
  "Only text inside the form that holds undefined # syntax puts its end in doubt.
A parenthesis in a comment between forms, or in another form, does not."
  (multiple-value-bind (display mode meta)
      (read-file-collapsed
       "(route #@\"/a\") ; first
#|
(defun old () 1)
|#
(route
  #@\"/b\";note
  x)
(defvar *text* \"
(defun quoted () 1)\")
(defun below () 2)
"
       :source-path #p"comments.lisp")
    (declare (ignore mode))
    (is = 4 (gethash "total_forms" meta))
    (false (gethash "parse_stopped" meta))
    (true (search "(defun below" display))))

(define-test definition-under-its-own-reader-conditional-line-is-read
  "A line that begins with a parenthesis above the undefined # syntax cannot come
from a misread of it, so the parse goes on."
  (dolist (conditional '("#-sbcl" "#+sbcl"))
    (multiple-value-bind (display mode meta)
        (read-file-collapsed
         (format nil "~A~%(defun remove-it (name)~%  (rmdir #@\"/tmp\" name))~2%(defun below () 2)~%"
                 conditional)
         :source-path #p"conditional.lisp")
      (declare (ignore mode))
      (false (gethash "parse_stopped" meta))
      (true (search "(defun below" display)))))

(define-test collapsed-view-of-a-whole-file-reports-no-stop
  "A file read to its end carries no note, in its text or its metadata.
Escape and Nul are character names only the running Lisp knows."
  (multiple-value-bind (display mode meta)
      (read-file-collapsed
       (format nil "(defvar *keys* '(#\\Escape #\\Nul #\\Space))~2%(defun below () 1)~%")
       :source-path #p"keys.lisp")
    (declare (ignore mode))
    (true (search "(defun below" display))
    (false (search "stopped" display))
    (false (nth-value 1 (gethash "parse_stopped" meta)))
    (false (nth-value 1 (gethash "assumed_reads" meta)))))

(define-test collapsed-view-reports-a-stop-under-a-named-readtable
  "The standard reader's stop is reported too, without the text of the file."
  (if (find-package :named-readtables)
      (skip "named-readtables is loaded, so the FIND-READTABLE stub cannot be installed")
      (let ((package (make-package :named-readtables :use '())))
        (unwind-protect
             (progn
               (setf (symbol-function (intern "FIND-READTABLE" package))
                     (lambda (designator)
                       (declare (ignore designator))
                       (copy-readtable nil)))
               (loop for (text line reason)
                       in '(("(defun above () 1)

(route #@\"/x\")
" 3 "no dispatch function")
                            ("(defun above () 1)

(defun open ()
" 4 "end of file"))
                     do (multiple-value-bind (display mode meta)
                            (read-file-collapsed text
                                                 :readtable "SITE-SYNTAX"
                                                 :source-path #p"routes.lisp")
                          (declare (ignore mode))
                          (true (search "stopped" display))
                          (true (search reason display))
                          (false (search "STREAM" display))
                          (is eql line (gethash "parse_stopped_line" meta)))))
          (delete-package package)))))

;;;; -------------------------------------------------------------------------
;;;; Tool integration tests (via tool-handle)
;;;; -------------------------------------------------------------------------

(define-test tool-handle-collapsed-view-via-fixture
  "The lisp-read-file MCP tool returns a collapsed view for a .lisp file
written under the session root."
  (with-temp-project-root (session root)
    (let* ((pn       (write-fixture-file root "example.lisp" *sample-lisp*))
           (abs-path (namestring pn))
           (tool     (get-tool-instance session "lisp-read-file"))
           (args     (let ((h (make-hash-table :test 'equal)))
                       (setf (gethash "path" h) abs-path)
                       h))
           (resp     (tool-handle tool 1 args))
           (res      (gethash "result" resp)))
      ;; No error
      (false (gethash "isError" res))
      ;; mode is lisp-collapsed
      (is string= "lisp-collapsed" (gethash "mode" res))
      ;; text contains the collapsed signature
      (let ((text (gethash "text" res)))
        (true (search "defun foo" text))
        (true (search "..." text))))))

(define-test tool-handle-no-root-returns-error
  "When no project root is set the tool returns a typed error rather than
crashing."
  ;; Build a session with nil root.
  (let* ((session (dsmr-mcp/src/state:make-session :id "no-root" :project-root nil))
         (tool    (get-tool-instance session "lisp-read-file"))
         (args    (let ((h (make-hash-table :test 'equal)))
                    (setf (gethash "path" h) "/tmp/anything.lisp")
                    h))
         (resp    (tool-handle tool 1 args))
         (res     (gethash "result" resp)))
    (true (gethash "isError" res))
    (is string= "project-root-not-set" (gethash "error_type" res))))
