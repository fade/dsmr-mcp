;;;; tests/lisp-patch-form-test.lisp
;;;; SPDX-License-Identifier: AGPL-3.0-or-later
;;;;
;;;; Tests for VERB-21: lisp-patch-form scoped exact-text replacement.
;;;; Covers the exact-once invariant, fail-hard structural break semantics
;;;; (file must not be written on error), and the basic replace path.

;; Package evolution guard
(eval-when (:compile-toplevel :load-toplevel :execute)
  (let ((pkg (find-package '#:dsmr-mcp/tests/lisp-patch-form-test)))
    (when pkg
      (sb-ext:without-package-locks (delete-package pkg)))))

(defpackage #:dsmr-mcp/tests/lisp-patch-form-test
  (:use #:cl #:zebra)
  (:import-from #:dsmr-mcp/src/lisp-patch-form
                #:patch-form
                #:patch-operation-error
                #:patch-operation-reason)
  (:import-from #:dsmr-mcp/src/state
                #:get-tool-instance)
  (:import-from #:dsmr-mcp/src/tools/base
                #:tool-handle)
  (:import-from #:dsmr-mcp/src/tools/lisp-patch-form)
  (:import-from #:dsmr-mcp/tests/support/fs-fixture
                #:with-temp-project-root
                #:write-fixture-file))

(in-package #:dsmr-mcp/tests/lisp-patch-form-test)

;;;; -------------------------------------------------------------------------
;;;; Helpers
;;;; -------------------------------------------------------------------------

(defun make-args (&rest kvs)
  (let ((ht (make-hash-table :test 'equal)))
    (loop for (k v) on kvs by #'cddr
          do (setf (gethash k ht) v))
    ht))

;;;; -------------------------------------------------------------------------
;;;; Test: exact match replaces once
;;;; -------------------------------------------------------------------------

(define-test exact-match-replaces-once
  "Patching old_text to new_text within the target form succeeds and the
file on disk reflects the single replacement."
  (with-temp-project-root (session root)
    (let* ((source "(defun foo (x)
  ;; compute result
  (* x x))
")
           (pn (write-fixture-file root "test.lisp" source)))
      (multiple-value-bind (updated changed-p)
          (patch-form (namestring root) (namestring pn)
                      "defun" "foo"
                      "(* x x)" "(+ x x)"
                      :dry-run nil)
        (declare (ignore updated))
        ;; Must report changed.
        (true changed-p))
      (let ((after (uiop:read-file-string pn)))
        ;; New text is present.
        (true (search "(+ x x)" after))
        ;; Old text is gone.
        (false (search "(* x x)" after))
        ;; Comment must be preserved (patch does not touch surrounding text).
        (true (search ";; compute result" after))))))

;;;; -------------------------------------------------------------------------
;;;; Test: structural break fails and does not write
;;;; -------------------------------------------------------------------------

(define-test structural-break-fails-and-writes-nothing
  "A patch whose new_text unbalances the form raises patch-operation-error
and the file on disk is byte-identical to before (D-08: no write on break)."
  (with-temp-project-root (session root)
    (let* ((source "(defun foo (x)
  (+ x 1))
")
           (pn (write-fixture-file root "test.lisp" source))
           (before (uiop:read-file-string pn))
           (error-signalled nil))
      ;; Replace closing paren with something that breaks balance.
      (handler-case
          (patch-form (namestring root) (namestring pn)
                      "defun" "foo"
                      "(+ x 1))" "(+ x 1"
                      :dry-run nil)
        (patch-operation-error ()
          (setf error-signalled t)))
      ;; The error must have been signalled.
      (true error-signalled)
      ;; The file must be byte-identical to before the patch attempt.
      (let ((after (uiop:read-file-string pn)))
        (is string= before after)))))

;;;; -------------------------------------------------------------------------
;;;; Test: ambiguous old_text (matches twice) raises an error
;;;; -------------------------------------------------------------------------

(define-test ambiguous-old-text-errors
  "When old_text matches more than once in the form, patch-operation-error is
signalled (the exact-once invariant, D-08)."
  (with-temp-project-root (session root)
    (let* ((source "(defun foo (x)
  (+ x 1)
  (+ x 1))
")
           (pn (write-fixture-file root "test.lisp" source))
           (error-signalled nil)
           (reason nil))
      (handler-case
          (patch-form (namestring root) (namestring pn)
                      "defun" "foo"
                      "(+ x 1)" "(* x 2)"
                      :dry-run nil)
        (patch-operation-error (e)
          (setf error-signalled t
                reason (patch-operation-reason e))))
      ;; Must signal the error.
      (true error-signalled)
      ;; The reason must mention matching multiple times.
      (true (search "matches" reason)))))

;;;; -------------------------------------------------------------------------
;;;; Test: dry-run does not write
;;;; -------------------------------------------------------------------------

(define-test dry-run-returns-preview-without-writing
  "patch-form dry_run=t returns a preview hash-table and does NOT modify the
file on disk."
  (with-temp-project-root (session root)
    (let* ((source "(defun foo (x)
  (+ x 1))
")
           (pn (write-fixture-file root "test.lisp" source))
           (before (uiop:read-file-string pn))
           (result (patch-form (namestring root) (namestring pn)
                               "defun" "foo"
                               "(+ x 1)" "(* x 2)"
                               :dry-run t)))
      ;; Result must be a hash-table with preview.
      (true (hash-table-p result))
      (true (gethash "would_change" result))
      (true (search "(* x 2)" (gethash "preview" result)))
      ;; File must be unchanged.
      (let ((after (uiop:read-file-string pn)))
        (is string= before after)))))

;;;; -------------------------------------------------------------------------
;;;; Test: tool-handle no-root guard
;;;; -------------------------------------------------------------------------

(define-test tool-handle-no-root-returns-error
  "When no project root is set the lisp-patch-form tool returns a typed error
rather than crashing (D-16 no-root guard)."
  (let* ((session (dsmr-mcp/src/state:make-session :id "no-root" :project-root nil))
         (tool    (get-tool-instance session "lisp-patch-form"))
         (args    (make-args "file_path" "/tmp/x.lisp"
                             "form_type" "defun"
                             "form_name" "foo"
                             "old_text"  "x"
                             "new_text"  "y"))
         (resp    (tool-handle tool 1 args))
         (res     (gethash "result" resp)))
    (true (gethash "isError" res))
    (is string= "project-root-not-set" (gethash "error_type" res))))

(define-test patch-validation-accepts-absent-package-symbols
  "Structural validation of a patched form must not reject forms that contain
package-qualified symbols from packages absent in the dispatcher image.
call-with-lenient-packages must be active during the read-from-string call
so that dsmr-mcp/src/cst::some-fn or similar qualified symbols do not produce
a false patch-operation-error."
  (with-temp-project-root (session root)
    (let* ((source "(defun foo (x)
  (format t \"hello ~A\" x))
")
           (pn (write-fixture-file root "test.lisp" source))
           (error-signalled nil))
      ;; Patch the body to contain a fully-qualified symbol from a package
      ;; that is not in the current image.  If %validate-form-parseable is not
      ;; wrapped in call-with-lenient-packages, this would incorrectly signal
      ;; patch-operation-error with "package does not exist".
      (handler-case
          (patch-form (namestring root) (namestring pn)
                      "defun" "foo"
                      "(format t \"hello ~A\" x)"
                      "(nonexistent-pkg::do-thing x)"
                      :dry-run t)
        (patch-operation-error (e)
          (setf error-signalled t)
          ;; Log the reason for debugging if this unexpectedly fails
          (format *test-debug-output* "unexpected patch error: ~A~%"
                  (patch-operation-reason e))))
      ;; The dry-run must succeed: lenient packages means absent-package
      ;; symbols are read without signalling.
      (false error-signalled
             "patch validation must not reject a form with absent-package qualified symbols"))))

(define-test patch-reads-past-unknown-syntax-and-reports-a-stop
  "A form below undefined # syntax can be patched, a dry run notes how that syntax
was read, and a missing form's error says where the parse stopped."
  (with-temp-project-root (session root)
    (let ((pn (write-fixture-file
               root "pages.lisp"
               (format nil "(define-page home #@\"/\" ())~2%(defun below () 1)~2%~
(foo #<x>)~2%(defun hidden () 1)~%"))))
      (let ((note (gethash "reader_note"
                           (patch-form (namestring root) (namestring pn)
                                       "defun" "below" "1" "2" :dry-run t)
                           "")))
        (true (search "#@" note))
        (true (search "line 5, column 7" note)))
      (handler-case
          (progn (patch-form (namestring root) (namestring pn)
                             "defun" "hidden" "1" "2" :dry-run t)
                 (true nil "a form below the stop must not be found"))
        (patch-operation-error (e)
          (true (search "line 5, column 7" (patch-operation-reason e))))))))

(define-test form-holding-undefined-dispatch-syntax-is-patchable
  "A form holding undefined # syntax can be patched, inside that syntax and
beside it.  Every other byte stays as it was.  A patch the source reader stops
on is refused with the place and the reason."
  (with-temp-project-root (session root)
    (let* ((template ";; Pages.
(define-page account #@\"~A\" ()
  (render \"~A\"))

(defun -main () 1) ; entry
")
           (source (format nil template "/account" "account"))
           (pn (write-fixture-file root "pages.lisp" source)))
      (flet ((patch (old new &rest keys)
               (apply #'patch-form (namestring root) (namestring pn)
                      "define-page" "account" old new keys)))
        (true (search "patched form"
                      (gethash "reader_note"
                               (patch "render \"account\"" "render \"x\"" :dry-run t)
                               "")))
        (loop for (new expected) in '((")) #<x>" "line 2")
                                      ("#\\NoSuchName))" "NoSuchName")
                                      (")" "of the patched form")
                                      (" #?r\"x\"))" "of the patched form")
                                      (")))" "after the form, at line 2, column 22 of")
                                      (")) (more)" "trailing")
                                      (")) ; note" "trailing"))
              do (handler-case
                     (progn (patch "\"account\"))" (concatenate 'string "\"account\"" new))
                            (true nil (format nil "~S must be refused" new)))
                   (patch-operation-error (e)
                     (true (search expected (patch-operation-reason e))
                           (format nil "~S gave: ~A" new e))))
                 (is string= source (uiop:read-file-string pn)))
        (patch "render \"account\"" "render \"profile\"")
        (is string= (format nil template "/account" "profile")
            (uiop:read-file-string pn))
        (patch "#@\"/account\"" "#@\"/profile/(.*)\"")
        (is string= (format nil template "/profile/(.*)" "profile")
            (uiop:read-file-string pn))))))

(define-test page-can-gain-and-keep-a-docstring-of-several-lines
  "A patch can add a docstring of plain lines below undefined # syntax, and the form
can still be patched afterwards."
  (with-temp-project-root (session root)
    (let ((pn (write-fixture-file
               root "pages.lisp"
               (format nil "(define-page account #@\"/x\" ()~%  (render 1))~%"))))
      (flet ((patch (old new)
               (patch-form (namestring root) (namestring pn)
                           "define-page" "account" old new)))
        (patch "(render 1)" (format nil "\"Show it.~2%  Signed in only.\"~%  (render 1)"))
        (patch "(render 1)" "(render 2)")
        (is string= (format nil "(define-page account #@\"/x\" ()~%  \"Show it.~2%  ~
Signed in only.\"~%  (render 2))~%")
            (uiop:read-file-string pn))))))

(define-test applied-patch-reports-how-the-file-was-read
  "The reply to an applied patch says where the parse of the file stopped and what
was read by assumption, as a dry run does.  A patch in a file read whole and
without assumption carries no note."
  (with-temp-project-root (session root)
    (flet ((reply (source old new)
             (let ((pn (write-fixture-file root "noted.lisp" source)))
               (gethash "result"
                        (tool-handle
                         (get-tool-instance session "lisp-patch-form") 1
                         (make-args "file_path" (namestring pn)
                                    "form_type" "defun" "form_name" "alpha"
                                    "old_text" old "new_text" new)))))
           (text (reply)
             (gethash "text" (elt (gethash "content" reply) 0))))
      (let ((source (format nil "(page #@\"/a\")~2%(defun alpha () 1)~2%(foo #<x>)~%")))
        (loop for (new facts)
                in '(("1" ("line 5, column 7" "#@ on line 1"))
                     ("#@\"/b\"" ("line 5, column 7" "#@ on line 1" "In the patched form: ")))
              do (let ((reply (reply source "1" new)))
                   (false (gethash "isError" reply))
                   (true (search "NOTE: " (text reply)))
                   (dolist (fact facts)
                     (true (search fact (gethash "reader_note" reply "")))
                     (true (search fact (text reply)))))))
      (let ((reply (reply (format nil "(defun alpha () 1)~%") "1" "2")))
        (false (gethash "isError" reply))
        (false (nth-value 1 (gethash "reader_note" reply)))
        (false (search "NOTE" (text reply)))))))

(define-test patch-that-hides-forms-below-is-refused
  "A patched form can be sound to the standard reader and still run on in a file
read through a named readtable.  The patch is refused and the file keeps its text."
  (if (find-package :named-readtables)
      (skip "named-readtables is loaded, so the FIND-READTABLE stub cannot be installed")
      (let ((package (make-package :named-readtables :use '()))
            (custom (copy-readtable nil)))
        ;; Here ! starts a comment, which hides the closing parentheses.
        (set-macro-character #\! (get-macro-character #\; custom) nil custom)
        (unwind-protect
             (with-temp-project-root (session root)
               (setf (symbol-function (intern "FIND-READTABLE" package))
                     (constantly custom))
               (let* ((source (format nil "(defun foo (x) (list x))~2%(defun below () 1)~%"))
                      (pn (write-fixture-file root "shorten.lisp" source)))
                 (dolist (dry-run '(t nil))
                   (handler-case
                       (progn (patch-form (namestring root) (namestring pn)
                                          "defun" "foo" "(list x)" "(list ! x)"
                                          :readtable "SITE-SYNTAX" :dry-run dry-run)
                              (true nil "the patch must be refused"))
                     (patch-operation-error (e)
                       (true (search "reading less far" (patch-operation-reason e)))
                       (true (search "of the edited text, not the file on disk"
                                     (patch-operation-reason e))))))
                 (is string= source (uiop:read-file-string pn))))
          (delete-package package)))))
