;;;; tests/lisp-edit-form-test.lisp
;;;; SPDX-License-Identifier: AGPL-3.0-or-later
;;;;
;;;; Tests for VERB-20: lisp-edit-form structural editor.
;;;; Covers comment preservation on replace, parinfer auto-repair warning,
;;;; and dry-run preview faithfulness.

;; Package evolution guard
(eval-when (:compile-toplevel :load-toplevel :execute)
  (let ((pkg (find-package '#:dsmr-mcp/tests/lisp-edit-form-test)))
    (when pkg
      (sb-ext:without-package-locks (delete-package pkg)))))

(defpackage #:dsmr-mcp/tests/lisp-edit-form-test
  (:use #:cl #:zebra)
  (:import-from #:dsmr-mcp/src/lisp-edit-form
                #:edit-form
                #:validate-and-repair-content)
  (:import-from #:dsmr-mcp/src/parinfer
                #:apply-indent-mode)
  (:import-from #:dsmr-mcp/src/state
                #:get-tool-instance)
  (:import-from #:dsmr-mcp/src/tools/base
                #:tool-handle)
  (:import-from #:dsmr-mcp/src/tools/lisp-edit-form)
  (:import-from #:dsmr-mcp/tests/support/fs-fixture
                #:with-temp-project-root
                #:write-fixture-file))

(in-package #:dsmr-mcp/tests/lisp-edit-form-test)

;;;; -------------------------------------------------------------------------
;;;; Helpers
;;;; -------------------------------------------------------------------------

(defun make-args (&rest kvs)
  (let ((ht (make-hash-table :test 'equal)))
    (loop for (k v) on kvs by #'cddr
          do (setf (gethash k ht) v))
    ht))

;;;; -------------------------------------------------------------------------
;;;; Test: replace preserves surrounding comments and adjacent forms
;;;; -------------------------------------------------------------------------

(define-test replace-preserves-surrounding-comments
  "Replacing a defun leaves its leading comment and adjacent forms intact.
The replaced content appears in the file; surrounding text is untouched."
  (with-temp-project-root (session root)
    (let* ((source ";; Module header comment.

;; This is the foo function.
(defun foo (x)
  \"Foo docstring.\"
  (* x x))

(defun bar (y)
  \"Bar docstring.\"
  (+ y 1))
")
           (pn (write-fixture-file root "test.lisp" source))
           (new-body (format nil "(defun foo (x)~%  \"New foo.\"~%  (1+ x))"))
           (after (multiple-value-bind (updated warning changed-p)
                      (edit-form (namestring root) (namestring pn)
                                 "defun" "foo"
                                 "replace" new-body
                                 :dry-run nil)
                    (declare (ignore updated warning))
                    (assert changed-p () "edit-form did not change the file")
                    (uiop:read-file-string pn))))
      ;; The module header comment must survive.
      (true (search ";; Module header comment." after))
      ;; The foo-specific comment must survive (it is outside the form boundary).
      (true (search ";; This is the foo function." after))
      ;; The new body must be present.
      (true (search "New foo." after))
      (true (search "(1+ x)" after))
      ;; The old body must be gone.
      (false (search "(* x x)" after))
      ;; bar must still be present and intact.
      (true (search "defun bar" after))
      (true (search "(+ y 1)" after)))))

;;;; -------------------------------------------------------------------------
;;;; Test: missing close paren triggers parinfer auto-repair warning
;;;; -------------------------------------------------------------------------

(define-test missing-close-paren-triggers-parinfer-warning
  "Supplying content with a missing closing paren auto-repairs via parinfer
and the result carries a non-nil parinfer_warning (D-07)."
  (with-temp-project-root (session root)
    (let* ((source "(defun foo (x)
  (* x x))
")
           (pn (write-fixture-file root "test.lisp" source))
           ;; Intentionally missing the closing paren for defun.
           (bad-content (format nil "(defun foo (x)~%  (+ x 1)"))
           (result (edit-form (namestring root) (namestring pn)
                              "defun" "foo"
                              "replace" bad-content
                              :dry-run t)))
      ;; Must report would_change = t
      (true (gethash "would_change" result))
      ;; Must carry a parinfer_warning (D-07).
      (true (gethash "parinfer_warning" result))
      ;; The parinfer warning must mention added delimiters.
      (true (search "parinfer" (string-downcase (gethash "parinfer_warning" result))))
      ;; The preview must contain the repaired content.
      (true (search "(+ x 1)" (gethash "preview" result))))))

;;;; -------------------------------------------------------------------------
;;;; Test: dry-run preview text matches the file content from a real apply
;;;; -------------------------------------------------------------------------

(define-test dry-run-preview-matches-apply
  "The dry_run preview is produced by the same code path as the real apply,
so the preview text is byte-identical to the file content after applying
the same edit (D-07 faithfulness)."
  (with-temp-project-root (session root)
    (let* ((source "(defun foo (x)
  (* x x))

(defun bar (y)
  y)
")
           (new-content (format nil "(defun foo (x)~%  (- x 1))"))
           ;; Dry-run first: capture preview.
           (pn-dry (write-fixture-file root "dry.lisp" source))
           (dry-result (edit-form (namestring root) (namestring pn-dry)
                                  "defun" "foo"
                                  "replace" new-content
                                  :dry-run t))
           (preview-text (gethash "preview" dry-result))
           ;; Real apply on a separate copy.
           (pn-real (write-fixture-file root "real.lisp" source)))
      (edit-form (namestring root) (namestring pn-real)
                 "defun" "foo"
                 "replace" new-content
                 :dry-run nil)
      (let ((applied-text (uiop:read-file-string pn-real)))
        ;; The dry-run preview must equal the applied file content exactly.
        (is string= applied-text preview-text)))))

;;;; -------------------------------------------------------------------------
;;;; Test: tool-handle no-root guard
;;;; -------------------------------------------------------------------------

(define-test tool-handle-no-root-returns-error
  "When no project root is set the lisp-edit-form tool returns a typed error
rather than crashing (D-16 no-root guard)."
  (let* ((session (dsmr-mcp/src/state:make-session :id "no-root" :project-root nil))
         (tool    (get-tool-instance session "lisp-edit-form"))
         (args    (make-args "file_path" "/tmp/x.lisp"
                             "form_type" "defun"
                             "form_name" "foo"
                             "operation" "replace"
                             "content"   "(defun foo () nil)"))
         (resp    (tool-handle tool 1 args))
         (res     (gethash "result" resp)))
    (true (gethash "isError" res))
    (is string= "project-root-not-set" (gethash "error_type" res))))

;;;; -------------------------------------------------------------------------
;;;; Test: compound name specs (e.g. sb-alien:define-alien-routine) are matchable
;;;; -------------------------------------------------------------------------

(define-test compound-name-spec-is-matchable
  "A top-level form whose name is a compound spec list — such as the
(\"c-name\" lisp-name) shape used by sb-alien:define-alien-routine — is located
by its Lisp-side symbol name, not stringified as the whole list. A dry-run
replace targeting the Lisp name locates the form and previews correctly."
  (with-temp-project-root (session root)
    (let* ((source ";; Alien bindings.
(sb-alien:define-alien-routine (\"sendmsg\" %scm-sendmsg) sb-alien:long
  (fd sb-alien:int)
  (msg sb-alien:system-area-pointer)
  (flags sb-alien:int))

(defun neighbor (x)
  (1+ x))
")
           (pn (write-fixture-file root "alien.lisp" source))
           (new-content (format nil
                                "(sb-alien:define-alien-routine (\"sendmsg\" %scm-sendmsg) sb-alien:long~%  (fd sb-alien:int)~%  (msg sb-alien:system-area-pointer)~%  (flags sb-alien:unsigned-int))"))
           ;; This call must NOT signal \"Form ... not found\" — the compound
           ;; name spec has to resolve to the Lisp-side symbol %scm-sendmsg.
           (result (edit-form (namestring root) (namestring pn)
                              "define-alien-routine" "%scm-sendmsg"
                              "replace" new-content
                              :dry-run t)))
      ;; The form was located and a real replacement would change the file.
      (true (gethash "would_change" result))
      ;; The preview carries the new content.
      (true (search "sb-alien:unsigned-int" (gethash "preview" result)))
      ;; The old element type is gone from the replaced form's preview.
      (false (search "(flags sb-alien:int)" (gethash "preview" result)))
      ;; The surrounding form is untouched in the preview.
      (true (search "defun neighbor" (gethash "preview" result))))))

;;;; -------------------------------------------------------------------------
;;;; Test: %definition-candidates pulls symbols out of a compound name spec
;;;; -------------------------------------------------------------------------

(define-test definition-candidates-extracts-symbols-from-name-spec
  "%definition-candidates yields a candidate per symbol in a compound name
spec (ignoring C-name strings), while the defstruct-with-options and
(setf name) clauses keep taking precedence."
  ;; Compound spec: the Lisp-side symbol is a candidate; the C-name string is not.
  (is equal '("%scm-sendmsg")
      (dsmr-mcp/src/lisp-edit-form-core::%definition-candidates
       '(sb-alien:define-alien-routine ("sendmsg" %scm-sendmsg) sb-alien:long)
       "define-alien-routine"))
  ;; (setf name) still resolves through its dedicated clause.
  (is equal '("foo" "(setf foo)")
      (dsmr-mcp/src/lisp-edit-form-core::%definition-candidates
       '(defun (setf foo) (v x)) "defun"))
  ;; defstruct-with-options still uses just the struct name.
  (is equal '("point")
      (dsmr-mcp/src/lisp-edit-form-core::%definition-candidates
       '(defstruct (point (:conc-name pt-)) x y) "defstruct"))
  ;; A bare-symbol name is unchanged.
  (is equal '("frobnicate")
      (dsmr-mcp/src/lisp-edit-form-core::%definition-candidates
       '(defun frobnicate (a b)) "defun")))

(define-test two-top-level-forms-in-one-call-is-refused
  "Content holding two top-level forms is refused, and the file is left byte
for byte as it was.

Parinfer repairs a missing delimiter; it cannot repair a payload that is simply
not one form, and asked to try it answers confidently and wrongly. It reads the
payload's indentation as structure, so a docstring continuation flush at column
zero looks like a dedent back to top level: a close paren lands inside the
docstring, the form's own closing paren then looks like an excess one and is
dropped, and the call still reports success. The refusal is what keeps the file
readable."
  (with-temp-project-root (session root)
    (let* ((source "(in-package #:cl-user)

(defun alpha (x)
  \"Alpha docstring.\"
  (* x 2))

(defun gamma (z)
  \"Gamma stays put.\"
  z)
")
           (pn (write-fixture-file root "two-form.lisp" source))
           ;; Two top-level forms in one payload. The second carries a
           ;; multi-line docstring whose continuation lines sit at column zero.
           (two-forms "(defun alpha (x)
  \"Alpha docstring.\"
  (* x 2))

(defun beta (y)
  \"First line of beta docstring.
Second line, flush at column zero.
Third line.\"
  (+ y 1))"))
      ;; The call must refuse outright.
      (fail (edit-form (namestring root) (namestring pn)
                       "defun" "alpha" "replace" two-forms
                       :dry-run nil))
      (let ((after (uiop:read-file-string pn)))
        ;; Nothing was written.
        (is string= source after)
        ;; In particular no close paren was smuggled into a docstring.
        (false (search "docstring.)" after))
        ;; And the form below the target still stands on its own.
        (true (search "(defun gamma (z)" after))))))

(define-test string-continuation-lines-are-not-read-as-indentation
  "apply-indent-mode leaves a multi-line string literal alone.

Leading whitespace on a line that begins inside a string is text, not
indentation. Read as indentation, a docstring continuation flush at column zero
dedents the enclosing form closed: the repair puts a close paren inside the
docstring and then drops the form's real one. Repairing the form below has to
append the single missing paren at the end and change nothing else."
  (let* ((paren-short "(defun alpha (x)
  \"First line of the docstring.
Second line, flush at column zero.
Third line.\"
  (* x 2)")
         (repaired (apply-indent-mode paren-short)))
    ;; No close paren was smuggled into the docstring.
    (false (search "docstring.)" repaired))
    ;; The repair is exactly one appended delimiter, nothing else moved.
    (is string= (concatenate 'string paren-short ")") repaired)))

(define-test forms-around-undefined-dispatch-syntax-are-selectable
  "A form holding undefined # syntax, and the forms below it, can be selected
with their exact text.  A dry run writes nothing and notes the assumption made
about that syntax."
  (with-temp-project-root (session root)
    (let* ((page "(define-page account #@\"/account\" ()
  (render \"account\"))")
           (keys "(define-test escape-is-refused
  (is eql #\\Escape (first-key)))")
           (main "(defun -main ()
  (start))")
           (source (format nil "(in-package #:cl-user)~2%~A~2%~A~2%~A~%" page keys main))
           (pn (write-fixture-file root "pages.lisp" source)))
      (loop for (type name text) in `(("define-page" "account" ,page)
                                      ("define-test" "escape-is-refused" ,keys)
                                      ("defun" "-main" ,main))
            do (let ((result (edit-form (namestring root) (namestring pn)
                                        type name "delete" nil :dry-run t)))
                 (is string= text (gethash "original" result))
                 (true (search "line 3" (gethash "reader_note" result "")))))
      (let* ((args (make-args "file_path" (namestring pn)
                              "form_type" "defun" "form_name" "-main"
                              "operation" "delete" "dry_run" t))
             (res (gethash "result"
                           (tool-handle (get-tool-instance session "lisp-edit-form")
                                        1 args))))
        (true (search "#@ on line 3" (gethash "reader_note" res "")))
        (true (search "NOTE: " (gethash "text" (elt (gethash "content" res) 0)))))
      (is string= source (uiop:read-file-string pn)))))

(define-test missing-form-error-says-where-the-parse-stopped
  "When the parse stopped early, failing to find a form says so and says where.
A file read to its end gets the plain message."
  (with-temp-project-root (session root)
    (flet ((message (source name)
             (let ((pn (write-fixture-file root "stops.lisp" source)))
               (handler-case
                   (progn (edit-form (namestring root) (namestring pn)
                                     "defun" name "delete" nil :dry-run t)
                          "")
                 (error (e) (princ-to-string e))))))
      (let ((stopped (format nil "(defun above () 1)~2%(foo #<x>)~2%(defun below () 1)~%")))
        (true (search "line 3, column 7" (message stopped "below")))
        (true (search "line 3, column 7" (message stopped "above[1]"))))
      (let ((whole (message (format nil "(defun above () 1)~%") "below")))
        (true (search "not found" whole))
        (false (search "stopped" whole))))))

(define-test edit-that-hides-forms-below-is-refused
  "An edit after which the file reads less far than before is refused, in a dry
run and for real, and the file keeps its text.  New text with something
unreadable after its form is refused before that."
  (with-temp-project-root (session root)
    (loop for (tail content normalize expected)
            in '(("(defun beta () 2)" "(defun alpha () 1))" t "of the new text")
                 ("(defun beta () 2)" "(defun alpha () 1) (oops" t "of the new text")
                 ("(defun beta () 2) (open" "(defun alpha () 1) (oops" t "of the new text")
                 ("#<unreadable>" "(defun alpha () 1))" t "of the new text")
                 ;; The comment swallows the form on the same line.
                 ("(defun beta () 2)" "(defun alpha () 1) ; done" nil "hiding 1 form below")
                 ("#-sbcl (defun beta () 2)" "(defun alpha () 1) ; done" nil
                  "hiding 1 form below")
                 ("#+sbcl (defun beta () 2)" "(defun alpha () 1) ; done" nil
                  "hiding 1 form below"))
          do (let* ((source (format nil "(defun alpha () 0) ~A~%" tail))
                    (pn (write-fixture-file root "shorten.lisp" source)))
               (dolist (dry-run '(t nil))
                 (handler-case
                     (progn (edit-form (namestring root) (namestring pn)
                                       "defun" "alpha" "replace" content
                                       :normalize-blank-lines normalize
                                       :dry-run dry-run)
                            (true nil (format nil "~S must be refused" content)))
                   (error (e)
                     (true (search expected (princ-to-string e))
                           (format nil "~S gave: ~A" content e)))))
               (is string= source (uiop:read-file-string pn))))))

(define-test definitions-a-misread-would-merge-survive-every-edit
  "Undefined # syntax with a quote of its own can make the reader run on into the
definitions below.  The form that holds it cannot then be edited, and an edit
above it keeps everything below."
  (with-temp-project-root (session root)
    (loop for (type name first-form last-form)
            in '(("defparameter" "*a*" "(defparameter *a* #?r\"\\\")"
                  "(defparameter *b* #?r\"\\\")")
                 ("defun" "q" "(defun q (x) (scan #/\"/ x))" "(defun r (x) (scan #/\"/ x))")
                 ("defun" "q" "(defun q (x) (scan #/a \"/ x))"
                  "#+sbcl (defun r (x) (scan #/a \"/ x))")
                 ("defun" "q" "(defun q (x) (scan #/\" /))"
                  " (defun r (x) (scan #/\" /))")
                 ("defun" "q" "(defun q (x) (scan #/\" / \" x\"))"
                  "'(defun r (x) (scan #/\" / \" x\"))"))
          do (let* ((below (format nil "~A~2%(defun hidden () 1)~2%~A~2%(defun below () 2)~%"
                                   first-form last-form))
                    (source (format nil "(defun above () 1)~2%~A" below))
                    (pn (write-fixture-file root "merge.lisp" source)))
               (loop for (operation content) in '(("delete" nil)
                                                  ("replace" "(defvar *new* 1)")
                                                  ("insert_before" "(defvar *new* 1)")
                                                  ("insert_after" "(defvar *new* 1)"))
                     do (handler-case
                            (progn (edit-form (namestring root) (namestring pn)
                                              type name operation content)
                                   (true nil (format nil "~A must be refused" operation)))
                          (error (e)
                            (true (search "stopped at line 3" (princ-to-string e)))))
                        (is string= source (uiop:read-file-string pn)))
               (edit-form (namestring root) (namestring pn)
                          "defun" "above" "replace" "(defun above () 2)")
               (is string= (format nil "(defun above () 2)~2%~A" below)
                   (uiop:read-file-string pn))))))

(define-test definitions-a-misread-would-merge-survive-in-any-layout
  "Definitions below a misread survive when they are indented, conditional, quoted,
or backquoted: the form that holds the misread cannot be edited."
  (with-temp-project-root (session root)
    (dolist (literal '("#/\"/" "#/\" /" "#/\" / \" x\"" "#?r\"\\\""))
      (dolist (prefix '(" " "#+sbcl " "#-sbcl " "'" "`"))
        (let* ((source (format nil "(defun q (x) (scan ~A))~2%~A(defun hidden () 1)~2%~
~A(defun r (x) (scan ~A))~%"
                               literal prefix prefix literal))
               (pn (write-fixture-file root "layout.lisp" source)))
          (loop for (operation content) in '(("delete" nil)
                                             ("replace" "(defvar *new* 1)"))
                do (handler-case
                       (progn (edit-form (namestring root) (namestring pn)
                                         "defun" "q" operation content)
                              (true nil (format nil "~A of ~S must be refused"
                                                operation source)))
                     (error (e)
                       (true (search "stopped at line 1" (princ-to-string e)))))
                   (is string= source (uiop:read-file-string pn))))))))

(define-test edit-above-an-existing-stop-is-applied
  "A file that already stops the parse can still be edited above that point,
with every operation."
  (with-temp-project-root (session root)
    (loop for (operation content) in '(("replace" "(defun beta () (list 1 2 3))")
                                       ("replace" "; beta is gone")
                                       ("insert_before" "(defun new () 1)")
                                       ("insert_after" "(defun new () 1)")
                                       ("delete" nil))
          do (let ((pn (write-fixture-file
                        root "stops.lisp"
                        (format nil "(defun alpha () 1)~%; note~%(defun beta () 2)~%~
; more~%(foo #<x>)~%"))))
               (true (nth-value 2 (edit-form (namestring root) (namestring pn)
                                             "defun" "beta" operation content)))
               (true (search "(foo #<x>)" (uiop:read-file-string pn)))))))

(define-test new-text-may-hold-undefined-dispatch-syntax
  "Text holding undefined # syntax, or a character name only the
running Lisp knows, can replace a form or be inserted beside one.  Every other
byte stays as it was, and a dry run notes how the new text was read."
  (with-temp-project-root (session root)
    (let* ((above (format nil ";; Pages.~%(in-package #:cl-user)~2%"))
           (page "(define-page account #@\"/account\" ()
  (render \"account\"))")
           (below (format nil "~2%;; Entry.~%(defun -main ()~%  (start))~%"))
           (source (concatenate 'string above page below))
           (new "(define-page profile #@\"/profile;(.*)\" ()
  (render \"profile\" #\\Escape))"))
      (loop for (operation expected)
              in `(("replace" ,(concatenate 'string above new below))
                   ("insert_before" ,(concatenate 'string above new
                                                  (format nil "~2%") page below))
                   ("insert_after" ,(concatenate 'string above page
                                                 (format nil "~2%") new below)))
            do (let* ((pn (write-fixture-file root "pages.lisp" source))
                      (dry (edit-form (namestring root) (namestring pn)
                                      "define-page" "account" operation new
                                      :dry-run t)))
                 (is string= expected (gethash "preview" dry))
                 (true (search "new text" (gethash "reader_note" dry "")))
                 (is string= source (uiop:read-file-string pn))
                 (edit-form (namestring root) (namestring pn)
                            "define-page" "account" operation new)
                 (is string= expected (uiop:read-file-string pn)))))))

(define-test page-with-a-docstring-of-several-lines-can-be-replaced
  "A docstring of plain lines below undefined # syntax does not stop the parse, in
the file or in the new text."
  (with-temp-project-root (session root)
    (let* ((template "(define-page account #@\"/x\" ()
  \"Show the account.

  The visitor must be signed in (see AUTH), or
  the page redirects.\"
  (render \"~A\"))

(defun -main () 1)
")
           (pn (write-fixture-file root "pages.lisp" (format nil template "account")))
           (new (format nil template "profile")))
      (edit-form (namestring root) (namestring pn) "define-page" "account" "replace"
                 (subseq new 0 (search (format nil "~2%(defun") new)))
      (is string= new (uiop:read-file-string pn))
      (true (gethash "original"
                     (edit-form (namestring root) (namestring pn)
                                "defun" "-main" "delete" nil :dry-run t))))))

(define-test applied-edit-reports-how-the-file-was-read
  "The reply to an applied edit says where the parse of the file stopped and what
was read by assumption, as a dry run does.  An edit of a file read whole and
without assumption carries no note."
  (with-temp-project-root (session root)
    (flet ((reply (source operation content)
             (let ((pn (write-fixture-file root "noted.lisp" source)))
               (gethash "result"
                        (tool-handle
                         (get-tool-instance session "lisp-edit-form") 1
                         (make-args "file_path" (namestring pn)
                                    "form_type" "defun" "form_name" "alpha"
                                    "operation" operation "content" content)))))
           (text (reply)
             (gethash "text" (elt (gethash "content" reply) 0))))
      (let ((source (format nil "(page #@\"/a\")~2%(defun alpha () 1)~2%(foo #<x>)~%")))
        (loop for (operation content facts)
                in '(("delete" nil ("line 5, column 7" "#@ on line 1"))
                     ("replace" "(defun alpha () 1)" ("line 5, column 7" "#@ on line 1"))
                     ("replace" "(defun alpha () #@\"/b\")"
                      ("line 5, column 7" "#@ on line 1" "In the new text: ")))
              do (let ((reply (reply source operation content)))
                   (false (gethash "isError" reply))
                   (true (search "NOTE: " (text reply)))
                   (dolist (fact facts)
                     (true (search fact (gethash "reader_note" reply "")))
                     (true (search fact (text reply)))))))
      (let ((reply (reply (format nil "(defun alpha () 1)~%") "replace" "(defun alpha () 2)")))
        (false (gethash "isError" reply))
        (false (nth-value 1 (gethash "reader_note" reply)))
        (false (search "NOTE" (text reply)))))))

(define-test new-text-the-source-reader-stops-on-is-refused
  "New text is refused, with the place and the reason, unless it is one form the
source reader gets through.  The file keeps its text."
  (with-temp-project-root (session root)
    (let* ((source (format nil "(defun alpha () 0)~2%(defun beta () 2)~%"))
           (pn (write-fixture-file root "refuse.lisp" source)))
      (loop for (content expected)
              in '(("(page #@\"/a\" #\\NoSuchName)" "line 1, column 16")
                   ("(page #@\"/a\" #<x>)" "line 1, column 15")
                   ("(page #@\"/a\" #;x y)" "line 1, column 15")
                   ("(page #@ \"/a\")" "line 1, column 8")
                   ("(page #@\"/a\")
 (page #@\"/b\")" "exactly one top-level form")
                   ("(page #@\"/a\"))" "line 1, column 14 of the new text")
                   ("(page #?r\"a\")" "line 1, column 8 of the new text")
                   ("(page #/\" /)

(page #/\" /)" "line 1, column 7 of the new text")
                   ("(page #@\"/a\") (page" "line 1, column 20")
                   ("(page #@\"/a" "line 1")
                   ("(page #@\"/a\" #.(error \"evaluated\") #<x>)" "line 1, column 37"))
            do (handler-case
                   (progn (edit-form (namestring root) (namestring pn)
                                     "defun" "alpha" "replace" content)
                          (true nil (format nil "~S must be refused" content)))
                 (error (e)
                   (true (search expected (princ-to-string e))
                         (format nil "~S gave: ~A" content e))))
               (is string= source (uiop:read-file-string pn))))))

(define-test parenthesis-repair-leaves-undefined-dispatch-syntax-alone
  "A missing closing parenthesis is added at the end, and nothing inside or
after the undefined # syntax changes, even where its string holds a parenthesis,
a semicolon, or an escaped quote."
  (dolist (paren-short '("(define-page a #@\"/a;(b)\\\")(\" ()
  (render \"a\")"
                         "(define-page a \"Two
lines)\" #@\"/a/b)\" ()
  (render #@\"(x\" #@\"y;\")"))
    (multiple-value-bind (repaired warning)
        (ignore-errors (validate-and-repair-content paren-short))
      (is equal (concatenate 'string paren-short ")") repaired)
      (true (stringp warning)))))

(define-test new-text-for-a-named-readtable-is-one-standard-form
  "Text for a file read through a named readtable is checked by the standard
reader.  It must be one form, with nothing unreadable after it."
  (flet ((check (text)
           (validate-and-repair-content text nil nil "SITE-SYNTAX")))
    (loop for (text expected) in '(("(defun a () 1))" "after the form cannot be read")
                                   ("(defun a () 1) (oops" "after the form cannot be read")
                                   ("(defun a () 1) #| open" "after the form cannot be read")
                                   ("(defun a () 1) (b)" "exactly one top-level form")
                                   ("(page #@\"/a\")" "content parse error"))
          do (handler-case (progn (check text)
                                  (true nil (format nil "~S must be refused" text)))
               (error (e)
                 (true (search expected (princ-to-string e))
                       (format nil "~S gave: ~A" text e)))))
    (is equal "(defun a () 1) ; note" (check "(defun a () 1) ; note"))
    (is equal "(defun a () 1)" (check "(defun a () 1"))))
